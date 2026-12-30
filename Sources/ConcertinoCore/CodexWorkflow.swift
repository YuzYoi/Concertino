import CryptoKit
import Foundation

public enum CodexWorkflow {
    /// Only a refusal *before* turn/start may return a draft to the editor.
    /// Loss of a receipt still requires recovery with the same request ID.
    public enum ReplyBlock: String, LocalizedError, CustomStringConvertible {
        case activeWriter = "Codex is using this conversation. Open it there or try again when it’s free."
        case runningTurn = "The Codex chat already has a running turn."

        public var errorDescription: String? { rawValue }
        public var description: String { rawValue }
    }

    private typealias Object = [String: Any]
    private static let fm = FileManager.default
    private static var storage: URL { SessionLinks.supportDirectory.appendingPathComponent("CodexTurns") }
    private static var codexHome: URL { LocalIndex.codexDirectory() }

    private struct Ticket: Codable {
        let prompt: String
        let root: String
        let target: String?
        let model: String?
        let effort: String?
        let independentReview: Bool?
        var replyProject: String?
        var replyCLI: Bool?
        var replyMode: ReplyOptions.Mode?
        var replySpeed: ReplyOptions.Speed?
        var projectStart: Bool?
        var standaloneSource: URL?
        var selectionFingerprint: Data?

        func fingerprint(proposal: Bool) throws -> Data {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            var input = self
            input.selectionFingerprint = nil
            var bytes = try encoder.encode(input)
            if proposal { bytes.append(Data("\0propose_review".utf8)) }
            return Data(SHA256.hash(data: bytes))
        }
    }
    private struct FinalFailure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
    // Persist each irreversible boundary before the RPC and its ID immediately afterwards.
    // If the reply is lost, retries recover by ID or stop without submitting a second prompt.
    private struct Progress: Codable {
        var project: String?
        var creating = false
        var thread: String?
        var submitting = false
        var turn: String?
        var model: String?
        var answer: String?
        var selectionFingerprint: Data?
    }
    static func source(_ id: UUID, projectPath: String?) throws -> (chat: Session, root: String) {
        let directory = fm.homeDirectoryForCurrentUser.appendingPathComponent(".gemini/antigravity")
        guard let chat = AntigravitySource.index(at: directory, conversation: id).sessions.first,
              chat.uuid == id.uuidString.lowercased(), chat.canLink, chat.antigravityOrigin == .desktop,
              let project = chat.projectID, DesktopAgentTurn.configured(project: project) else {
            throw SourceError.unavailable("Connect this Antigravity Desktop chat’s project in Concertino first.")
        }
        guard let root = projectPath.flatMap(canonicalRoot) ?? (projectPath == nil && chat.roots.count == 1 ? chat.roots.first : nil),
              chat.roots.contains(root) else { throw SourceError.unavailable("Choose a project_path belonging to the calling Antigravity chat.") }
        // A conversation can retain a workspace URI after its project is removed or moved.
        // Require the same original project and folder at intake and again in the worker.
        guard AntigravitySource.projectPaths(at: directory)[project]?.contains(root) == true else {
            throw SourceError.unavailable("Connect this Antigravity Desktop chat’s project in Concertino first.")
        }
        return (chat, root)
    }

    static func callerID(_ context: String?) throws -> UUID {
        let parts = context?.components(separatedBy: ".") ?? []
        guard parts.count == 2, let id = UUID(uuidString: parts[0]), UUID(uuidString: parts[1]) != nil,
              let token = try? String(contentsOf: SessionLinks.supportDirectory.appendingPathComponent("CallerContexts/antigravity/" + id.uuidString.lowercased()), encoding: .utf8),
              token == parts[1] else { throw SourceError.unavailable("Use the caller_context provided to this conversation by the Antigravity hook.") }
        return id
    }

    private static func linked(_ target: String, source: Session) -> Bool {
        if source.agent == .codex { return source.uuid == target }
        return SessionLinks.pairs(in: SessionLinks.preferences).contains(SessionPair(source.id, "codex/" + target))
    }

    private static func replySource(_ uuid: String, root: String, project: String?, cli: Bool?,
                                    matching original: Session? = nil) throws -> Session {
        guard let session = CodexSource.session(uuid: uuid, at: codexHome, matching: original?.sourceFile),
              session.replyDirectory() == root, session.codexProjectID == project, session.isCodexCLI == cli,
              original.map({ $0.isProjectless == session.isProjectless && Set($0.roots) == Set(session.roots) }) != false else {
            throw SourceError.unavailable("The original Codex conversation or its directory changed.")
        }
        if original != nil { try session.verifyCodexTranscriptIdentity() }
        return session
    }

