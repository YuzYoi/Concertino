import Foundation

/// Lexical matches for display and draft editing. Only the router can validate recipients.
public enum GroupMentions {
    public struct Match: Equatable, Sendable {
        public let alias: String
        public let range: Range<String.Index>
    }

    /// Return ranges in the unmodified draft, including the original @ or ＠.
    public static func matches(in text: String, aliases: [String]) -> [Match] {
        guard text.contains("@") || text.contains("＠") else { return [] }
        let names = (aliases + ["all"])
            .filter { !$0.contains("@") && !$0.contains("＠") && !$0.contains(where: \.isNewline) }
            .map { (alias: $0, words: words($0)) }
            .filter { !$0.words.isEmpty }
            .sorted { $0.words.joined().count > $1.words.joined().count }
        let hidden = referenceOffsets(in: text)
        var matches: [Match] = []
        for at in text.indices where text[at] == "@" || text[at] == "＠" {
            guard at == text.startIndex || canPrecede(text[text.index(before: at)]),
                  hidden.isEmpty || !hidden.contains(at.utf16Offset(in: text)) else { continue }
            let rest = text[text.index(after: at)...]
            for name in names {
                guard let tail = after(name.words, in: rest) else { continue }
                if boundary(tail, allowAdjacency: name.alias != "all") {
                    matches.append(Match(alias: name.alias, range: at..<tail.startIndex))
                }
                // Never fall back to a shorter alias if the longest prefix was malformed.
                break
            }
        }
        return matches
    }

    private static func words(_ alias: String) -> [String] {
        alias.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
    }

    private static func after(_ words: [String], in text: Substring) -> Substring? {
        var rest = text
        for (index, word) in words.enumerated() {
            if index > 0 {
                guard let space = rest.first, space.isWhitespace, !space.isNewline else { return nil }
                rest = rest.drop(while: { $0.isWhitespace && !$0.isNewline })
            }
            let part = rest.prefix(word.count)
            guard part.lowercased() == word else { return nil }
            rest = rest[part.endIndex...]
        }
        return rest
    }

    public static func completion(in text: String) -> String? {
        guard let at = text.suffix(33).lastIndex(where: { $0 == "@" || $0 == "＠" }),
              at == text.startIndex || canPrecede(text[text.index(before: at)]) else { return nil }
        let query = text[text.index(after: at)...]
        guard query.last?.isWhitespace != true, !query.contains(where: \.isNewline),
              !referenceOffsets(in: text).contains(at.utf16Offset(in: text)) else { return nil }
        return String(query)
    }

    public static func needsComma(_ alias: String, aliases: [String]) -> Bool {
        let prefix = words(alias).joined(separator: " ") + " "
        return aliases.contains { words($0).joined(separator: " ").hasPrefix(prefix) }
    }

    public static func inserting(_ alias: String, in text: String, aliases: [String], completing: Bool) -> String {
        var body = text
        if completing, let query = completion(in: text),
           query.isEmpty || alias.localizedCaseInsensitiveContains(query) {
            body.removeLast(query.count + 1)
        }
        if matches(in: body, aliases: aliases).contains(where: { $0.alias == alias }) { return body }
        // Terminate a shorter name before typing the next word can change its target.
        let ambiguous = needsComma(alias, aliases: aliases)
        let separator = body.isEmpty || body.last?.isWhitespace == true ? "" : " "
        let result = body + separator + "@" + alias + (ambiguous ? ", " : " ")
        // Appending inside a quote or an unfinished code block would hide this
        // mention from both the router and the next member click.
        if !body.isEmpty, referenceOffsets(in: result).contains(body.utf16.count + separator.utf16.count) {
            return "@" + alias + ",\n" + body
        }
        return result
    }

    static func canPrecede(_ character: Character) -> Bool {
        delimiter(character) || eastAsian(character)
    }

    // The marker replacement preserves UTF-16 offsets, even when lowercasing would not.
    private static func referenceOffsets(in text: String) -> IndexSet {
        let source = text.replacingOccurrences(of: "＠", with: "@", options: .literal)
        var result = IndexSet()
        for regex in editingReferences {
            regex.enumerateMatches(in: source, range: NSRange(source.startIndex..., in: source)) { match, _, _ in
                if let match, let range = Range(match.range) { result.insert(integersIn: range) }
            }
        }
        return result
    }

