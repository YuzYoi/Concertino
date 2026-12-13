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
            .init(sessionID: first.id, date: now, tokens: 12),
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
        let report = view()
        try expect(report.week.tokens == 100 && report.month.tokens == 220 && report.previousTokens == 45 &&
                   report.previous.upperBound == lastWeek && report.week.dates.first == offset(-6),
                   "Calendar dates and equal previous-week cutoffs must survive a DST crossing")
        try expect(report.byDay[fallback]?.count == 2 && report.week.daily[fallback] == 30 &&
                   report.week.daily.count == 3, "Repeated local hours should be distinct, without duplicating the day")
        try expect(report.week.projects.count == 2 && report.week.sessions.count == 2 &&
                   report.week.projects.first?.tokens == 85 && report.week.projects.first?.handoffs == 1,
                   "Groups use full paths. Plain updates cannot increase measured usage")
        try expect(report.handoffs == 1 && report.completed == 1, "Do not count duplicate handoff receipts")
        let one = view([.codex])
        try expect(one.handoffs == 0 && one.week.tokens == 85 && one.month.projects.count == 1,
                   "Disabled agents must not leak into Insights")
        let moment = NetworkMoment(.sites(failed: 1, slow: 2), at: now.addingTimeInterval(2))
        let events = report.events(on: today, network: [moment, NetworkMoment(.restored, at: fallback)], calendar: calendar)
        try expect(events.count == 5 && events.first?.time == moment.date &&
                   events.contains { if case .usage(first.id, .codex, 25) = $0.detail { return true }; return false } &&
                   events.contains { if case .updated(chat.id, .codex) = $0.detail { return true }; return false },
                   "Timeline should combine one session-hour and include only the selected day's network records")
        var journal = NetworkJournal()
        journal.record([:], at: now)
        try expect(journal.entries.isEmpty, "No incident for an empty result")
        for _ in 0..<54 { journal.record(["test": SiteReport(samples: [], failure: .timeout)], at: now) }
        try expect(journal.entries.count == 48, "The in-memory incident history must be bounded")
        codex.markIncompleteUsage(from: lastWeek, through: lastWeek)
        library.profiles[.codex] = codex
        let partial = view()
        try expect(!partial.week.incomplete && partial.month.incomplete && partial.previousTokens == nil,
                   "Do not claim a trend if the comparison period has a known gap")
        let suite = "io.github.idealstarry.concertino.insights." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AppStore(defaults: defaults)
        store.library = library
        let layout = store.layout(hasServers: false)
        try expect(layout.shows(.insights, on: .sidebar) && !layout.shows(.insights, on: .overview),
                   "Insights should leave Overview unchanged by default")
        store.select(.insights)
        store.insightDay = fallback
        store.openInLibrary(first.id, rememberRoute: true)
        try expect(store.routeHistory.last == .insights && store.insightDay == fallback, "Preserve the selected day across navigation")
        store.workspace.set(.insights, on: .sidebar, visible: false)
        store.applyLayout(store.layout(hasServers: false))
        try expect(!store.routeHistory.contains(.insights), "A hidden route must not strand the back button")
        store.workspace.set(.insights, on: .overview, visible: true)
        try expect(store.layout(hasServers: false).hasEntry(for: .insights), "Overview should be an independent entry")
    }
}
