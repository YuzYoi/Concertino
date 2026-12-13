import Foundation

/// An excerpt identifies its source, never a persisted copy of a conversation.
/// A completed turn can be a question or a plan. Only explicit results enter the review.
public struct SessionReply: Identifiable, Sendable {
    public let sessionID: String
    public let date: Date
    public let preview: String
    public let isProgress: Bool
    public let isOutcome: Bool
    private let step: Int?
    private let fingerprint: String
    private let length: Int
    public var id: String { "\(sessionID)/\(date.timeIntervalSince1970)/\(step ?? -1)/\(fingerprint)" }

    init?(sessionID: String, date: Date, text: String, step: Int? = nil, isProgress: Bool = false) {
        guard let excerpt = Excerpt.extract(text) else { return nil }
        self.sessionID = sessionID
        self.date = date
        self.step = step
        fingerprint = ReplyReference.hash(text)
        length = text.count
        // Normalize spacing once for display and review deduplication. The
        // fingerprint above still points at the exact, unmodified message.
        preview = excerpt.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        self.isProgress = isProgress
        isOutcome = !isProgress && excerpt.result
    }

    public func messageID(in messages: [Message]) -> Int? {
        // Matching a sentence fragment or title can jump into a different turn.
        // If identical replies have no stable step ID, leave the bookmark alone.
        var match: Int?
        for message in messages where !message.isUser && message.text.count == length {
            guard ReplyReference.hash(message.text) == fingerprint else { continue }
            if step == message.id { return message.id }
            if match != nil && step == nil { return nil }
            match = match == nil ? message.id : -1
        }
        return match == -1 ? nil : match
    }
}

private enum Excerpt {
    // Match actions conservatively. Never promote an unfinished status, a
    // speculative statement or a successful command copied from a code block.
    private static func matchesAny(_ patterns: [String]) -> NSRegularExpression {
        try! NSRegularExpression(pattern: patterns.joined(separator: "|"), options: .caseInsensitive)
    }

