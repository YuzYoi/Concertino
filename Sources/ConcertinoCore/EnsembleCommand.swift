import CryptoKit
import Foundation

/// The prompt hook records a one-use fingerprint, never a copy of the conversation.
/// A tool call cannot choose a different project, substitute a new goal or write to
/// the conversation which is currently waiting for the tool.
public struct EnsembleCommand: Sendable, Codable {
    public struct Identity: Codable, Equatable, Sendable {
        public let client: Agent
        public let sessionID: String
        public let path: String
        public let project: String

        /// A client without MCP forms can only continue after a new user
        /// prompt supplies the one-time code for this precise run.
        public func confirms(_ code: String, now: Date = Date()) -> Bool {
            let uuid = String(sessionID.dropFirst(client.rawValue.count + 1))
            let file = SessionLinks.supportDirectory.appendingPathComponent("CallerContexts/EnsembleOffers/\(client.rawValue)-\(uuid).json")
            guard let data = try? Data(contentsOf: file),
                  let offer = try? JSONDecoder().decode(Offer.self, from: data),
                  offer.path == path, (0...600).contains(now.timeIntervalSince(offer.time)) else { return false }
            return offer.digest == fingerprint("confirm " + code)
        }
    }
    public let identity: Identity
    public let goal: String
    public let request: UUID
    public let verified: Bool
    public let created: Date

    private struct Offer: Codable {
        let request: UUID
        let path: String
        let digest: Data
        let turn: String?
        let firstStep: Int?
        let time: Date
    }

    private static func fingerprint(_ text: String) -> Data { Data(SHA256.hash(data: Data(text.utf8))) }

