import CryptoKit
import Darwin
import Foundation

private struct AntigravityTurn: Codable {
    let uri: String
    let callerURI: String
    let projectPath: String
    let projectID: String
    let requestID: String
    var observedModel: String? = nil
    var replyOffset: Int? = nil
    var replyLength: Int? = nil
}

public typealias AntigravityTurnStatus = AgentTurnStatus

public enum AntigravityWorkflow {
    private static let fm = FileManager.default
    private static var agyRoot: URL { fm.homeDirectoryForCurrentUser.appendingPathComponent(".gemini/antigravity") }
    private static var storage: URL { SessionLinks.supportDirectory.appendingPathComponent("AgentTurns") }

    // A shared MCP host may lack a thread ID. The Codex prompt hook hands the actual
    // caller an opaque context, so a title, project path or arbitrary URI cannot select a chat.
    static func hookContext(uuid: String, in directory: URL) throws -> String {
        let file = directory.appendingPathComponent(uuid)
        return try SessionLinks.withLock(at: directory) {
            if !fm.fileExists(atPath: file.path) {
                try Data(UUID().uuidString.lowercased().utf8).write(to: file, options: .atomic)
            }
            return uuid + "." + (try String(contentsOf: file, encoding: .utf8))
        }
    }

    private static func caller(_ context: String?) throws -> Session {
        let env = ProcessInfo.processInfo.environment
        var uuid = env["CODEX_THREAD_ID"].flatMap(UUID.init(uuidString:))?.uuidString.lowercased()
        if let context {
            let parts = context.split(separator: ".")
            guard parts.count == 2, let id = UUID(uuidString: String(parts[0]))?.uuidString.lowercased(),
                  uuid == nil || uuid == id,
                  let saved = try? String(contentsOf: SessionLinks.supportDirectory.appendingPathComponent("CallerContexts/" + id), encoding: .utf8),
                  saved == String(parts[1]) else { throw SourceError.unavailable("Invalid Codex caller context.") }
            uuid = id
        }
        guard let uuid else {
            throw SourceError.unavailable("Pass the caller_context supplied with this Codex prompt. If it is missing, open /hooks in Codex, check that the Concertino UserPromptSubmit hook is enabled and trusted, then submit a new prompt.")
        }
        return try codexSession(uuid)
    }

