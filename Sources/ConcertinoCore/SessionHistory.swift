import Foundation

extension Session {
    /// Older clients sometimes used an entire generated request as the title.
    /// Recognize its header for display only. Never rewrite the transcript.
    static func clientTitle(_ title: String) -> String {
        if title.hasPrefix("Summarize the outcome for the user in their language. Distinguish completed\nwork from gaps. No further delegation, tools or changes.") {
            return "Concertino"
        }
        guard title.hasPrefix("You are the "), title.utf8.count >= 80 else { return title }
        let request = "You are the user-facing Designer in Concertino. Respond in the user's language.\nPlan only."
        let task = [
            "You are the Worker in Concertino. Only make the changes explicitly requested in this project.",
            "You are the Planner in Concertino. Read-only. Do not modify any file or setting.\nComplete only",
            "You are the QC in Concertino. Read-only. Do not modify any file or setting.\nComplete only",
            "You are the Composer in Concertino. Read-only. Do not modify any file or setting.\nComplete only"
        ]
        func matches(_ header: String) -> Bool { title.hasPrefix(header) || header.hasPrefix(title) }
        let isRequest = matches(request)
        guard isRequest || task.contains(where: matches) else { return title }
        guard let marker = title.range(of: isRequest ? "\n\nUser request\n" : "\n\nTask\n") else { return "Concertino" }
        var content = title[marker.upperBound...]
        if !isRequest, let previous = content.range(of: "\n\nPrevious results\n") {
            content = content[..<previous.lowerBound]
        }
        let firstLine = content.trimmingCharacters(in: .whitespacesAndNewlines).prefix { !$0.isNewline }
        let sentence = firstLine.prefix { !"。！？".contains($0) }
        let name = sentence.isEmpty ? firstLine : sentence
        return name.isEmpty ? "Concertino" : String(name.prefix(80))
    }
}

/// An excerpt identifies its source, never a persisted copy of a conversation.
/// A completed turn can be a question or a plan. Only explicit results enter the review.
public struct SessionReply: Identifiable, Sendable {
    public let sessionID: String
    public let date: Date
    public let preview: String
    public let isProgress: Bool
    public let isOutcome: Bool
    public let topic: String?
    public var isSummary: Bool { topic != nil }

    /// A test receipt may be useful in the timeline without being a weekly accomplishment.
    public let isWeeklyResult: Bool

    public static func meaningfulTitle(_ title: String?) -> String? {
        guard let title = title?.trimmingCharacters(in: .whitespacesAndNewlines),
              title.utf8.count <= 800, !Excerpt.isGenericTitle(title), Excerpt.accepts(title) else { return nil }
        return title
    }

    private let step: Int?
    private let fingerprint: String
    private let length: Int
    public var id: String { "\(sessionID)/\(date.timeIntervalSince1970)/\(step ?? -1)/\(fingerprint)" }

    init?(sessionID: String, date: Date, text: String, step: Int? = nil, isProgress: Bool = false) {
        guard let excerpt = Excerpt.extract(text) else { return nil }
        topic = nil
        self.sessionID = sessionID
        self.date = date
        self.step = step
        fingerprint = ReplyReference.hash(text)
        length = text.count
        // Normalize spacing once for display and review deduplication. The
        // fingerprint above still points at the exact, unmodified message.
        preview = excerpt.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        self.isProgress = isProgress
        isOutcome = !isProgress && excerpt.kind != .context
        isWeeklyResult = !isProgress && excerpt.kind == .outcome
    }

    public init(_ item: WorkSummary) {
        sessionID = item.sessionID
        date = item.date
        topic = item.topic
        preview = item.summary
        isProgress = item.status == .progress
        isOutcome = !isProgress
        isWeeklyResult = isOutcome
        step = nil
        fingerprint = "summary-" + ReplyReference.hash(item.topic + item.summary)
        length = 0
    }

    func matchesCompletedStep(sessionID: String, date: Date, step: Int, text: String) -> Bool {
        !isSummary && !isProgress && self.sessionID == sessionID && self.step == step && self.date == date &&
            length == text.count && fingerprint == ReplyReference.hash(text)
    }