    static func fromApp(_ turn: ConversationTurn, waitSeconds: Int, session: EnsembleCodexSession? = nil) throws -> AgentTurnStatus {
        let original = turn.source
        let chat: Session
        if turn.singleSubmission && original.isProjectless {
            chat = try CodexSource.standaloneSession(original.uuid, at: codexHome, directory: turn.directory,
                                                     file: original.sourceFile)
        } else if turn.isReply || turn.isProjectStart {
            chat = try replySource(original.uuid, root: turn.directory, project: original.codexProjectID, cli: original.isCodexCLI)
        } else {
            guard let id = UUID(uuidString: original.uuid) else { throw SourceError.unavailable("Invalid conversation ID.") }
            chat = try source(id, projectPath: turn.directory).chat
        }
        guard chat.id == original.id, chat.projectID == original.projectID,
              turn.target.map({ linked($0.uuid, source: chat) }) != false else {
            throw SourceError.unavailable("The calling project or session link has changed.")
        }
        if turn.singleSubmission {
            guard turn.matchesOriginalSource(chat) else { throw ConversationTurn.OriginalIssue.changed }
            try Task.checkCancellation()
        }
        let key = turn.id.uuidString.lowercased()
        do {
            return try submit(chat: chat, root: turn.directory, key: key,
                              prompt: turn.preview, target: turn.target?.uuid, model: turn.options.model, effort: turn.options.effort,
                              replyMode: turn.options.mode, replySpeed: turn.options.speed,
                              independentReview: turn.review, approval: nil, waitSeconds: waitSeconds, onProgress: nil,
                              session: session, firstOnly: turn.singleSubmission)
        } catch SourceError.unavailable(let reason) {
            // Worker errors cross a process boundary. Never classify a free-form
            // RPC error, a changed chat or a partially recorded send as unsent.
            let job = storage.appendingPathComponent("Replies/\(chat.uuid)/\(key)")
            guard turn.isReply, let block = originalReplyBlock(in: job, reason: reason)
            else { throw SourceError.unavailable(reason) }
            throw block
        }
    }

    public static func run(prompt: String, requestID: String, callerContext: String?, projectPath: String?,
                           uri: String?, model: String?, effort: String?, independentReview: Bool = false,
                           approval: AutoHandoffs.Approval? = nil, waitSeconds: Int,
                           onProgress: ((Int, Int) -> Void)? = nil) throws -> AgentTurnStatus {
        guard (approval == nil || independentReview), !independentReview || uri == nil else {
            throw SourceError.unavailable("Start an independent review in a new desktop conversation.")
        }
        let prompt = try independentReview ? IndependentReview.prompt(for: prompt) : prompt
        guard let key = UUID(uuidString: requestID)?.uuidString.lowercased(), (0...60).contains(waitSeconds),
              !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, prompt.utf8.count <= 64_000, !prompt.utf8.contains(0)
        else { throw SourceError.unavailable("Provide a request UUID and a nonempty prompt of up to 64 KB.") }
        for selection in [model, effort].compactMap({ $0 }) {
            guard !selection.isEmpty, selection.utf8.count <= 128 else { throw SourceError.unavailable("Provide a Codex model or reasoning effort from its model list.") }
        }
        let (chat, root) = try source(callerID(callerContext), projectPath: projectPath)
        let target: String?
        if let uri {
            guard let url = URL(string: uri), let id = Session.id(from: url), id.hasPrefix("codex/"),
                  linked(String(id.dropFirst(6)), source: chat) else { throw SourceError.unavailable("Use a Codex link paired with this Antigravity chat.") }
            target = String(id.dropFirst(6))
        } else { target = nil }
        return try submit(chat: chat, root: root, key: key, prompt: prompt, target: target, model: model,
                          effort: effort, independentReview: independentReview, approval: approval,
                          waitSeconds: waitSeconds, onProgress: onProgress)
    }

