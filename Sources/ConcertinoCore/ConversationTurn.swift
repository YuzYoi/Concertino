import Foundation

extension Session {
    /// Standalone Codex chats can resume only their own native thread. Its
    /// process directory never becomes a project root or a handoff grant.
    public func supportsGroupReply(in directory: String) -> Bool {
        guard isProjectless else { return supportsOriginalDesktop(in: directory) }
        return agent == .codex && !isCodexCLI && roots.isEmpty && projectID == nil && codexProjectID == nil &&
            sourceFile.isFileURL && directory.hasPrefix("/") && directory != "/" && !directory.utf8.contains(0) &&
            !directory.split(separator: "/").contains("..") && replyDirectory() == directory
    }

    /// A Codex process may work below its displayed project. A Desktop
    /// Antigravity request must select one of the actual project roots.
    public func supportsOriginalDesktop(in directory: String) -> Bool {
        guard canLink, !isProjectless, !isCodexCLI, !isAntigravityCLI,
              agent == .codex || isAntigravityDesktop, directory.hasPrefix("/"),
              !directory.utf8.contains(0), !directory.split(separator: "/").contains(".."),
              replyDirectory(in: directory) == directory else { return false }
        return roots.contains { root in
            root.hasPrefix("/") && (root == directory || (agent == .codex && directory.hasPrefix(root == "/" ? "/" : root + "/")))
        }
    }

    public func hasSameDesktopSource(as previous: Session, in path: String) -> Bool {
        id == previous.id && projectID == previous.projectID && codexProjectID == previous.codexProjectID &&
            canLink && !isCodexCLI && (agent == .codex || isAntigravityDesktop) &&
            roots.contains(path) && replyDirectory(in: path) == path
    }

    /// Replies use the original process directory, which can be a subdirectory
    /// of the project shown in the sidebar. Never infer a destination by title.
    public func replyDirectory(in project: String? = nil) -> String? {
        guard !archived, !isChild, !isHeadlessExec, !isSideChat,
              UUID(uuidString: uuid)?.uuidString.lowercased() == uuid else { return nil }
        if agent == .codex { return codexDirectory }
        guard antigravityOrigin != nil, let projectID, !projectID.isEmpty,
              isAntigravityCLI || UUID(uuidString: projectID) != nil else { return nil }
        if let project, roots.contains(project) { return project }
        return roots.count == 1 ? roots[0] : nil
    }
}

/// Only the application creates this value after an explicit send. MCP callers
/// still go through the two workflows' hook, grant and pairing checks.
public struct ConversationTurn: Sendable, Identifiable {
    public enum Destination: Sendable {
        case original
        case linked(Session)
        case newConversation(review: Bool)
        /// Use only the selected desktop project's identity. Neither resume
        /// the reference session nor pair it with the newly created chat.
        case newInProject
    }

    public let id: UUID
    let singleSubmission: Bool
    public let source: Session
    public let target: Session?
    public let agent: Agent
    public let directory: String
    public let prompt: String
    public let review: Bool
    public let options: ReplyOptions
    public var isReply: Bool { source.id == target?.id }
    var isProjectStart: Bool { target == nil && source.agent == agent }
    public var preview: String { get throws { try review ? IndependentReview.prompt(for: prompt) : prompt } }

    /// A locally journaled request may enter the original desktop workflow
    /// once. The workflow checks freshness under its existing per-job lock.
    /// Subsequent checks use readOriginalReceipt(), never another submit.
    public init(original source: Session, directory: String, prompt: String, requestID: UUID,
                options: ReplyOptions = .init()) throws {
        guard source.supportsGroupReply(in: directory) else { throw OriginalIssue.changed }
        guard options.mode == nil, options.speed == nil else { throw OriginalIssue.settings }
        if options != .init() {
            do {
                try options.validate(for: source)
                if source.agent == .antigravity { _ = try AntigravityWorkflow.originalVariant(options) }
            } catch { throw OriginalIssue.settings }
        }
        try self.init(source: source, project: directory, destination: .original, prompt: prompt,
                      options: options, originalID: requestID)
    }

    public init(source: Session, project: String?, destination: Destination, prompt: String,
                options: ReplyOptions = .init()) throws {
        try self.init(source: source, project: project, destination: destination, prompt: prompt,
                      options: options, originalID: nil)
    }

