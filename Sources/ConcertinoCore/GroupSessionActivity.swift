import Foundation

/// A native session's last observable state. This is independent of whether
/// a group is authorized to send it work. Never retain the transcript here.
public enum GroupSessionActivity: String, Equatable, Codable, Sendable {
    case running, idle, syncing, completed, stopped, failed
    case waitingForInput, waitingForApproval, queued, stale, unavailable

    public static let staleInterval: TimeInterval = 15 * 60

    public static func read(_ members: [Session], now: Date = Date()) -> [String: Self] {
        let eligible = members.filter { !$0.archived && !$0.isChild && !$0.isSideChat && !$0.isHeadlessExec }
        let chats = eligible.filter { $0.agent == .codex && !$0.isCodexCLI }
        let conversations = eligible.filter { $0.agent == .antigravity && $0.isAntigravityDesktop }
        var result: [String: Self] = [:]
        if !chats.isEmpty && !Task.isCancelled {
            result = codex(chats, root: LocalIndex.codexDirectory(), now: now)
        }
        if !conversations.isEmpty && !Task.isCancelled {
            let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini/antigravity")
            result.merge(antigravity(conversations, root: root, now: now)) { _, _ in .unavailable }
        }
        return result
    }
}