    private static func submit(chat: Session, root: String, key: String, prompt: String, target: String?,
                               model: String?, effort: String?, replyMode: ReplyOptions.Mode? = nil,
                               replySpeed: ReplyOptions.Speed? = nil, independentReview: Bool,
                               approval: AutoHandoffs.Approval?, waitSeconds: Int,
                               onProgress: ((Int, Int) -> Void)?, session: EnsembleCodexSession? = nil,
                               firstOnly: Bool = false) throws -> AgentTurnStatus {
        let reply = chat.agent == .codex
        var ticket = Ticket(prompt: prompt, root: root, target: target, model: model, effort: effort,
                            independentReview: independentReview ? true : nil,
                            replyProject: reply ? chat.codexProjectID : nil, replyCLI: reply ? chat.isCodexCLI : nil,
                            replyMode: replyMode, replySpeed: replySpeed,
                            projectStart: reply && target == nil ? true : nil,
                            standaloneSource: firstOnly && chat.isProjectless ? chat.sourceFile : nil)
        let job = storage.appendingPathComponent(reply ? "Replies" : "Requests").appendingPathComponent("\(chat.uuid)/\(key)")
        let receipt = job.appendingPathComponent("receipt.json")
        // The first request also waits for the user's decision. Follow-up polls
        // can use the full wait budget once the approved input exists.
        let waitSeconds = approval != nil && !fm.fileExists(atPath: job.appendingPathComponent("input").path)
            ? min(5, waitSeconds) : waitSeconds
        let hash = try ticket.fingerprint(proposal: approval != nil)
        if firstOnly, model != nil || effort != nil { ticket.selectionFingerprint = hash }
        try SessionLinks.withLock(at: job) {
            if firstOnly { try ConversationTurn.requireFreshJob(job) }
            let input = job.appendingPathComponent("input")
            if fm.fileExists(atPath: input.path) {
                guard try Data(contentsOf: input) == hash else { throw SourceError.unavailable("This request_id belongs to a different turn.") }
            } else {
                if !reply { try IndependentReview.checkCaller(chat.link.absoluteString) }
                try AutoHandoffs.authorize(approval, caller: chat, path: root, request: key, job: job)
                try hash.write(to: input, options: .atomic)
            }
            let local: ((FileHandle) -> Void)? = reply ? session.map { owner in
                { lock in
                    owner.enqueue(lock: lock) {
                        work(owner: chat.uuid, request: key, reply: true, session: owner)
                    }
                }
            } : nil
            try AgentTurnWorker.start(ticket: ticket, job: job, owner: chat.uuid, request: key,
                                      command: reply ? "--codex-reply-worker" : "--codex-turn-worker",
                                      review: independentReview, local: local)
        }
        let started = ProcessInfo.processInfo.systemUptime
        let deadline = started + Double(waitSeconds)
        var nextProgress = started + 3
        repeat {
            if firstOnly { break } // The caller observes this job read-only.
            if fm.fileExists(atPath: receipt.path) {
                let result = try JSONDecoder().decode(AgentTurnStatus.self, from: Data(contentsOf: receipt))
                return result.refreshedReply(codexHome: codexHome) { id, _ in
                    guard let progress = try? load(job), let thread = progress.thread, id == "codex/" + thread,
                          let answer = progress.answer, answer.count == result.replyLength else { return nil }
                    return ReplyReference(sessionID: id, step: nil, length: answer.count, fingerprint: ReplyReference.hash(answer))
                }
            }
            try AgentTurnWorker.checkFailure(in: job)
            let now = ProcessInfo.processInfo.systemUptime
            if now >= deadline { break }
            if AgentTurnWorker.readyToPoll(in: job, elapsed: now - started) {
                if fm.fileExists(atPath: receipt.path) { continue }
                try AgentTurnWorker.checkFailure(in: job)
                break
            }
            if let onProgress, now >= nextProgress {
                onProgress(min(waitSeconds, Int((now - started).rounded())), waitSeconds)
                nextProgress = now + 3
            }
            Thread.sleep(forTimeInterval: now - started < 2.0 ? 0.03 : 0.1)
        } while true
        let progress = try load(job)
        return AgentTurnStatus(surface: chat.isCodexCLI ? "cli" : "desktop", status: fm.fileExists(atPath: job.appendingPathComponent("syncing").path) ? "syncing" : "running",
            requestID: key, callerURI: chat.link.absoluteString, projectPath: root,
            uri: (progress.thread ?? target).map { "concertino://session/codex/" + $0 }, projectID: progress.project,
            selectionFingerprint: ticket.selectionFingerprint)
    }

    private static func load(_ job: URL) throws -> Progress {
        let file = job.appendingPathComponent("progress.json")
        return fm.fileExists(atPath: file.path) ? try JSONDecoder().decode(Progress.self, from: Data(contentsOf: file)) : Progress()
    }

    static func originalInput(_ turn: ConversationTurn) throws -> Data {
        try Ticket(prompt: turn.prompt, root: turn.directory, target: turn.source.uuid,
                   model: turn.options.model, effort: turn.options.effort, independentReview: nil,
                   replyProject: turn.source.codexProjectID, replyCLI: false,
                   replyMode: turn.options.mode, replySpeed: turn.options.speed,
                   standaloneSource: turn.source.isProjectless ? turn.source.sourceFile : nil).fingerprint(proposal: false)
    }

    static func originalReplyBlock(in job: URL, reason: String) -> ReplyBlock? {
        guard let block = ReplyBlock(rawValue: reason), let progress = try? load(job),
              !progress.submitting, progress.turn == nil, !progress.creating, progress.thread == nil else { return nil }
        return block
    }

    private static func verifySelection(_ settings: RecordedReplySettings, progress: Progress,
                                        model: String?, effort: String?, binding: Data?) throws {
        guard progress.selectionFingerprint == binding else { throw ConversationTurn.OriginalIssue.mismatch }
        guard binding != nil else { return }
        guard let observed = settings.model, observed == progress.model,
              model == nil || model == observed, effort == nil || effort == settings.effort
        else { throw ConversationTurn.OriginalIssue.mismatch }
    }

    // The writer can exit after receiving an answer but before the native
    // transcript flushes. Match the recorded turn ID and answer together,
    // without reopening the client or calling turn/start again.
    static func syncedOriginalReceipt(_ request: ConversationTurn, in job: URL, session: Session) throws -> AgentTurnStatus? {
        let progress = try load(job), source = request.source
        guard progress.submitting, progress.thread == source.uuid, progress.project == source.codexProjectID,
              let turn = progress.turn, !turn.isEmpty, let answer = progress.answer, !answer.isEmpty
        else { throw ConversationTurn.OriginalIssue.unconfirmed }
        guard request.matchesOriginalSource(session) else { throw ConversationTurn.OriginalIssue.mismatch }
        let binding = request.options == .init() ? nil : try request.originalInput()
        let transcript = try CodexSource.transcript(in: session, turn: turn, answer: answer, includeSettings: binding != nil)
        guard let reply = transcript.reply else { return nil }
        try verifySelection(transcript.settings, progress: progress, model: request.options.model,
                            effort: request.options.effort, binding: binding)
        return AgentTurnStatus(surface: "desktop", status: "completed", requestID: request.id.uuidString.lowercased(),
            callerURI: source.link.absoluteString, projectPath: request.directory, uri: session.link.absoluteString,
            projectID: progress.project, observedModel: binding == nil ? nil : progress.model, replyLength: reply.text.count,
            replyRef: ReplyReference(sessionID: session.id, message: reply).token, selectionFingerprint: binding)
    }