    private init(source: Session, project: String?, destination: Destination, prompt: String,
                 options: ReplyOptions, originalID: UUID?) throws {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 64_000, !text.utf8.contains(0),
              UUID(uuidString: source.uuid)?.uuidString.lowercased() == source.uuid else {
            throw SourceError.unavailable("Enter a message of up to 64 KB.")
        }
        id = originalID ?? UUID()
        singleSubmission = originalID != nil
        self.source = source
        self.prompt = text
        self.options = options
        switch destination {
        case .newInProject:
            try options.validate(for: source)
            guard source.canLink, !source.isCodexCLI, source.agent == .codex || source.isAntigravityDesktop,
                  let project, source.roots.contains(project), source.replyDirectory(in: project) == project,
                  options.mode == nil, options.speed == nil else {
                throw SourceError.unavailable("The calling project or session link has changed.")
            }
            directory = project
            agent = source.agent
            target = nil
            review = false
        case .original:
            try options.validate(for: source)
            guard let cwd = source.replyDirectory(in: project) else {
                throw SourceError.unavailable("Open the original client to continue this session.")
            }
            directory = cwd
            agent = source.agent
            target = source
            review = false
        case .linked, .newConversation:
            guard options == ReplyOptions() else {
                throw SourceError.unavailable("Reply settings apply only to the original conversation.")
            }
            guard let project, source.roots.contains(project), source.canLink,
                  source.agent == .codex || source.isAntigravityDesktop else {
                throw SourceError.unavailable("Connect both desktop clients before handing off.")
            }
            directory = project
            agent = source.agent == .codex ? .antigravity : .codex
            if case .linked(let peer) = destination {
                guard peer.agent == agent, peer.allowsStoredLink, peer.roots.contains(project),
                      peer.replyDirectory(in: project) != nil else {
                    throw SourceError.unavailable("The calling project or session link has changed.")
                }
                target = peer
            } else { target = nil }
            if case .newConversation(let independent) = destination { review = independent }
            else { review = false }
        }
        guard try preview.utf8.count <= 64_000 else { throw SourceError.unavailable("Enter a message of up to 64 KB.") }
    }

