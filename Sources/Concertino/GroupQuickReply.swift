import ConcertinoCore
import Foundation

/// A roster snapshot answers an explicit present-tense roll call, not a request
/// to assign work, explain a task, predict availability or infer who's online.
enum GroupQuickReply {
    static func supports(_ text: String) -> Bool {
        question(text, fallback: "") != nil
    }

    static func answer(_ text: String, seats: [GroupHostTurn.Seat], language: String) -> String? {
        guard !seats.isEmpty, let lang = question(text, fallback: language) else { return nil }
        func names(_ members: [GroupHostTurn.Seat]) -> String {
            let values = members.map(\.name)
            if lang == .english { return values.formatted(.list(type: .and).locale(lang.locale)) }
            let list = values.joined(separator: "、")
            // Chinese sentences start with the names. Separate a Latin name from the verb.
            return lang != .japanese && list.last?.isASCII == true ? list + " " : list
        }
        // Keep the first occurrence of each activity and roster order within it.
        // A local turn can overlap any client state, including an explicit idle reading.
        let groups = Dictionary(grouping: seats, by: \.activity)
        var reported = Set<GroupSessionActivity>()
        var lines: [String] = []
        for seat in seats where reported.insert(seat.activity).inserted {
            guard let members = groups[seat.activity] else { continue }
            var key = "GroupQuickReply.\(seat.activity.rawValue)"
            if members.count > 1 && seat.activity != .unavailable && seat.activity != .stale {
                key += ".plural"
            }
            lines.append(lang.text(key, names(members)))
        }
        let pending = seats.filter { $0.status == "in_progress" }
        if !pending.isEmpty { lines.append(lang.text("GroupQuickReply.local", names(pending))) }
        return lines.joined(separator: "\n")
    }

    private static func question(_ text: String, fallback: String) -> AppLanguage? {
        // Match the entire original post. Do not strip quotes, Markdown, names or second clauses.
        guard !text.isEmpty, text.utf8.count <= 256, !text.contains(where: \.isNewline) else { return nil }
        let words = text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if matches(english, words) { return .english }
        let compact = words.replacingOccurrences(of: " ", with: "")
        if matches(japanese, compact) { return .japanese }
        guard matches(chinese, compact) else { return nil }
        if compact.contains(where: { "誰們閒還現嗎麼裡員這會兒".contains($0) }) { return .traditionalChinese }
        if compact.contains(where: { "谁们闲还现吗么里员这会儿".contains($0) }) { return .simplifiedChinese }
        return fallback == AppLanguage.traditionalChinese.rawValue ? .traditionalChinese : .simplifiedChinese
    }

    private static func matches(_ pattern: NSRegularExpression, _ text: String) -> Bool {
        pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private static func whole(_ cases: [String]) -> NSRegularExpression {
        try! NSRegularExpression(pattern: #"\A(?:"# + cases.joined(separator: "|") + #")\z"#)
    }

    private static let english: NSRegularExpression = {
        let who = #"who(?: is|['’]s)"#
        let state = #" (?:currently )?(?:free|available|idle|busy|working)(?: (?:right )?now)?"#
        return whole([
            "(?:" + who + #"|is (?:anyone|anybody|everyone|everybody)|are (?:you all|all of you))"# + state + #"(?: ?[?？])?"#,
            #"(?:anyone|anybody|everyone|everybody|you all)"# + state + #" ?[?？]"#,
            who + state + #",? and "# + who + state + #"(?: ?[?？])?"#
        ])
    }()

    private static let japanese = whole([
        #"(?:今[、,]?)?誰が(?:今)?(?:(?:忙しくて[、,]?誰が)?(?:手が)?空いて(?:る|います)|忙しい(?:です)?|作業中(?:です)?)(?:か|の)?[?？]?"#,
        #"(?:今[、,]?)?誰が(?:手が)?空いてて[、,]?誰が(?:忙しい|作業中)(?:ですか|の)?[?？]?"#,
        #"(?:今[、,]?)?(?:みんな|皆さん|みなさん|全員|誰か)[、,]?(?:今|いま)?(?:(?:手が)?空いて(?:る|います)|忙しい(?:です)?|作業中(?:です)?)(?:か[?？]?|の?[?？])"#
    ])

    private static let chinese: NSRegularExpression = {
        let now = #"(?:[现現]在|目前|此刻|[这這][会會][儿兒]?)?"#
        let group = now + #"(?:大家|你[们們]|各位|所有人|群[里裡]的?成[员員])[，,、]?"# + now + "都?"
        let free = #"(?:有空|是?空[闲閒]的?|[闲閒][着著])"#
        let busy = #"(?:在?忙|(?:正在|在)(?:工作|working))"#
        let state = "(?:" + free + "|" + busy + ")"
        let or = #"[，,]?[还還]是"#
        let who = #"[谁誰]"# + now + #"[还還]?"#
        return whole([
            now + #"(?:群[里裡])?(?:有?[谁誰]|哪些成[员員])"# + now + state + #"[呢呀啊]?[?？]?"#,
            now + who + state + #"[，,、]"# + who + state + #"[呢呀啊]?[?？]?"#,
            group + state + #"(?:[吗嗎么麼嘛][?？]?|[?？])"#,
            group + #"(?:忙不忙|有[没沒]有空)[呢呀啊]?[?？]?"#,
            group + free + or + "(?:" + busy + "|工作|working)[呢呀啊]?[?？]?",
            group + busy + or + free + "[呢呀啊]?[?？]?"
        ])
    }()
}