    public static func work(owner: String, request: String, reply: Bool = false) {
        work(owner: owner, request: request, reply: reply, session: nil)
    }

    private static func work(owner: String, request: String, reply: Bool, session: EnsembleCodexSession?) {
        guard let id = UUID(uuidString: owner), id.uuidString.lowercased() == owner, UUID(uuidString: request)?.uuidString.lowercased() == request else { return }
        let job = storage.appendingPathComponent(reply ? "Replies" : "Requests").appendingPathComponent("\(owner)/\(request)")
        let file = job.appendingPathComponent("ticket.json")
        defer { try? fm.removeItem(at: file) }
        do {
            let ticket = try JSONDecoder().decode(Ticket.self, from: Data(contentsOf: file))
            if ticket.standaloneSource != nil {
                guard reply, ticket.target == owner, ticket.projectStart == nil, ticket.replyProject == nil,
                      ticket.replyCLI == false, ticket.replyMode == nil, ticket.replySpeed == nil,
                      try ticket.fingerprint(proposal: false) == Data(contentsOf: job.appendingPathComponent("input"))
                else { throw ConversationTurn.OriginalIssue.mismatch }
            }
            if let binding = ticket.selectionFingerprint {
                guard reply, ticket.target == owner, ticket.replyCLI == false, ticket.replyMode == nil, ticket.replySpeed == nil,
                      ticket.model != nil || ticket.effort != nil, try binding == ticket.fingerprint(proposal: false),
                      try binding == Data(contentsOf: job.appendingPathComponent("input"))
                else { throw ConversationTurn.OriginalIssue.mismatch }
            }
            let lock = storage.appendingPathComponent("Locks/" + (ticket.target ?? request))
            try SessionLinks.withLock(at: lock, wait: !reply, busyError: ReplyBlock.runningTurn) {
                let chat: Session
                if reply {
                    guard (ticket.projectStart == true ? ticket.target == nil && ticket.replyCLI == false : ticket.target == owner),
                          ticket.independentReview == nil else {
                        throw SourceError.unavailable("Could not verify the destination of this message.")
                    }
                    if let file = ticket.standaloneSource {
                        chat = try CodexSource.standaloneSession(owner, at: codexHome, directory: ticket.root, file: file)
                    } else {
                        chat = try replySource(owner, root: ticket.root, project: ticket.replyProject, cli: ticket.replyCLI)
                    }
                    if ticket.projectStart == true {
                        guard chat.canLink, chat.roots.contains(ticket.root), ticket.replyMode == nil, ticket.replySpeed == nil else {
                            throw SourceError.unavailable("The calling project or session link has changed.")
                        }
                    }
                } else {
                    guard ticket.projectStart == nil else { throw SourceError.unavailable("Invalid conversation ID.") }
                    let origin = try source(id, projectPath: ticket.root)
                    guard origin.root == ticket.root else { throw SourceError.unavailable("The calling project or session link has changed.") }
                    chat = origin.chat
                }
                guard ticket.target.map({ linked($0, source: chat) }) != false else {
                    throw SourceError.unavailable("The calling project or session link has changed.")
                }
                var progress = try load(job)
                if progress.answer == nil {
                    try dispatch(ticket, chat: chat, request: request, job: job, progress: &progress, session: session)
                }
                guard let target = progress.thread, let turn = progress.turn, let answer = progress.answer else {
                    try Data().write(to: job.appendingPathComponent("syncing"), options: .atomic)
                    return
                }
                // Codex can emit turn/completed slightly before SQLite/rollout flushes finish.
                // Poll briefly in-worker to avoid an unnecessary syncing round-trip.
                let syncDeadline = ProcessInfo.processInfo.systemUptime + 2.0
                var ready: (native: Session, reply: Message, offset: Int)?
                while true {
                    var native = CodexSource.session(uuid: target, at: codexHome).flatMap { candidate -> Session? in
                        if ticket.projectStart == true {
                            guard candidate.id != chat.id, !candidate.isCodexCLI, candidate.canLink,
                                  candidate.roots.contains(ticket.root), candidate.replyDirectory() == ticket.root,
                                  candidate.codexProjectID == nil || candidate.codexProjectID == progress.project else { return nil }
                        } else if reply {
                            guard candidate.id == chat.id, candidate.replyDirectory() == ticket.root else { return nil }
                            if let file = ticket.standaloneSource {
                                guard candidate.isProjectless, candidate.sourceFile == file,
                                      candidate.supportsGroupReply(in: ticket.root) else { return nil }
                            }
                        } else {
                            guard candidate.canLink, candidate.roots.contains(ticket.root) else { return nil }
                        }
                        return candidate
                    }
                    if native == nil && !reply {
                        native = CodexSource.index(at: codexHome).sessions.first(where: {
                            $0.uuid == target && $0.canLink && $0.roots.contains(ticket.root)
                        })
                    }
                    if let native,
                       let transcript = try? CodexSource.transcript(in: native, turn: turn, answer: answer,
                                                                    includeSettings: ticket.selectionFingerprint != nil),
                       let reply = transcript.reply,
                       let offset = SessionLinkReader.offset(of: reply, in: transcript.messages) {
                        try verifySelection(transcript.settings, progress: progress, model: ticket.model,
                                            effort: ticket.effort, binding: ticket.selectionFingerprint)
                        ready = (native, reply, offset)
                        break
                    }
                    if ProcessInfo.processInfo.systemUptime >= syncDeadline { break }
                    Thread.sleep(forTimeInterval: 0.04)
                }
                guard let ready else {
                    try Data().write(to: job.appendingPathComponent("syncing"), options: .atomic)
                    return
                }
                if !reply && ticket.target == nil {
                    // The user may have unlinked the new chat while Codex was answering.
                    SessionLinks.updateTitles(sessions: [chat, ready.native], in: SessionLinks.preferences)
                }
                let result = AgentTurnStatus(surface: chat.isCodexCLI ? "cli" : "desktop", status: "completed", requestID: request, callerURI: chat.link.absoluteString,
                    projectPath: ticket.root, uri: ready.native.link.absoluteString, projectID: progress.project, observedModel: progress.model,
                    replyOffset: ready.offset, replyLength: ready.reply.text.count, replyRef: ReplyReference(sessionID: ready.native.id, message: ready.reply).token,
                    selectionFingerprint: ticket.selectionFingerprint)
                try JSONEncoder().encode(result).write(to: job.appendingPathComponent("receipt.json"), options: .atomic)
            }
        } catch {
            if let issue = error as? ConversationTurn.OriginalIssue, issue == .settings || issue == .mismatch {
                let marker = issue == .settings ? "selection-unavailable" : "selection-mismatch"
                try? Data().write(to: job.appendingPathComponent(marker), options: .atomic)
                return
            }
            let target = (try? load(job))?.thread
            let message = error.localizedDescription + (target.map { " Conversation: concertino://session/codex/" + $0 } ?? "")
            let name = error is FinalFailure ? "failed" : "error"
            try? Data(message.utf8).write(to: job.appendingPathComponent(name), options: .atomic)
        }
    }

