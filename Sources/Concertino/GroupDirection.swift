import ConcertinoCore
import Foundation

/// A short directive at the start of the user's own group message. Never
/// inspect a rendered prompt, a quoted message, or a member's transcript.
struct GroupDirection: Equatable, Sendable {
    private enum Issue: String, LocalizedError {
        case conflict = "Specify one model and one reasoning effort per message."
        case choose = "Specify the exact model name for this message."
        case model = "This model name doesn’t match a single model in the original client."
        case effort = "The selected model doesn’t support this reasoning effort."
        var errorDescription: String? { rawValue }
    }

    private var model: String?
    private var effort: String?
    private var issue: Issue?
    var requestedModel: String? { issue == nil ? model : nil }

    nonisolated func resolve(in catalog: ReplyCatalog, agent: Agent, currentModel: String? = nil) throws -> ReplyOptions {
        if let issue { throw issue }
        let selected: ReplyCatalog.Model
        if let model {
            let matches = catalog.models.filter { $0.id.lowercased() == model || $0.title.lowercased() == model }
            guard matches.count == 1, let match = matches.first else { throw Issue.model }
            selected = match
        } else if let current = catalog.currentModel ?? (agent == .antigravity ? currentModel : nil) {
            guard let match = catalog.models.first(where: { $0.id == current }) else { throw Issue.choose }
            selected = match
        } else {
            guard agent == .antigravity, catalog.models.count == 1,
                  let only = catalog.models.first else { throw Issue.choose }
            selected = only
        }

        // Effort levels have a defined order. Models have none. A literal
        // "effort=max" always means that exact level, never a fallback.
        let level: String?
        if effort == "highest" {
            let order = ["none", "minimal", "low", "medium", "high", "xhigh", "max"]
            guard selected.efforts.allSatisfy(order.contains),
                  let highest = order.last(where: selected.efforts.contains) else { throw Issue.effort }
            level = highest
        } else {
            level = effort ?? selected.requiredEffort
        }
        if let level, !selected.efforts.contains(level) { throw Issue.effort }
        return ReplyOptions(model: model != nil || agent == .antigravity ? selected.id : nil, effort: level)
    }

    nonisolated static func read(_ text: String) async -> Self? { parse(text) }

    // Only the contiguous command prefix is meaningful. Stop at the first
    // ordinary word, quote or code delimiter, including on subsequent lines.
    nonisolated static func parse(_ text: String) -> Self? {
        guard !text.isEmpty, text.utf8.count <= 64_000, !text.utf8.contains(0) else { return nil }
        let input = text.lowercased()
        let units = input as NSString
        var result = Self()
        var offset = 0
        func consume(_ expression: NSRegularExpression) -> String? {
            let range = NSRange(location: offset, length: units.length - offset)
            guard let match = expression.firstMatch(in: input, options: .anchored, range: range) else { return nil }
            offset = NSMaxRange(match.range)
            for index in 1..<match.numberOfRanges where match.range(at: index).location != NSNotFound {
                return units.substring(with: match.range(at: index))
            }
            return ""
        }
        // One setting of each kind is sufficient. Cap redundant repeats to
        // avoid rescanning a long sequence of pasted assignments.
        var count = 0
        while offset < units.length {
            _ = consume(address)
            if consume(strongest) != nil {
                result.issue = .choose
            } else if let name = consume(namedModel) ?? (count > 0 ? consume(nextModel) : nil) {
                if let previous = result.model, previous != name { result.issue = .conflict }
                result.model = name
            } else if let raw = consume(reasoning) ?? (count > 0 ? consume(nextEffort) : nil) {
                let value = aliases[raw] ?? raw
                if let previous = result.effort, previous != value { result.issue = .conflict }
                result.effort = value
            } else {
                if count > 0, consume(incomplete) != nil { result.issue = .conflict }
                break
            }
            if consume(discussion) != nil { return nil }
            count += 1
            if count > 4 || consume(alternative) != nil {
                result.issue = .conflict
                break
            }
            _ = consume(separator)
        }
        return result == Self() ? nil : result
    }

    private static let aliases = [
        "最高": "highest", "最大": "highest", "最强": "highest", "最強": "highest", "maximum": "highest",
        "极高": "xhigh", "極高": "xhigh", "很高": "xhigh", "非常に高い": "xhigh", "extra high": "xhigh",
        "高": "high", "高い": "high", "高く": "high", "中等": "medium", "中": "medium",
        "低": "low", "低い": "low", "低く": "low",
        "极低": "minimal", "極低": "minimal", "最小": "minimal", "最低": "minimal", "超高": "ultra"
    ]

