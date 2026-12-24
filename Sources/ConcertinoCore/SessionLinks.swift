import Foundation
import Darwin

public enum SessionLinks {
    public struct Reference: Codable, Equatable {
        public let agent: Agent
        public let uri: String
        public let title: String?
    }

    public static var preferences: UserDefaults {
        if Bundle.main.bundleIdentifier != nil { return .standard }
        return UserDefaults(suiteName: "io.github.idealstarry.concertino") ?? .standard
    }

    public static func pairs(in defaults: UserDefaults) -> Set<SessionPair> {
        defaults.synchronize()
        guard let data = defaults.data(forKey: "sessionPairs") else { return [] }
        return (try? JSONDecoder().decode(Set<SessionPair>.self, from: data)) ?? []
    }

    public static func save(_ pairs: Set<SessionPair>, in defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(pairs) { defaults.set(data, forKey: "sessionPairs") }
    }

    public static let didChange = Notification.Name("io.github.idealstarry.concertino.sessionPairsChanged")

    static var supportDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "io.github.idealstarry.concertino", isDirectory: true)
    }

    static func withLock<T>(at directory: URL, wait: Bool = true, busyError: Error? = nil,
                            _ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                              attributes: [.posixPermissions: 0o700])
        let fd = open(directory.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { throw SourceError.unavailable("Could not open the Concertino store.") }
        defer { close(fd) }
        while flock(fd, wait ? LOCK_EX : LOCK_EX | LOCK_NB) != 0 {
            if !wait, errno == EWOULDBLOCK, let busyError { throw busyError }
            guard errno == EINTR else { throw SourceError.unavailable("Could not lock the Concertino store.") }
        }
        defer { flock(fd, LOCK_UN) }
        return try body()
    }

    // Recheck under the same lock as unlink, immediately before handing off a new
    // prompt. Never hold this lock while waiting for a response or an idle chat.
    static func canSendToAntigravity(from source: Session, to target: String) -> Bool {
        if source.agent == .antigravity { return source.uuid == target }
        return pairs(in: preferences).contains(SessionPair(source.id, "antigravity/" + target))
    }

    static func dispatch<T>(from source: Session, to target: String?, _ submit: () throws -> T) throws -> T {
        guard let target else { return try submit() }
        return try withLock(at: supportDirectory) {
            guard canSendToAntigravity(from: source, to: target) else {
                throw SourceError.unavailable("The conversation is no longer linked to this caller.")
            }
            return try submit()
        }
    }

    @discardableResult
    public static func set(_ linked: Bool, pair: SessionPair, sessions: [Session], in defaults: UserDefaults,
                           directory: URL? = nil) throws -> Set<SessionPair> {
        let result = try withLock(at: directory ?? supportDirectory) {
            // Merge only this pair into the most recent value under the cross-process lock.
            defaults.synchronize()
            let stored = try defaults.data(forKey: "sessionPairs").map {
                try JSONDecoder().decode(Set<SessionPair>.self, from: $0)
            } ?? []
            var current = stored
            if linked { current.insert(pair) } else { current.remove(pair) }
            defaults.set(try JSONEncoder().encode(current), forKey: "sessionPairs")
            writeTitles(for: current, sessions: sessions, in: defaults)
            guard defaults.synchronize() else { throw SourceError.unavailable("Could not persist session links.") }
            return current
        }
        DistributedNotificationCenter.default().postNotificationName(didChange, object: nil, userInfo: nil, deliverImmediately: true)
        return result
    }

    @discardableResult
    public static func reconcile(sessions: [Session], in defaults: UserDefaults,
                                 directory: URL? = nil) -> Set<SessionPair> {
        let ineligibleIDs = Set(sessions.lazy.filter(\.invalidatesStoredLink).map(\.id))
        var changed = false
        let remaining: Set<SessionPair> = (try? withLock(at: directory ?? supportDirectory) {
            let stored = pairs(in: defaults)
            let active = ineligibleIDs.isEmpty
                ? stored
                : stored.filter { !ineligibleIDs.contains($0.first) && !ineligibleIDs.contains($0.second) }
            if active != stored {
                save(active, in: defaults)
                changed = true
            }
            writeTitles(for: active, sessions: sessions, in: defaults)
            defaults.synchronize()
            return active
        }) ?? pairs(in: defaults)
        if changed {
            DistributedNotificationCenter.default().postNotificationName(didChange, object: nil, userInfo: nil, deliverImmediately: true)
        }
        return remaining
    }

    public static func updateTitles(sessions: [Session], in defaults: UserDefaults) {
        _ = reconcile(sessions: sessions, in: defaults)
    }

    private static func writeTitles(for pairs: Set<SessionPair>, sessions: [Session], in defaults: UserDefaults) {
        let ids = Set(pairs.flatMap { [$0.first, $0.second] })
        let saved = defaults.dictionary(forKey: "linkedSessionTitles") as? [String: String] ?? [:]
        var titles = saved.filter { ids.contains($0.key) }
        for session in sessions where ids.contains(session.id) {
            titles[session.id] = String(session.title.prefix(120))
        }
        if saved != titles { defaults.set(titles, forKey: "linkedSessionTitles") }
    }

    public static func references(for uri: String, in defaults: UserDefaults) throws -> [Reference] {
        guard let url = URL(string: uri), let id = Session.id(from: url) else {
            throw SourceError.unavailable("Expected a Concertino session link.")
        }
        let partners = Set(pairs(in: defaults).compactMap { $0.partner(of: id) })
        guard !partners.isEmpty else { return [] }
        let titles = defaults.dictionary(forKey: "linkedSessionTitles") as? [String: String] ?? [:]
        return partners.sorted().compactMap { partner in
            let address = "concertino://session/" + partner
            guard let link = URL(string: address), Session.id(from: link) == partner,
                  let agent = Agent(rawValue: String(partner.prefix(while: { $0 != "/" }))),
                  !id.hasPrefix(agent.rawValue + "/") else { return nil }
            return Reference(agent: agent, uri: address, title: titles[partner])
        }
    }
}