    /// Same immutable destination, ID and payload for initial delivery and
    /// recovery. No automatic fallback to a new thread or another surface.
    public func poll(waitSeconds: Int = 3) throws -> AgentTurnStatus {
        if singleSubmission {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: directory, isDirectory: &isDirectory), isDirectory.boolValue,
                  FileManager.default.fileExists(atPath: source.sourceFile.path) else { throw OriginalIssue.changed }
        }
        guard (0...60).contains(waitSeconds), canonicalRoot(directory) == directory else {
            throw SourceError.unavailable("The calling project or session link has changed.")
        }
        let status: AgentTurnStatus
        switch agent {
        case .codex: status = try CodexWorkflow.fromApp(self, waitSeconds: waitSeconds)
        case .antigravity: status = try AntigravityWorkflow.fromApp(self, waitSeconds: waitSeconds)
        }
        if singleSubmission, options != .init(), !matchesOriginalReceipt(status) { throw OriginalIssue.mismatch }
        let cli = target?.isCodexCLI == true || target?.isAntigravityCLI == true
        guard status.surface == (cli ? "cli" : "desktop"),
              status.requestID == id.uuidString.lowercased(), status.callerURI == source.link.absoluteString,
              status.projectPath == directory,
              status.uri.map({ uri in
                  guard let url = URL(string: uri), let key = Session.id(from: url) else { return false }
                  return target.map { $0.id == key } ?? (key != source.id && key.hasPrefix(agent.rawValue + "/"))
              }) ?? (status.status == "running" || status.status == "syncing") else {
            throw SourceError.unavailable("Could not verify the destination of this message.")
        }
        return status
    }

    public enum OriginalIssue: Error, Sendable {
        case changed, busy, failed, unconfirmed, mismatch, oversized, settings
    }

    public func matchesOriginalSource(_ session: Session) -> Bool {
        singleSubmission && isReply && session.id == source.id && session.sourceFile == source.sourceFile &&
            session.projectID == source.projectID && session.codexProjectID == source.codexProjectID &&
            session.isProjectless == source.isProjectless && session.supportsGroupReply(in: directory)
    }

    private func originalSession() throws -> Session {
        let home = LocalIndex.codexDirectory()
        if source.agent == .codex, source.isProjectless {
            return try CodexSource.standaloneSession(source.uuid, at: home, directory: directory, file: source.sourceFile)
        }
        return try SessionLinkReader.session(source.id, codexHome: home)
    }

    static func requireFreshJob(_ job: URL) throws {
        try Task.checkCancellation()
        guard try FileManager.default.contentsOfDirectory(atPath: job.path).isEmpty else {
            throw OriginalIssue.unconfirmed
        }
    }

    func originalInput() throws -> Data {
        switch agent {
        case .codex: try CodexWorkflow.originalInput(self)
        case .antigravity: try AntigravityWorkflow.originalInput(self)
        }
    }

    /// Reads only the original request's journal. A dead, unacknowledged
    /// worker is ambiguous. Reading its status must never start a worker,
    /// consume a retry marker, or substitute a more recent message.
    public func readOriginalReceipt() throws -> AgentTurnStatus? {
        try readOriginalReceipt(in: originalJob)
    }

    private var originalJob: URL {
        let root = agent == .codex ? "CodexTurns" : "AgentTurns"
        return SessionLinks.supportDirectory.appendingPathComponent(
            "\(root)/Replies/\(source.uuid)/\(id.uuidString.lowercased())", isDirectory: true)
    }

    /// A directory notification only prompts a fresh, verified read. Register
    /// before the first read so an atomic receipt replacement cannot slip past.
    public func originalReceiptChanges() async -> AsyncStream<Void>? {
        guard singleSubmission, isReply else { return nil }
        return await Self.originalReceiptChanges(in: originalJob)
    }

    static func originalReceiptChanges(in job: URL) async -> AsyncStream<Void>? {
        let fd = open(job.path, O_EVTONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        let watch = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .delete, .rename],
                                                             queue: .global(qos: .userInitiated))
        let (changes, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        watch.setEventHandler { signal.yield() }
        watch.setCancelHandler { close(fd) }
        signal.onTermination = { _ in watch.cancel() }
        await withCheckedContinuation { ready in
            watch.setRegistrationHandler { ready.resume() }
            watch.activate()
        }
        return changes
    }

    /// Require the exact request and a current-format native reply reference.
    /// A passing transcript read must also reproduce its length and digest.
    public func matchesOriginalReceipt(_ receipt: AgentTurnStatus, reply: String? = nil) -> Bool {
        guard singleSubmission, isReply, receipt.surface == "desktop", receipt.requestID == id.uuidString.lowercased(),
              receipt.callerURI == source.link.absoluteString, receipt.uri == receipt.callerURI,
              receipt.projectPath == directory else { return false }
        let pending = receipt.status == "running" || receipt.status == "syncing"
        guard receipt.projectID == (agent == .codex ? source.codexProjectID : source.projectID) ||
                (pending && receipt.projectID == nil) else { return false }
        if options == .init() {
            guard receipt.selectionFingerprint == nil else { return false }
        } else {
            guard let expected = try? originalInput(), receipt.selectionFingerprint == expected else { return false }
            if receipt.status == "completed" {
                let model = agent == .codex ? options.model : try? AntigravityWorkflow.originalVariant(options)
                guard let observed = receipt.observedModel, ReplyOptions.validID(observed),
                      model == nil || model == observed else { return false }
            }
        }
        guard receipt.status == "completed" else { return reply == nil && receipt.replyRef == nil }
        guard let token = receipt.replyRef, let reference = ReplyReference(token, sessionID: source.id),
              let step = reference.step, step >= 0, reference.token == token, reference.length == receipt.replyLength
        else { return false }
        guard let reply else { return true }
        return reply.count == reference.length && ReplyReference.hash(reply) == reference.fingerprint
    }

    func readOriginalReceipt(in job: URL) throws -> AgentTurnStatus? {
        guard singleSubmission, isReply else { throw OriginalIssue.changed }
        func exists(_ name: String) -> Bool {
            FileManager.default.fileExists(atPath: job.appendingPathComponent(name).path)
        }
        guard exists("input") else { throw OriginalIssue.unconfirmed }
        // A worker publishes its terminal record before dropping its lock.
        // Take the lock snapshot first so a fast completion cannot be missed.
        if AgentTurnWorker.isRunning(in: job) || AgentTurnWorker.isObserving(in: job) { return nil }
        guard try Data(contentsOf: job.appendingPathComponent("input")) == originalInput()
        else { throw OriginalIssue.mismatch }
        if exists("receipt.json") {
            let data = try Data(contentsOf: job.appendingPathComponent("receipt.json"))
            let receipt = try agent == .codex ? JSONDecoder().decode(AgentTurnStatus.self, from: data)
                : AntigravityWorkflow.originalReceipt(data, in: job)
            guard matchesOriginalReceipt(receipt) else { throw OriginalIssue.mismatch }
            return receipt
        }
        if options != .init() {
            if exists("selection-unavailable") { throw OriginalIssue.settings }
            if exists("selection-mismatch") { throw OriginalIssue.mismatch }
        }
        if exists("failed") { throw OriginalIssue.failed }
        if exists("error") {
            if agent == .codex, let reason = try? String(contentsOf: job.appendingPathComponent("error"), encoding: .utf8),
               let block = CodexWorkflow.originalReplyBlock(in: job, reason: reason) { throw block }
            throw OriginalIssue.unconfirmed
        }
        if agent == .codex, exists("syncing") {
            let session = try originalSession()
            return try CodexWorkflow.syncedOriginalReceipt(self, in: job, session: session)
        }
        throw OriginalIssue.unconfirmed
    }

    /// A newer message in the same session is not necessarily this turn's
    /// answer. Resolve only the receipt's exact reply in the chosen directory.
    public func confirmedReply(_ receipt: AgentTurnStatus) throws -> (session: Session, text: String) {
        if singleSubmission {
            let session = try originalSession()
            return (session, try originalReply(receipt, in: session))
        }
        return try Self.confirmedReply(receipt, source: source, agent: agent, directory: directory,
                                       id: id, targetID: target?.id)
    }

    // The MCP reader paginates at 16,000 characters. A group stores the
    // complete answer or leaves it in the original client, never a prefix.
    static let originalReplyByteLimit = 256_000

    func originalReply(_ receipt: AgentTurnStatus, in session: Session) throws -> String {
        guard matchesOriginalSource(session), receipt.status == "completed", matchesOriginalReceipt(receipt),
              let token = receipt.replyRef, let reference = ReplyReference(token, sessionID: session.id)
        else { throw OriginalIssue.mismatch }
        guard reference.length <= Self.originalReplyByteLimit else { throw OriginalIssue.oversized }
        let reply = try SessionLinkReader.referencedReply(reference, in: session)
        guard reply.text.utf8.count <= Self.originalReplyByteLimit else { throw OriginalIssue.oversized }
        return reply.text
    }

    static func confirmedReply(_ receipt: AgentTurnStatus, source: Session, agent: Agent, directory: String,
                               id: UUID, targetID: String?) throws -> (session: Session, text: String) {
        let home = LocalIndex.codexDirectory()
        guard receipt.requestID == id.uuidString.lowercased(), receipt.projectPath == directory,
              receipt.callerURI == source.link.absoluteString, receipt.status == "completed",
              receipt.surface == "desktop", let uri = receipt.uri, let url = URL(string: uri),
              let key = Session.id(from: url), let reference = receipt.replyRef,
              targetID.map({ $0 == key }) ?? (key != source.id) else {
            throw SourceError.unavailable("Could not verify the destination of this message.")
        }
        let session = try SessionLinkReader.session(key, codexHome: home)
        guard session.agent == agent, session.link == url, session.canLink, session.roots.contains(directory),
              session.replyDirectory(in: directory) == directory,
              agent == .codex
                ? (!session.isCodexCLI && (session.codexProjectID == nil || session.codexProjectID == receipt.projectID))
                : (session.isAntigravityDesktop && session.projectID == receipt.projectID &&
                   (source.agent != .antigravity || source.projectID == session.projectID)) else {
            throw SourceError.unavailable("The calling project or session link has changed.")
        }
        let page = try SessionLinkReader.read(uri, limit: 16_000, replyRef: reference, codexHome: home)
        guard let answer = page.messages.first, answer.role == "assistant", !answer.text.isEmpty,
              page.nextOffset == nil else {
            throw SourceError.unavailable("Open the original conversation to check the full reply.")
        }
        return (session, answer.text)
    }

    /// A worker can only claim a ticket already written by a workflow.
    public static func handleWorker(_ arguments: [String]) -> Bool {
        guard arguments.count == 3 else { return false }
        switch arguments[0] {
        case "--codex-turn-worker", "--codex-reply-worker":
            CodexWorkflow.work(owner: arguments[1], request: arguments[2], reply: arguments[0] == "--codex-reply-worker")
        case "--antigravity-turn-worker", "--antigravity-reply-worker":
            AntigravityWorkflow.work(owner: arguments[1], request: arguments[2], reply: arguments[0] == "--antigravity-reply-worker")
        default: return false
        }
        return true
    }
}