    private static func matchingProject(_ rpc: CodexAppServer, root: String) throws -> String {
        var params: Object = [:], matches = Set<String>(), cursors = Set<String>()
        repeat {
            let page = try rpc.request("project/list", params)
            guard let projects = page["data"] as? [Object] else { throw SourceError.unavailable("Codex did not provide its desktop projects.") }
            for project in projects {
                let roots = project["roots"] as? [Object] ?? []
                if roots.contains(where: { ($0["path"] as? String).flatMap(canonicalRoot) == root }), let id = project["id"] as? String { matches.insert(id) }
            }
            if let next = page["nextCursor"] as? String, !next.isEmpty {
                guard cursors.insert(next).inserted, cursors.count <= 100 else {
                    throw SourceError.unavailable("Codex did not provide its desktop projects.")
                }
                params["cursor"] = next
            } else { params["cursor"] = nil }
        } while params["cursor"] != nil
        guard matches.count == 1, let id = matches.first else { throw SourceError.unavailable("Open this folder in exactly one local Codex Desktop project.") }
        return id
    }

    private static func checkedModel(_ rpc: CodexAppServer, model: String?, effort: String?,
                                     speed: ReplyOptions.Speed? = nil, provider: String? = nil) throws -> String {
        let selected = try rpc.replyModels(provider: provider) { entry in
            if let model { return entry["model"] as? String == model }
            return entry["isDefault"] as? Bool == true
        }.first
        guard let selected else { throw FinalFailure(message: "The model is not available in this Codex installation.") }
        if let effort, !selected.efforts.contains(effort) {
            throw FinalFailure(message: "Codex does not offer that reasoning effort for " + selected.id + ".")
        }
        if let speed, !selected.speeds.contains(speed) {
            throw FinalFailure(message: "This Codex model doesn’t support the selected speed.")
        }
        return selected.id
    }

    private static func firstRecord(_ rpc: CodexAppServer, method: String, params: Object,
                                    matching: (Object) throws -> Bool) throws -> Object? {
        var pageParams = params
        repeat {
            let page = try rpc.request(method, pageParams)
            guard let records = page["data"] as? [Object] else { throw SourceError.unavailable("Codex returned an unreadable history page.") }
            if let record = try records.first(where: matching) { return record }
            pageParams["cursor"] = page["nextCursor"] as? String
        } while pageParams["cursor"] != nil
        return nil
    }

    private static func item(_ rpc: CodexAppServer, thread: String, turn: String,
                             matching: (Object) -> Bool) throws -> Object? {
        let params: Object = ["threadId": thread, "turnId": turn, "sortDirection": "desc", "limit": 20,
                              "deferOutput": ["commandExecution": true, "mcpToolCall": true]]
        do {
            let entry = try firstRecord(rpc, method: "thread/items/list", params: params) { entry in
                guard entry["turnId"] as? String == turn, let item = entry["item"] as? Object else { return false }
                return matching(item)
            }
            return entry?["item"] as? Object
        } catch let error as CodexAppServer.RequestError where error.code == -32601 {
            // Some Codex versions expose turn items only through the full history view.
            let record = try firstRecord(rpc, method: "thread/turns/list", params: [
                "threadId": thread, "sortDirection": "desc", "itemsView": "full", "limit": 1
            ]) { $0["id"] as? String == turn }
            return (record?["items"] as? [Object])?.last(where: matching)
        }
    }