    // Remove references before looking for mentions, closing phrases or role
    // words. Keep a separator so text on opposite sides cannot form a name.
    private static let references = try! NSRegularExpression(pattern: [
        #"(?s:```.*?(?:```|\z)|~~~.*?(?:~~~|\z)|/\*.*?(?:\*/|\z))"#,
        #"(?s:<(pre|code|blockquote|div|span|p)(?:\s[^<>]*)?>.*?(?:</\1>|\z))"#,
        #"(?ms:^[ \t]*(?:example|sample|quote|transcript|original (?:message|text)|forwarded message|示例|范例|範例|原文|引用|引文|转发|轉發|例文|引用文)[ \t]*[:：].*\z)"#,
        #"(?m:^(?:\t| {4}|[ \t]*(?:>|//|# |\$ |(?:let|var|const|func|def|import|class)\s|[\[{]")).*$)"#,
        #"(?m:^[ \t]*@[\w.]+(?:\(|\s+(?:func|var|let|def|class|struct)\s).*$)"#,
        #"(?m:[ \t]//.*$)|=[ \t]*@[\w.-]+"#,
        #"`[^`\r\n]*`?|"[^"\r\n]*"?|“[^”\r\n]*”?|「[^」\r\n]*」?|『[^』\r\n]*』?|‘[^’\r\n]*’?"#,
        #"(?<!\w)'[^'\r\n]*'(?!\w)"#,
        // Stop at the next label on malformed Markdown, avoiding repeated
        // scans to the end of a long unfinished link.
        #"\[[^\[\]\r\n]*\]\([^\[\r\n)]*\)?"#
    ].joined(separator: "|"))

    private static let addressMarker = try! NSRegularExpression(pattern: #"[\w.+%-]@"#)
    private static let addresses = try! NSRegularExpression(
        pattern: #"(?<![\w.+%-])[\w.+%-]+@[\w-]+(?:[.。．｡][\w-]+)+|(?<![a-z0-9.+_%-])[a-z0-9.+_%-]+@[\w.-]+"#
    )
    private static let links = try! NSRegularExpression(
        pattern: #"(?:(?<![a-z])[a-z][a-z0-9+.-]{0,24}://|www\.|mailto:)[^\s，。！？、；）]+"#
    )
    private static let editingReferences = [references, links, addresses].map {
        try! NSRegularExpression(pattern: $0.pattern, options: .caseInsensitive)
    }

    /// Prose outside quotes, code and links, for classifying the author's own words.
    public static func excludingReferences(in text: String) -> String {
        var prose = references.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: " ")
        if ["://", "www.", "mailto:"].contains(where: { prose.range(of: $0, options: .literal) != nil }) {
            prose = links.stringByReplacingMatches(in: prose, range: NSRange(prose.startIndex..., in: prose), withTemplate: " ")
        }
        let range = NSRange(prose.startIndex..., in: prose)
        guard prose.unicodeScalars.contains("@"), addressMarker.firstMatch(in: prose, range: range) != nil else { return prose }
        return addresses.stringByReplacingMatches(in: prose, range: range, withTemplate: " ")
    }

    private static let attachedWords = """
        请 請 帮 幫 把 看 改 写 寫 来 來 做 也 和 与 與 再 你 您 能 可 麻烦 麻煩 说 說 调 調 检 檢 测 測 给 給
        先 接 确认 確認 翻 验 驗 负责 負責 回 跟 对 對 有 要 这 這 跑 处理 處理 整理 分析 支援 是否 补 補
        自己分工 自行分工 分工 を は が と の に へ さん お願い
        """.split(whereSeparator: \.isWhitespace).map(String.init)

    static func boundary(_ tail: Substring, allowAdjacency: Bool) -> Bool {
        guard let first = tail.first else { return true }
        if first == "." { return tail.drop(while: { $0 == "." }).first.map(delimiter) ?? true }
        // Attached CJK requests are common. Avoid treating an unknown longer
        // alias (e.g. @文案组 when only 文案 is present) as the shorter name.
        return delimiter(first) || (allowAdjacency && eastAsian(first) && attachedWords.contains { tail.hasPrefix($0) })
    }

    private static func delimiter(_ character: Character) -> Bool {
        character.isWhitespace || ",，、。・!！?？:：;；()（）[]【】…".contains(character)
    }

    static func eastAsian(_ character: Character) -> Bool {
        guard let value = character.unicodeScalars.first?.value else { return false }
        return (0x3040...0x30FF).contains(value) || (0x3400...0x9FFF).contains(value) ||
            (0x20000...0x323AF).contains(value)
    }
}