    public func messageID(in messages: [Message]) -> Int? {
        guard !isSummary else { return nil }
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

enum Excerpt {
    enum Kind { case context, receipt, outcome }
    // Match actions conservatively. Never promote an unfinished status, a
    // speculative statement or a successful command copied from a code block.
    static func matchesAny(_ patterns: [String]) -> NSRegularExpression {
        try! NSRegularExpression(pattern: patterns.joined(separator: "|"), options: .caseInsensitive)
    }

    static let result = matchesAny([
        #"^(?:(?:i|we)\s+(?:have\s+)?|(?:i|we)['’]ve\s+)?(?:fixed|added|implemented|updated|removed|merged|released|resolved|published|verified|completed|created|restored|replaced|built|repaired|deployed|installed|tested|refactored|exported|generated|wrote|reduced|improved|redesigned)\s+(?:a\s+)?\S{2,}"#,
        #"\b(?:tests?|checks?|builds?)\s+(?:passed|succeeded)\b"#,
        #"(?:已[经經]?|[我已]把|已將|已将).{0,28}(?:修[复復正]|解决|解決|完成|更新|实现|實現|合[并併]|移除|删除|刪除|新增|添加|增加|加入|加上|减少|減少|缩短|縮短|改[为為成]|调[整好]|調[整好]|恢复|恢復|發布|发布|整理|重[构構]|生成|导出|匯出|部署|安装|安裝|通过|通過|验证|驗證|同步|提交|替换|替換|补[充齐]|補[充齊]|統一|统一|對齊|对齐|整合)"#,
        #"(?:修[复復正]|实现|實現|完成|移除|解决|解決|更新|新增|添加|整理|生成|通过|通過|縮短|缩短|减少|減少|統一|统一|對齊|对齐|整合)了"#,
        #"(?:测试|測試|检查|檢查).{0,6}(?:通过|通過)"#,
        #"(?:実装|修正|追加|変更|削除|確認|更新|作成|完了|解決|公開|改善|復元|合格)(?:済み|しました|されました|した)"#,
        #"テスト.{0,8}(?:通過|成功)"#
    ])
    private static let uncertain = matchesAny([
        #"[?？]"#,
        #"\b(?:not|no|never|cannot|\w+n['’]t|failed|fails?|failing|unable|could|would|should|will|might|if|whether|please confirm|pending|partially|planning|plan to|still|but|however|unless|example|todo)\b"#
    ])
    // A decision to do something or a condition for release is not an outcome.
    // Apply the same rule to older conversations and authored summaries.
    static let deferredAction = [
        #"(?:是否|能否|请确认|請確認|待確認|待确认|仍需|尚需|尚未|还需|還需|仍未|有待|需再)|[，,。](?:但|不过|不過)"#,
        #"\b(?:whether|please (?:check|confirm)|but (?:the )?.{0,32}(?:failed|pending))\b|[，,、][^，,、。]{0,20}(?:失败|失敗)[。.!！]?$"#,
        #"(?:失败|失敗|未通过|未通過|未成功|失敗しました|できませんでした)[。！.!]?$"#,
        #"\b(?:has |have |had )?(?:failed|aborted|timed out|is blocked|was cancelled|was canceled)[.!]?$|^failed to\b"#,
        #"ましたが[、,]|まだ確認|要確認|かどうか"#,
        #"[将將](?:在|于|於|要|会|會)|(?:确认|確認|决定|決定)(?:要|先|将|將)"#,
        #"(?:通过|通過|完成|修复|修復)[后後](?:再|才|会|會|将|將)"#,
        #"(?:无法|無法|无从|無從|不能)(?:确认|確認|验证|驗證)"#,
        #"(?:成功|通過|完了|修正|確認|合格|解決|終了)したら|次第[、，]?(?:公開|更新|修正|実装|リリース)"#
    ].joined(separator: "|")
    private static let uncertainCJK = matchesAny([
        deferredAction,
                // “整理了复习计划” names a finished artifact. “计划整理资料” describes intent.
        #"(?:计划|計劃|計畫)(?![。！.!]?$)|(?<!模)拟|(?<!等)待"#,
        #"？|准备|準備|建议|建議|接下来|接下來|預計|预计|需要|可能|尚|未|没|沒"#,
        #"不(?:能|会|會|打算|确定|確定|成功|通过|通過|算|建议|建議|一致|统一|統一|对齐|對齊)|失败|失敗|还要|還要|如果|可以|我会|我會|将会|將會"#,
        #"但是|但还|但還|^例如|^示例|正在|尝试|嘗試|打算|即将|即將|才算|才能|假设|假設"#,
        #"予定|ません|ない|これから|場合|まだ|つもり|例えば"#
    ])
    // Keep alternatives with different prefixes separate so the expression engine can skip unrelated text.
    private static let sensitive = matchesAny([
        #"://|/(?:Users|home|private|tmp|usr|var|etc|Volumes|opt)/|~[/\\]|(?:api[_ -]?key|secret|password|passwd|credential|authorization|bearer|cookie|access[_ -]?token|私钥|私鑰|密[码碼钥鑰]|口令|凭据|憑證)|(?:sk-|gh[pousr]_|github_pat_|AIza|xox[baprs]-)[\w-]+|<[^>]+>|^:codex-"#
    ])
    // A scope heading, file inventory or tool transcript makes a poor summary.
    private static let inventory = matchesAny([
        #"^(?:仅?只读范围|僅?唯讀範圍|僅?只讀範圍|审查范围|審查範圍|read.only scope|files? reviewed|確認範囲|対象ファイル)"#,
        #"(?:Sources|Tests|Scripts|Resources)/|\.(?:swift|tsx?|jsx?|py|rs|jsonl?|plist|toml|md|ya?ml)\b"#
    ])
    static let link = try! NSRegularExpression(pattern: #"\[([^\]\n]{1,100})\]\([^)\n]+\)"#)
    static let separator = try! NSRegularExpression(pattern: #"[。！？!?]|[.](?=\s|$)"#)

    static let genericTitle = matchesAny([
        #"^(?:update[s]?|work|new (?:chat|session|conversation)|untitled|session|chat|continue|progress|更新|进度|進度|继续|繼續|未命名|新会话|新對話|新しいチャット|アップデート)[。.!！ ]*$"#
    ])
    static let filler = matchesAny([
        #"^(?:(?:i|we)(?:['’]ve| have)? )?(?:fixed|updated|completed|implemented|verified|improved|resolved|changed) (?:(?:the|this|that|a|all) )?(?:app|application|settings|change[s]?|issue[s]?|bug[s]?|problem[s]?|task[s]?|remaining items|everything)(?: as requested)?[.! ]*$"#,
        #"^(?:我|我们|我們)?(?:已经|已經|已|都|现已|現已)?(?:完成|修复|修復|解决|解決|修改|优化|優化|调整|調整|更新|处理|處理)(?:了)?(?:本次|这次|這次|本轮|这轮|本輪|這輪|这个|這個|该|該|相关|相關|所有|上述)?(?:的)?(?:问题|問題|需求|内容|內容|调整|調整|修改|改动|改動|更新|修复|修復|工作|任务|任務|应用|應用)?(?:了|完毕|完畢)?[。！ ]*$"#,
        #"^(?:(?:こちら|これ|それ|すべて|全て)(?:の修正)?[もはをが]?)?(?:修正|対応|更新|完了)(?:しました|済み|されました)[。！ ]*$"#,
        #"^(?:(?:i|we)(?:['’]ve| have)? )?(?:fixed|updated|completed|verified|resolved|changed|implemented) (?:it|this|that|the rest|the above|everything|a few (?:more )?(?:things|changes|items))[\s.!]*$"#,
        #"^(?:已|已经|已經)?(?:帮你|幫你)?(?:把|将|將)?(?:这些|這些|以上|上述|所有|剩余|其他|其余|其餘)(?:问题|問題|改动|改動|修改|细节|細節)?(?:也|都|全部|一并|一併|已|已经|已經)?(?:改好|更新|处理|處理|修复|修復|完成|改完|解决|解決)(?:了|完毕|完畢|好|完成|[。！ ])*$"#,
        #"^(?:刚才|剛才|这次|這次|刚刚|剛剛).{0,32}(?:因为|因為|原因是|是我)"#,
        #"^(?:另外|其他|其余|其餘|以上|这些|這些|这几|這幾|这个|這個|还有|還有)(?:几处|幾處|几点|幾點|部分|地方|项|項|都|也|已)"#,
        #"^(?:已经|已經|已|都)?(?:完成|改好|修好|处理好|處理好|搞定|更新|调整|調整|优化|優化|同步|验证|驗證)(?:了|完毕|完畢|并|並|且|更新|同步|完成|到|你|的|本机|本機|本地|最新|版本| ✓|啦|好|也|都|[。.!！ ])*$"#,
        #"^(?:已|已經|已经)?(?:完成并|完成並)?(?:同步|提交|推送|合并|合併)(?:到|至|了)?\s*(?:github|main|远端|遠端|远程|遠端)"#,
        #"^(?:我|已|已经|已經|现已|現已|現在|现在|正在){0,3}(?:直接)?(?:查看|看完|阅读|讀取|读完|检查|檢查|读取).{0,56}(?:截图|截圖|离屏|離屏|张图|張圖|日志|日誌|文件列表)"#,
        #"^(?:未执行动作|未執行動作|非破坏性检查|证据|證據|视觉证据|視覺證據|现状|現況|只读|唯讀|以下|接下来会|已按你的要求|按你的要求|我先|让我先|讓我先|我来先|本轮检修已完成|这轮检修已完成)"#,
        #"^(?:i(?:['’]ve| have)? |we(?:['’]ve| have)? )?(?:read|opened|looked at|reviewed|checked) (?:all |the )?(?:\d+ )?(?:offscreen |attached )?(?:screenshots|files|images|logs)\b"#,
        #"^(?:done|all done|done as requested|updated|fixed|changes made|completed|looks good|everything is ready|thanks|ok|好的|可以了|没问题|わかりました)[.!。！ ]*$"#,
        #"^(?:plutil|git|rg|swiftc?|node|python[3]?|cd|curl|xcodebuild|make|bash|zsh)\s+(?:-|status|diff|log|test|build|run|push|commit)"#,
        #"^(?:task|scope|summary|status|result|checks?|[一二三四]、|结论|結果|说明|注意|当前进展|下一步)[：:]?$"#
    ])
    private static let unsafeFormat = matchesAny([
        #"(?:^|[\s"'（(，：])(?:/{1,2}|[a-z]:\\)|(?<![a-z0-9])/[\w.-]+/[\w.-]+|(?:^|[\s"'`])(?:build|tmp|dist|src)/|\b(?:\d{1,3}\.){3}\d{1,3}\b"#,
        #"[\u202A-\u202E\u2066-\u2069]|\b(?:caller_context|reply_ref|request_id|private[_ -]?key|session[_ -]?id)\b"#
    ])
    private static let opaqueToken = matchesAny([#"[a-z0-9+/=_-]{36,}"#])
    private static let email = matchesAny([#"[a-z0-9_.+-]{1,64}@[a-z0-9.-]+\.[a-z]{2,}"#])
    private static let leadIn = matchesAny([#"^(?:已完成|已經完成|已经完成|完成了|处理好了|處理好了|done|all done)[，,、]\s*"#])
    private static let listPrefix = matchesAny([#"^\d{1,2}[.)、]\s*"#])
    private static let priority = matchesAny([#"^[【\[](?:P[0-3]|高|中|低|严重|嚴重|high|medium|low)[】\]]\s*"#])
    private static let finding = matchesAny([
        #"缺少|缺失|省略|脱节|错位|截断|重叠|不一致|重复|建议|发现|確認|原因|问题在|誤り|問題"#,
        #"\b(?:missing|overlap|truncat\w+|inconsistent|duplicates?|cause|found|identified)\b"#
    ])
    private static let receipt = matchesAny([
        #"^(?:(?:i|we)(?:['’]ve| have)? )?(?:verified|tested|built|installed) (?:the )?(?:app|build|package|installer|dmg|archive)[.! ]*$"#,
        #"^(?:(?:i|we)(?:['’]ve| have)? )?(?:merged|opened|created) (?:a |the )?(?:pull request|pr)\s*#?\d+[.! ]*$"#,
        #"^(?:(?:i|we)(?:['’]ve| have)? )?(?:updated|installed|switched|upgraded) (?:concertino )?(?:to )?(?:build\s*#?\d+|v?\d+(?:\.\d+){1,3})[.! ]*$"#,
        #"^(?:all )?(?:\d+ )?(?:(?:unit|integration|regression) )?(?:tests?|checks?|builds?) (?:all )?(?:passed|succeeded)(?:\s+(?:in|on|locally)\b.*)?[.! ]*$"#,
        #"^(?:已|已经|已經)?(?:(?:全部|所有|共)?\s*\d*\s*[项項]?(?:回归|回歸|单元|單元|集成)?(?:测试|測試|检查|檢查)(?:均|全部|都|已)?(?:通过|通過)|(?:通过|通過)了?(?:全部|所有)?\s*\d*\s*[项項]?(?:回归|回歸|单元|單元|集成)?(?:测试|測試|检查|檢查))[。！ ]*$"#,
        #"^(?:全ての|すべての)?テスト(?:が|は)?(?:成功|通過)しました[。！ ]*$"#,
        #"^(?:已|已经|已經)?(?:新增|建立|生成|创建|創建|完成)(?:一份|一个|一次|一個)?(?:提交|合并请求|合併請求)[。！ ]*$"#,
        #"^(?:github|gitlab).{0,40}(?:源码压缩包|源码归档|源碼歸檔|校验和|校驗和)"#,
        #"^(?:已|已经|已經)?(?:完成|同步|发布|安装|部署)[，。！ ]+(?:本地|本機|本机|github|版本|提交|云端|遠端|远端|更新|构建|校验)"#,
        #"^(?:已|已经|已經)?(?:全部)?(?:测试|測試|检查|檢查|编译|編譯|验证|驗證|构建|建置)(?:全部|均|都|已经|已)?(?:通过|通過|成功)[。！ ]*$"#,
        #"^(?:已|已经|已經|又|刚刚|剛剛|本机|本機|这轮|這輪|本次|目前|现在|現在| ){0,5}(?:更新|同步|切换|切換|升級|升级|安装|安裝|打包).{0,18}\bbuild\s*#?\d+\b"#,
        #"^(?:已|已经|已經)?(?:完成|验证|驗證|检查|檢查|核对|核對).{0,10}(?:源码归档|安装包校验|校验和|dmg 校验)"#
    ])

    // A fixed symptom can itself contain negative language. Only disregard
    // symptom words inside an explicit, single-clause fix with a named object.
    private static let repairedSymptom = matchesAny([
        #"^(?:我|我們|我们)?(?:已经|已經|已)?(?:修[复復正]|解决|解決)了?(?:[^，,。！？?!；;]{2,}时，|[^，,。！？?!；;]{2,}時，)?[^，,。！？?!；;]{3,}(?:问题|問題|错误|錯誤|故障|异常|異常)[。！]?$"#,
        #"^(?:(?:i|we) (?:have )?)?fixed [^.,!?;]{3,} when no \w+ (?:matched|were selected|were available)[.!]?$"#,
        #"^(?:(?:i|we) (?:have )?)?(?:fixed|resolved|repaired) [^.,!?;]{3,}\bfailed (?:uploads?|downloads?|requests?|connections?|imports?|exports?|logins?|jobs?|payments?)[.！!]?$"#
    ])
    private static let repairTerms = matchesAny([#"失败|失敗|未|不一致|不[对對][齐齊]|不[统統]一|\bfailed\b|\bwhen no\b"#])
    private static let nonResultSection = matchesAny([
        #"^(?:examples?|sample (?:output|summary)|next steps?|plans?|to[- ]?do|示例|范例|範例|举例|舉例|计划|計畫|計劃|下一步|接下来|接下來|待办|待辦|例|例文|予定|次の手順)[：: ]*$"#
    ])

    private static func isUncertain(_ sentence: String) -> Bool {
        let span = NSRange(sentence.startIndex..., in: sentence)
        let mixed = sentence.utf8.contains { $0 >= 128 }
        let latin = !mixed || sentence.utf8.contains { $0 < 128 }
        func uncertainAction(_ text: String, range: NSRange) -> Bool {
            (mixed && uncertainCJK.firstMatch(in: text, range: range) != nil) ||
                (latin && uncertain.firstMatch(in: text, range: range) != nil)
        }
        guard uncertainAction(sentence, range: span) else { return false }
        guard repairedSymptom.firstMatch(in: sentence, range: span) != nil else { return true }
        let action = repairTerms.stringByReplacingMatches(in: sentence, range: span, withTemplate: "")
        return uncertainAction(action, range: NSRange(action.startIndex..., in: action))
    }

    static func isGenericTitle(_ value: String) -> Bool {
        genericTitle.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil
    }

    static func isFiller(_ value: String) -> Bool {
        let range = NSRange(value.startIndex..., in: value)
        return filler.firstMatch(in: value, range: range) != nil
    }

    static func isReceipt(_ value: String) -> Bool {
        receipt.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil
    }

    static func accepts(_ value: String) -> Bool {
        let range = NSRange(value.startIndex..., in: value)
        guard !value.isEmpty, value.rangeOfCharacter(from: .controlCharacters) == nil,
              !value.contains("`"), !value.contains("**"), !value.contains("\u{2028}"), !value.contains("\u{2029}") else { return false }
        return (!value.utf8.contains(UInt8(ascii: "@")) || email.firstMatch(in: value, range: range) == nil) &&
            unsafeFormat.firstMatch(in: value, range: range) == nil &&
            inventory.firstMatch(in: value, range: range) == nil &&
            (value.utf8.count < 36 || opaqueToken.firstMatch(in: value, range: range) == nil) &&
            sensitive.firstMatch(in: value, range: range) == nil
    }

    /// Keep a complete, specific sentence from public assistant text. A scope
    /// preamble, a numbered list or an isolated "done" is not a work result.
    static func extract(_ source: String) -> (text: String, kind: Kind)? {
        guard !source.isEmpty, source.utf8.count <= 262_144 else { return nil }
        var best: (text: String, score: Int)?
        var receipt: String?
        var outcome: String?
        var code = false, skipSection = false
        let prefix = source.prefix(6_144)
        let lines = prefix.split(maxSplits: 36, whereSeparator: \.isNewline)
        for raw in lines.prefix(36) {
            // Never turn an incomplete sentence at the scan limit into a completed action.
            if raw.endIndex == prefix.endIndex && prefix.endIndex != source.endIndex { break }
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("~~~") || line.hasPrefix("'''") || line.hasPrefix("```") { code.toggle(); continue }
            guard !code, !line.isEmpty, line.utf8.count < 4_096, !line.hasPrefix(">"), !line.hasPrefix("|"),
                  !line.hasPrefix(":"), !line.hasPrefix("{"), !line.hasPrefix("<") else { continue }
            let heading = line.hasPrefix("#")
            if line.contains("](") {
                line = link.stringByReplacingMatches(in: line, range: NSRange(line.startIndex..., in: line), withTemplate: "$1")
            }
            if line.contains("*") { line = line.replacingOccurrences(of: "**", with: "") }
            if line.contains("`") { line = line.replacingOccurrences(of: "`", with: "") }
            if heading || line.hasPrefix("-") || line.hasPrefix("•") || line.hasPrefix("*") {
                line = line.trimmingCharacters(in: CharacterSet(charactersIn: "#-*• \t"))
            }
            if heading { skipSection = false }
            if nonResultSection.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil {
                skipSection = true
                continue
            }
            guard !skipSection, !line.hasPrefix("[ ]") else { continue }
            if line.first?.isNumber == true {
                line = listPrefix.stringByReplacingMatches(in: line, range: NSRange(line.startIndex..., in: line), withTemplate: "")
            }
            let ranked = (line.hasPrefix("【") || line.hasPrefix("[")) && priority.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil
            if ranked { line = priority.stringByReplacingMatches(in: line, range: NSRange(line.startIndex..., in: line), withTemplate: "") }
            guard (!heading || ranked), accepts(line), !line.hasSuffix(":"), !line.hasSuffix("：") else { continue }
            var cursor = line.startIndex
            for _ in 0..<6 {
                guard cursor < line.endIndex else { break }
                let range = NSRange(cursor..<line.endIndex, in: line)
                let end = separator.firstMatch(in: line, range: range).flatMap { Range($0.range, in: line)?.upperBound } ?? line.endIndex
                var sentence = String(line[cursor..<end]).trimmingCharacters(in: .whitespaces)
                cursor = end
                guard (5...162).contains(sentence.count), !isFiller(sentence), !isGenericTitle(sentence) else { continue }
                if let prefix = leadIn.firstMatch(in: sentence, range: NSRange(sentence.startIndex..., in: sentence)),
                   let lead = Range(prefix.range, in: sentence) {
                    let clean = String(sentence[lead.upperBound...])
                    guard clean.count >= 5, !isFiller(clean), !isGenericTitle(clean) else { continue }
                    sentence = clean
                }
                let span = NSRange(sentence.startIndex..., in: sentence)
                let uncertain = isUncertain(sentence)
                if !ranked, result.firstMatch(in: sentence, range: span) != nil, !uncertain {
                    if isReceipt(sentence) { receipt = sentence; continue }
                    // Keep a terse result if nothing more specific follows.
                    // Prefer the first complete, descriptive sentence over a short lead-in.
                    if sentence.count >= 12 && (sentence.contains(where: { !$0.isASCII }) || sentence.split(separator: " ").count >= 5) {
                        return (sentence, .outcome)
                    }
                    if outcome == nil { outcome = sentence }
                    continue
                }
                // A ranked review finding is context for a task, not an action taken.
                if ranked { return outcome.map { ($0, .outcome) } ?? (sentence, .context) }
                let score = finding.firstMatch(in: sentence, range: span) != nil ? 3 : uncertain ? 1 : 2
                if score > (best?.score ?? 0) { best = (sentence, score) }
            }
        }
        return outcome.map { ($0, .outcome) } ?? best.map { ($0.text, .context) } ?? receipt.map { ($0, .receipt) }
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

    private nonisolated static func decode(_ session: Session, version: TranscriptVersion, start: Date,
                                           previous: [SessionReply], retryOnChange: Bool = true) -> Entry? {
        guard !Task.isCancelled else { return nil }
        do {
            let replies = try autoreleasepool {
                switch session.agent {
                case .codex: return try CodexSource.history(in: session, since: start)
                case .antigravity: return try AntigravitySource.history(in: session, since: start, reusing: previous)
                }
            }
            guard !Task.isCancelled, let current = TranscriptVersion(session) else { return nil }
            if current != version {
                // Active chats can receive a final answer while an older snapshot
                // is being read. Retry once and only cache a stable read.
                return retryOnChange ? decode(session, version: current, start: start,
                                              previous: previous, retryOnChange: false) : nil
            }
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
                let prior = cache[session.id]
                if let hit = prior, hit.version == version, hit.start <= period.lowerBound {
                    entries[index] = hit
                    continue
                }
                if pending == 3, let (slot, response) = await group.next() {
                    entries[slot] = response
                    pending -= 1
                }
                pending += 1
                let previous = session.agent == .antigravity ? prior?.replies ?? [] : []
                group.addTask(priority: .utility) {
                    (index, Self.decode(session, version: version, start: period.lowerBound, previous: previous))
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