    static let result = matchesAny([
        #"^(?:(?:i|we)\s+(?:have\s+)?|(?:i|we)['’]ve\s+)?(?:fixed|added|implemented|updated|removed|merged|released|resolved|published|verified|completed|created|restored|replaced|built|repaired|deployed|installed|tested|refactored|exported|generated|wrote|reduced|improved|redesigned)\s+\S{2,}"#,
        #"\b(?:tests?|checks?|builds?)\s+(?:passed|succeeded)\b"#,
        #"(?:已[经經]?|[我已]把|已將|已将).{0,28}(?:修[复復正]|解决|解決|完成|更新|实现|實現|合[并併]|移除|删除|刪除|新增|加入|加上|改[为為成]|调[整好]|調[整好]|恢复|恢復|發布|发布|整理|重[构構]|生成|导出|匯出|部署|安装|安裝|通过|通過|验证|驗證|同步|提交|替换|替換|补[充齐]|補[充齊]|統一|统一|對齊|对齐|整合)"#,
        #"(?:修[复復正]|实现|實現|完成|移除|解决|解決|更新|新增|添加|整理|生成|通过|通過|統一|统一|對齊|对齐|整合)了"#,
        #"(?:测试|測試|检查|檢查).{0,6}(?:通过|通過)"#,
        #"(?:実装|修正|追加|変更|削除|確認|更新|作成|完了|解決|公開|改善|復元|合格)(?:済み|しました|されました|した)"#,
        #"テスト.{0,8}(?:通過|成功)"#
    ])
    static let uncertain = matchesAny([
        #"[?？]"#,
        #"\b(?:not|no|never|cannot|\w+n['’]t|failed|fails?|failing|unable|could|would|should|will|might|if|pending|partially|planning|plan to|still|but|however|unless|example|todo)\b"#,
        #"计划|計劃|計畫|准备|準備|建议|建議|接下来|接下來|拟|預計|预计|需要|可能|待|尚|未|没|沒"#,
        #"不(?:能|会|會|打算|确定|確定|成功|通过|通過|算|建议|建議|一致|统一|統一|对齐|對齊)|失败|失敗|还要|還要|如果|可以|我会|我會|将会|將會"#,
        #"但是|但还|但還|^例如|^示例|正在|尝试|嘗試|打算|即将|即將|才算|才能|假设|假設"#,
        #"予定|ません|ない|これから|場合|まだ|つもり|例えば"#
    ])
    static let sensitive = try! NSRegularExpression(pattern:
        #"(?i)://|/Users/|/home/|/private/|~[/\\]|[a-z0-9_.+-]+@[a-z0-9.-]+\.[a-z]{2,}|(?:api[_ -]?key|secret|password|passwd|credential|authorization|bearer|cookie|access[_ -]?token|私钥|私鑰|密[码碼钥鑰]|口令|凭据|憑證)|(?:sk-|gh[pousr]_|github_pat_|AIza|xox[baprs]-)[\w-]+|[a-z0-9+/=_-]{36,}|<[^>]+>|^:codex-"#)
    // A scope heading, file inventory or tool transcript makes a poor summary.
    static let inventory = matchesAny([
        #"^(?:仅?只读范围|僅?唯讀範圍|僅?只讀範圍|审查范围|審查範圍|read.only scope|files? reviewed|確認範囲|対象ファイル)"#,
        #"(?:Sources|Tests|Scripts|Resources)/|\.(?:swift|tsx?|jsx?|py|rs|jsonl?|plist|toml|md|ya?ml)\b"#
    ])
    static let link = try! NSRegularExpression(pattern: #"\[([^\]\n]{1,100})\]\([^)\n]+\)"#)
    static let separator = try! NSRegularExpression(pattern: #"[。！？!?]|[.](?=\s|$)"#)

    static func extract(_ source: String) -> (text: String, result: Bool)? {
        guard !source.isEmpty, source.utf8.count <= 262_144 else { return nil }
        var fallback: String?
        var code = false
        for raw in source.prefix(2_048).split(whereSeparator: \.isNewline).prefix(14) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("~~~") || line.hasPrefix("'''") || line.hasPrefix("```") { code.toggle(); continue }
            guard !code, !line.isEmpty, !line.hasPrefix(">"), !line.hasPrefix("#"), !line.hasPrefix("|"),
                  !line.hasPrefix(":"), !line.hasPrefix("{"), !line.hasPrefix("<") else { continue }
            if line.contains("](") {
                line = link.stringByReplacingMatches(in: line, range: NSRange(line.startIndex..., in: line),
                                                     withTemplate: "$1")
            }
            line = line.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
                .trimmingCharacters(in: CharacterSet(charactersIn: "-*• \t"))
            let range = NSRange(line.startIndex..., in: line)
            guard !line.isEmpty, sensitive.firstMatch(in: line, range: range) == nil,
                  inventory.firstMatch(in: line, range: range) == nil else { continue }
            let boundary = separator.firstMatch(in: line, range: range).flatMap { Range($0.range, in: line) }?.upperBound
            let sentence = String(line[..<(boundary ?? line.endIndex)])
            guard sentence.count >= 5 else { continue }
            let short = sentence.count <= 162 ? sentence : String(sentence.prefix(158)) + "…"
            if fallback == nil { fallback = short }
            let span = NSRange(sentence.startIndex..., in: sentence)
            if sentence.count <= 162, result.firstMatch(in: sentence, range: span) != nil,
               uncertain.firstMatch(in: sentence, range: span) == nil {
                return (short, true)
            }
        }
        return fallback.map { ($0, false) }
    }
}

/// Scoped to one library and its enabled sources. Excerpts stay in memory
/// only. Re-entering Insights revalidates all files, including SQLite WALs.
public actor SessionHistory {
    private struct Entry: Sendable {
        let version: TranscriptVersion
        let start: Date
        let replies: [SessionReply]
        let cost: Int

        init(version: TranscriptVersion, start: Date, replies: [SessionReply]) {
            self.version = version
            self.start = start
            self.replies = replies
            // Account for array storage, SHA-256 strings, source IDs and excerpt payloads.
            self.cost = 512 + replies.reduce(0) {
                $0 + MemoryLayout<SessionReply>.stride + 160 + $1.sessionID.utf8.count + $1.preview.utf8.count
            }
        }
    }
    private var cache: [String: Entry] = [:]

    public init() {}

    private var generation = 0

    private nonisolated static func decode(_ session: Session, version: TranscriptVersion, start: Date) -> Entry? {
        guard !Task.isCancelled else { return nil }
        do {
            let replies = try autoreleasepool {
                switch session.agent {
                case .codex: return try CodexSource.history(in: session, since: start)
                case .antigravity: return try AntigravitySource.history(in: session, since: start)
                }
            }
            guard !Task.isCancelled, TranscriptVersion(session) == version else { return nil }
            return Entry(version: version, start: start, replies: replies)
        } catch { return nil }
    }

    public func read(_ sessions: [Session], agents: Set<Agent>, during period: ClosedRange<Date>,
                     includeProgress: Bool = false) async -> [SessionReply] {
        generation += 1
        let request = generation
        let filter = SessionFilter()
        var entries = [Entry?](repeating: nil, count: sessions.count)
        // Bound concurrent file reads and keep the result in index order.
        await withTaskGroup(of: (Int, Entry?).self) { group in
            var pending = 0
            for (index, session) in sessions.enumerated() where agents.contains(session.agent) && filter.matches(session) {
                guard !Task.isCancelled, request == generation else { group.cancelAll(); return }
                guard let version = TranscriptVersion(session),
                      max(version.lastWrite, session.updated) >= period.lowerBound else { continue }
                if let hit = cache[session.id], hit.version == version, hit.start <= period.lowerBound {
                    entries[index] = hit
                    continue
                }
                if pending == 3, let (slot, response) = await group.next() {
                    entries[slot] = response
                    pending -= 1
                }
                pending += 1
                group.addTask(priority: .utility) {
                    (index, Self.decode(session, version: version, start: period.lowerBound))
                }
            }
            for await (slot, response) in group { entries[slot] = response }
        }
        guard !Task.isCancelled, request == generation else { return [] }
        var result = [SessionReply]()
        var retained: [String: Entry] = [:]
        var budget = 24 * 1024 * 1024
        for (session, response) in zip(sessions, entries) {
            guard let response else { continue }
            for reply in response.replies where period.contains(reply.date) && (includeProgress || !reply.isProgress) {
                result.append(reply)
            }
            if response.cost <= budget {
                retained[session.id] = response
                budget -= response.cost
            }
        }
        cache = retained
        return result
    }
}
