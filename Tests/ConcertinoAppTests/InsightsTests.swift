import Foundation
@testable import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

enum InsightChecks {
    @MainActor static func run() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        // The week includes the fall-back day, with two distinct 01:00 hours.
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 3, hour: 15, minute: 22))!
        let today = calendar.startOfDay(for: now)
        func offset(_ days: Int, from date: Date = .distantPast) -> Date {
            calendar.date(byAdding: .day, value: days, to: date == .distantPast ? today : date)!
        }
        func make(_ agent: Agent, _ path: String, _ name: String) -> Session {
            Session(agent: agent, uuid: UUID().uuidString.lowercased(), title: name, roots: [path], updated: now,
                    archived: false, isChild: false, isSideChat: false, projectID: nil, sourceFile: URL(fileURLWithPath: path))
        }
        let first = make(.codex, "/one/Example", "First")
        let other = make(.antigravity, "/two/Example", "Other")
        var chat = make(.codex, "/tmp", "Chat")
        chat.isProjectless = true
        let lastWeek = offset(-7, from: now)
        var codex = Profile(), ag = Profile()
        codex.available = true
        ag.available = true
        let fallback = offset(-2)
        let calendarStart = offset(-29)
        codex.readings = [
            .init(sessionID: first.id, date: now, tokens: 12, dollars: 0.01),
            .init(sessionID: first.id, date: now.addingTimeInterval(-10), tokens: 13),
            .init(sessionID: first.id, date: offset(-6), tokens: 30),
            .init(sessionID: first.id, date: fallback.addingTimeInterval(3900), tokens: 10),
            .init(sessionID: first.id, date: fallback.addingTimeInterval(7500), tokens: 20),
            .init(sessionID: first.id, date: lastWeek, tokens: 45),
            .init(sessionID: first.id, date: lastWeek.addingTimeInterval(1), tokens: 60),
            .init(sessionID: first.id, date: calendarStart, tokens: 15),
            .init(sessionID: first.id, date: calendarStart.addingTimeInterval(-1), tokens: 9_000),
            .init(sessionID: first.id, date: now.addingTimeInterval(1), tokens: 5_000)
        ]
        ag.readings = [.init(sessionID: other.id, date: now, tokens: 15)]
        let turn = AgentLoopRecord(id: "turn", requestID: "same", direction: .codexToAntigravity, phase: .completed,
                                   surface: "desktop", callerURI: first.link.absoluteString, targetURI: other.link.absoluteString,
                                   projectPath: first.roots.first, promptPreview: nil, model: nil, error: nil,
                                   startedAt: now.addingTimeInterval(-60), updatedAt: now)
        var library = Library(refreshed: now)
        library.sessions = [first, other, chat]
        library.profiles = [.codex: codex, .antigravity: ag]
        func view(_ agents: Set<Agent> = Set(Agent.allCases)) -> Insights {
            Insights(library: library, agents: agents, loops: [turn, turn], calendar: calendar)
        }
        try activityHistory(first, chat, now: now, calendar: calendar)
        try milestones(first, other, now: now, calendar: calendar)
        let report = view()
        let rhythm = SessionRhythm(library, agents: [.codex], calendar: calendar)
        try expect(rhythm.count == 1 && rhythm.hours[15] == 1 && rhythm.hours.reduce(0, +) == 1,
                   "Overview should only count each session once per hour and respect agent settings")
        try expect(InsightTab.allCases == [.timeline, .weekly], "Projects is a filter, not a third report")
        try expect(report.dates.first == offset(-6) && report.dates.last == today && report.byDay[lastWeek] == nil,
                   "The week must end today and respect local calendar days")
        try expect(report.byDay[fallback]?.count == 2, "Repeated local hours must not merge")
        try expect(report.projects.count == 3 && report.projects.contains(.chats), "Keep distinct full paths and projectless sessions")
        let one = view([.codex])
        try expect(one.byDay[today]?.count == 2 && one.projects.count == 2, "Disabled agents and their handoffs must be hidden")
        let moment = NetworkMoment(.sites(failed: 1, slow: 2), at: now.addingTimeInterval(2))
        let events = report.events(on: today, network: [moment, NetworkMoment(.restored, at: fallback)], calendar: calendar)
        try expect(events.count == 5 && events.first?.time == moment.date, "Order session events, deduplicated handoffs and today's checks")
        let filtered = report.events(on: today, network: [moment], project: UsageProject(first), filter: .sessions, calendar: calendar)
        guard filtered.count == 1, case .session(let activity) = filtered.first?.detail else {
            throw AppCheckFailure("Project filter must limit sessions and exclude unrelated network checks")
        }
        try expect(activity.tokens == 25 && activity.dollars == 0.01 && activity.unpriced,
                   "Merge the same interval once and disclose incomplete pricing")
        let result = SessionReply(sessionID: first.id, date: now, text: "已修复登录后窗口错位的问题。")!
        let duplicate = SessionReply(sessionID: first.id, date: fallback, text: result.preview)!
        let plan = SessionReply(sessionID: other.id, date: now, text: "I will update the settings tomorrow.")!
        let earlier = SessionReply(sessionID: first.id, date: lastWeek, text: "Added a new icon.")!
        let summary = Insights(library: library, agents: [.codex, .antigravity], loops: [turn],
                               replies: [result, duplicate, plan, earlier], calendar: calendar)
        try expect(summary.outcomes.map(\.id) == [result.id], "Only the latest, in-range, distinct outcome belongs in the review")
        try expect(Insights(library: library, agents: [.antigravity], loops: [turn], replies: [result, plan], calendar: calendar).outcomes.isEmpty,
                   "Do not infer achievements from receipts, plans, or disabled sources")
        try expect(summary.events(on: today, network: [], project: UsageProject(other), calendar: calendar).count == 1,
                   "A reply must merge with its session rather than duplicate its usage")
        for text in ["未完成更新。", "尚未统一设置页。", "我会统一设置页。", "改完后间距依然不统一。", "测试不通过。", "测试没有通过。", "我会修复这个问题。", "已准备更新文档。",
                     "Did the tests pass?", "I fixed this but the tests failed.", "I haven’t fixed it.", "Tests passed? No.",
                     "テストに失敗しました。", "明日実装する予定です。", "我已經計畫更新介面。"] {
            try expect(SessionReply(sessionID: first.id, date: now, text: text)?.isOutcome != true, "Promoted a plan or failure")
        }
        for text in ["已修复设置界面。", "已统一设置页各组之间的间距。", "已對齊圖示。", "測試全部通過。", "I've fixed the preview.", "テストが成功しました。"] {
            try expect(SessionReply(sessionID: first.id, date: now, text: text)?.isOutcome == true, "Lost an explicit result")
        }
        for text in ["Updated API key: sample value", "Fixed the file at /Users/demo/notes", "Verified pat@example.org",
                     "Updated cookie settings", "Added https://example.org/private", "已更新账户密码。"] {
            try expect(SessionReply(sessionID: first.id, date: now, text: text) == nil, "A sensitive excerpt was retained")
        }
        var journal = NetworkJournal()
        journal.record([:], at: now)
        try expect(journal.entries.isEmpty, "No incident for an empty result")
        for _ in 0..<54 { journal.record(["test": SiteReport(samples: [], failure: .timeout)], at: now) }
        try expect(journal.entries.count == 48, "The in-memory incident history must be bounded")
        let suite = "io.github.idealstarry.concertino.insights." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AppStore(defaults: defaults)
        store.library = library
        let revision = store.libraryRevision
        store.recentInsights = summary
        store.applyScannedLibrary(library)
        try expect(store.recentInsights == nil && store.libraryRevision != revision,
                   "A rescan must invalidate old excerpts even at the same timestamp")
        let layout = store.layout(hasServers: false)
        try expect(layout.shows(.insights, on: .sidebar) && !layout.shows(.insights, on: .overview),
                   "Insights should leave Overview unchanged by default")
        store.select(.insights)
        store.insightDay = fallback
        store.insightProject = UsageProject(first)
        store.openInLibrary(first.id, rememberRoute: true, reply: result)
        try expect(store.pendingInsightReply?.id == result.id && store.insightProject == UsageProject(first), "Keep the exact reply and project filter")
        try expect(store.routeHistory.last == .insights && store.insightDay == fallback, "Preserve the selected day across navigation")
        store.workspace.set(.insights, on: .sidebar, visible: false)
        store.applyLayout(store.layout(hasServers: false))
        try expect(!store.routeHistory.contains(.insights), "A hidden route must not strand the back button")
        store.workspace.set(.insights, on: .overview, visible: true)
        try expect(store.layout(hasServers: false).hasEntry(for: .insights), "Overview should be an independent entry")
    }

    private static func milestones(_ caller: Session, _ recipient: Session, now: Date, calendar: Calendar) throws {
        let day = calendar.startOfDay(for: now)
        func before(_ seconds: TimeInterval) -> Date { now.addingTimeInterval(-seconds) }
        var library = Library(refreshed: before(90))
        library.sessions = [caller, recipient]
        var profile = Profile()
        for minute in stride(from: 0, through: 540, by: 10) {
            profile.readings.append(.init(sessionID: recipient.id, date: before(Double(minute * 60)), tokens: 100, dollars: 0.5))
        }
        library.profiles[recipient.agent] = profile
        let handoff = AgentLoopRecord(id: "review", requestID: "review", direction: .codexToAntigravity, phase: .completed,
                                      surface: "desktop", callerURI: caller.link.absoluteString, targetURI: recipient.link.absoluteString,
                                      projectPath: recipient.roots.first, promptPreview: nil, model: nil, error: nil,
                                      startedAt: before(75), updatedAt: before(10))
        func milestone(_ time: TimeInterval, _ topic: String, _ summary: String, _ status: WorkSummary.Status = .completed) -> SessionReply {
            SessionReply(WorkSummary(sessionID: recipient.id, date: before(time), topic: topic, summary: summary, status: status))
        }
        let old = milestone(900, "History", "Added project headings to the weekly review.")
        let result = milestone(12, "History", "Grouped the weekly review by project and removed duplicate receipts.")
        let draft = milestone(310, "Network", "Testing the policy group.", .progress)
        let receipt = SessionReply(sessionID: recipient.id, date: before(9), text: "Updated the weekly review layout.")!
        let quiet = SessionReply(sessionID: recipient.id, date: before(3250), text: "Tests passed.")!
        let localized = SessionReply(sessionID: caller.id, date: before(1400), text: "已发布学习网站，保留原来的访问权限。")!
        func report(_ records: [AgentLoopRecord]) -> Insights {
            Insights(library: library, agents: [.codex, .antigravity], loops: records,
                     replies: [old, result, receipt, quiet, draft, localized], asOf: now, calendar: calendar)
        }
        let data = report([handoff, handoff])
        let sessions = data.events(on: day, network: [], project: UsageProject(recipient), filter: .sessions, calendar: calendar)
        let handoffs = data.events(on: day, network: [], filter: .handoffs, calendar: calendar)
        guard handoffs.count == 1 && handoffs.first?.id == sessions.first?.id,
              case .session(let last) = handoffs[0].detail else {
            throw AppCheckFailure("The recipient and receipt should appear once and remain in both filters")
        }
        try expect(last.handedOffBy == caller.agent && last.reply?.id == result.id,
                   "An explicit work summary outranks the closing message")
        let stretches = sessions.compactMap { event -> InsightEvent.Activity? in
            guard case .session(let activity) = event.detail, event.time.timeIntervalSince(activity.start) <= 90 * 60
            else { return nil }
            return activity
        }
        try expect(stretches.count == sessions.count && stretches.count > 1 &&
                   stretches.reduce(0) { $0 + $1.tokens } == 5500 &&
                   stretches.reduce(0) { $0 + ($1.dollars ?? 0) } == 27.5,
                   "Long sessions must split without losing or doubling costs")
        try expect(data.week.count == 2 && Set(data.outcomes.map(\.id)) == [result.id, localized.id],
                   "One result per revised topic. Exclude progress, receipts and duplicate final text")
        try expect(report([]).events(on: day, network: [], filter: .handoffs).isEmpty, "No synthetic handoffs")
        let pending = milestone(20, "History", "Reviewing the weekly layout.", .progress)
        for mixed in [[pending, receipt], [receipt, milestone(2, "Review", "Checking the output.", .progress)]] {
            let history = Insights(library: library, agents: [recipient.agent], loops: [], replies: mixed,
                                   asOf: now, calendar: calendar)
            try expect(history.outcomes.map(\.id) == [receipt.id],
                       "A progress note hid a nearby completed result in the weekly review")
            guard case .session(let active) = history.events(on: day, network: [], calendar: calendar).first?.detail else {
                throw AppCheckFailure("Missing progress timeline entry")
            }
            try expect(active.reply?.id == mixed.last?.id, "The timeline should follow progress and completion in order")
        }
        let duplicate = milestone(4, "Layout", result.preview)
        let revised = Insights(library: library, agents: [recipient.agent], loops: [], replies: [old, result, duplicate],
                               asOf: now, calendar: calendar)
        try expect(revised.outcomes.map(\.id) == [duplicate.id], "A duplicate milestone resurrected superseded work")
        let masked = Insights(library: library, agents: [.codex], loops: [handoff], replies: [result, localized],
                              asOf: now, calendar: calendar)
        try expect(masked.outcomes.map(\.id) == [localized.id] && masked.events(on: day, network: [], filter: .handoffs).isEmpty,
                   "Never reveal a disabled source through its summary or handoff")
    }

    private static func activityHistory(_ first: Session, _ other: Session, now: Date, calendar: Calendar) throws {
        let day = calendar.startOfDay(for: now)
        func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }
        var library = Library(refreshed: now)
        library.sessions = [first, other]
        var profile = Profile()
        // Interleaved, out-of-order readings across several wall-clock boundaries.
        for minute in [0.0, 4, 14, 24, 44, 34] {
            profile.readings.append(.init(sessionID: first.id, date: ago(minute), tokens: 10, dollars: 0.25))
            profile.readings.append(.init(sessionID: other.id, date: ago(minute), tokens: 2))
        }
        profile.readings += [
            .init(sessionID: first.id, date: ago(64), tokens: 3),
            .init(sessionID: first.id, date: ago(84).addingTimeInterval(-1), tokens: 8),
            .init(sessionID: first.id, date: day.addingTimeInterval(-1), tokens: 4),
            .init(sessionID: first.id, date: day, tokens: 6)
        ]
        library.profiles = [.codex: profile]
        let inventory = "仅只读范围：Sources/Concertino/ 下视图 Swift 文件（含 NetworkViews.swift）。"
        try expect(SessionReply(sessionID: first.id, date: ago(20), text: inventory) == nil,
                   "A file inventory must not become the description")
        let completed = SessionReply(sessionID: first.id, date: ago(9), text: inventory + "\n已修复图标错位。")!
        let older = SessionReply(sessionID: first.id, date: ago(15), text: "Updated the welcome view.")!
        let progress = SessionReply(sessionID: other.id, date: ago(5), text: "Updated the draft.", isProgress: true)!
        let repeated = SessionReply(sessionID: first.id, date: ago(16), text: "Updated   the welcome view.")!
        let history = Insights(library: library, agents: [.codex], loops: [],
                               replies: [completed, progress, older, repeated], calendar: calendar)
        try expect(history.outcomes.map(\.id) == [completed.id, older.id],
                   "A stretch may contain several results. Only finals reach the review")
        let sameProject = history.events(on: day, network: [], project: UsageProject(first), calendar: calendar)
        guard sameProject.count == 3, case .session(let latest) = sameProject[0].detail,
              case .session(let old) = sameProject[1].detail, case .session(let midnight) = sameProject[2].detail,
              let parallel = history.events(on: day, network: [], project: .chats, calendar: calendar).first,
              case .session(let second) = parallel.detail else {
            throw AppCheckFailure("Split only on a new date, another session, or a gap longer than 20 minutes")
        }
        try expect(latest.start == ago(64) && latest.tokens == 63 && latest.dollars == 1.5 && latest.unpriced &&
                   latest.reply?.preview == "已修复图标错位。" && old.tokens == 8 && midnight.tokens == 6,
                   "Use the latest reply and count each reading once, respecting midnight and partial pricing")
        try expect(second.tokens == 12 && second.reply?.id == progress.id && second.dollars == nil,
                   "A concurrent session retains its own usage and progress")
        let recent = SessionReply(sessionID: first.id, date: ago(1), text: "Checking the filters.", isProgress: true)!
        let active = Insights(library: library, agents: [.codex], loops: [], replies: [recent, completed], calendar: calendar)
        guard case .session(let resumed) = active.events(on: day, network: [], project: UsageProject(first)).first?.detail else {
            throw AppCheckFailure("A later update should remain in the same activity")
        }
        try expect(resumed.reply?.id == recent.id && active.outcomes.map(\.id) == [completed.id],
                   "Show fresh progress after a finished turn without losing the completed result in the review")
        let indexed = Insights(library: library, agents: [.codex], loops: [], calendar: calendar)
        guard let entry = indexed.events(on: day, network: [], project: .chats, calendar: calendar).first,
              case .session(let period) = entry.detail else { throw AppCheckFailure("Missing indexed session") }
        for lang in AppLanguage.allCases {
            let span = period.summary(through: entry.time, in: lang)
            let single = old.summary(through: old.start, in: lang)
            try expect(span.contains(first.agent.name) && span.contains(":") && single.contains(first.agent.name) &&
                       !single.contains(":") && second.summary(through: parallel.time, in: lang) == progress.preview,
                       "Show a real time span, a single update or the visible excerpt in every language")
        }
    }
}
