import CryptoKit
import Foundation

/// An opt-in belongs to one folder and its original Antigravity project. Reusing
/// a folder or switching off and back on must not revive an outstanding proposal.
public struct AutoHandoffs: Equatable, Sendable {
    struct Setting: Codable, Equatable, Sendable {
        let project: String
        let generation: UUID
    }
    private static let key = "autoHandoffs.v1"
    private var settings: [String: Setting]

    public init(in defaults: UserDefaults) {
        settings = defaults.data(forKey: Self.key).flatMap {
            try? JSONDecoder().decode([String: Setting].self, from: $0)
        } ?? [:]
    }

    public func isEnabled(path: String, project: String) -> Bool {
        settings[path]?.project == project
    }

    public mutating func set(_ enabled: Bool, path: String, project: String, in defaults: UserDefaults) throws {
        guard !path.isEmpty, !project.isEmpty, enabled != isEnabled(path: path, project: project) else { return }
        var updated = settings
        updated[path] = enabled ? Setting(project: project, generation: UUID()) : nil
        defaults.set(try JSONEncoder().encode(updated), forKey: Self.key)
        guard defaults.synchronize() else {
            defaults.set(try JSONEncoder().encode(settings), forKey: Self.key)
            throw SourceError.unavailable("Could not save the handoff setting.")
        }
        settings = updated
    }

    /// One opportunity per source turn. The hook never queues a message or saves the user text.
    private struct Opportunity: Codable, Equatable {
        let request: String
        let path: String
        let setting: Setting
        let turn: Data
        let firstStep: Int?
    }

    private static func file(in contexts: URL, agent: Agent, owner: String) -> URL {
        contexts.appendingPathComponent("ReviewOpportunities/\(agent.rawValue)-\(owner).json")
    }

    // Resolve the current project and bridge again on both sides of the approval.
    // Only the Codex transport may be started on demand.
    private static func available(path: String, setting: Setting) -> Bool {
        guard let executable = Bundle.main.executableURL,
              (try? AntigravityWorkflow.connectedDesktopProject(for: path)) == setting.project,
              MCPRegistration(executable: executable).antigravityHookStatus() == .ready,
              MCPConnection.activity(.antigravity, projectToolsOnly: true) == .current else { return false }
        switch MCPConnection.activity(.codex, projectToolsOnly: true) {
        case .otherBuild, .mixed: return false
        case .inactive, .current: break
        }
        do {
            try DesktopAgentTurn.checkWorker(project: setting.project)
            return true
        } catch { return false }
    }

    func opportunity(agent: Agent, owner: String, event: [String: Any], contexts: URL, enabled: Bool) -> String? {
        let file = Self.file(in: contexts, agent: agent, owner: owner)
        // A change of workspace or a new manual turn supersedes an open question,
        // even if the old folder is still opted in.
        func clear() -> String? {
            if FileManager.default.fileExists(atPath: file.path) {
                try? SessionLinks.withLock(at: file.deletingLastPathComponent()) {
                    try FileManager.default.removeItem(at: file)
                }
            }
            return nil
        }
        guard enabled, !settings.isEmpty else { return clear() }
        let paths = (agent == .antigravity ? event["workspacePaths"] as? [String] : nil)
            ?? (event["cwd"] as? String).map { [$0] } ?? []
        guard paths.count == 1, let path = canonicalRoot(paths[0]), let setting = settings[path] else { return clear() }
        guard !IndependentReview.isIncoming(agent: agent, event: event),
              Self.available(path: path, setting: setting) else { return clear() }
        let turn: String?
        switch agent {
        case .codex:
            // UserPromptSubmit runs once per user turn, including on older clients without turn_id.
            turn = event["turn_id"] as? String ?? UUID().uuidString
        case .antigravity:
            if let prompt = event["lastUserInput"] as? String,
               !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                turn = prompt
            } else {
                // A repeated call without text is not a new user turn. Reuse only
                // the current project's ID, so a decline cannot be offered again.
                guard (event["invocationNum"] as? Int ?? 0) > 0 else { return clear() }
                turn = nil
            }
        }
        let digest = turn.map { Data(SHA256.hash(data: Data($0.utf8))) }
        return try? SessionLinks.withLock(at: file.deletingLastPathComponent()) {
            // PreInvocation repeats throughout an Antigravity turn. A later user can
            // submit identical text again, with a new starting position.
            let step = event["initialNumSteps"] as? Int
            if let data = try? Data(contentsOf: file),
               let prior = try? JSONDecoder().decode(Opportunity.self, from: data),
               prior.setting == setting, prior.path == path, digest == nil || prior.turn == digest,
               agent == .codex || event["invocationNum"] as? Int != 0 || prior.firstStep == step {
                return prior.request
            }
            guard let digest else {
                // A blank callback in a different project cannot inherit the
                // old opportunity. This lock already protects the removal.
                try? FileManager.default.removeItem(at: file)
                return nil
            }
            let next = Opportunity(request: UUID().uuidString.lowercased(), path: path, setting: setting,
                                   turn: digest, firstStep: step)
            try JSONEncoder().encode(next).write(to: file, options: .atomic)
            return next.request
        }
    }

    public typealias Approval = (_ projectPath: String) throws -> Void

    /// Called under the lock of this one request, before creating its input or starting
    /// a worker. Never hold a project, conversation, or preferences lock across user input.
    static func authorize(_ approval: Approval?, caller: Session, path: String, request: String, job: URL) throws {
        let marker = job.appendingPathComponent("approval-requested")
        guard !FileManager.default.fileExists(atPath: marker.path) else {
            throw SourceError.unavailable("This proposal was already closed. Do not retry or send it another way.")
        }
        let file = file(in: SessionLinks.supportDirectory.appendingPathComponent("CallerContexts"),
                        agent: caller.agent, owner: caller.uuid)
        func current() -> Opportunity? {
            guard let data = try? Data(contentsOf: file) else { return nil }
            return try? JSONDecoder().decode(Opportunity.self, from: data)
        }
        guard let approval else {
            guard current()?.request != request else {
                throw SourceError.unavailable("This request_id is reserved for a review proposal.")
            }
            return
        }
        func verify() throws {
            let defaults = SessionLinks.preferences
            defaults.synchronize()
            guard let proposal = current(), proposal.request == request, proposal.path == path,
                  AutoHandoffs(in: defaults).settings[path] == proposal.setting,
                  caller.agent == .codex || caller.projectID == proposal.setting.project,
                  Self.available(path: path, setting: proposal.setting) else {
                throw SourceError.unavailable("This review proposal is no longer active for this project. Do not send it.")
            }
        }
        try verify()
        // A decline, a disconnected client or a crash leaves a consumed proposal, never a grant.
        try Data().write(to: marker, options: .withoutOverwriting)
        try approval(path)
        try verify()
    }
}