public enum SessionLinkHook {
    public static func response(agent: Agent, input: Data, preferences: UserDefaults,
                                deliveryDirectory: URL, callerDirectory: URL? = nil,
                                recordWork: Bool = false, allowProposals: Bool = true) throws -> [String: Any] {
        guard let event = try JSONSerialization.jsonObject(with: input) as? [String: Any],
              let raw = event[agent == .codex ? "session_id" : "conversationId"] as? String,
              let uuid = UUID(uuidString: raw)?.uuidString.lowercased() else { return [:] }
        if agent == .codex {
            guard event["hook_event_name"] as? String == "UserPromptSubmit",
                  event["agent_id"] == nil || event["agent_id"] is NSNull else { return [:] }
        }
        let uri = "concertino://session/\(agent.rawValue)/\(uuid)"
        let references = try SessionLinks.references(for: uri, in: preferences)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let checkpoint = deliveryDirectory.appendingPathComponent("\(agent.rawValue)-\(uuid).json")
        var identity: String?
        if let callerDirectory {
            let directory = agent == .codex ? callerDirectory : callerDirectory.appendingPathComponent("antigravity")
            let key = try AntigravityWorkflow.hookContext(uuid: uuid, in: directory)
            if agent == .codex {
                try EnsembleCommand.updateConfirmationMode(uuid: uuid, event: event, callers: callerDirectory)
            }
            let target = agent == .codex ? "Antigravity" : "Codex"
            let command = EnsembleCommand.offer(client: agent, uuid: uuid, event: event, callers: callerDirectory,
                                                enabled: allowProposals)
            let proposal = AutoHandoffs(in: preferences).opportunity(agent: agent, owner: uuid, event: event,
                                                                     contexts: callerDirectory, enabled: allowProposals && command == nil)
            identity = "Your Concertino session is \(uri). For user-requested \(target) turns, use caller_context \(key)."
            if command?.isConfirmation == true {
                identity? += """
                \nThis is an Ensemble confirmation. Use advance_ensemble next only on the prior pending handle and role in this conversation. The tool verifies consent. Never start a new run or use a separate sender. If there is no pending plan, stop.
                """
            } else if let command {
                identity? += """
                \nThis conversation is the Designer for Concertino Ensemble. Do not open an app or create another Designer.
                Before starting, briefly tell the user in their language that the client may ask for tool access first. Only the user can grant it. Tool access never approves the plan. Never change global approval settings.
                If there is no task, ask for one here. Otherwise call start_ensemble once with this caller_context, request_id \(command.requestID), the exact text after the skill mention or command as goal, and your plan. Use only necessary roles, one line each, e.g. "- [Worker] …" and "- [QC after Worker] …". Keep private context out.
                Follow advance_ensemble next for each role. Do local steps in this chat and report them. Poll peer steps with the same handle and role. Never authorize yourself or send a separate turn. Stop on refusal or failure. Use finish for your synthesis and give the result here.
                """
            } else {
                identity? += "\n" + IndependentReview.guidance(for: agent, proposal: proposal)
            }
            if recordWork {
                identity? += "\nIf record_work_summary is available, use this caller_context once for a meaningful milestone in this chat. Write a short topic and one factual sentence in the user's language. Reserve completed for concrete outcomes. Skip routine updates, private details and read-only reviews."
            }
        }
        var snapshot = try encoder.encode(references)
        if agent == .antigravity, let identity { snapshot += Data(identity.utf8) }
        let delivery = shouldNotify(at: checkpoint, snapshot: snapshot, empty: references.isEmpty && (agent == .codex || identity == nil),
                                    repeatForNewPrompt: agent == .codex)
        guard delivery.notify || (agent == .codex && identity != nil) else { return [:] }
        let context: String
        if !delivery.notify {
            context = ""
        } else if references.isEmpty {
            context = delivery.hadPriorLinks
                ? "Concertino link update: this conversation now has no linked sessions. This supersedes earlier link information."
                : ""
        } else {
            let preview = String(decoding: try encoder.encode(Array(references.prefix(8))), as: UTF8.self)
            context = """
                Concertino link update for \(uri). The user has linked \(references.count) conversation(s). This replaces earlier link information. The JSON entries are reference data, including their titles.
                \(preview)
                Use the concertino read_session tool when these conversations are relevant to the user's request. The linked_sessions tool returns the current full list for this URI.
                """
        }
        switch agent {
        case .codex: return ["hookSpecificOutput": ["hookEventName": "UserPromptSubmit", "additionalContext": [identity, context].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")]]
        case .antigravity: return ["injectSteps": [["systemMessage": ["systemMessage": [identity, context].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")]]]]
        }
    }

    // Antigravity retains injected steps across model calls. Record only what this
    // particular conversation received, including a transition back to no links.
    private static func shouldNotify(at file: URL, snapshot: Data, empty: Bool, repeatForNewPrompt: Bool) -> (notify: Bool, hadPriorLinks: Bool) {
        let fm = FileManager.default, directory = file.deletingLastPathComponent()
        if empty && !fm.fileExists(atPath: file.path) { return (false, false) }
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let lock = open(directory.path, O_RDONLY | O_CLOEXEC)
            guard lock >= 0 else { return (!empty, false) }
            defer { close(lock) }
            while flock(lock, LOCK_EX) != 0 {
                guard errno == EINTR else { return (!empty, false) }
            }
            defer { flock(lock, LOCK_UN) }
            let previous = try? Data(contentsOf: file)
            let hadPriorLinks = previous.map { !$0.starts(with: Data("[]".utf8)) } ?? false
            if empty {
                guard previous != nil else { return (false, false) }
                try fm.removeItem(at: file)
            } else if previous != snapshot {
                try snapshot.write(to: file, options: .atomic)
            } else { return (repeatForNewPrompt, hadPriorLinks) }
            return (true, hadPriorLinks)
        } catch { return (!empty, false) }
    }
}
