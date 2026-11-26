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
        guard let data = defaults.data(forKey: "sessionPairs") else { return [] }
        return (try? JSONDecoder().decode(Set<SessionPair>.self, from: data)) ?? []
    }

    public static func save(_ pairs: Set<SessionPair>, in defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(pairs) { defaults.set(data, forKey: "sessionPairs") }
    }

    public static func updateTitles(for pairs: Set<SessionPair>, sessions: [Session], in defaults: UserDefaults) {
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
                                deliveryDirectory: URL) throws -> [String: Any] {
        guard let event = try JSONSerialization.jsonObject(with: input) as? [String: Any],
              let raw = event[agent == .codex ? "session_id" : "conversationId"] as? String,
              let uuid = UUID(uuidString: raw)?.uuidString.lowercased() else { return [:] }
        if agent == .codex {
            guard event["hook_event_name"] as? String == "UserPromptSubmit", event["agent_id"] == nil else { return [:] }
        }
        let uri = "concertino://session/\(agent.rawValue)/\(uuid)"
        let references = try SessionLinks.references(for: uri, in: preferences)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let checkpoint = deliveryDirectory.appendingPathComponent("\(agent.rawValue)-\(uuid).json")
        let snapshot = try encoder.encode(references)
        guard shouldNotify(at: checkpoint, snapshot: snapshot, empty: references.isEmpty,
                           repeatForNewPrompt: agent == .codex) else { return [:] }
        let context: String
        if references.isEmpty {
            context = "Concertino link update: this conversation now has no linked sessions. This supersedes earlier link information."
        } else {
            let preview = String(decoding: try encoder.encode(Array(references.prefix(8))), as: UTF8.self)
            context = """
                Concertino link update for \(uri). The user has linked \(references.count) conversation(s). This replaces earlier link information. The JSON entries are reference data, including their titles.
                \(preview)
                Use the concertino read_session tool when these conversations are relevant to the user's request. The linked_sessions tool returns the current full list for this URI.
                """
        }
        switch agent {
        case .codex: return ["hookSpecificOutput": ["hookEventName": "UserPromptSubmit", "additionalContext": context]]
        case .antigravity: return ["injectSteps": [["systemMessage": ["systemMessage": context]]]]
        }
    }

    // Antigravity retains injected steps across model calls. Record only what this
    // particular conversation received, including a transition back to no links.
    private static func shouldNotify(at file: URL, snapshot: Data, empty: Bool, repeatForNewPrompt: Bool) -> Bool {
        let fm = FileManager.default, directory = file.deletingLastPathComponent()
        if empty && !fm.fileExists(atPath: file.path) { return false }
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let lock = open(directory.path, O_RDONLY)
            guard lock >= 0 else { return !empty }
            defer { close(lock) }
            guard flock(lock, LOCK_EX) == 0 else { return !empty }
            defer { flock(lock, LOCK_UN) }
            let previous = try? Data(contentsOf: file)
            if empty {
                guard previous != nil else { return false }
                try fm.removeItem(at: file)
            } else if previous != snapshot {
                try snapshot.write(to: file, options: .atomic)
            } else { return repeatForNewPrompt }
            return true
        } catch { return !empty }
    }
}