    private static func codexSession(_ uuid: String) throws -> Session {
        let home = ProcessInfo.processInfo.environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) } ?? fm.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        guard let session = CodexSource.index(at: home).sessions.first(where: { $0.uuid == uuid }), session.canLink else {
            throw SourceError.unavailable("The calling Codex chat must be an active main conversation in a local project.")
        }
        return session
    }

    public static func run(prompt: String, requestID: String, callerContext: String?, projectPath: String?, uri: String?, surface: String? = nil, model: String? = nil, effort: String? = nil, waitSeconds: Int = 15) throws -> AntigravityTurnStatus {
        guard (0...25).contains(waitSeconds), let request = UUID(uuidString: requestID)?.uuidString.lowercased(),
              !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, prompt.utf8.count <= 64_000,
              !prompt.utf8.contains(0) else { throw SourceError.unavailable("Provide a request UUID and a nonempty prompt of up to 64 KB.") }
        let source = try caller(callerContext)
        let root: String
        if let projectPath, let path = canonicalRoot(projectPath), source.roots.contains(path) { root = path }
        else if projectPath == nil, source.roots.count == 1 { root = source.roots[0] }
        else { throw SourceError.unavailable("Choose a project_path belonging to this Codex conversation.") }

        let target: String?
        if let uri {
            guard let url = URL(string: uri), let id = Session.id(from: url), id.hasPrefix("antigravity/"),
                  SessionLinks.pairs(in: SessionLinks.preferences).contains(SessionPair(id, source.id)) else {
                throw SourceError.unavailable("Use an Antigravity session link paired with the calling Codex chat.")
            }
            target = String(id.dropFirst("antigravity/".count))
        } else { target = nil }

        let job = storage.appendingPathComponent("Requests/\(source.uuid)/\(request)")
        let receipt = job.appendingPathComponent("receipt.json")
        if let surface, !["cli", "desktop"].contains(surface) { throw SourceError.unavailable("Unknown Antigravity surface.") }
        let surfaceFile = job.appendingPathComponent("surface")
        let selected = try SessionLinks.withLock(at: job) { () -> String in
            let stored = try? String(contentsOf: surfaceFile, encoding: .utf8)
            let legacy = fm.fileExists(atPath: job.appendingPathComponent("input").path)
            let existing = stored ?? (legacy ? "cli" : nil)
            let mode: String
            if let existing, fm.fileExists(atPath: receipt.path) {
                mode = existing
            } else if let target {
                mode = try DesktopAgentTurn.surface(of: target)
                if let existing, existing != mode {
                    // Older builds could record CLI while the native desktop body was syncing.
                    let dispatched = ["pending.ndjson", "outcome.json", "desktop-id", "receipt.json"].contains {
                        fm.fileExists(atPath: job.appendingPathComponent($0).path)
                    }
                    guard !dispatched else {
                        throw SourceError.unavailable("An earlier version attempted this request on another surface. Check the original conversation before issuing a new turn.")
                    }
                }
            } else { mode = existing ?? surface ?? "desktop" }
            if let surface, surface != mode { throw SourceError.unavailable("This conversation or request belongs to the " + mode + " surface.") }
            if stored != mode { try Data(mode.utf8).write(to: surfaceFile, options: .atomic) }
            return mode
        }
        let selection = try ModelSelection(model: model, effort: effort, desktop: selected == "desktop")
        let ticket = Ticket(prompt: prompt, root: root, target: target, surface: selected, selection: selection)
        try SessionLinks.withLock(at: job) {
            let fingerprint = digest((target ?? "create") + "\0" + root + "\0" + prompt + (selection?.fingerprint ?? ""))
            let key = job.appendingPathComponent("input")
            if fm.fileExists(atPath: key.path) {
                guard try String(contentsOf: key, encoding: .utf8) == fingerprint else {
                    throw SourceError.unavailable("This request_id belongs to a different turn.")
                }
            } else { try Data(fingerprint.utf8).write(to: key, options: .atomic) }
            try AgentTurnWorker.start(ticket: ticket, job: job, owner: source.uuid, request: request, command: "--antigravity-turn-worker") {
                if selected == "desktop" { _ = try desktopProject(for: ticket, job: job, owner: source.uuid, request: request) }
            }
        }
        let deadline = ProcessInfo.processInfo.systemUptime + Double(waitSeconds)
        repeat {
            if fm.fileExists(atPath: receipt.path) {
                let turn = try JSONDecoder().decode(AntigravityTurn.self, from: Data(contentsOf: receipt))
                return AntigravityTurnStatus(surface: selected, status: "completed", requestID: request, callerURI: source.link.absoluteString,
                                             projectPath: root, uri: turn.uri, projectID: turn.projectID, observedModel: turn.observedModel,
                                             replyOffset: turn.replyOffset, replyLength: turn.replyLength)
            }
            try AgentTurnWorker.checkFailure(in: job)
            if fm.fileExists(atPath: job.appendingPathComponent("syncing").path) || ProcessInfo.processInfo.systemUptime >= deadline { break }
            Thread.sleep(forTimeInterval: 0.1)
        } while true
        let outcome = job.appendingPathComponent("outcome.json")
        let recordedID = (try? JSONDecoder().decode(Outcome.self, from: Data(contentsOf: outcome)))?.uuid
        let desktopID = try? String(contentsOf: job.appendingPathComponent("desktop-id"), encoding: .utf8)
        let id = target ?? desktopID ?? recordedID ?? (try? parse(job.appendingPathComponent("pending.ndjson"), initialOnly: true))?.uuid
        let syncing = fm.fileExists(atPath: job.appendingPathComponent("syncing").path)
        return AntigravityTurnStatus(surface: selected, status: syncing ? "syncing" : "running", requestID: request, callerURI: source.link.absoluteString,
                                     projectPath: root, uri: id.map { "concertino://session/antigravity/" + $0 }, projectID: nil)
    }

    private struct ModelSelection: Codable {
        static let levels = ["low", "medium", "high", "xhigh", "max"]
        let model: String?
        let effort: String?

        init?(model: String?, effort: String?, desktop: Bool) throws {
            if model == nil && effort == nil { return nil }
            if let model, model.range(of: #"^[a-z0-9][a-z0-9_.-]{0,127}$"#, options: .regularExpression) == nil || model.contains(where: { $0.isWhitespace }) {
                throw SourceError.unavailable("Use a model ID from agy models.")
            }
            if let effort, !Self.levels.contains(effort) { throw SourceError.unavailable("Unknown reasoning effort.") }
            if desktop && model == nil { throw SourceError.unavailable("Choose a desktop model as well as an effort level.") }
            if let tail = model?.split(separator: "-").last, Self.levels.contains(String(tail)), let effort, String(tail) != effort {
                throw SourceError.unavailable("The model variant and requested effort disagree.")
            }
            self.model = model
            self.effort = effort
        }

        var fingerprint: String { "\0model=" + (model ?? "") + "\0effort=" + (effort ?? "") }
        var cliFlags: [String] { (model.map { ["--model", $0] } ?? []) + (effort.map { ["--effort", $0] } ?? []) }
        var desktopVariant: String? {
            guard let model, let effort, !model.hasSuffix("-" + effort) else { return model }
            return model + "-" + effort
        }
    }

    private struct Ticket: Codable {
        let prompt: String
        let root: String
        let target: String?
        let surface: String?
        let selection: ModelSelection?
    }

    public static func work(owner: String, request: String) {
        guard UUID(uuidString: owner)?.uuidString.lowercased() == owner,
              UUID(uuidString: request)?.uuidString.lowercased() == request else { return }
        let job = storage.appendingPathComponent("Requests/\(owner)/\(request)")
        let ticketFile = job.appendingPathComponent("ticket.json")
        defer { try? fm.removeItem(at: ticketFile) }
        do {
            let ticket = try JSONDecoder().decode(Ticket.self, from: Data(contentsOf: ticketFile))
            let source = try codexSession(owner)
            guard source.roots.contains(ticket.root) else { throw SourceError.unavailable("The caller's project has changed.") }
            if ticket.surface == "desktop" {
                try finishDesktop(source: source, request: request, job: job, ticket: ticket)
            } else { try finish(source: source, request: request, job: job, ticket: ticket) }
        } catch {
            try? Data(error.localizedDescription.utf8).write(to: job.appendingPathComponent("error"), options: .atomic)
        }
    }

    private static func connectedDesktopProject(for root: String) throws -> String {
        let projects = AntigravitySource.projectPaths(at: agyRoot).filter { $0.value.contains(root) }
        let connected = DesktopAgentTurn.configuredProjects().intersection(projects.keys)
        guard connected.count == 1, let project = connected.first else {
            throw SourceError.unavailable("Connect exactly one Antigravity Desktop project for this folder in Concertino, then retry the same request.")
        }
        return project
    }

    private static func desktopProject(for ticket: Ticket, job: URL, owner: String, request: String) throws -> String {
        let binding = job.appendingPathComponent("desktop-project")
        let existingChat = ticket.target ?? (try? String(contentsOf: job.appendingPathComponent("desktop-id"), encoding: .utf8))
        let recovery = existingChat.flatMap(UUID.init(uuidString:)).map {
            " Open the original conversation: concertino://session/antigravity/" + $0.uuidString.lowercased()
        } ?? ""
        let project: String
        if fm.fileExists(atPath: binding.path) {
            project = try String(contentsOf: binding, encoding: .utf8)
            guard UUID(uuidString: project) != nil else {
                throw SourceError.unavailable("The saved desktop project is invalid. Check the original request." + recovery)
            }
        } else {
            // Older builds left authoritative dispatch evidence in the original project queue.
            let recorded = try DesktopAgentTurn.recordedProjects(owner: owner, request: request)
            if recorded.count == 1, let original = recorded.first { project = original }
            else if !recorded.isEmpty || (ticket.target == nil && existingChat != nil) {
                throw SourceError.unavailable("An earlier desktop delivery could not be tied to one project. Check the original request." + recovery)
            } else { project = try connectedDesktopProject(for: ticket.root) }
            try Data(project.utf8).write(to: binding, options: .atomic)
        }
        guard (try? connectedDesktopProject(for: ticket.root)) == project else {
            throw SourceError.unavailable("This request belongs to the original Antigravity project. Restore that binding to retry it." + recovery)
        }
        return project
    }

    private struct DesktopPending: Codable, Equatable {
        let project: String
        let owner: String
        let request: String

        var recorded: Bool {
            DesktopAgentTurn.dispatchRecorded(project: project, owner: owner, request: request)
        }
    }

    private struct DesktopReply: Codable {
        let conversation: String
        let step: Int
        let textHash: String

        func matches(_ message: Message) -> Bool {
            !message.isUser && message.id == step && digest(message.text) == textHash
        }
    }

    private static func finishDesktop(source: Session, request: String, job: URL, ticket: Ticket) throws {
        let project = try desktopProject(for: ticket, job: job, owner: source.uuid, request: request)
        let variant = ticket.selection?.desktopVariant
        let lock = ticket.target.map { "chat-" + $0 } ?? "desktop-create-" + source.uuid + "-" + request
        let lockDirectory = storage.appendingPathComponent("Locks/" + lock)
        let pending = DesktopPending(project: project, owner: source.uuid, request: request)
        try SessionLinks.withLock(at: lockDirectory) {
            let inFlight = lockDirectory.appendingPathComponent("desktop-pending.json")
            let replyFile = job.appendingPathComponent("desktop-reply.json")
            let confirmed = fm.fileExists(atPath: replyFile.path)
                ? try JSONDecoder().decode(DesktopReply.self, from: Data(contentsOf: replyFile)) : nil
            var ownsPending = false
            defer { if ownsPending && !pending.recorded { try? fm.removeItem(at: inFlight) } }
            var afterStep: Int?
            var legacyCount = 0
            if let target = ticket.target {
                guard SessionLinks.pairs(in: SessionLinks.preferences).contains(SessionPair(source.id, "antigravity/" + target)),
                      try DesktopAgentTurn.surface(of: target) == "desktop" else {
                    throw SourceError.unavailable("A linked desktop conversation is required to continue this turn.")
                }
                var session = try indexed(target, root: ticket.root)
                session.sourceFile = DesktopAgentTurn.desktopBody(target)
                guard session.projectID == project else { throw SourceError.unavailable("Wrong desktop project.") }
                if confirmed == nil {
                    if fm.fileExists(atPath: inFlight.path) {
                        let prior = try JSONDecoder().decode(DesktopPending.self, from: Data(contentsOf: inFlight))
                        if prior != pending && prior.recorded {
                            try DesktopAgentTurn.checkWorker(project: project)
                            throw SourceError.unavailable("An earlier desktop turn is still awaiting confirmation. Retry its request_id to recover it before sending another turn.")
                        }
                    }
                    let cursor = job.appendingPathComponent("desktop-cursor")
                    if pending.recorded {
                        let baseline = job.appendingPathComponent("desktop-baseline")
                        if fm.fileExists(atPath: cursor.path) {
                            afterStep = try JSONDecoder().decode(Int.self, from: Data(contentsOf: cursor))
                        } else {
                            guard fm.fileExists(atPath: baseline.path) else {
                                throw SourceError.unavailable("The earlier desktop request has no transcript position. Check the original conversation before sending again.")
                            }
                            legacyCount = try JSONDecoder().decode(Int.self, from: Data(contentsOf: baseline))
                        }
                    } else {
                        try waitForDesktopIdle(target, project: project)
                        guard let prior = try? LocalIndex.messages(for: session) else {
                            throw SourceError.unavailable("The desktop transcript is not readable yet. Retry this same request after it syncs.")
                        }
                        let step = prior.last?.id ?? -1
                        try JSONEncoder().encode(step).write(to: cursor, options: .atomic)
                        afterStep = step
                    }
                    try JSONEncoder().encode(pending).write(to: inFlight, options: .atomic)
                    ownsPending = true
                }
            }
            // The chat may have spent time waiting for another turn before dispatch.
            _ = try desktopProject(for: ticket, job: job, owner: source.uuid, request: request)
            let uuid: String, prompt: String
            var uncertain: DesktopAgentTurn.UncertainDelivery?
            if let confirmed {
                guard UUID(uuidString: confirmed.conversation) != nil,
                      ticket.target == nil || ticket.target == confirmed.conversation else {
                    throw SourceError.unavailable("The saved desktop reply does not match this request.")
                }
                uuid = confirmed.conversation
                prompt = ticket.prompt
            } else {
                do {
                    let acknowledgement = try DesktopAgentTurn.send(.init(project: project, target: ticket.target, prompt: ticket.prompt,
                                                                          model: ticket.target == nil ? variant : nil),
                                                                    owner: source.uuid, request: request)
                    try Data(acknowledgement.uuid.utf8).write(to: job.appendingPathComponent("desktop-id"), options: .atomic)
                    uuid = acknowledgement.uuid
                    prompt = acknowledgement.prompt
                } catch let error as DesktopAgentTurn.UncertainDelivery {
                    // The target and saved step cursor let an existing chat prove delivery from native history.
                    guard let target = ticket.target, afterStep != nil else { throw error }
                    uuid = target
                    prompt = ticket.prompt
                    uncertain = error
                }
            }
            // The official send call can return before the model responds. Polling this
            // request reuses its dispatch receipt, including after an MCP disconnect.
            var idleChecks = 0
            while true {
                if fm.fileExists(atPath: DesktopAgentTurn.desktopBody(uuid).path), try DesktopAgentTurn.idle(uuid, project: project) == true {
                    let agent = try indexed(uuid, root: ticket.root)
                    guard agent.projectID == project else { throw SourceError.unavailable("Unexpected desktop project.") }
                    var native = agent
                    native.sourceFile = DesktopAgentTurn.desktopBody(uuid)
                    let (messages, sidecarInputs) = try AntigravitySource.transcript(in: native)
                    let delta = afterStep.map { step in messages.drop(while: { $0.id <= step }) } ?? messages.dropFirst(legacyCount)
                    let reply: Message?
                    if let confirmed { reply = messages.first(where: confirmed.matches) }
                    else { reply = desktopReply(after: delta, prompt: prompt, sidecarInputs: ticket.target == nil ? nil : sidecarInputs) }
                    if let reply {
                        if confirmed == nil {
                            let anchor = DesktopReply(conversation: uuid, step: reply.id, textHash: digest(reply.text))
                            try JSONEncoder().encode(anchor).write(to: replyFile, options: .atomic)
                        }
                        let originalPending = try? JSONDecoder().decode(DesktopPending.self, from: Data(contentsOf: inFlight))
                        if originalPending == pending {
                            try fm.removeItem(at: inFlight)
                            ownsPending = false
                        }
                        let readable = try agent.sourceFile == native.sourceFile ? messages : LocalIndex.messages(for: agent)
                        guard let offset = SessionLinkReader.offset(of: reply, in: readable) else {
                            try Data().write(to: job.appendingPathComponent("syncing"), options: .atomic)
                            return
                        }
                        if ticket.target == nil { try SessionLinks.set(true, pair: SessionPair(source.id, agent.id), sessions: [source, agent], in: SessionLinks.preferences) }
                        var observed: String?
                        if let variant {
                            let evidence = try? DesktopAgentTurn.model(in: native.sourceFile, reply: reply.id)
                            guard evidence?.matches(variant) == true else {
                                throw SourceError.unavailable("Requested " + variant + "; the desktop reply recorded " + (evidence?.label ?? "no verifiable model") + ". Conversation: " + agent.link.absoluteString)
                            }
                            observed = evidence?.label
                        }
                        let result = AntigravityTurn(uri: agent.link.absoluteString, callerURI: source.link.absoluteString, projectPath: ticket.root, projectID: project,
                                                     requestID: request, observedModel: observed, replyOffset: offset, replyLength: reply.text.count)
                        try JSONEncoder().encode(result).write(to: job.appendingPathComponent("receipt.json"), options: .atomic)
                        return
                    }
                    idleChecks += 1
                    if idleChecks >= 20 {
                        throw SourceError.unavailable("Desktop is idle without a completed reply. Retry this same request to check again: " + agent.link.absoluteString)
                    }
                } else {
                    idleChecks = 0
                }
                if let uncertain { throw uncertain }
                try DesktopAgentTurn.checkWorker(project: project)
                Thread.sleep(forTimeInterval: 1)
            }
        }
    }

    private static func desktopReply(after messages: ArraySlice<Message>, prompt: String, sidecarInputs: Set<Int>?) -> Message? {
        let expected = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        func matches(_ message: Message) -> Bool { message.text.trimmingCharacters(in: .whitespacesAndNewlines) == expected }
        let input: Int
        if let sidecarInputs {
            let matching = messages.indices.filter { sidecarInputs.contains(messages[$0].id) && matches(messages[$0]) }
            guard matching.count == 1, let unique = matching.first else { return nil }
            input = unique
        } else {
            guard let first = messages.firstIndex(where: \.isUser), matches(messages[first]) else { return nil }
            input = first
        }
        return messages.suffix(from: messages.index(after: input)).prefix(while: { !$0.isUser }).last
    }

    private static func waitForDesktopIdle(_ target: String, project: String) throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 25
        while true {
            guard let idle = try DesktopAgentTurn.idle(target, project: project) else {
                throw SourceError.unavailable("The desktop project index has not synced this conversation. Retry this same request after it appears.")
            }
            if idle { return }
            guard ProcessInfo.processInfo.systemUptime < deadline else {
                throw SourceError.unavailable("The desktop conversation is still busy. Retry this same request after its current turn finishes.")
            }
            try DesktopAgentTurn.checkWorker(project: project)
            Thread.sleep(forTimeInterval: 0.5)
        }
    }

    // The CLI can finish before the transcript used by read_session has synced.
    private struct CLITranscriptTurn: Codable {
        let afterStep: Int
        let promptHash: String
        let replyHash: String?
        let requestID: String

        func reply(in messages: [Message]) -> Message? {
            let delta = messages.drop(while: { $0.id <= afterStep })
            guard let user = delta.firstIndex(where: { $0.isUser && digest($0.text.trimmingCharacters(in: .whitespacesAndNewlines)) == promptHash }) else { return nil }
            let replies = delta[delta.index(after: user)...].prefix(while: { !$0.isUser })
            guard let replyHash else { return replies.last }
            return replies.last { digest($0.text.trimmingCharacters(in: .whitespacesAndNewlines)) == replyHash }
        }
    }

    private static func finish(source: Session, request: String, job: URL, ticket: Ticket) throws {
        let root = ticket.root, target = ticket.target, prompt = ticket.prompt
        let receipt = job.appendingPathComponent("receipt.json")
        let baseline = job.appendingPathComponent("cli-baseline.json")
        let pending = target.map { storage.appendingPathComponent("Locks/chat-" + $0 + "/cli-sync.json") }
        func perform() throws {
            let log = job.appendingPathComponent("pending.ndjson")
            let normalized = job.appendingPathComponent("outcome.json")
            let outcome: Outcome
            if fm.fileExists(atPath: normalized.path) {
                outcome = try JSONDecoder().decode(Outcome.self, from: Data(contentsOf: normalized))
            } else {
                var sender: Process?
                if !fm.fileExists(atPath: log.path) {
                    let args: [String]
                    if let target {
                        guard SessionLinks.pairs(in: SessionLinks.preferences).contains(SessionPair(source.id, "antigravity/" + target)) else {
                            throw SourceError.unavailable("The conversation is no longer linked to this caller.")
                        }
                        guard try DesktopAgentTurn.surface(of: target) == "cli" else {
                            throw SourceError.unavailable("Use the original desktop conversation to continue this turn.")
                        }
                        let session = try indexed(target, root: root)
                        let messages = try LocalIndex.messages(for: session)
                        if let pending, fm.fileExists(atPath: pending.path) {
                            let previous = try JSONDecoder().decode(CLITranscriptTurn.self, from: Data(contentsOf: pending))
                            guard previous.reply(in: messages) != nil else {
                                throw SourceError.unavailable("The prior CLI turn is still syncing. Retry after its reply appears.")
                            }
                            try fm.removeItem(at: pending)
                        }
                        try JSONEncoder().encode(messages.last?.id ?? -1).write(to: baseline, options: .atomic)
                        args = ["--conversation", target]
                    } else {
                        args = try matchingProject(root).map { ["--project", $0] } ?? ["--new-project"]
                    }
                    sender = try launch(prompt, args: args + (ticket.selection?.cliFlags ?? []), root: root, log: log)
                }
                // The CLI writes the ID here itself, even if the MCP client disconnects.
                // Replaying this request recovers that ID and never launches a second turn.
                outcome = try parse(log, waitingFor: sender)
                if outcome.complete {
                    try JSONEncoder().encode(outcome).write(to: normalized, options: .atomic)
                    try? fm.removeItem(at: log)
                }
            }
            let uuid = outcome.uuid
            let link = "concertino://session/antigravity/" + uuid
            do {
                guard target == nil || uuid == target, outcome.cwd.flatMap(canonicalRoot) == root else {
                    throw SourceError.unavailable("The CLI returned an unexpected conversation or working directory.")
                }
                let agent = try indexed(uuid, root: root)
                guard outcome.success else { throw SourceError.unavailable(outcome.complete ? "The CLI did not complete the turn successfully." : "The CLI has not emitted a final result.") }
                guard target == nil || fm.fileExists(atPath: baseline.path) else {
                    throw SourceError.unavailable("This older CLI request has no saved transcript position. Inspect its reply in the original conversation.")
                }
                let cursor = try target == nil ? -1 : JSONDecoder().decode(Int.self, from: Data(contentsOf: baseline))
                let expected = CLITranscriptTurn(afterStep: cursor, promptHash: digest(prompt.trimmingCharacters(in: .whitespacesAndNewlines)),
                                                 replyHash: outcome.replyHash, requestID: request)
                let chatLock = storage.appendingPathComponent("Locks/chat-" + uuid)
                func confirmTranscript() throws {
                    let syncFile = chatLock.appendingPathComponent("cli-sync.json")
                    let previous = fm.fileExists(atPath: syncFile.path)
                        ? try JSONDecoder().decode(CLITranscriptTurn.self, from: Data(contentsOf: syncFile)) : nil
                    let messages = (try? LocalIndex.messages(for: agent)) ?? []
                    let reply = expected.reply(in: messages)
                    let offset = reply.flatMap { SessionLinkReader.offset(of: $0, in: messages) }
                    if offset == nil, previous == nil || previous?.requestID == request {
                        try JSONEncoder().encode(expected).write(to: syncFile, options: .atomic)
                    }
                    if target == nil { try SessionLinks.set(true, pair: SessionPair(source.id, agent.id), sessions: [source, agent], in: SessionLinks.preferences) }
                    guard let reply, let offset else {
                        try Data().write(to: job.appendingPathComponent("syncing"), options: .atomic)
                        return
                    }
                    if previous?.requestID == request { try fm.removeItem(at: syncFile) }
                    let result = AntigravityTurn(uri: link, callerURI: source.link.absoluteString, projectPath: root,
                                                projectID: agent.projectID!, requestID: request, replyOffset: offset, replyLength: reply.text.count)
                    try JSONEncoder().encode(result).write(to: receipt, options: .atomic)
                }
                // A new conversation's ID only becomes known after launch. Publish its
                // link and pending transcript under the same lock used by follow-ups.
                if target == nil { try SessionLinks.withLock(at: chatLock, confirmTranscript) }
                else { try confirmTranscript() }
            } catch {
                throw SourceError.unavailable("\(error.localizedDescription) Recover this conversation with \(link). Replay the same request_id to finish pairing.")
            }
        }
        if let target {
            return try SessionLinks.withLock(at: storage.appendingPathComponent("Locks/chat-" + target), perform)
        }
        if try matchingProject(root) != nil { return try perform() }
        return try SessionLinks.withLock(at: storage.appendingPathComponent("Locks/project-" + digest(root)), perform)
    }

    private static func matchingProject(_ root: String) throws -> String? {
        let configured = AntigravitySource.projectPaths(at: agyRoot).filter { $0.value.contains(root) && DesktopAgentTurn.configured(project: $0.key) }
        guard configured.count <= 1 else { throw SourceError.unavailable("Multiple desktop sidecars are bound to this folder.") }
        if let id = configured.keys.first { return id }
        let matches = AntigravitySource.projectPaths(at: agyRoot, includeSidecars: false).filter { $0.value.contains(root) }
        guard matches.count <= 1 else { throw SourceError.unavailable("Multiple Antigravity projects are bound to this folder.") }
        return matches.keys.first
    }

    private static func indexed(_ uuid: String, root: String) throws -> Session {
        for attempt in 0..<10 {
            let index = AntigravitySource.index(at: agyRoot, conversation: UUID(uuidString: uuid))
            if let session = index.sessions.first(where: { $0.uuid == uuid }), session.canLink, session.roots.contains(root),
               let pid = session.projectID, AntigravitySource.projectPaths(at: agyRoot)[pid]?.contains(root) == true {
                return session
            }
            if attempt < 9 { Thread.sleep(forTimeInterval: 0.2) }
        }
        throw SourceError.unavailable("Antigravity has not indexed this conversation in a native project bound to the calling folder.")
    }

    private static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private struct Outcome: Codable {
        var uuid: String
        var cwd: String?
        var complete: Bool
        var success: Bool
        var replyHash: String?
    }

    private static func parse(_ log: URL, initialOnly: Bool = false, waitingFor sender: Process? = nil) throws -> Outcome {
        // Read one event at a time; CLI tool output is not copied into the receipt or sent to Codex.
        guard let stream = fopen(log.path, "r") else { throw SourceError.unavailable("Cannot read the pending CLI turn.") }
        defer { fclose(stream) }
        var buffer: UnsafeMutablePointer<CChar>?, capacity = 0, outcome: Outcome?
        defer { free(buffer) }
        while true {
            let mayAppend = sender?.isRunning == true
            let offset = ftello(stream)
            let count = getline(&buffer, &capacity, stream)
            if mayAppend, count < 1 || buffer?[count - 1] != 10 {
                guard ferror(stream) == 0, fseeko(stream, offset, SEEK_SET) == 0 else {
                    throw SourceError.unavailable("Could not follow the CLI turn output.")
                }
                Thread.sleep(forTimeInterval: 0.25)
                continue
            }
            guard count > 0, let buffer else { break }
            guard let event = try? JSONSerialization.jsonObject(with: Data(bytes: buffer, count: count)) as? [String: Any] else { continue }
            if event["event"] as? String == "init", let raw = event["conversation_id"] as? String,
               let id = UUID(uuidString: raw)?.uuidString.lowercased() {
                outcome = Outcome(uuid: id, cwd: (event["init"] as? [String: Any])?["cwd"] as? String, complete: false, success: false)
                if initialOnly { break }
            }
            if event["event"] as? String == "result", let result = event["result"] as? [String: Any],
               let raw = result["conversation_id"] as? String, let id = UUID(uuidString: raw)?.uuidString.lowercased() {
                guard outcome?.uuid == id else { throw SourceError.unavailable("Mismatched CLI result ID: concertino://session/antigravity/" + id) }
                outcome?.complete = true
                if let response = (result["response"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !response.isEmpty {
                    outcome?.replyHash = digest(response)
                }
                outcome?.success = result["status"] as? String == "SUCCESS" && result["finished_reason"] == nil
                break
            }
        }
        guard let outcome else { throw SourceError.unavailable("agy did not report a conversation ID. Check the official CLI login, project access and native session list before starting a new request.") }
        return outcome
    }

    private static func launch(_ prompt: String, args: [String], root: String, log: URL) throws -> Process {
        guard let executable = AntigravityCLI.executable else { throw SourceError.unavailable("Install the official agy CLI first.") }
        let process = Process()
        process.executableURL = executable
        process.currentDirectoryURL = URL(fileURLWithPath: root, isDirectory: true)
        process.arguments = args + ["--output-format", "stream-json", "--disable-slash-commands", "-p", prompt]
        var environment = ProcessInfo.processInfo.environment
        environment.removeValue(forKey: "CODEX_THREAD_ID")
        process.environment = environment
        guard fm.createFile(atPath: log.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw SourceError.unavailable("Could not create the CLI recovery file.")
        }
        let output = try FileHandle(forWritingTo: log)
        defer { try? output.close() }
        process.standardOutput = output
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { try? fm.removeItem(at: log); throw error }
        return process
    }
}