    private static let address = try! NSRegularExpression(
        pattern: #" {0,3}(?:@[\p{L}\p{N}_.-]+[\s:：,，、]++)*+(?:please\s+|[请請](?:你|您)?\s*)?"#
    )
    private static let separator = try! NSRegularExpression(
        pattern: #"[\s,，、;；。\.]*+(?:(?:and|then|also)\s+|[和并並]|[+]\s+)?"#
    )
    private static let incomplete = try! NSRegularExpression(pattern: #"(?:model|(?:reasoning[_ ]?)?effort)\s*="#)
    private static let alternative = try! NSRegularExpression(
        pattern: #"(?:[+@_-]|\.[a-z0-9]|\s*(?:or\b|或|または|/|、?あるいは))"#
    )
    private static let discussion = try! NSRegularExpression(pattern: #"\s*(?:"# + [
        #"[?？=()#]|//|&&|\|\||(?:is|was|means|vs|instead|rather|not|if|would|might)\b"#,
        #"[吗嗎呢么麼的是会會有]|[为為]什[么麼]|怎[么麼]|表示|能否|可不可以|可以[吗嗎]|好[吗嗎]|不[是会會能]"#,
        #"しない|せず|しなく|ではなく|は不要|はいけない|ほしくない|欲しくない|とは|について"#
    ].joined(separator: "|") + ")")

    private static let use = #"(?:(?:使用|采用|採用|切[换換]到|改?用)\s*+|(?:use|switch to|with)\s++(?:the\s++)?)"#
    private static let strongest = try! NSRegularExpression(pattern: [
        use + #"(?:最(?:高[档檔级級阶階]?|[强強]大?|好)的?模型|(?:best|strongest|most powerful|top|highest(?:[- ]tier)?)\s+model\b)"#,
        #"(?:最強|最高(?:性能)?|最上位)の?モデル(?:で(?!す)|を使って|を使用して)"#
    ].joined(separator: "|"))

    private static let name: String = {
        let word = #"[a-z0-9](?:[a-z0-9._/+:~-]{0,158}[a-z0-9_+])?(?![a-z0-9_])"#
        let stop = #"(?!(?:model|effort|and|or|use|with|for|to|please|reasoning|is|was|if|review|check|explain|inspect|write)\b)"#
        return "(" + word + "(?:[ \\t]+" + stop + word + "){0,7})"
    }()
    private static let family = #"(?=(?:gpt|gemini|claude)(?![a-z]))"# + name
    private static let nextModel = try! NSRegularExpression(pattern: family)
    private static let namedModel = try! NSRegularExpression(pattern: [
        #"(?:model\s*=\s*|"# + use + #"(?:model\s+|模型\s*))"# + name,
        use + name + #"\s*模型"#,
        use + family + #"(?:\s*(?:模型|model\b))?"#,
        family + #"\s*(?:モデル)?(?:で(?!す|は)|を使って|を使用して|に切り替えて)"#
    ].joined(separator: "|"))

    private static let level = "(?:" + (Array(aliases.keys) + ["highest", "none", "minimal", "low", "medium", "high", "xhigh", "max"])
        .sorted(by: >).joined(separator: "|") + ")(?![a-z0-9_-])"
    private static let strength = "(" + level + #")\s*(?:[档檔]?(?:[强強]度)?(?:推理|思考)(?:[强強]度)?|(?:reasoning\s+)?effort\b|reasoning\b)"#
    private static let nextEffort = try! NSRegularExpression(pattern: strength)
    private static let reasoning: NSRegularExpression = {
        let cn = #"(?:推理|思考)(?:[强強]度|力度|等[级級]|深度)"#
        let ja = #"(?:推論|思考)の?(?:強度|レベル)"#
        return try! NSRegularExpression(pattern: [
            #"(?:reasoning[_ ]?)?effort\s*=\s*([a-z0-9_-]+)"#,
            use + strength,
            use + #"(xhigh)(?![a-z0-9_-])"#,
            #"(?:把|将|將)?"# + cn + #"\s*(?:[调調]整?|[设設]置?|切[换換])(?:到|[为為]|成|至)\s*("# + level + ")",
            #"set\s+(?:the\s+)?(?:reasoning\s+)?effort\s+to\s+("# + level + ")",
            ja + #"(?:を|は)\s*("# + level + #")\s*(?:に(?:設定|変更)?して|で|(?<=く)して)"#,
            "(" + level + #")の?"# + ja + #"(?:で|を使って)"#
        ].joined(separator: "|"))
    }()
}
