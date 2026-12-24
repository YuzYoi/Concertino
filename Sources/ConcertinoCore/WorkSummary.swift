import Foundation

/// A short, local history entry written by the assistant in its own conversation.
/// The hook proves the caller's identity. No conversation, clock or project
/// identifier is accepted from the tool arguments.
public struct WorkSummary: Codable, Sendable, Equatable {
    public enum Status: String, Codable, Sendable { case progress, completed }
    public let sessionID: String
    public let date: Date
    public let topic: String
    public let summary: String
    public let status: Status

    public static let didChange = Notification.Name("io.github.idealstarry.concertino.workSummaryChanged")
    private static let capacity = 1_024
    private static let maxBytes = 2_097_152

    // A structured report can name the error it fixed ("failed uploads")
    // without being rejected as a failed task. Reject explicit plans instead.
    private static let unfinished = Excerpt.matchesAny([
        #"[?？]|\b(?:will|might|could|planning|plan to|pending|todo|still failing|couldn['’]t|cannot|didn['’]t|unable to|haven['’]t)\b"#,
        #"\bnot (?:yet|done|finished|completed?|ready|fix(?:ed)?|resolve(?:d)?|deploy(?:ed)?|implement(?:ed)?|publish(?:ed)?|released?|pass(?:ed)?|successful)\b"#,
        #"^(?:计划|計畫|計劃|正在|预计|預計|尚未|还未|還未|没有|沒有|未能|未修复|未修復|建议|建議)"#,
        #"我会|我會|将会|將會|接下来|接下來|还没完成|還沒完成|未完成|する予定|これから|できませんでした"#,
        Excerpt.deferredAction
    ])

    private var valid: Bool {
        guard (2...48).contains(topic.count), (6...200).contains(summary.count),
              topic.utf8.count <= 200, summary.utf8.count <= 800,
              topic.caseInsensitiveCompare(summary) != .orderedSame,
              Excerpt.accepts(topic), Excerpt.accepts(summary),
              !Excerpt.isFiller(summary), !Excerpt.isReceipt(summary), !Excerpt.isGenericTitle(topic) else { return false }
        // One complete sentence, including internal decimal points and version numbers.
        let range = NSRange(summary.startIndex..., in: summary)
        if let end = Excerpt.separator.firstMatch(in: summary, range: range),
           NSMaxRange(end.range) < range.length { return false }
        return status != .completed || Self.unfinished.firstMatch(in: summary, range: range) == nil
    }

    private static func file(for agent: Agent, in root: URL) -> URL {
        root.appendingPathComponent("WorkHistory", isDirectory: true)
            .appendingPathComponent(agent.rawValue + ".json")
    }

    private static func load(_ file: URL) throws -> [WorkSummary] {
        let directory = file.deletingLastPathComponent()
        let parent = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard parent.isDirectory == true, parent.isSymbolicLink != true else {
            throw SourceError.unavailable("Cannot open the work history folder.")
        }
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? .max) <= maxBytes else {
            throw SourceError.unavailable("Cannot read the work history.")
        }
        return try JSONDecoder().decode([WorkSummary].self, from: Data(contentsOf: file))
    }

    /// Same caller_context contract as the desktop bridge. A shared host may
    /// serve many conversations, but a known Codex thread always has to match.
    private static func owner(_ context: String, client: Agent, root: URL, thread: String?) throws -> String {
        guard context.utf8.count == 73 else { throw SourceError.unavailable("Invalid caller context.") }
        let fields = context.components(separatedBy: ".")
        let callers = root.appendingPathComponent(client == .codex ? "CallerContexts" : "CallerContexts/antigravity")
        guard fields.count == 2,
              let id = UUID(uuidString: fields[0])?.uuidString.lowercased(), UUID(uuidString: fields[1]) != nil,
              client != .codex || thread == nil || thread?.lowercased() == id,
              let saved = try? String(contentsOf: callers.appendingPathComponent(id), encoding: .utf8),
              saved == fields[1] else { throw SourceError.unavailable("Use the caller context from this conversation.") }
        return client.rawValue + "/" + id
    }

    /// Reuse the original prompt hook identity for local agent commands.
    public static func verifiedCaller(_ context: String, client: Agent) throws -> String {
        let owner = try owner(context, client: client, root: SessionLinks.supportDirectory,
                              thread: ProcessInfo.processInfo.environment["CODEX_THREAD_ID"])
        try IndependentReview.checkCaller("concertino://session/" + owner)
        return owner
    }

    @discardableResult
    public static func record(client: Agent, context: String, topic: String, summary: String, status: Status,
                              supportDirectory: URL? = nil, now: Date = Date(),
                              thread: String? = ProcessInfo.processInfo.environment["CODEX_THREAD_ID"]) throws -> Bool {
        let root = supportDirectory ?? SessionLinks.supportDirectory
        let id = try owner(context, client: client, root: root, thread: thread)
        let item = WorkSummary(sessionID: id, date: now, topic: topic.trimmingCharacters(in: .whitespaces),
                               summary: summary.trimmingCharacters(in: .whitespaces), status: status)
        guard item.valid else {
            throw SourceError.unavailable("Use a short topic and one concrete sentence. Omit file paths, links and private data.")
        }
        let file = file(for: client, in: root)
        let cutoff = TokenActivity.lastSevenDays(through: now)[0]
        let changed = try SessionLinks.withLock(at: file.deletingLastPathComponent()) {
            var items = try load(file).filter { $0.date >= cutoff }
            // Clients may retry after a lost acknowledgement.
            if items.contains(where: { $0.sessionID == id && $0.topic == item.topic && $0.summary == item.summary && $0.status == status &&
                Calendar.current.isDate($0.date, inSameDayAs: now) }) { return false }
            items.append(item)
            let data = try JSONEncoder().encode(items.suffix(capacity))
            guard data.count <= maxBytes else { throw SourceError.unavailable("Work history is full.") }
            try data.write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            return true
        }
        if changed && supportDirectory == nil {
            DistributedNotificationCenter.default().postNotificationName(didChange, object: nil, userInfo: nil, deliverImmediately: true)
        }
        return changed
    }

    public static func read(agents: Set<Agent>, during period: ClosedRange<Date>,
                            supportDirectory: URL? = nil) -> [WorkSummary] {
        let root = supportDirectory ?? SessionLinks.supportDirectory
        return agents.flatMap { agent -> [WorkSummary] in
            let file = file(for: agent, in: root)
            guard let items = try? load(file) else { return [] }
            return items.suffix(capacity).filter { $0.sessionID.hasPrefix(agent.rawValue + "/") &&
                period.contains($0.date) && $0.valid }
        }
    }
}