    private static func dispatch(_ ticket: Ticket, chat: Session, request: String, job: URL, progress: inout Progress,
                                 session: EnsembleCodexSession?) throws {
        guard let executable = CodexAppServer.executable(home: fm.homeDirectoryForCurrentUser) else { throw MCPRegistration.Problem.noCodex }
        func openServer() throws -> CodexAppServer {
            let server = try CodexAppServer(command: executable, home: URL(fileURLWithPath: ticket.root), codexHome: codexHome)
            do {
                try server.initialize(experimental: true)
                return server
            } catch {
                server.close()
                throw error
            }
        }
        var native: Session?
        func unconfirmedInterruption(_ record: Object, thread: String, turn: String) throws -> Bool {
            guard record["status"] as? String == "interrupted" else { return false }
            // A fresh reader can label an unfinished turn interrupted before its owner has finished.
            if native == nil { native = CodexSource.session(uuid: thread, at: codexHome) }
            guard let native else { return true }
            return try !CodexSource.recordedInterruption(in: native, turn: turn)
        }
        let rpc = try session?.connection(directory: ticket.root, target: progress.thread ?? ticket.target,
                                          open: openServer) ?? openServer()
        defer { if session == nil { rpc.close() } }
        let file = job.appendingPathComponent("progress.json")
        func save(_ value: Progress) throws { try JSONEncoder().encode(value).write(to: file, options: .atomic) }
        func start(_ method: String, _ params: Object, marking flag: WritableKeyPath<Progress, Bool>) throws -> Object {
            progress[keyPath: flag] = true
            try save(progress)
            do { return try rpc.request(method, params, timeout: 45) }
            catch where error is CodexAppServer.Overloaded
                || (error as? CodexAppServer.RequestTimeout)?.unsent == true
                || (error as? CodexAppServer.WriteFailure)?.unsent == true {
                // Only a confirmed refusal or a write that sent no bytes is safe to retry.
                progress[keyPath: flag] = false
                try save(progress)
                throw error
            }
        }
        let fresh = ticket.projectStart == true
        let reply = chat.agent == .codex && !fresh
        let selectedReply = ticket.selectionFingerprint != nil
        let project = try reply ? chat.codexProjectID : matchingProject(rpc, root: ticket.root)
        if fresh, let prior = chat.codexProjectID, prior != project {
            throw SourceError.unavailable("The Codex project assignment changed.")
        }
        guard progress.project == nil || progress.project == project else { throw SourceError.unavailable("The Codex project assignment changed.") }
        progress.project = project
        var selectedModel = ticket.model
        var resumedEffort: String?, provider: String?
        if let mode = ticket.replyMode, !progress.submitting {
            guard reply, try rpc.replyModes().contains(mode) else {
                throw FinalFailure(message: "These reply settings are unavailable in this session.")
            }
        }
        if let model = ticket.model, !reply, !progress.submitting {
            selectedModel = try checkedModel(rpc, model: model, effort: ticket.effort)
        }
        var params: Object = ["cwd": ticket.root]
        // A group override belongs to turn/start only. A normal session
        // reply keeps its existing thread/resume behavior.
        if !selectedReply { params["model"] = ticket.model }
        if let target = progress.thread ?? ticket.target {
            guard (!reply || target == chat.uuid), (!fresh || target != chat.uuid) else {
                throw SourceError.unavailable("Codex resumed a different chat.")
            }
            let info = try rpc.request("thread/read", ["threadId": target, "includeTurns": false])["thread"] as? Object
            guard info?["id"] as? String == target, info?["projectId"] as? String == project,
                  (info?["cwd"] as? String).flatMap(canonicalRoot) == ticket.root else {
                throw SourceError.unavailable("This Codex chat belongs to another project or directory.")
            }
            let history: Object = ["threadId": target, "sortDirection": "desc", "itemsView": "notLoaded", "limit": 20]
            if progress.submitting {
                let existing = try firstRecord(rpc, method: "thread/turns/list", params: history) { row in
                    guard let id = row["id"] as? String else { return false }
                    if let known = progress.turn { return known == id }
                    return try item(rpc, thread: target, turn: id) { $0["type"] as? String == "userMessage" && $0["clientId"] as? String == request } != nil
                }
                guard let existing, let id = existing["id"] as? String else { throw SourceError.unavailable("The earlier send has no confirmed turn ID. Check the linked chat before sending again.") }
                progress.turn = id
                try save(progress)
                if try existing["status"] as? String == "inProgress" || unconfirmedInterruption(existing, thread: target, turn: id) {
                    // work() publishes syncing after this server has finished closing.
                    return
                }
                progress.answer = try finalAnswer(in: existing) {
                    try item(rpc, thread: target, turn: id, matching: $0)
                }
                try save(progress)
                return
            }
            guard reply || ticket.target == nil || CodexSource.index(at: codexHome).sessions.contains(where: { $0.uuid == target && $0.canLink }) else {
                throw SourceError.unavailable("Choose an active main Codex chat.")
            }
            if reply {
                provider = info?["modelProvider"] as? String
                if let model = ticket.model, !selectedReply {
                    selectedModel = try checkedModel(rpc, model: model, effort: ticket.effort,
                                                     speed: ticket.replySpeed, provider: provider)
                }
            }
            let latest = try rpc.request("thread/turns/list", history.merging(["limit": 1]) { _, last in last })["data"] as? [Object]
            guard let latest, latest.first?["status"] as? String != "inProgress",
                  try latest.first.map({ row in
                      guard reply, let id = row["id"] as? String else { return true }
                      return try !unconfirmedInterruption(row, thread: target, turn: id)
                  }) ?? true,
                  (info?["status"] as? Object)?["type"] as? String != "active" else { throw ReplyBlock.runningTurn }
            // Only our own live writer can skip resume. The project, directory,
            // target and absence of running work were verified again above.
            if let session, session.thread == target, let model = session.model,
               (info?["status"] as? Object)?["type"] as? String == "idle", ticket.replyMode == nil {
                progress.model = model
            } else {
                params["excludeTurns"] = true
                params["threadId"] = target
                let response: Object
                do {
                    response = try rpc.request("thread/resume", params, timeout: 45)
                } catch let refusal as CodexAppServer.RequestError
                    where refusal.code == -32600 && refusal.message == "Codex thread/resume: thread \(target) already has an active writer" {
                    throw ReplyBlock.activeWriter
                }
                guard let resumed = response["thread"] as? Object, resumed["id"] as? String == target,
                      !reply || ((resumed["cwd"] as? String).flatMap(canonicalRoot) == ticket.root &&
                          resumed["projectId"] as? String == project) else { throw SourceError.unavailable("Codex resumed a different chat.") }
                if selectedReply, let current = resumed["modelProvider"] as? String {
                    guard provider == nil || provider == current else { throw ConversationTurn.OriginalIssue.settings }
                    provider = current
                }
                progress.model = response["model"] as? String
                resumedEffort = response["reasoningEffort"] as? String
            }
            progress.thread = target
        } else {
            guard !progress.creating else { throw SourceError.unavailable("Codex creation was interrupted before its ID was recorded. Check the project before starting another request.") }
            if selectedModel == nil, let effort = ticket.effort {
                let settings = try rpc.request("config/read", ["cwd": ticket.root, "includeLayers": false])
                guard let config = settings["config"] as? Object else { throw SourceError.unavailable("Codex did not provide the project’s model configuration.") }
                selectedModel = try checkedModel(rpc, model: config["model"] as? String, effort: effort)
                params["model"] = selectedModel
            }
            params["projectId"] = project
            let response = try start("thread/start", params, marking: \.creating)
            guard let thread = response["thread"] as? Object, let raw = thread["id"] as? String, let id = UUID(uuidString: raw) else {
                throw SourceError.unavailable("Codex did not return a conversation ID.")
            }
            progress.thread = id.uuidString.lowercased()
            progress.model = response["model"] as? String
            try save(progress)
            guard thread["projectId"] as? String == project, (thread["cwd"] as? String).flatMap(canonicalRoot) == ticket.root else {
                throw SourceError.unavailable("Codex did not assign the new chat to the requested project.")
            }
            // Pair both chats as soon as the new Codex thread is confirmed so Concertino and
            // Codex session hooks immediately see the link while the first turn is still running.
            if !fresh {
                try SessionLinks.set(true, pair: SessionPair(chat.id, "codex/" + id.uuidString.lowercased()),
                                     sessions: [chat], in: SessionLinks.preferences)
            }
        }
        guard let target = progress.thread else { throw SourceError.unavailable("Missing Codex thread ID.") }
        session?.bind(thread: target, model: progress.model)
        if selectedReply {
            guard let effective = ticket.model ?? progress.model else { throw ConversationTurn.OriginalIssue.settings }
            do {
                let options = try rpc.replyModels(provider: provider) {
                    $0["hidden"] as? Bool != true && $0["model"] as? String == effective
                }
                guard let offered = options.first, ticket.effort.map(offered.efforts.contains) != false
                else { throw ConversationTurn.OriginalIssue.settings }
            } catch { throw ConversationTurn.OriginalIssue.settings }
            progress.model = effective
            progress.selectionFingerprint = ticket.selectionFingerprint
        } else if let selectedModel, selectedModel != progress.model {
            throw SourceError.unavailable("Codex did not select the requested model.")
        } else if selectedModel == nil, ticket.effort != nil || ticket.replySpeed != nil {
            guard let model = progress.model else { throw SourceError.unavailable("Codex did not report the resumed chat’s model.") }
            _ = try checkedModel(rpc, model: model, effort: ticket.effort, speed: ticket.replySpeed, provider: provider)
        }
        var turnParams: Object = ["threadId": target, "input": [["type": "text", "text": ticket.prompt]], "clientUserMessageId": request]
        // This override belongs to this reply alone. Leaving it out inherits
        // the session speed, including on a retry after a client-side change.
        if reply, let speed = ticket.replySpeed { turnParams["serviceTierForTurn"] = speed.rawValue }
        if let mode = ticket.replyMode {
            // Codex gives collaborationMode precedence over top-level model
            // and effort. Supply the resolved settings in that object only.
            guard let model = progress.model else { throw SourceError.unavailable("Codex did not report the resumed chat’s model.") }
            let settings: Object = ["model": model, "reasoning_effort": (ticket.effort ?? resumedEffort) as Any? ?? NSNull(),
                                    "developer_instructions": NSNull()]
            turnParams["collaborationMode"] = ["mode": mode.rawValue, "settings": settings] as Object
        } else {
            turnParams["model"] = ticket.model
            turnParams["effort"] = ticket.effort
        }
        if fresh {
            guard ticket.target == nil, target != chat.uuid, progress.creating else {
                throw SourceError.unavailable("Could not verify the destination of this message.")
            }
        } else if !linked(target, source: chat) {
            throw SourceError.unavailable("Pair this Codex chat with the calling Antigravity chat before retrying this request.")
        }
        // A resume or model lookup may outlive the original chat's eligibility.
        if let file = ticket.standaloneSource {
            _ = try CodexSource.standaloneSession(target, at: codexHome, directory: ticket.root, file: file)
        } else if reply {
            _ = try replySource(target, root: ticket.root, project: ticket.replyProject, cli: ticket.replyCLI, matching: chat)
        }
        let result = try start("turn/start", turnParams, marking: \.submitting)
        guard let turn = (result["turn"] as? Object)?["id"] as? String else { throw SourceError.unavailable("Codex did not acknowledge the turn.") }
        progress.turn = turn
        try save(progress)

        // Keep the submitting server alive: it owns the turn and any interaction requests.
        var prefersObserver = false
        var observer: CodexAppServer?
        var observerSawCompletion = false
        var durableCompletion = false
        defer { observer?.close() }
        func hasDurableCompletion() -> Bool {
            if !durableCompletion {
                if native == nil { native = CodexSource.session(uuid: target, at: codexHome) }
                if let native { durableCompletion = (try? CodexSource.recordedCompletion(in: native, turn: turn)) == true }
            }
            return durableCompletion
        }
        func readObserver<T>(_ read: (CodexAppServer) throws -> T) throws -> T {
            let hasCompletion = hasDurableCompletion()
            // A server opened while the turn was running may retain that snapshot.
            // Refresh it once when native history proves the turn completed.
            if hasCompletion, !observerSawCompletion {
                observer?.close()
                observer = nil
            }
            let reader = try observer ?? openServer()
            observer = reader
            observerSawCompletion = hasCompletion
            do { return try read(reader) }
            catch where CodexAppServer.transportFailed(error) {
                reader.close()
                observer = nil
                throw error
            }
        }
        func readHistory<T>(_ read: (CodexAppServer) throws -> T) throws -> T {
            if !prefersObserver {
                do { return try read(rpc) }
                catch where CodexAppServer.transportFailed(error) {
                    prefersObserver = true
                }
            }
            return try readObserver(read)
        }
        let completed = try rpc.waitForTurn(thread: target, turn: turn) {
            func terminal(_ record: Object?) -> Bool {
                guard let status = record?["status"] as? String else { return false }
                return status != "inProgress"
            }
            func readTurn(_ reader: CodexAppServer) throws -> Object? {
                let record = try firstRecord(reader, method: "thread/turns/list", params: [
                    "threadId": target, "sortDirection": "desc", "itemsView": "notLoaded", "limit": 20
                ]) { $0["id"] as? String == turn }
                if let record, try unconfirmedInterruption(record, thread: target, turn: turn) { return nil }
                return record
            }
            do {
                let record = try readHistory(readTurn)
                // A normal in-progress record is expected. Only consult a second
                // server if the owner's history disagrees with a durable completion.
                if !prefersObserver, !terminal(record), hasDurableCompletion(),
                   let fresh = try? readObserver(readTurn), terminal(fresh) {
                    prefersObserver = true
                    return fresh
                }
                return record
            } catch where prefersObserver {
                // The observer may also be temporarily unavailable. Keep listening to the live turn.
                return nil
            }
        }
        progress.answer = try finalAnswer(in: completed) { matches in
            try readHistory { reader in try item(reader, thread: target, turn: turn, matching: matches) }
        }
        try save(progress)
    }

    private static func finalAnswer(in turn: Object, readItem: ((Object) -> Bool) throws -> Object?) throws -> String {
        guard turn["status"] as? String == "completed" else {
            let reason = (turn["error"] as? Object)?["message"] as? String ?? (turn["status"] as? String ?? "unknown status")
            let message = "Codex turn did not complete: " + String(reason.prefix(320))
            if let status = turn["status"] as? String, ["failed", "interrupted"].contains(status) { throw FinalFailure(message: message) }
            throw SourceError.unavailable(message)
        }
        func finalMessage(_ item: Object) -> Bool {
            item["type"] as? String == "agentMessage" && item["phase"] as? String != "commentary"
        }
        // Completion notifications may omit items. Fetch just this turn, newest item first.
        let inline = (turn["items"] as? [Object])?.last(where: finalMessage)
        let message = try inline ?? readItem(finalMessage)
        guard let answer = message?["text"] as? String, !answer.isEmpty else { throw SourceError.unavailable("Codex returned no final text for this turn. Retry the same request after it syncs.") }
        return answer
    }
}
