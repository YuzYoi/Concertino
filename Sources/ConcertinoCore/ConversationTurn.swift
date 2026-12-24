import Foundation

extension Session {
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

    public let id = UUID()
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

    public init(source: Session, project: String?, destination: Destination, prompt: String,
                options: ReplyOptions = .init()) throws {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 64_000, !text.utf8.contains(0),
              UUID(uuidString: source.uuid)?.uuidString.lowercased() == source.uuid else {
            throw SourceError.unavailable("Enter a message of up to 64 KB.")
        }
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
    public func poll(waitSeconds: Int = 3, codexSession: EnsembleCodexSession? = nil) throws -> AgentTurnStatus {
        guard (0...60).contains(waitSeconds), canonicalRoot(directory) == directory else {
            throw SourceError.unavailable("The calling project or session link has changed.")
        }
        let status: AgentTurnStatus
        switch agent {
        case .codex: status = try CodexWorkflow.fromApp(self, waitSeconds: waitSeconds, session: codexSession)
        case .antigravity: status = try AntigravityWorkflow.fromApp(self, waitSeconds: waitSeconds)
        }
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

    /// A newer message in the same session is not necessarily this turn's
    /// answer. Resolve only the receipt's exact reply in the chosen directory.
    public func confirmedReply(_ receipt: AgentTurnStatus) throws -> (session: Session, text: String) {
        try Self.confirmedReply(receipt, source: source, agent: agent, directory: directory,
                                id: id, targetID: target?.id)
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
