import ConcertinoCore
import Foundation

/// Only a complete, stand-alone question can replace a model → tool → model
/// exchange with a single model turn. No transcript, draft or tool output is
/// considered when deciding which field the user requested.
enum GroupHostFacts {
    enum Pool: String, CaseIterable {
        case codex, antigravity, gemini, claude
        var agent: Agent { self == .codex ? .codex : .antigravity }
    }

    enum Question: Equatable {
        case quota(Pool)
        case language, appearance

        // Match the whole utterance. A substring match could, for example,
        // turn a quoted request or "don't check my quota" into a data read.
        init?(_ post: String) {
            guard post.utf8.count <= 240, !post.contains(where: \.isNewline) else { return nil }
            var text = post.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if text.last == "?" || text.last == "？" { text.removeLast() }
            text = text.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { return nil }
            let range = NSRange(text.startIndex..., in: text)
            if let result = Self.balance.firstMatch(in: text, range: range) {
                for index in 1..<result.numberOfRanges {
                    if let span = Range(result.range(at: index), in: text), let pool = Pool(rawValue: String(text[span])) {
                        self = .quota(pool)
                        return
                    }
                }
            }
            if Self.languageQuestion.firstMatch(in: text, range: range) != nil { self = .language }
            else if Self.appearanceQuestion.firstMatch(in: text, range: range) != nil { self = .appearance }
            else { return nil }
        }

        private static func whole(_ alternatives: [String]) -> NSRegularExpression {
            try! NSRegularExpression(pattern: #"\A(?:"# + alternatives.joined(separator: "|") + #")\z"#)
        }

        private static let balance: NSRegularExpression = {
            let pool = "(" + Pool.allCases.map(\.rawValue).joined(separator: "|") + ")"
            let now = #"(?:[现現]在|目前)?"#
            let amount = #"[还還]?剩[余餘下]?多少"#
            let quota = #"[额額]度"#
            return whole([
                #"(?:[请請]?[帮幫]我)?(?:查一下|看看)? ?"# + now + " ?" + pool + " ?" + now +
                    "(?:" + amount + quota + "|的?" + quota + amount + ")[呢啊]?",
                "how much " + pool + #" quota (?:is left|do i have left)(?: (?:right )?now)?"#,
                "what(?: is|['’]s) my remaining " + pool + " quota",
                pool + #" ?の(?:残り枠|利用枠)は(?:あと)?(?:どれくらい|どのくらい|いくら)?(?:ですか)?"#
            ])
        }()

        private static let languageQuestion = whole([
            #"concertino ?(?:[现現]在|目前)?(?:用的|使用的|的)?(?:界面|介面)?(?:是什[么麼][语語]言|[语語]言是什[么麼])"#,
            #"what (?:language is concertino using|is concertino['’]s interface language)"#,
            #"concertino ?の表示言語は(?:何ですか)?"#
        ])
        private static let appearanceQuestion = whole([
            #"concertino ?(?:[现現]在|目前)?(?:是什[么麼][显顯]示模式|的[显顯]示模式是什[么麼])"#,
            #"what (?:appearance mode is concertino using|is concertino['’]s appearance mode)"#,
            #"concertino ?の外観モードは(?:何ですか)?"#
        ])
    }

    /// Use the same active windows and per-window freshness as the menu.
    /// Never refresh, scan a session or forward unrelated usage or settings.
    @MainActor static func observation(_ question: Question, store: AppStore, now: Date) -> String? {
        let fields: LocalCommand.Object
        switch question {
        case .language:
            fields = ["language": store.language.rawValue]
        case .appearance:
            fields = ["appearance": store.appearance.setting]
        case .quota(let pool):
            let agent = pool.agent
            guard store.ready, store.workspace.enabledAgents.contains(agent) else { return nil }
            let cached = store.usesCachedQuota(for: agent)
            func windows(_ readings: [Quota]) -> [LocalCommand.Object] {
                Quota.currentWindows(readings, at: now).map { quota in
                    let lastKnown = quota.isLastKnown(at: now, cached: cached)
                    var value: LocalCommand.Object = [
                        "window_minutes": quota.minutes, "remaining_percent": quota.remainingPercent,
                        "last_known": lastKnown
                    ]
                    if lastKnown {
                        value["observed"] = LocalCommand.timestamp(quota.observed)
                    }
                    return value
                }
            }
            var balances = [String: [LocalCommand.Object]]()
            if pool != .claude {
                balances[agent == .codex ? "Codex" : "Gemini"] = windows(store.readings(for: agent, at: now))
            }
            if pool == .antigravity || pool == .claude {
                balances["Claude"] = windows(store.claudeMenuQuotas)
            }
            fields = ["remaining_quota": balances]
        }
        guard let data = try? LocalCommand.encode(fields), data.count <= 4096 else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}
