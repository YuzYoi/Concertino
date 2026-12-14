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
        try weeklyCopy(first, other, chat, now: now, calendar: calendar)
        let report = view()
        let pending = Insights(loadingAt: now, agents: [.codex])
        let ready = Insights(library: library, agents: [.codex], loops: [])
        try expect(pending.dates == ready.dates && pending.agents == ready.agents &&
                   pending.byDay.isEmpty && pending.outcomes.isEmpty,
                   "The first frame must use the same week as the results without inventing entries")
        try recentWork(first, other, chat, now: now, calendar: calendar)
        try expect(InsightTab.allCases == [.timeline, .weekly], "Projects is a filter, not a third report")
        try expect(report.dates.first == offset(-6) && report.dates.last == today && report.byDay[lastWeek] == nil,
                   "The week must end today and respect local calendar days")
        try expect(report.byDay[fallback]?.count == 2, "Repeated local hours must not merge")
        try expect(report.projects.count == 3 && report.projects.contains(.chats), "Keep distinct full paths and projectless sessions")
        let one = view([.codex])
        try expect(one.byDay[today]?.count == 2 && one.projects.count == 2, "Disabled agents and their handoffs must be hidden")
        let moment = NetworkMoment(.sites(.init(symptom: .dns, affected: 2, total: 11)), at: now.addingTimeInterval(2))
        let events = report.events(on: today, network: [moment, NetworkMoment(.restored, at: fallback)], calendar: calendar)
        try expect(events.count == 5 && events.first?.time == moment.date, "Order session events, deduplicated handoffs and today's checks")
        let filtered = report.events(on: today, network: [moment], project: UsageProject(first), filter: .sessions, calendar: calendar)
        guard filtered.count == 1, case .session(let activity) = filtered.first?.detail else {
            throw AppCheckFailure("Project filter must limit sessions and exclude unrelated network checks")
        }
        try expect(activity.start == now.addingTimeInterval(-10) && filtered.first?.time == now,
                   "Merge activity samples into a single interval with both endpoints")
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
        let journal = NetworkJournal()
        journal.record([:], at: now)
        try expect(journal.entries.isEmpty, "No incident for an empty result")
        let timeout = SiteReport(samples: [], failure: .timeout)
        let missing = ["one": timeout]
        for n in 0..<3 { journal.record(missing, at: now.addingTimeInterval(Double(n * 300))) }
        guard case .check(.sites(_, 3)) = journal.entries.last?.kind, journal.entries.count == 1 else {
            throw AppCheckFailure("Repeated observations must fold into one incident")
        }
        journal.record(["two": timeout], at: now.addingTimeInterval(620))
        journal.record(["two": timeout], at: now.addingTimeInterval(640), sameExit: false)
        journal.record(["two": SiteReport(samples: [], failure: .lost)], at: now.addingTimeInterval(660))
        journal.record(missing, at: now.addingTimeInterval(680))
        journal.record([:], at: now.addingTimeInterval(700))
        journal.record(missing, at: now.addingTimeInterval(720))
        journal.record(missing, at: now.addingTimeInterval(1800))
        try expect(journal.entries.count == 7, "Site, exit, failure, recovery and time gaps separate incidents")
        for i in 0..<54 { journal.record(["test-\(i)": timeout], at: now.addingTimeInterval(1900)) }
        try expect(journal.entries.count == 48, "The in-memory incident history must be bounded")
        let suite = "io.github.idealstarry.concertino.insights." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        try networkPrivacy(defaults, now: now)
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
        store.select(.overview)
        store.libraryVisible = true
        try expect(store.isShowing(.overview) && !store.keepsWorkOverview, "Overview must be active at the root")
        store.openProductPage(.licenses)
        try expect(!store.isShowing(.overview), "A modal must suspend the underlying Overview")
        store.closeProductPage()
        store.insightDay = fallback
        store.insightProject = .chats
        store.insightTab = .weekly
        store.insightFilter = .handoffs
        store.openWorkTimeline()
        try expect(store.route == .insights && store.insightTab == .timeline && store.insightFilter == .all &&
                   store.insightProject == nil && store.insightDay == nil,
                   "Recent work opens the complete timeline even after viewing a filtered review")
        try expect(store.keepsWorkOverview && store.backLeadsToOverview && store.isShowing(.insights) && !store.isShowing(.overview),
                   "Pause Overview without discarding it under the timeline")
        store.openInLibrary(first.id, rememberRoute: true)
        try expect(store.keepsWorkOverview && !store.backLeadsToOverview && !store.isShowing(.insights),
                   "A conversation under Timeline must return through Timeline")
        store.back()
        try expect(store.route == .insights && store.keepsWorkOverview && store.backLeadsToOverview,
                   "Keep the original Overview across nested navigation")
        store.back()
        try expect(store.isShowing(.overview) && !store.keepsWorkOverview, "Resume Overview from the timeline header")
        store.openInLibrary(first.id, rememberRoute: true)
        try expect(store.trail.last == first.id && store.keepsWorkOverview && store.backLeadsToOverview && !store.isShowing(.overview),
                   "A work row opens the matching conversation directly over Overview")
        store.showLinked(other, from: first)
        try expect(store.keepsWorkOverview && !store.backLeadsToOverview,
                   "A linked conversation must lead back to the original conversation first")
        store.back()
        try expect(store.trail.last == first.id && store.backLeadsToOverview, "Restore the direct work route")
        store.back()
        try expect(store.trail.isEmpty && store.route == .overview, "A conversation opened from Recent work returns to Overview")
        store.openWorkTimeline()
        store.select(.insights)
        try expect(!store.keepsWorkOverview && !store.canGoBack && !store.isShowing(.overview),
                   "A sidebar selection should release the old Overview, even for the current route")
        store.libraryVisible = false
        try expect(!store.isShowing(.insights), "A hidden library must pause the timeline")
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

    @MainActor private static func networkPrivacy(_ defaults: UserDefaults, now: Date) throws {
        let first = NetworkJournal(defaults: defaults, now: now)
        first.record(["sensitive-site": SiteReport(samples: [], failure: .lookup)], at: now.addingTimeInterval(-10))
        try expect(!first.saving && NetworkJournal(defaults: defaults, now: now).entries.isEmpty,
                   "The default journal must not write history")
        first.setSaving(true)
        let before = NetworkJournal(defaults: defaults, now: now)
        try expect(before.saving && before.entries.isEmpty, "Saving should not backfill private events")
        first.record(["sensitive-site": SiteReport(samples: [], failure: .lookup)], at: now)
        first.record(["sensitive-site": SiteReport(samples: [], failure: .lookup)], at: now)
        first.add(.load(down: false, up: true), at: now)
        first.add(.rolledBack, at: now)
        let key = "network.incidents.v1"
        guard let data = defaults.data(forKey: key) else { throw AppCheckFailure("History not saved") }
        let saved = String(decoding: data, as: UTF8.self)
        try expect(!saved.contains("sensitive-site") && !saved.contains(first.entries[1].id),
                   "Saving retained a host name or long-lived identifier")
        let reload = NetworkJournal(defaults: defaults, now: now)
        guard case .check(.sites(_, 2)) = reload.entries.first?.kind else {
            throw AppCheckFailure("A saved incident must retain only the post-consent repeat count")
        }
        try expect(reload.entries.count == 3 && reload.entries.map(\.date).allSatisfy { $0 == now },
                   "A retained event is missing or predates the opt-in")
        for _ in 0..<55 { reload.add(.restored, at: now) }
        let capped = NetworkJournal(defaults: defaults, now: now)
        try expect(capped.entries.count == 48, "The disk journal must have one cap across IP and VPN")
        let nextWeek = Calendar.current.date(byAdding: .day, value: 7, to: now)!
        let expired = NetworkJournal(defaults: defaults, now: nextWeek)
        try expect(expired.saving && expired.entries.isEmpty, "Retain only seven local days after relaunch")
        expired.add(.switched, at: nextWeek)
        expired.setSaving(false)
        try expect(defaults.object(forKey: key) == nil && expired.entries.isEmpty &&
                   !NetworkJournal(defaults: defaults, now: nextWeek).saving, "Turning off saving must purge stored records")
        defaults.set(Data("broken".utf8), forKey: key)
        let unreadable = NetworkJournal(defaults: defaults, now: nextWeek)
        try expect(!unreadable.saving && unreadable.entries.isEmpty, "Corrupt history must not opt a user into saving")
        defaults.removeObject(forKey: key)
    }

    private static func weeklyCopy(_ first: Session, _ other: Session, _ chat: Session,
                                   now: Date, calendar: Calendar) throws {
        let day = calendar.startOfDay(for: now)
        var library = Library(refreshed: now)
        library.sessions = [first, other, chat]
        let distinct = ["Fixed missing sidebar icons.", "Added new project search filters.",
                        "Updated the weekly review layout.", "Added support for [Q1] and task_lists."]
        let results = distinct.enumerated().map { index, sentence in
            SessionReply(sessionID: first.id, date: now.addingTimeInterval(Double(-index - 2)), text: sentence)!
        }
        let routine = SessionReply(sessionID: first.id, date: now, text: "All 39 tests passed.")!
        let duplicate = SessionReply(sessionID: first.id, date: now.addingTimeInterval(-7), text: "Fixed missing sidebar icons")!
        let parallel = SessionReply(sessionID: other.id, date: now.addingTimeInterval(-9), text: "Added network diagnostics.")!
        let progress = SessionReply(sessionID: chat.id, date: now, text: "Working on a draft.", isProgress: true)!
        let report = Insights(library: library, agents: [.codex, .antigravity], loops: [],
                              replies: results + [duplicate, routine, parallel, progress], calendar: calendar)
        let project = UsageProject(first)
        let entries = report.events(on: day, network: [], project: project, calendar: calendar)
        guard case .session(let activity) = entries.first?.detail else { throw AppCheckFailure("Missing timeline work") }
        try expect(activity.reply?.id == results[0].id, "A test receipt replaced the change it verified")
        try expect(report.weeklyProjects(matching: project).first?.results.map(\.id) == results.map(\.id),
                   "Only deduplicate punctuation variants within the same project")
        for lang in AppLanguage.allCases {
            let text = report.weeklyMarkdown(matching: nil, in: lang) ?? ""
            try expect(text.hasPrefix("# " + lang.text("Weekly review")) && text.contains("## Example (1)") &&
                       text.contains("## Example (2)") && !text.contains("/") && !text.contains("Working on") &&
                       !text.contains(first.uuid) && !text.contains("tests passed") && text.contains("network diagnostics"),
                       "The default report must omit paths, links, IDs, progress, receipts and hidden state")
            let filtered = report.weeklyMarkdown(matching: project, in: lang, includeSessionLinks: true) ?? ""
            try expect(filtered.components(separatedBy: first.link.absoluteString).count == 5 && !filtered.contains(other.uuid) &&
                       !filtered.contains("network diagnostics") && filtered.contains(#"\[Q1\] and task\_lists"#),
                       "Linked Markdown must include all four results of only the chosen project and escape markup")
            try expect(report.weeklyMarkdown(matching: .chats, in: lang) == nil, "Empty filters must not copy unrelated content")
        }
    }

    private static func recentWork(_ first: Session, _ other: Session, _ chat: Session,
                                   now: Date, calendar: Calendar) throws {
        let start = TokenActivity.lastSevenDays(through: now, calendar: calendar)[0]
        func sample(_ title: String, at date: Date) -> Session {
            Session(agent: .codex, uuid: UUID().uuidString.lowercased(), title: title, roots: first.roots, updated: date,
                    archived: false, isChild: false, isSideChat: false, projectID: nil, sourceFile: first.sourceFile)
        }
        let placeholder = sample("Update", at: now)
        let untitled = sample("Update", at: now)
        let named = sample("Design the export preview", at: now.addingTimeInterval(-60))
        let earlier = sample("Review navigation", at: start)
        let old = sample("Draft an outline", at: start.addingTimeInterval(-1))
        let future = sample("New import", at: now.addingTimeInterval(1))
        var archived = first
        archived.archived = true
        func note(_ session: Session, _ date: Date, _ text: String) -> WorkSummary {
            WorkSummary(sessionID: session.id, date: date, topic: "Preview", summary: text, status: .completed)
        }
        let result = note(placeholder, now.addingTimeInterval(-5), "Fixed line wrapping in the export preview.")
        let notes = [result, note(placeholder, start, "Revised the export preview."),
                     note(placeholder, future.updated, "Future entry."), note(untitled, old.updated, "Old result."),
                     note(archived, now, "Private archive."), note(other, now, "Reviewed contrast in dark mode.")]
        let sessions = [old, other, named, earlier, future, untitled, archived, placeholder]
        func rows(_ sessions: [Session], _ agents: Set<Agent> = [.codex]) -> [RecentWork] {
            RecentWork.latest(in: sessions, agents: agents, notes: notes, during: start...now)
        }
        let work = rows(sessions)
        let repeated = sample(named.title, at: named.updated.addingTimeInterval(-1))
        let privateTitle = sample("Follow up with reader@example.org", at: now)
        try expect(rows([privateTitle, repeated, named, earlier, named]).map(\.id) == [named.id, earlier.id],
                   "Skip private titles and repeated subjects while looking for a second record")
        try expect(work.map(\.id) == [placeholder.id, named.id] && work.first?.text == result.summary &&
                   work.first?.date == result.date && work.last?.text == named.title,
                   "Prefer the latest in-range note, then a descriptive session title. Show two distinct sessions")
        try expect(rows(sessions, Set(Agent.allCases)).map(\.id) == [other.id, placeholder.id] &&
                   rows(sessions, []).isEmpty && rows([untitled, old, future, archived]).isEmpty,
                   "Never expose disabled, missing, archived, undated or generic activity on Overview")
        var standalone = sample("Review a chapter", at: now)
        standalone.isProjectless = true
        try expect(rows([earlier]).first?.date == start && rows([standalone]).first?.project == .chats &&
                   rows([chat]).isEmpty,
                   "Use the timeline’s seven calendar days and retain standalone sessions")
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
                   stretches.last?.start == before(540 * 60) && sessions.first?.time == now &&
                   Set(sessions.map(\.id)).count == sessions.count,
                   "Long sessions must split into distinct stretches covering the whole day")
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
        try expect(latest.start == ago(64) && sameProject[0].time == now && latest.reply?.preview == "已修复图标错位。" &&
                   old.start == ago(84).addingTimeInterval(-1) && midnight.start == day,
                   "Respect gaps and midnight, and use the latest reply for each activity")
        try expect(second.start == ago(44) && second.reply?.id == progress.id && parallel.time == now,
                   "A concurrent session retains its own timeline and progress")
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
