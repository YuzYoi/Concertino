import ConcertinoCore
import Foundation

/// The reference identifies a native workspace only. Never use its draft,
/// reply settings, title, or transcript as the first message.
struct ProjectConversation {
    let path: String
    let reference: Session

    var agent: Agent { reference.agent }

    private func key(for nativeID: String) -> String {
        "new/\(agent.rawValue)/\(nativeID.utf8.count):\(nativeID)/\(path)"
    }

    @MainActor func draftKey(in store: AppStore) -> String {
        guard agent == .codex, reference.codexProjectID == nil else {
            return key(for: reference.codexProjectID ?? reference.projectID ?? "")
        }
        // A legacy reference may have no ID even though the registry knows it.
        // Without either identity keep the draft local to this reference.
        if let ids = store.library.codexProjectIDs[path], ids.count == 1, let id = ids.first {
            return key(for: id)
        }
        return "unbound/\(reference.id)/\(path)"
    }

    private static func eligible(_ item: Session, in project: Project, enabled: Set<Agent>, codexIDs: Set<String>?) -> Bool {
        guard enabled.contains(item.agent), project.agents.contains(item.agent), item.roots.contains(project.path),
              item.supportsOriginalDesktop(in: project.path) else { return false }
        // Older indexes omit the registry. Core still checks project/list before dispatch.
        guard item.agent == .codex, let codexIDs else { return true }
        return codexIDs.count == 1 && (item.codexProjectID == nil || item.codexProjectID == codexIDs.first)
    }

    static func references(in project: Project, enabled: Set<Agent>, codexIDs: Set<String>?,
                           connection: DesktopProjectConnection?) -> [Self] {
        let root = project.path
        return Agent.allCases.compactMap { agent in
            guard enabled.contains(agent), project.agents.contains(agent) else { return nil }
            let source = project.sessions.first { item in
                guard item.agent == agent, eligible(item, in: project, enabled: enabled, codexIDs: codexIDs) else { return false }
                return agent == .codex || item.projectID.map { connection == .connected($0) } == true
            }
            return source.map { Self(path: root, reference: $0) }
        }
    }

    @MainActor func current(in store: AppStore) -> Bool {
        guard let project = store.projectsByPath[path], let live = store.sessionsByID[reference.id],
              live.sourceFile == reference.sourceFile, live.hasSameDesktopSource(as: reference, in: path),
              Self.eligible(live, in: project, enabled: store.workspace.enabledAgents,
                            codexIDs: store.library.codexProjectIDs[path]) else { return false }
        if agent == .codex { return true }
        return store.pendingConnections[path] == nil && live.projectID.map { store.desktopConnections[path] == .connected($0) } == true
    }

    func turn(_ message: String) throws -> ConversationTurn {
        try ConversationTurn(source: reference, project: path, destination: .newInProject, prompt: message)
    }
}

extension ConversationTurn {
    var projectStart: ProjectConversation? {
        target == nil && agent == source.agent ? ProjectConversation(path: directory, reference: source) : nil
    }
}

extension ConversationOutbox.Delivery {
    /// A desktop ID can arrive before indexing. Never infer it from recency.
    @MainActor func projectSession(in store: AppStore) -> Session? {
        guard turn.projectStart != nil, !phase.retryable, let targetID, let session = store.sessionsByID[targetID],
              session.agent == turn.agent, session.id != turn.source.id, session.roots.contains(turn.directory),
              session.supportsOriginalDesktop(in: turn.directory),
              store.workspace.enabledAgents.contains(turn.agent) else { return nil }
        if session.agent == .antigravity {
            guard session.projectID == turn.source.projectID else { return nil }
        } else {
            guard let projectID, session.codexProjectID == nil || session.codexProjectID == projectID,
                  store.library.codexProjectIDs[turn.directory].map({ $0 == [projectID] }) != false else { return nil }
        }
        return session
    }
}

/// After the initial poll, observe only this request's terminal journal.
/// Calling poll again can start another worker if the previous one exited.
struct ProjectReceipt: Decodable, Sendable {
    let requestID: String
    let callerURI: String
    let projectPath: String
    let projectID: String?
    let uri: String?
    private let surface: String?
    private let status: String?
    private let replyRef: String?

    init(_ result: AgentTurnStatus) {
        requestID = result.requestID
        callerURI = result.callerURI
        projectPath = result.projectPath
        projectID = result.projectID
        uri = result.uri
        surface = result.surface
        status = result.status
        replyRef = result.replyRef
    }

    func check(_ turn: ConversationTurn) throws -> (ConversationOutbox.Phase, String?) {
        let id = uri.flatMap(URL.init(string:)).flatMap(Session.id(from:))
        let pending = status == "running" || status == "syncing"
        let expected = turn.agent == .codex ? turn.source.codexProjectID : turn.source.projectID
        guard turn.projectStart != nil, requestID == turn.id.uuidString.lowercased(),
              callerURI == turn.source.link.absoluteString, projectPath == turn.directory,
              surface == "desktop" || (surface == nil && turn.agent == .antigravity),
              (pending && projectID == nil) || (projectID?.isEmpty == false && (expected == nil || projectID == expected)),
              id.map({ $0 != turn.source.id && $0.hasPrefix(turn.agent.rawValue + "/") &&
                  uri == "concertino://session/" + $0 }) ?? (pending && uri == nil)
        else { throw ConversationIssue("Could not verify the destination of this message.") }
        switch status {
        case "running": return (.sending, id)
        case "syncing": return (.syncing, id)
        case "ended_without_reply" where replyRef == nil: return (.unanswered, id)
        case "completed", nil:
            // Desktop's native journal omits status on a successful turn.
            guard (status != nil || turn.agent == .antigravity), let id,
                  replyRef?.hasPrefix("v1/" + id + "/") == true else { return (.uncertain, nil) }
            return (.received, id)
        default: return (.uncertain, nil)
        }
    }

    static func read(_ turn: ConversationTurn, support: URL, home: URL, codexHome: URL) throws -> Self? {
        guard turn.projectStart != nil else { throw ConversationIssue("Check delivery") }
        let root = turn.agent == .codex ? "CodexTurns" : "AgentTurns"
        let job = support.appendingPathComponent("\(root)/Replies/\(turn.source.uuid)/\(turn.id.uuidString.lowercased())")
        let receipt = job.appendingPathComponent("receipt.json")
        guard FileManager.default.fileExists(atPath: receipt.path) else {
            for marker in ["failed", "error"] where FileManager.default.fileExists(atPath: job.appendingPathComponent(marker).path) {
                throw ConversationIssue("Delivery unconfirmed")
            }
            return nil
        }
        let result = try JSONDecoder().decode(Self.self, from: Data(contentsOf: receipt))
        let (phase, targetID) = try result.check(turn)
        if turn.agent == .antigravity {
            let uuid = try String(contentsOf: job.appendingPathComponent("desktop-id"), encoding: .utf8)
            guard try String(contentsOf: job.appendingPathComponent("surface"), encoding: .utf8) == "desktop",
                  try String(contentsOf: job.appendingPathComponent("desktop-project"), encoding: .utf8) == turn.source.projectID,
                  targetID == "antigravity/" + uuid
            else { throw ConversationIssue("Could not verify the destination of this message.") }
        }
        if phase == .received, let uri = result.uri, let ref = result.replyRef {
            // The reader checks the exact native message and digest before pagination.
            guard (try? SessionLinkReader.read(uri, limit: 1, replyRef: ref, home: home, codexHome: codexHome)) != nil else { return nil }
        }
        return result
    }
}
