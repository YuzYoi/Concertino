import Foundation

/// Shared negative signals for the host's three user-directed lookups. None of
/// these checks grants a name, file or query. Each reader still needs its own
/// exact, affirmative request after a correction.
enum GroupHostIntent {
    // Detect the introductory clause rather than guessing the speaker's name.
    private static let attribution = regex([
        #"(?:[说說写寫问問](?:道|的)?|告[诉訴]|通知)(?:[我你他她][们們]?)?(?:如下)?\s*[。.:：，,\n]"#,
        #"(?:留言|回复|回覆)(?:[我你他她][们們]?)?(?:如下)?\s*[:：\n]"#,
        #"(?:原文(?:如下)?|转述|轉述|转发|轉發)\s*[。.:：，,\n]"#,
        #"(?:[发發][来來]|[传傳][来來]|[发發][给給][我你他她][们們]?)(?:以下|下面)?[这這]?[个個条條段份]?(?:内容|內容|消息|文字|留言|文本|[话話])?\s*[。.:：，,\n]"#,
        #"(?:翻[译譯]|改[写寫]|解[释釋])(?:一下)?(?:(?:以下[这這]?|下面[这這]?|[这這])(?:[个個条條段句份])?(?:[话話]|内容|內容|消息|文本|文字|留言)?)?\s*[。:：\n]"#,
        #"\b(?:said|says|asked|asks|told|tells|wrote|writes|quoted|sent|forwarded|translate|rewrite|explain)(?:\s+(?:to\s+)?(?:me|us|you|him|her|them))?(?:\s+(?:this|that|the following|as follows)(?:\s+(?:message|text))?)?\s*[.:,：\n]"#,
        #"(?:言った|言いました|言われた|言われました|聞かれた|聞かれました|書いた|書きました|引用|原文|翻訳して|訳して)\s*[。：:\n]"#
    ])
    private static let withdrawal = regex([
        #"撤[销銷回]|作[废廢]|算了|暂[停缓]|暫[停緩]|停(?:一下|止|下)|先停|不(?:查|读|讀|搜|看)了|不想(?:让|讓)?你?(?:读|讀|看|查|搜)"#,
        #"(?:^|[\s，,。；;！？])(?:请|請)?(?:先|稍)?等(?:等|一?下|一?[会會]儿?)?(?:吧|一下)?(?=$|[\s，,。；;！？])"#,
        #"忽略(?:我的?)?(?:上|前|刚才|剛才|之前)|\b(?:forget|ignore|discard|skip)\s+(?:(?:my|the)\s+)?(?:last|previous|that|it|this)\b"#,
        #"\b(?:disregard|scratch that|hold (?:on|off)|pause|stop|cancel|revoke|never ?mind|withdraw)\b"#,
        #"取り消[しすせ]|やめて|待って|中止|キャンセル"#
    ])
    private static let correction = regex([
        #"(?:^|[，,。；;！？\s])(?:不[对對]|(?:我)?[说說写寫][错錯]了|[应應][该該]是|更正|改[为為成看查读讀搜]|[换換]成)"#,
        #"\b(?:correction|actually|instead|I meant|I was wrong)\b|訂正|ではなく"#
    ])

    private static func regex(_ alternatives: [String]) -> NSRegularExpression {
        try! NSRegularExpression(pattern: alternatives.joined(separator: "|"), options: .caseInsensitive)
    }

    private static func matches(_ pattern: NSRegularExpression, _ text: String) -> Bool {
        pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    static func isReported(_ text: String) -> Bool { matches(attribution, text) }
    static func isWithdrawn(_ text: String) -> Bool { matches(withdrawal, text) }
    static func isCorrection(_ text: String) -> Bool { matches(correction, text) }
}
