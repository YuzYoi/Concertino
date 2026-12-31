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
    var replyRef: String? = nil
    var status: String? = nil
    var selectionFingerprint: Data? = nil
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

    static func caller(_ context: String?) throws -> Session {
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
        let home = LocalIndex.codexDirectory()
        let direct = CodexSource.session(uuid: uuid, at: home)
        let session = (direct?.canLink == true ? direct : nil)
            ?? CodexSource.index(at: home).sessions.first(where: { $0.uuid == uuid })
        guard let session, session.canLink else {
            throw SourceError.unavailable("The calling Codex chat must be an active main conversation in a local project.")
        }
        return session
    }

    public static func run(prompt: String, requestID: String, callerContext: String?, projectPath: String?, uri: String?, surface: String? = nil, model: String? = nil, effort: String? = nil, independentReview: Bool = false, approval: AutoHandoffs.Approval? = nil, waitSeconds: Int = 15, onProgress: ((Int, Int) -> Void)? = nil) throws -> AntigravityTurnStatus {
        guard (approval == nil || independentReview), !independentReview || (uri == nil && (surface ?? "desktop") == "desktop") else {
            throw SourceError.unavailable("Start an independent review in a new desktop conversation.")
        }
        let prompt = try independentReview ? IndependentReview.prompt(for: prompt) : prompt
        guard (0...60).contains(waitSeconds), let request = UUID(uuidString: requestID)?.uuidString.lowercased(),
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

        return try submit(source: source, root: root, request: request, prompt: prompt, target: target,
                          surface: surface, model: model, effort: effort, independentReview: independentReview,
                          approval: approval, waitSeconds: waitSeconds, onProgress: onProgress)
    }

    static func fromApp(_ turn: ConversationTurn, waitSeconds: Int) throws -> AgentTurnStatus {
        let source = try (turn.isReply || turn.isProjectStart)
            ? indexed(turn.source.uuid, root: turn.directory) : codexSession(turn.source.uuid)
        guard source.id == turn.source.id, source.roots.contains(turn.directory),
              source.projectID == turn.source.projectID,
              turn.target.map({ SessionLinks.canSendToAntigravity(from: source, to: $0.uuid) }) != false else {
            throw SourceError.unavailable("The calling project or session link has changed.")
        }
        if turn.singleSubmission {
            guard turn.matchesOriginalSource(source), let project = source.projectID
            else { throw ConversationTurn.OriginalIssue.changed }
            guard DesktopProjectConnection.status(path: turn.directory, revision: nil) == .connected(project)
            else { throw ReplyCatalog.DesktopIssue.notConnected }
            guard try DesktopAgentTurn.activity(source.uuid, project: project) == .idle
            else { throw ConversationTurn.OriginalIssue.busy }
            if turn.options != .init() {
                do {
                    let catalog = try ReplyCatalog.read(for: source, project: turn.directory)
                    _ = try originalVariant(turn.options, offered: catalog.models)
                } catch let issue as ReplyCatalog.DesktopIssue { throw issue }
                catch { throw ConversationTurn.OriginalIssue.settings }
            }
            try Task.checkCancellation()
        }
        return try submit(source: source, root: turn.directory, request: turn.id.uuidString.lowercased(),
                          prompt: turn.preview, target: turn.target?.uuid,
                          surface: turn.target?.antigravityOrigin?.rawValue ?? "desktop",
                          model: turn.options.model, effort: turn.options.effort, replyMode: turn.options.mode,
                          independentReview: turn.review, approval: nil, waitSeconds: waitSeconds, onProgress: nil,
                          firstOnly: turn.singleSubmission)
    }

    static func originalReceipt(_ data: Data, in job: URL) throws -> AgentTurnStatus {
        let turn = try JSONDecoder().decode(AntigravityTurn.self, from: data)
        let surface = try String(contentsOf: job.appendingPathComponent("surface"), encoding: .utf8)
        guard surface == "desktop",
              try String(contentsOf: job.appendingPathComponent("desktop-project"), encoding: .utf8) == turn.projectID
        else { throw ConversationTurn.OriginalIssue.mismatch }
        // Keep the persisted identifiers. Reconstructing them from the caller
        // could make a receipt from another request appear to belong here.
        return AgentTurnStatus(surface: surface, status: turn.status ?? "completed", requestID: turn.requestID,
            callerURI: turn.callerURI, projectPath: turn.projectPath, uri: turn.uri, projectID: turn.projectID,
            observedModel: turn.observedModel, replyOffset: turn.replyOffset,
            replyLength: turn.replyLength, replyRef: turn.replyRef, selectionFingerprint: turn.selectionFingerprint)
    }

    static func inputFingerprint(target: String?, root: String, prompt: String, details: String = "") -> String {
        digest((target ?? "create") + "\0" + root + "\0" + prompt + details)
    }

    static func originalInput(_ turn: ConversationTurn) throws -> Data {
        let selection = try ModelSelection(model: turn.options.model, effort: turn.options.effort, desktop: true)
        return Data(inputFingerprint(target: turn.source.uuid, root: turn.directory, prompt: turn.prompt,
                                     details: selection?.fingerprint ?? "").utf8)
    }

    /// Desktop accepts a concrete variant, not a separate effort setting.
    /// Never fill in a missing level just because it is first in the picker.
    static func originalVariant(_ options: ReplyOptions, offered: [ReplyCatalog.Model]? = nil) throws -> String {
        guard let variant = try ModelSelection(model: options.model, effort: options.effort, desktop: true)?.desktopVariant,
              ReplyOptions.validID(variant), offered?.contains(where: { entry in
                  (entry.id == variant && entry.requiredEffort == nil) ||
                      entry.efforts.contains { entry.id + "-" + $0 == variant }
              }) != false else { throw ConversationTurn.OriginalIssue.settings }
        return variant
    }

    static func confirmsOriginalVariant(_ variant: String, evidence: AntigravitySource.GenerationModel?) -> Bool {
        guard let evidence else { return false }
        let settings = evidence.replySettings
        if let level = ModelSelection.levels.first(where: { variant.hasSuffix("-" + $0) }) {
            guard settings.effort == level else { return false }
            if let recorded = ModelSelection.levels.first(where: { evidence.id.hasSuffix("-" + $0) }),
               recorded != level { return false }
            if let model = settings.model, model + "-" + level == variant { return true }
        }
        // Some native builds record an opaque provider ID and the public
        // variant only in the generation's display label.
        return evidence.matches(variant) || settings.model == variant
    }

    private static func submit(source: Session, root: String, request: String, prompt: String, target: String?,
                               surface: String?, model: String?, effort: String?, replyMode: ReplyOptions.Mode? = nil,
                               independentReview: Bool,
                               approval: AutoHandoffs.Approval?, waitSeconds: Int,
                               onProgress: ((Int, Int) -> Void)?, firstOnly: Bool = false) throws -> AgentTurnStatus {
        let reply = source.agent == .antigravity
        let job = storage.appendingPathComponent(reply ? "Replies" : "Requests").appendingPathComponent("\(source.uuid)/\(request)")
        let receipt = job.appendingPathComponent("receipt.json")
        // The first request also waits for the user's decision. Follow-up polls
        // can use the full wait budget once the approved input exists.
        let waitSeconds = approval != nil && !fm.fileExists(atPath: job.appendingPathComponent("input").path)
            ? min(5, waitSeconds) : waitSeconds
        if let surface, !["cli", "desktop"].contains(surface) { throw SourceError.unavailable("Unknown Antigravity surface.") }
        let surfaceFile = job.appendingPathComponent("surface")
        let dispatchSurface = job.appendingPathComponent("dispatch-surface")
        let unconfirmed = job.appendingPathComponent("cli-unconfirmed.json")
        let (selected, priorUnconfirmed, binding) = try SessionLinks.withLock(at: job) { () -> (String, AntigravityTurn?, Data?) in
            if firstOnly { try ConversationTurn.requireFreshJob(job) }
            let stored = try? String(contentsOf: surfaceFile, encoding: .utf8)
            let key = job.appendingPathComponent("input")
            let legacy = fm.fileExists(atPath: key.path)
            let existing = stored ?? (legacy ? "cli" : nil)
            let mode: String
            let acknowledgedDesktop = existing == "desktop" && fm.fileExists(atPath: job.appendingPathComponent("desktop-id").path)
            if let existing, fm.fileExists(atPath: receipt.path) || acknowledgedDesktop {
                mode = existing
            } else if let target {
                mode = try DesktopAgentTurn.surface(of: target)
                if fm.fileExists(atPath: dispatchSurface.path),
                   try String(contentsOf: dispatchSurface, encoding: .utf8) != mode {
                    throw SourceError.unavailable("This request was already dispatched on another surface. Retry the same request_id when its original conversation is available: concertino://session/antigravity/" + target)
                }
                if let existing, existing != mode {
                    // Older builds could record a surface before launch. Preserve that migration only
                    // until a live ticket, local receipt or project queue can already own the send.
                    let recorded = ["ticket.json", "pending.ndjson", "outcome.json", "desktop-id", "desktop-reply.json"].contains {
                        fm.fileExists(atPath: job.appendingPathComponent($0).path)
                    }
                    guard !recorded, try DesktopAgentTurn.recordedProjects(owner: source.uuid, request: request).isEmpty else {
                        throw SourceError.unavailable("An earlier version attempted this request on another surface. Retry the same request_id when its original conversation is available: concertino://session/antigravity/" + target)
                    }
                }
            } else { mode = existing ?? surface ?? "desktop" }
            if let surface, surface != mode { throw SourceError.unavailable("This conversation or request belongs to the " + mode + " surface.") }
            let selection = try ModelSelection(model: model, effort: effort, desktop: mode == "desktop")
            guard replyMode == nil || (reply && mode == "cli" && replyMode == .plan) else {
                throw SourceError.unavailable("These reply settings are unavailable in this session.")
            }
            var ticket = Ticket(prompt: prompt, root: root, target: target, surface: mode, selection: selection,
                                independentReview: independentReview ? true : nil, replyProject: reply ? source.projectID : nil,
                                replyMode: replyMode, projectStart: reply && target == nil ? true : nil)
            if firstOnly { ticket.singleSubmission = true }
            let details = (selection?.fingerprint ?? "") + (independentReview ? "\0independent_review" : "")
                + (replyMode.map { "\0mode=" + $0.rawValue } ?? "")
                + (approval == nil ? "" : "\0propose_review")
                + (ticket.projectStart == true ? "\0project_start" : "")
            let fingerprint = inputFingerprint(target: target, root: root, prompt: prompt, details: details)
            if firstOnly, selection != nil { ticket.selectionFingerprint = Data(fingerprint.utf8) }
            if legacy {
                guard try String(contentsOf: key, encoding: .utf8) == fingerprint else {
                    throw SourceError.unavailable("This request_id belongs to a different turn.")
                }
            } else {
                if !reply { try IndependentReview.checkCaller(source.link.absoluteString) }
                try AutoHandoffs.authorize(approval, caller: source, path: root, request: request, job: job)
                try Data(fingerprint.utf8).write(to: key, options: .atomic)
            }
            if stored != mode { try Data(mode.utf8).write(to: surfaceFile, options: .atomic) }
            let prior = try? JSONDecoder().decode(AntigravityTurn.self, from: Data(contentsOf: unconfirmed))
            try AgentTurnWorker.start(ticket: ticket, job: job, owner: source.uuid, request: request,
                                      command: reply ? "--antigravity-reply-worker" : "--antigravity-turn-worker",
                                      review: independentReview, preflight: {
                if mode == "desktop" { _ = try desktopProject(for: ticket, job: job, owner: source.uuid, request: request) }
                if fm.fileExists(atPath: unconfirmed.path) { try fm.removeItem(at: unconfirmed) }
            })
            return (mode, prior, ticket.selectionFingerprint)
        }
        func unconfirmedStatus(_ turn: AntigravityTurn) -> AntigravityTurnStatus {
            AntigravityTurnStatus(surface: selected, status: "delivery_unconfirmed", requestID: request,
                callerURI: source.link.absoluteString, projectPath: root, uri: turn.uri, projectID: turn.projectID,
                replyRef: turn.replyRef)
        }
        let started = ProcessInfo.processInfo.systemUptime
        let deadline = started + Double(waitSeconds)
        var nextProgress = started + 3
        repeat {
            if firstOnly { break } // The caller observes this job read-only.
            if fm.fileExists(atPath: receipt.path) {
                let turn = try JSONDecoder().decode(AntigravityTurn.self, from: Data(contentsOf: receipt))
                let result = AntigravityTurnStatus(surface: selected, status: turn.status ?? "completed", requestID: request, callerURI: source.link.absoluteString,
                                                   projectPath: root, uri: turn.uri, projectID: turn.projectID, observedModel: turn.observedModel,
                                                   replyOffset: turn.replyOffset, replyLength: turn.replyLength, replyRef: turn.replyRef)
                return result.refreshedReply { id, messages in
                    legacyReplyReference(job: job, sessionID: id, length: turn.replyLength, messages: messages)
                }
            }
            try AgentTurnWorker.checkFailure(in: job)
            if let data = try? Data(contentsOf: unconfirmed) {
                return try unconfirmedStatus(JSONDecoder().decode(AntigravityTurn.self, from: data))
            }
            let now = ProcessInfo.processInfo.systemUptime
            if now >= deadline { break }
            if AgentTurnWorker.readyToPoll(in: job, elapsed: now - started) {
                if fm.fileExists(atPath: receipt.path) || fm.fileExists(atPath: unconfirmed.path) { continue }
                try AgentTurnWorker.checkFailure(in: job)
                break
            }
            if let onProgress, now >= nextProgress {
                onProgress(min(waitSeconds, Int((now - started).rounded())), waitSeconds)
                nextProgress = now + 3
            }
            Thread.sleep(forTimeInterval: now - started < 2.0 ? 0.03 : 0.1)
        } while true
        if let priorUnconfirmed { return unconfirmedStatus(priorUnconfirmed) }
        let outcome = job.appendingPathComponent("outcome.json")
        let recordedID = (try? JSONDecoder().decode(Outcome.self, from: Data(contentsOf: outcome)))?.uuid
        let desktopID = try? String(contentsOf: job.appendingPathComponent("desktop-id"), encoding: .utf8)
        let id = target ?? desktopID ?? recordedID ?? (try? parse(job.appendingPathComponent("pending.ndjson"), initialOnly: true))?.uuid
        let syncing = fm.fileExists(atPath: job.appendingPathComponent("syncing").path)
            && AgentTurnWorker.observedPhase(in: job) != .running
        return AntigravityTurnStatus(surface: selected, status: syncing ? "syncing" : "running", requestID: request, callerURI: source.link.absoluteString,
                                     projectPath: root, uri: id.map { "concertino://session/antigravity/" + $0 }, projectID: nil,
                                     selectionFingerprint: binding)
    }

    private struct ModelSelection: Codable {
        static let levels = ReplyCatalog.antigravityEfforts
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
        let independentReview: Bool?
        var replyProject: String?
        var replyMode: ReplyOptions.Mode?
        var projectStart: Bool?
        var selectionFingerprint: Data?
        var singleSubmission: Bool?
    }

    public static func work(owner: String, request: String, reply: Bool = false) {
        guard UUID(uuidString: owner)?.uuidString.lowercased() == owner,
              UUID(uuidString: request)?.uuidString.lowercased() == request else { return }
        let job = storage.appendingPathComponent(reply ? "Replies" : "Requests").appendingPathComponent("\(owner)/\(request)")
        let ticketFile = job.appendingPathComponent("ticket.json")
        defer { try? fm.removeItem(at: ticketFile) }
        do {
            let ticket = try JSONDecoder().decode(Ticket.self, from: Data(contentsOf: ticketFile))
            if let binding = ticket.selectionFingerprint {
                guard reply, ticket.surface == "desktop", ticket.target == owner, ticket.replyMode == nil,
                      let selection = ticket.selection, selection.desktopVariant != nil,
                      binding == Data(inputFingerprint(target: owner, root: ticket.root, prompt: ticket.prompt,
                                                       details: selection.fingerprint).utf8),
                      try binding == Data(contentsOf: job.appendingPathComponent("input"))
                else { throw ConversationTurn.OriginalIssue.mismatch }
            }
            let source = try reply ? indexed(owner, root: ticket.root) : codexSession(owner)
            if reply {
                guard (ticket.projectStart == true ? ticket.target == nil && source.canLink && source.isAntigravityDesktop
                                                   : ticket.target == owner),
                      ticket.independentReview == nil, source.projectID == ticket.replyProject,
                      let origin = source.antigravityOrigin, origin.rawValue == ticket.surface else {
                    throw SourceError.unavailable("Could not verify the destination of this message.")
                }
            } else if ticket.projectStart != nil { throw SourceError.unavailable("Invalid conversation ID.") }
            guard source.roots.contains(ticket.root) else { throw SourceError.unavailable("The caller's project has changed.") }
            if ticket.surface == "desktop" {
                let group = reply && ticket.singleSubmission == true && source.agent == .antigravity && ticket.target == source.uuid
                let wait = GroupReplyWait(group ? DesktopAgentTurn.desktopBody(source.uuid) : nil)
                if try !finishDesktop(source: source, request: request, job: job, ticket: ticket, wait: wait) {
                    try observeDesktop(source: source, request: request, job: job, ticket: ticket, wait: wait)
                }
            } else { try finish(source: source, request: request, job: job, ticket: ticket) }
        } catch {
            try? fm.removeItem(at: job.appendingPathComponent("syncing"))
            if case ConversationTurn.OriginalIssue.mismatch = error {
                try? Data().write(to: job.appendingPathComponent("selection-mismatch"), options: .atomic)
                return
            }
            try? Data(error.localizedDescription.utf8).write(to: job.appendingPathComponent("error"), options: .atomic)
        }
    }

    static func connectedDesktopProject(for root: String) throws -> String {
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
        guard (try? connectedDesktopProject(for: ticket.root)) == project,
              ticket.projectStart != true || ticket.replyProject == project else {
            throw SourceError.unavailable("This request belongs to the original Antigravity project. Restore that binding to retry it." + recovery)
        }
        return project
    }

    private struct DesktopPending: Codable, Equatable {
        let project: String
        let owner: String
        let request: String
        var reply: Bool?

        var recorded: Bool {
            let job = storage.appendingPathComponent(reply == true ? "Replies" : "Requests").appendingPathComponent("\(owner)/\(request)")
            // A terminal receipt commits completion even if its worker exited
            // before deleting the per-chat guard.
            let receipt = job.appendingPathComponent("receipt.json")
            if let bytes = try? Data(contentsOf: receipt),
               let turn = try? JSONDecoder().decode(AntigravityTurn.self, from: bytes),
               turn.requestID == request && turn.projectID == project { return false }
            return fm.fileExists(atPath: job.appendingPathComponent("desktop-id").path)
                || DesktopAgentTurn.dispatchRecorded(project: project, owner: owner, request: request)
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

    // Written only after we find the assistant's reply for this exact turn, but
    // before model verification and the final receipt. This is display evidence,
    // never permission to skip verification, retry a send or fabricate a receipt.
    static func recordedDesktopReply(in job: URL, conversation: String) -> Bool {
        guard UUID(uuidString: conversation) != nil,
              let data = try? Data(contentsOf: job.appendingPathComponent("desktop-reply.json")),
              let reply = try? JSONDecoder().decode(DesktopReply.self, from: data),
              reply.conversation == conversation, reply.step >= 0, reply.textHash.utf8.count == 64 else { return false }
        return reply.textHash.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static let pendingLink = Data("pending".utf8)

    private static func prepareInitialLink(in job: URL) throws {
        let marker = job.appendingPathComponent("initial-link")
        if !fm.fileExists(atPath: marker.path) { try pendingLink.write(to: marker, options: .atomic) }
    }

    // A pre-upgrade MCP host can remove syncing and cli-unconfirmed before starting
    // this worker. Only a reserved first link may be published. No marker on a
    // replay, or an empty marker from a completed attempt, preserves any unlink.
    private static func linkCreatedChat(_ agent: Session, to source: Session, job: URL) throws {
        let marker = job.appendingPathComponent("initial-link")
        guard fm.fileExists(atPath: marker.path), try Data(contentsOf: marker) == pendingLink else { return }
        try Data().write(to: marker, options: .atomic)
        do {
            try SessionLinks.set(true, pair: SessionPair(source.id, agent.id), sessions: [source, agent], in: SessionLinks.preferences)
        } catch {
            try? pendingLink.write(to: marker, options: .atomic)
            throw error
        }
    }

    private static func legacyReplyReference(job: URL, sessionID: String, length: Int?, messages: [Message]) -> ReplyReference? {
        guard let length, length > 0, let uuid = sessionID.split(separator: "/").last else { return nil }
        if let data = try? Data(contentsOf: job.appendingPathComponent("desktop-reply.json")),
           let desktop = try? JSONDecoder().decode(DesktopReply.self, from: data), desktop.conversation == uuid {
            return ReplyReference(sessionID: sessionID, step: desktop.step, length: length, fingerprint: desktop.textHash)
        }
        guard let data = try? Data(contentsOf: job.appendingPathComponent("outcome.json")),
              let outcome = try? JSONDecoder().decode(Outcome.self, from: data), outcome.uuid == uuid,
              let hash = outcome.replyHash,
              let reply = messages.first(where: {
                  !$0.isUser && $0.text.count == length && digest($0.text.trimmingCharacters(in: .whitespacesAndNewlines)) == hash
              }) else { return nil }
        return ReplyReference(sessionID: sessionID, message: reply)
    }

    struct DesktopObservation {
        private let original: Bool
        private var lastProgress: TimeInterval
        private(set) var interval: TimeInterval
        var deadline: TimeInterval { lastProgress + 60 * 60 }

        init(source: Session, target: String?, now: TimeInterval) {
            original = source.agent == .antigravity && target == source.uuid
            lastProgress = now
            interval = original ? 1 : 2
        }

        mutating func advance(at now: TimeInterval, changed: Bool) {
            if changed { lastProgress = now }
            // Keep the initial one-second cadence while an original reply is
            // making progress. Idle observers eventually wake only every 10 s.
            interval = original && now - lastProgress < 60 ? 1 : min(interval * 2, 10)
        }

        // A planner can be readable before its generation has finished, even
        // when the summary still says idle. Only a completed planner with no
        // intervening work can shorten the wait. Checkpoints have no reply.
        static func groupReplyReady(in body: URL, step: Int?, early: Bool) throws -> Bool {
            let db = try ReadDatabase(body, waitIfBusy: !early)
            guard try db.columns("steps").isSuperset(of: ["step_type", "status"]) else { return !early }
            var ready = false
            let selection = step.map { "idx >= \($0) AND" } ?? ""
            let order = step == nil ? "DESC LIMIT 1" : "ASC LIMIT 2"
            try db.rows("""
                SELECT idx, step_type, status FROM steps
                WHERE \(selection) (step_type IS NULL OR step_type != 17) ORDER BY idx \(order)
                """) { row in
                if let step, row.number(0) != step {
                    // A later user post does not invalidate this completed turn.
                    ready = ready && !early && [14, 101].contains(row.number(1))
                } else if row.number(1) == 15 && !row.string(2).isEmpty {
                    ready = row.number(2) == 3
                } else {
                    ready = !early
                }
            }
            return ready
        }
    }

    // Only observe this member's own files. Never poll the shared project
    // index faster for unrelated sessions or for a stream of partial tokens.
    private final class GroupReplyWait {
        let files: [URL]
        private var stamps: [FileStamp?]
        private let until = ProcessInfo.processInfo.systemUptime + 60
        private var nextCheck: TimeInterval = 0
        private var recheck = false
        private(set) var early = false

        init(_ body: URL?) {
            files = body.map { [$0, URL(fileURLWithPath: $0.path + "-wal")] } ?? []
            stamps = files.map(FileStamp.init)
        }

        func pause(_ interval: TimeInterval) {
            early = false
            let now = ProcessInfo.processInfo.systemUptime
            guard let body = files.first, now < until, interval == 1 else {
                Thread.sleep(forTimeInterval: interval)
                return
            }
            // An early wake must not postpone the next regular check.
            if nextCheck == 0 { nextCheck = now + interval }
            while true {
                let left = nextCheck - ProcessInfo.processInfo.systemUptime
                guard left > 0 else { break }
                Thread.sleep(forTimeInterval: min(0.16, left))
                if ProcessInfo.processInfo.systemUptime >= nextCheck { break }
                let current = files.map(FileStamp.init)
                let changed = current != stamps
                if !changed && !recheck { continue }
                recheck = false
                stamps = current
                if (try? DesktopObservation.groupReplyReady(in: body, step: nil, early: true)) == true {
                    // The summary can become idle just after the body commit.
                    recheck = changed
                    early = true
                    return
                }
            }
            recheck = false
            nextCheck = 0
        }
    }

    private static func observeDesktop(source: Session, request: String, job: URL, ticket: Ticket, wait: GroupReplyWait) throws {
        let uuid = try String(contentsOf: job.appendingPathComponent("desktop-id"), encoding: .utf8)
        let project = try String(contentsOf: job.appendingPathComponent("desktop-project"), encoding: .utf8)
        try AgentTurnWorker.observing(in: job) {
            // Keep following long turns while their native history advances. After an
            // hour without progress, the next same-ID call can resume observation.
            let body = DesktopAgentTurn.desktopBody(uuid)
            let files = [body, URL(fileURLWithPath: body.path + "-wal")]
            var stamps = files.map(FileStamp.init)
            var observation = DesktopObservation(source: source, target: ticket.target, now: ProcessInfo.processInfo.systemUptime)
            while ProcessInfo.processInfo.systemUptime < observation.deadline {
                wait.pause(observation.interval)
                try DesktopAgentTurn.checkWorker(project: project)
                let current = files.map(FileStamp.init)
                observation.advance(at: ProcessInfo.processInfo.systemUptime, changed: current != stamps)
                stamps = current
                let activity = current[0] == nil ? nil : try DesktopAgentTurn.activity(uuid, project: project)
                if activity == .idle,
                   try finishDesktop(source: source, request: request, job: job, ticket: ticket, wait: wait, observationSeconds: 0) {
                    try? fm.removeItem(at: job.appendingPathComponent("syncing"))
                    return
                }
                if activity != .idle {
                    try AgentTurnWorker.markObservation(in: job, running: activity == .running)
                }
            }
        }
    }

    private static func finishDesktop(source: Session, request: String, job: URL, ticket: Ticket,
                                      wait: GroupReplyWait, observationSeconds: TimeInterval = 12) throws -> Bool {
        let project = try desktopProject(for: ticket, job: job, owner: source.uuid, request: request)
        let variant = ticket.selection?.desktopVariant
        // Only a direct reply in the app can use agentapi's user surface.
        // Linked turns retain their agent identity and check model evidence.
        let userSelection = source.agent == .antigravity && ticket.target == source.uuid && variant != nil
        let lock = ticket.target.map { "chat-" + $0 } ?? "desktop-create-" + source.uuid + "-" + request
        let lockDirectory = storage.appendingPathComponent("Locks/" + lock)
        let pending = DesktopPending(project: project, owner: source.uuid, request: request, reply: source.agent == .antigravity ? true : nil)
        return try SessionLinks.withLock(at: lockDirectory) {
            let inFlight = lockDirectory.appendingPathComponent("desktop-pending.json")
            let idFile = job.appendingPathComponent("desktop-id")
            let acknowledged = fm.fileExists(atPath: idFile.path) ? try String(contentsOf: idFile, encoding: .utf8) : nil
            if let acknowledged, UUID(uuidString: acknowledged)?.uuidString.lowercased() != acknowledged
                || (ticket.target != nil && acknowledged != ticket.target) {
                throw SourceError.unavailable("The saved desktop acknowledgement does not match this request.")
            }
            let replyFile = job.appendingPathComponent("desktop-reply.json")
            let confirmed = fm.fileExists(atPath: replyFile.path)
                ? try JSONDecoder().decode(DesktopReply.self, from: Data(contentsOf: replyFile)) : nil
            var ownsPending = false
            defer { if ownsPending && !pending.recorded { try? fm.removeItem(at: inFlight) } }
            var afterStep: Int?
            var legacyCount = 0
            if let target = ticket.target {
                guard SessionLinks.canSendToAntigravity(from: source, to: target) else {
                    throw SourceError.unavailable("A linked desktop conversation is required to continue this turn.")
                }
                // After acknowledgement, the original ID and project are pinned. Its index
                // may be temporarily missing. Check the native project again when reading the reply.
                var session: Session?
                if acknowledged == nil {
                    guard try DesktopAgentTurn.surface(of: target) == "desktop" else {
                        throw SourceError.unavailable("A linked desktop conversation is required to continue this turn.")
                    }
                    var native = try indexed(target, root: ticket.root)
                    guard native.projectID == project else { throw SourceError.unavailable("Wrong desktop project.") }
                    native.sourceFile = DesktopAgentTurn.desktopBody(target)
                    session = native
                }
                if confirmed == nil {
                    if fm.fileExists(atPath: inFlight.path) {
                        let prior = try JSONDecoder().decode(DesktopPending.self, from: Data(contentsOf: inFlight))
                        if prior != pending && prior.recorded {
                            try DesktopAgentTurn.checkWorker(project: project)
                            throw SourceError.unavailable("An earlier desktop turn is still awaiting confirmation. Retry its request_id (\(prior.request)) to recover it, or continue in the original desktop chat: concertino://session/antigravity/" + target)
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
                        guard let session else { throw SourceError.unavailable("Missing desktop transcript before dispatch.") }
                        let cliPending = lockDirectory.appendingPathComponent("cli-sync.json")
                        if fm.fileExists(atPath: cliPending.path) { try clearConfirmedCLIPending(cliPending, in: CLITranscripts(session)) }
                        try waitForDesktopIdle(target, project: project, caller: source)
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
            } else if let acknowledged {
                // The sidecar queue can be cleaned or restored independently from this journal.
                // A saved acknowledgement must never go back through send().
                uuid = acknowledged
                prompt = ticket.prompt
            } else {
                do {
                    try Data("desktop".utf8).write(to: job.appendingPathComponent("dispatch-surface"), options: .atomic)
                    let acknowledgement = try DesktopAgentTurn.send(.init(project: project, target: ticket.target, prompt: ticket.prompt,
                                                                          model: ticket.target == nil || userSelection ? variant : nil),
                                                                    source: source, request: request) { target in
                        guard DesktopAgentTurn.configured(project: project),
                              AntigravitySource.canSendToDesktop(target, at: agyRoot, project: project, directory: ticket.root)
                        else { throw SourceError.unavailable("The original Antigravity conversation or its project changed.") }
                    }
                    try Data(acknowledgement.uuid.utf8).write(to: idFile, options: .atomic)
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
            let observationDeadline = ProcessInfo.processInfo.systemUptime + observationSeconds
            let body = DesktopAgentTurn.desktopBody(uuid)
            let files = confirmed == nil && uncertain == nil ? wait.files : []
            while true {
                let activity = fm.fileExists(atPath: body.path)
                    ? try DesktopAgentTurn.activity(uuid, project: project) : nil
                if activity == .idle {
                    let agent = try indexed(uuid, root: ticket.root)
                    guard agent.projectID == project else { throw SourceError.unavailable("Unexpected desktop project.") }
                    var native = agent
                    native.sourceFile = body
                    let before = files.map(FileStamp.init)
                    let transcript = try AntigravitySource.transcript(in: native, checkTermination: confirmed == nil)
                    let messages = transcript.messages
                    let delta = afterStep.map { step in messages.drop(while: { $0.id <= step }) } ?? messages.dropFirst(legacyCount)
                    let input = desktopInput(in: delta, prompt: prompt,
                                             sidecarInputs: ticket.target == nil || userSelection ? nil : transcript.sidecarInputs,
                                             allowLegacyPrefix: acknowledged != nil && ticket.target != nil)
                    var reply: Message?
                    if let confirmed { reply = messages.first(where: confirmed.matches) }
                    else if let input { reply = delta.suffix(from: delta.index(after: input)).prefix(while: { !$0.isUser }).last }
                    else { reply = nil }
                    let ended = input.map { transcript.endedInputs.contains(delta[$0].id) } == true
                    if !files.isEmpty, let candidate = reply {
                        let ready = try? DesktopObservation.groupReplyReady(in: body, step: candidate.id, early: wait.early)
                        if ended || ready != true || before != files.map(FileStamp.init) { reply = nil }
                    }
                    if ticket.target == nil, ticket.projectStart != true, confirmed == nil, reply != nil || ended {
                        try prepareInitialLink(in: job)
                        try linkCreatedChat(agent, to: source, job: job)
                    }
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
                        let readable = agent.sourceFile == native.sourceFile ? messages : (try? LocalIndex.messages(for: agent)) ?? []
                        let reference = ReplyReference(sessionID: agent.id, message: reply)
                        let offset = reference.index(in: readable).flatMap { SessionLinkReader.offset(of: readable[$0], in: readable) }
                        var observed: String?
                        if let variant {
                            let evidence = try? DesktopAgentTurn.model(in: native.sourceFile, reply: reply.id)
                            if ticket.selectionFingerprint != nil {
                                guard confirmsOriginalVariant(variant, evidence: evidence) else {
                                    throw ConversationTurn.OriginalIssue.mismatch
                                }
                                observed = variant
                            } else if evidence?.matches(variant) == true { observed = evidence?.label }
                            else {
                                throw SourceError.unavailable("Requested " + variant + "; the desktop reply recorded " + (evidence?.label ?? "no verifiable model") + ". Conversation: " + agent.link.absoluteString)
                            }
                        }
                        let result = AntigravityTurn(uri: agent.link.absoluteString, callerURI: source.link.absoluteString, projectPath: ticket.root, projectID: project,
                                                     requestID: request, observedModel: observed, replyOffset: offset,
                                                     replyLength: reference.length, replyRef: reference.token,
                                                     selectionFingerprint: ticket.selectionFingerprint)
                        try JSONEncoder().encode(result).write(to: job.appendingPathComponent("receipt.json"), options: .atomic)
                        return true
                    }
                    if confirmed == nil, ended {
                        let result = AntigravityTurn(uri: agent.link.absoluteString, callerURI: source.link.absoluteString,
                                                     projectPath: ticket.root, projectID: project, requestID: request,
                                                     status: "ended_without_reply", selectionFingerprint: ticket.selectionFingerprint)
                        try JSONEncoder().encode(result).write(to: job.appendingPathComponent("receipt.json"), options: .atomic)
                        // The defer clears our pending file after committing the receipt.
                        return true
                    }
                }
                if let uncertain {
                    throw SourceError.unavailable(uncertain.localizedDescription + " Retry this same request_id to check the original conversation.")
                }
                try DesktopAgentTurn.checkWorker(project: project)
                if ProcessInfo.processInfo.systemUptime >= observationDeadline {
                    // Leave the pending owner and cursor intact. The native turn can keep
                    // running while an explicit same-ID poll resumes this observation.
                    try AgentTurnWorker.markObservation(in: job, running: activity == .running)
                    return false
                }
                wait.pause(1)
            }
        }
    }

    private static func desktopInput(in messages: ArraySlice<Message>, prompt: String, sidecarInputs: Set<Int>?,
                                     allowLegacyPrefix: Bool) -> Int? {
        let expected = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        func matches(_ message: Message) -> Bool {
            let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return text == expected || (allowLegacyPrefix && text == ("-- " + prompt).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if let sidecarInputs {
            let matching = messages.indices.filter { sidecarInputs.contains(messages[$0].id) && matches(messages[$0]) }
            return matching.count == 1 ? matching.first : nil
        }
        guard let first = messages.firstIndex(where: \.isUser), matches(messages[first]) else { return nil }
        return first
    }

    private static func waitForDesktopIdle(_ target: String, project: String, caller: Session) throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 25
        while true {
            guard SessionLinks.canSendToAntigravity(from: caller, to: target) else {
                throw SourceError.unavailable("The conversation is no longer linked to this caller.")
            }
            guard let activity = try DesktopAgentTurn.activity(target, project: project) else {
                throw SourceError.unavailable("The desktop project index has not synced this conversation. Retry this same request after it appears.")
            }
            if activity == .idle { return }
            guard ProcessInfo.processInfo.systemUptime < deadline else {
                throw SourceError.unavailable("The desktop conversation is still busy. Retry this same request after its current turn finishes.")
            }
            try DesktopAgentTurn.checkWorker(project: project)
            Thread.sleep(forTimeInterval: 0.5)
        }
    }

    // The CLI can finish before the transcript used by read_session has synced.
    private struct CLICursor: Codable {
        let cli: Int?
        let desktop: Int?

        init(cli: Int?, desktop: Int?) {
            self.cli = cli
            self.desktop = desktop
        }

        init(legacy: Int) { self.init(cli: legacy, desktop: legacy) }
    }

    private struct CLITranscripts {
        let cli: [Message]?
        let desktop: [Message]?
        let preferred: [Message]

        init(_ session: Session) {
            func body(_ origin: AntigravitySource.Origin) -> URL {
                AntigravitySource.nativeBody(for: origin, conversation: session.uuid, at: agyRoot)
            }
            func read(_ body: URL) -> [Message]? {
                var copy = session
                copy.sourceFile = body
                return try? LocalIndex.messages(for: copy)
            }
            let cliBody = body(.cli)
            cli = read(cliBody)
            desktop = read(body(.desktop))
            preferred = (session.sourceFile.path == cliBody.path ? cli : desktop) ?? []
        }

        var cursor: CLICursor {
            CLICursor(cli: cli.map { $0.last?.id ?? -1 }, desktop: desktop.map { $0.last?.id ?? -1 })
        }
    }

    private struct CLITranscriptTurn: Codable {
        var afterStep: Int? = nil // Legacy sync files used one cursor from the selected transcript.
        var cursor: CLICursor? = nil
        let promptHash: String
        let replyHash: String?
        let requestID: String

        func reply(in transcripts: CLITranscripts) -> Message? {
            guard let cursor = cursor ?? afterStep.map(CLICursor.init(legacy:)) else { return nil }
            if let messages = transcripts.cli, let step = cursor.cli, let reply = reply(in: messages, after: step) {
                return reply
            }
            // Only a terminal reply hash can corroborate a reply recovered from another writer's mirror.
            guard replyHash != nil else { return nil }
            if let messages = transcripts.desktop, let step = cursor.desktop, let reply = reply(in: messages, after: step) {
                return reply
            }
            // An older release may have saved the mirror's higher step in the shared cursor.
            // Require a unique prompt and terminal reply match when that step is beyond the native body.
            if let afterStep, let messages = transcripts.cli, (messages.last?.id ?? -1) < afterStep {
                return reply(in: messages, after: -1)
            }
            return nil
        }

        private func reply(in messages: [Message], after afterStep: Int) -> Message? {
            let delta = messages.drop(while: { $0.id <= afterStep })
            let inputs = delta.indices.filter {
                delta[$0].isUser && digest(delta[$0].text.trimmingCharacters(in: .whitespacesAndNewlines)) == promptHash
            }
            let matches = inputs.compactMap { input in
                let replies = delta[delta.index(after: input)...].prefix(while: { !$0.isUser })
                guard let replyHash else { return replies.last }
                return replies.last { digest($0.text.trimmingCharacters(in: .whitespacesAndNewlines)) == replyHash }
            }
            guard matches.count == 1, replyHash != nil || inputs.count == 1 else { return nil }
            return matches.first
        }
    }

    private static func clearConfirmedCLIPending(_ file: URL, in transcripts: CLITranscripts) throws {
        let previous = try JSONDecoder().decode(CLITranscriptTurn.self, from: Data(contentsOf: file))
        guard previous.reply(in: transcripts) != nil else {
            throw SourceError.unavailable("The prior CLI turn is still syncing. Retry after its reply appears.")
        }
        try fm.removeItem(at: file)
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
                        guard SessionLinks.canSendToAntigravity(from: source, to: target) else {
                            throw SourceError.unavailable("The conversation is no longer linked to this caller.")
                        }
                        guard try DesktopAgentTurn.surface(of: target) == "cli" else {
                            throw SourceError.unavailable("Use the original desktop conversation to continue this turn.")
                        }
                        let session = try indexed(target, root: root)
                        if let pending {
                            let desktopPending = pending.deletingLastPathComponent().appendingPathComponent("desktop-pending.json")
                            if fm.fileExists(atPath: desktopPending.path),
                               try JSONDecoder().decode(DesktopPending.self, from: Data(contentsOf: desktopPending)).recorded {
                                throw SourceError.unavailable("An earlier desktop turn is still awaiting confirmation. Retry its original request_id before sending on another surface.")
                            }
                        }
                        let transcripts = CLITranscripts(session)
                        if let pending, fm.fileExists(atPath: pending.path) {
                            try clearConfirmedCLIPending(pending, in: transcripts)
                        }
                        let cursor = transcripts.cursor
                        guard cursor.cli != nil else {
                            throw SourceError.unavailable("The native CLI transcript is not readable yet. Retry this same request after it syncs.")
                        }
                        try JSONEncoder().encode(cursor).write(to: baseline, options: .atomic)
                        args = ["--conversation", target]
                    } else {
                        args = try matchingProject(root).map { ["--project", $0] } ?? ["--new-project"]
                    }
                    sender = try SessionLinks.dispatch(from: source, to: target) {
                        if target == nil { try prepareInitialLink(in: job) }
                        try Data("cli".utf8).write(to: job.appendingPathComponent("dispatch-surface"), options: .atomic)
                        let plan = ticket.replyMode == .plan ? ["--mode", "plan"] : []
                        return try launch(prompt, args: args + (ticket.selection?.cliFlags ?? []) + plan, root: root, log: log)
                    }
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
                guard target == nil || fm.fileExists(atPath: baseline.path) else {
                    throw SourceError.unavailable("This older CLI request has no saved transcript position. Inspect its reply in the original conversation.")
                }
                let cursor: CLICursor?, legacyStep: Int?
                if target == nil { (cursor, legacyStep) = (CLICursor(legacy: -1), nil) }
                else {
                    let data = try Data(contentsOf: baseline)
                    let decoder = JSONDecoder()
                    if let saved = try? decoder.decode(CLICursor.self, from: data) { (cursor, legacyStep) = (saved, nil) }
                    else { (cursor, legacyStep) = (nil, try decoder.decode(Int.self, from: data)) }
                }
                let expected = CLITranscriptTurn(afterStep: legacyStep, cursor: cursor, promptHash: digest(prompt.trimmingCharacters(in: .whitespacesAndNewlines)),
                                                 replyHash: outcome.replyHash, requestID: request)
                let chatLock = storage.appendingPathComponent("Locks/chat-" + uuid)
                func confirmTranscript() throws {
                    let syncFile = chatLock.appendingPathComponent("cli-sync.json")
                    let previous = fm.fileExists(atPath: syncFile.path)
                        ? try JSONDecoder().decode(CLITranscriptTurn.self, from: Data(contentsOf: syncFile)) : nil
                    if outcome.complete, !outcome.success {
                        if previous?.requestID == request { try fm.removeItem(at: syncFile) }
                        throw SourceError.unavailable("The CLI did not complete the turn successfully.")
                    }
                    let transcripts = CLITranscripts(agent)
                    let reference = expected.reply(in: transcripts).map { ReplyReference(sessionID: agent.id, message: $0) }
                    if reference == nil, previous == nil || previous?.requestID == request {
                        try JSONEncoder().encode(expected).write(to: syncFile, options: .atomic)
                    }
                    if target == nil { try linkCreatedChat(agent, to: source, job: job) }
                    if !outcome.complete {
                        if reference != nil, previous?.requestID == request { try fm.removeItem(at: syncFile) }
                        let result = AntigravityTurn(uri: link, callerURI: source.link.absoluteString, projectPath: root,
                                                   projectID: agent.projectID!, requestID: request, replyRef: reference?.token)
                        try JSONEncoder().encode(result).write(to: job.appendingPathComponent("cli-unconfirmed.json"), options: .atomic)
                        return
                    }
                    guard let reference else {
                        try Data().write(to: job.appendingPathComponent("syncing"), options: .atomic)
                        return
                    }
                    if previous?.requestID == request { try fm.removeItem(at: syncFile) }
                    let messages = transcripts.preferred
                    let offset = reference.index(in: messages).flatMap { SessionLinkReader.offset(of: messages[$0], in: messages) }
                    let result = AntigravityTurn(uri: link, callerURI: source.link.absoluteString, projectPath: root,
                                                projectID: agent.projectID!, requestID: request, replyOffset: offset, replyLength: reference.length,
                                                replyRef: reference.token)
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
            if let session = index.sessions.first(where: { $0.uuid == uuid }), session.allowsStoredLink, session.roots.contains(root),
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
                outcome?.success = result["status"] as? String == "SUCCESS"
                    && (result["finished_reason"] == nil || result["finished_reason"] is NSNull)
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