    static func command(in prompt: String) -> String? {
        let parts = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(maxSplits: 1, whereSeparator: \.isWhitespace)
        guard let prefix = parts.first, ["/concertino", "$concertino", "@concertino"].contains(String(prefix)) else { return nil }
        return parts.count == 2 ? String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines) : ""
    }

    static func offer(client: Agent, uuid: String, event: [String: Any], callers: URL,
                      enabled: Bool, now: Date = Date()) -> String? {
        let file = callers.appendingPathComponent("EnsembleOffers/\(client.rawValue)-\(uuid).json")
        let prompt = event[client == .codex ? "prompt" : "lastUserInput"] as? String
        let roots = client == .codex ? (event["cwd"] as? String).map { [$0] } : event["workspacePaths"] as? [String]
        guard enabled, let prompt, let goal = command(in: prompt), goal.utf8.count <= 48_000,
              let roots, roots.count == 1, let path = canonicalRoot(roots[0]) else {
            if FileManager.default.fileExists(atPath: file.path) {
                try? SessionLinks.withLock(at: file.deletingLastPathComponent()) { try FileManager.default.removeItem(at: file) }
            }
            return nil
        }
        let digest = fingerprint(goal)
        let turn = event["turn_id"] as? String
        let step = event["invocationNum"] as? Int ?? event["initialNumSteps"] as? Int
        return try? SessionLinks.withLock(at: file.deletingLastPathComponent()) {
            if let old = try? JSONDecoder().decode(Offer.self, from: Data(contentsOf: file)),
               old.path == path, old.digest == digest, now.timeIntervalSince(old.time) < 600,
               (client == .codex && turn != nil && old.turn == turn ||
                client == .antigravity && (step == nil || step != 0 || old.firstStep == event["initialNumSteps"] as? Int)) {
                return old.request.uuidString.lowercased()
            }
            let value = Offer(request: UUID(), path: path, digest: digest, turn: turn,
                              firstStep: event["initialNumSteps"] as? Int, time: now)
            try JSONEncoder().encode(value).write(to: file, options: .atomic)
            return value.request.uuidString.lowercased()
        }
    }

    // A client can strip a skill mention before its prompt hook. Such a request
    // requires explicit approval in the calling conversation.
    static func verified(client: Agent, uuid: String, request: UUID, goal: String, path: String,
                         callers: URL, now: Date) throws -> Bool {
        let file = callers.appendingPathComponent("EnsembleOffers/\(client.rawValue)-\(uuid).json")
        guard FileManager.default.fileExists(atPath: file.path) else { return false }
        return try SessionLinks.withLock(at: file.deletingLastPathComponent()) {
            guard let offer = try? JSONDecoder().decode(Offer.self, from: Data(contentsOf: file)),
                  offer.path == path, offer.request == request, offer.digest == fingerprint(goal),
                  (0...600).contains(now.timeIntervalSince(offer.time)) else {
                throw SourceError.unavailable("Use the unchanged request and request_id from this conversation’s latest /concertino command.")
            }
            return true
        }
    }

    public static func resolve(client: Agent, context: String, request: UUID, goal: String) throws -> Self {
        let goal = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard goal.utf8.count <= 48_000, !goal.utf8.contains(0) else {
            throw SourceError.unavailable("Enter a request of up to 48 KB.")
        }
        let identity = try caller(client: client, context: context)
        let now = Date()
        let uuid = String(identity.sessionID.dropFirst(client.rawValue.count + 1))
        let explicit = try verified(client: client, uuid: uuid, request: request, goal: goal, path: identity.path,
                                    callers: SessionLinks.supportDirectory.appendingPathComponent("CallerContexts"), now: now)
        return Self(identity: identity, goal: goal, request: request, verified: explicit, created: now)
    }

    public static func caller(client: Agent, context: String) throws -> Identity {
        try checkedCaller(client: client, context: context).identity
    }

    private static func checkedCaller(client: Agent, context: String) throws -> (identity: Identity, source: Session) {
        let source: Session
        let path: String
        switch client {
        case .codex:
            source = try AntigravityWorkflow.caller(context)
            guard !source.isCodexCLI, source.roots.count == 1, let root = source.roots.first else {
                throw SourceError.unavailable("Use a desktop conversation with one working folder.")
            }
            path = root
        case .antigravity:
            (source, path) = try CodexWorkflow.source(CodexWorkflow.callerID(context), projectPath: nil)
        }
        guard source.replyDirectory(in: path) == path else {
            throw SourceError.unavailable("The calling project or session link has changed.")
        }
        try IndependentReview.checkCaller(source.link.absoluteString)
        let project = try AntigravityWorkflow.connectedDesktopProject(for: path)
        guard source.agent == .codex || source.projectID == project else {
            throw SourceError.unavailable("The Antigravity project has changed.")
        }
        return (Identity(client: client, sessionID: source.id, path: path, project: project), source)
    }

    public static func desktopModels() throws -> ReplyCatalog {
        try ReplyCatalog.antigravityModelsForClient(desktop: true)
    }

    /// A command always uses the originating client's authenticated MCP
    /// workflow. Only the opposite client receives a new turn, never the
    /// Designer. Polls reuse the exact request, prompt, options and target.
    public static func send(from caller: Identity, context: String, request: UUID, prompt: String,
                            peer: String?, options: ReplyOptions) throws -> (uri: String?, text: String?) {
        let invalid = SourceError.unavailable("Could not verify the destination of this message.")
        let (current, source) = try checkedCaller(client: caller.client, context: context)
        guard caller == current else { throw invalid }
        let id = request.uuidString.lowercased()
        let to: Agent = caller.client == .codex ? .antigravity : .codex
        let receipt: AgentTurnStatus
        if to == .codex {
            receipt = try CodexWorkflow.run(prompt: prompt, requestID: id, callerContext: context,
                projectPath: caller.path, uri: peer, model: options.model, effort: options.effort, waitSeconds: 5)
        } else {
            receipt = try AntigravityWorkflow.run(prompt: prompt, requestID: id, callerContext: context,
                projectPath: caller.path, uri: peer, surface: "desktop", model: options.model, effort: options.effort,
                waitSeconds: 5)
        }
        guard receipt.surface == "desktop", receipt.requestID == id, receipt.projectPath == caller.path,
              receipt.callerURI == source.link.absoluteString,
              peer == nil || receipt.uri == nil || receipt.uri == peer else { throw invalid }
        switch receipt.status {
        case "running", "syncing": return (nil, nil)
        case "completed":
            guard let uri = receipt.uri, peer == nil || peer == uri, let url = URL(string: uri),
                  let key = Session.id(from: url), key.hasPrefix(to.rawValue + "/"),
                  to != .antigravity || receipt.projectID == caller.project else { throw invalid }
            let reply = try ConversationTurn.confirmedReply(receipt, source: source, agent: to,
                directory: caller.path, id: request, targetID: key)
            return (uri, reply.text)
        default:
            throw SourceError.unavailable("Check delivery in the original client before trying again.")
        }
    }
}
