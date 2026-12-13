import AppKit
import SwiftUI
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif
@testable import ConcertinoCore

enum UsageChecks {
    @MainActor static func menuReopen() throws {
        let event = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEReopenApplication),
                                           targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID),
                                           transactionID: AETransactionID(kAnyTransactionID))
        func presents(active: Bool = false, visible: Bool = false) -> Bool {
            UsageMenu.shouldOpenOnReopen(hasVisibleWindows: visible, active: active, event: event)
        }
        try expect(!presents() && presents(active: true), "An inactive background reopen must not start menu tracking")
        event.setParam(NSAppleEventDescriptor(boolean: true), forKeyword: AEKeyword(kAEApplicationActivationExpected))
        try expect(presents() && !presents(visible: true), "An intentional reopen should present the menu only without a window")
        event.setParam(NSAppleEventDescriptor(boolean: false), forKeyword: AEKeyword(kAEApplicationActivationExpected))
        try expect(!presents(active: true), "An explicitly nonactivating reopen popped the menu")
    }

    @MainActor
    static func transcriptRefresh() throws {
        let id = UUID().uuidString
        var transcript = SessionTranscriptState(sessionID: id)
        let error = CocoaError(.fileReadNoPermission)
        transcript.didFail(error)
        try expect(transcript.entry == nil && transcript.readError != nil, "Initial read failure must be visible")

        transcript.didRead([Message(id: 1, isUser: false, text: "First reply")])
        try expect(transcript.readError == nil, "First successful read must clear the initial error")
        guard let firstRead = transcript.entry?.readAt else { throw AppCheckFailure("Missing initial read time") }
        var reopened = SessionTranscriptState(sessionID: id)
        reopened.didFail(error)
        try expect(reopened.readError != nil, "Failed cached refresh must be visible")
        try expect(reopened.entry?.messages.map(\.text) == ["First reply"], "Failed refresh discarded cached messages")
        try expect(reopened.entry?.readAt == firstRead, "Failed refresh advanced the last successful read time")

        reopened.didRead([Message(id: 2, isUser: false, text: "Latest reply")])
        try expect(reopened.readError == nil && reopened.entry?.messages.map(\.text) == ["Latest reply"],
                   "Retry did not recover the latest reply")
        try expect(SessionTranscriptState(sessionID: UUID().uuidString).entry == nil, "Cache crossed session identities")
    }

    @MainActor
    static func sevenDayUsage() throws {
        let end = Date(timeIntervalSince1970: 1_797_071_335)
        var sample = Profile()
        sample.available = true
        let days = TokenActivity.lastSevenDays(through: end)
        let events = [(days[0].addingTimeInterval(-1), 999), (days[0], 2_000_000),
                      (days[1].addingTimeInterval(-0.001), 3), (days[6].addingTimeInterval(-1), 4),
                      (end, 9), (end.addingTimeInterval(1), 999)]
        sample.events = events.map {
            UsageEvent(date: $0.0, tokens: $0.1, requestID: nil)
        }
        let intervals = CombinedUsage.Interval.week(sample, endingAt: end)
        try expect(intervals.map(\.day) == days && intervals.map(\.usage.count) == [2_000_003, 0, 0, 0, 0, 4, 9]
                   && WindowUsage(combining: intervals.map(\.usage)).count ==
                      sample.tokens(since: days[0], through: end, includingStart: true),
                   "Seven bars must cover today and the six previous calendar days, including the first midnight")
        let jan1 = Calendar.current.date(from: DateComponents(year: 2027, month: 1, day: 1))!
        let december = TokenActivity.lastSevenDays(through: jan1)[0]
        for lang in AppLanguage.allCases {
            let label = lang.usageDates(days[0]...end)
            try expect(label == lang.usageDates(days[0]...days[6]) && !label.contains(":"),
                       "The seven-day date label moved during the day in \(lang)")
            let newYear = lang.usageDates(december...jan1)
            try expect(newYear.contains("2026") && newYear.contains("2027") && !newYear.contains(":"),
                       "Cross-year usage dates must identify both years in \(lang)")
        }
        var pacific = Calendar(identifier: .gregorian)
        pacific.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        for (month, date, hours) in [(3, 8, 23), (11, 1, 25)] {
            let midnight = pacific.date(from: DateComponents(year: 2026, month: month, day: date + 1))!
            let week = TokenActivity.lastSevenDays(through: midnight, calendar: pacific)
            var local = Profile()
            local.available = true
            local.events = week.map { UsageEvent(date: $0, tokens: 1, requestID: nil) }
            let bars = CombinedUsage.Interval.week(local, endingAt: midnight, calendar: pacific)
            try expect(week[6].timeIntervalSince(week[5]) == Double(hours * 3600)
                       && bars.map(\.usage.count) == Array(repeating: 1, count: 7),
                       "Daylight saving time moved a midnight event to a different day")
        }
        sample.markIncompleteUsage(from: days[4], through: days[4])
        let partial = CombinedUsage.Interval.week(sample, endingAt: end)
        try expect(partial[4].usage.unavailable && !partial[3].usage.unavailable
                   && WindowUsage(combining: partial.map(\.usage)).lowerBound,
                   "An unknown interval must not be treated as a measured zero")

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = CombinedUsage.cacheURL(in: directory, codexHome: directory)
        let other = CombinedUsage.cacheURL(in: directory, codexHome: directory.appendingPathComponent("other"))
        sample.sessions = 42
        sample.projectTokens = [.project("/private/sample-project"): 17]
        sample.quotas = [Quota(minutes: 300, usedPercent: 30, resets: nil, observed: end)]
        var library = Library(refreshed: end)
        library.profiles = [.codex: sample, .antigravity: Profile()]
        let summary = CombinedUsage(library)
        summary.save(at: cache)
        let restored = CombinedUsage.saved(at: cache, now: end)
        try expect(restored?.week.count == summary.week.count && restored?.partial == true &&
                   restored?.entries.first?.sessions == 42 && restored?.entries.first?.quotas == sample.quotas,
                   "Startup preview lost coverage or the original quota timestamp")
        let bytes = try Data(contentsOf: cache)
        try expect(bytes.range(of: Data("sample-project".utf8)) == nil && cache != other &&
                   CombinedUsage.saved(at: cache, now: end.addingTimeInterval(-1)) == nil &&
                   CombinedUsage.saved(at: cache, now: end.addingTimeInterval(86_400)) == nil,
                   "Startup preview crossed days or data sources, or persisted a project path")
        try Data("invalid".utf8).write(to: cache)
        try expect(CombinedUsage.saved(at: cache, now: end) == nil, "A broken preview must fall back to a scan")

        let english = AppLanguage.english
        try expect(english.linkedPairCount(1) == "1 linked pair" && english.linkedPairCount(2) == "2 linked pairs"
                   && english.connectedProjectCount(1) == "1 project connected" && english.connectedProjectCount(2) == "2 projects connected"
                   && english.sessionCount(1) == "1 session" && english.currentProjectCount(1) == "1 current project",
                   "Overview and usage summaries should agree with their counts")
        let now = Date()
        var profile = Profile()
        let start = Calendar.current.startOfDay(for: now)
        func reading() -> WindowUsage { CombinedUsage.Interval.week(profile, endingAt: now)[6].usage }
        func emptyState(breakdown: Bool) -> String {
            ProfileView.emptyWeeklyUsageKey(profile, through: now, breakdown: breakdown)
        }
        try expect(emptyState(breakdown: false) == "Usage unavailable", "Unavailable history displayed as zero")
        try expect(reading().compact(in: .english) == "—" && reading().description(in: .english) == "Unavailable",
                   "Missing records must have an unknown value in the overview and profile")
        profile.available = true
        try expect(reading().compact(in: .english) == "0" && reading().description(in: .english) == "0 tokens",
                   "A verified empty window should show an exact zero")
        try expect(emptyState(breakdown: true) == "No usage in the last 7 days", "Complete empty history should display zero")
        profile.events = [UsageEvent(date: now, tokens: 100, requestID: nil)]
        try expect(reading().compact(in: .english) == "100" && reading().description(in: .english) == "100 tokens",
                   "A complete usage window should show its exact total")
        try expect(profile.breakdown.total == 0 && emptyState(breakdown: true) == "Token breakdown unavailable",
                   "Total-only usage must identify missing categories")

        profile.events = [UsageEvent(date: now.addingTimeInterval(-8 * 86_400), tokens: 100, requestID: nil)]
        try expect(emptyState(breakdown: true) == "No usage in the last 7 days", "An old event leaked into the seven-day window")
        profile.markIncompleteUsage(from: now, through: now)
        try expect(emptyState(breakdown: false) == "Usage unavailable" && emptyState(breakdown: true) == "Usage unavailable",
                   "Incomplete seven-day coverage displayed as zero")
        profile.events = [UsageEvent(date: start, tokens: 100, requestID: nil)]
        try expect(reading().overviewCount(in: .english) == "100+" && reading().compact(in: .english) == "At least 100"
                   && reading().description(in: .english) == "At least 100 tokens",
                   "Partial usage including the first event at midnight must show a lower bound")

        profile.projectTokens = [.chats: 150, .unidentified: 100, .project("/fixture"): 750]
        profile.modelTokens = ["known": 100]
        try expect(profile.recordedWeekTokens == 1000, "Model shares must include tokens without a model or project")
    }

    @MainActor static func profileLayout() throws {
        for lang in AppLanguage.allCases {
            try expect(lang.usageShare(64, total: 16_206) == "<" + lang.percent(1)
                       && lang.usageShare(42, total: 16_206) != lang.percent(0)
                       && lang.usageShare(8460, total: 16_206) == lang.percent(52)
                       && lang.usageShare(0, total: 0) == "—", "Usage share lost a small positive value")
        }
        let suite = "io.github.idealstarry.concertino.check." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AppStore(defaults: defaults)
        let now = Date()

        // Measure the real layout without presenting a window or running profile refresh tasks.
        @MainActor func height(width: CGFloat, used: Double?, early: Bool = false, weeklyOnly: Bool = false) -> CGFloat {
            var profile = Profile()
            profile.available = true
            if let used {
                profile.quotas = (weeklyOnly ? [10_080] : [300, 10_080]).map { minutes in
                    Quota(minutes: minutes, usedPercent: used,
                          resets: now.addingTimeInterval(Double(minutes) * (early ? 59.4 : 30)), observed: now)
                }
            }
            var library = Library(refreshed: now)
            library.profiles[.codex] = profile
            store.library = library
            let view = ProfileView(agent: .codex, availableWidth: width)
                .modifier(AppEnvironment(store: store))
                .frame(width: width)
            return NSHostingView(rootView: view).fittingSize.height
        }

        for width in [DesignTokens.profileTwoColumnBreakpoint, DesignTokens.profileMaxWidth] {
            let heights = [nil, 0, 25, 85, 100].map { height(width: width, used: $0) }
                + [height(width: width, used: 3, early: true, weeklyOnly: true), height(width: width, used: 3, early: true)]
            try expect(heights[0] > 0 && Set(heights).count == 1,
                       "Forecast length moved the usage cards at width \(width): \(heights)")
        }
        @MainActor func chartHeight(_ intervals: [CombinedUsage.Interval]) -> CGFloat {
            let chart = SevenDayBarChart(intervals: intervals, tint: .blue, barWidth: nil,
                                         showDayLabels: true, interactive: true)
            return NSHostingView(rootView: chart.frame(width: 300)).fittingSize.height
        }
        try expect(chartHeight([]) == chartHeight(CombinedUsage.Interval.week(nil, endingAt: now)),
                   "Missing data moved the seven-day chart footer")
    }

    @MainActor static func handoffLayout() throws {
        @MainActor func height(_ width: CGFloat, name: String = "Concertino", status: String = "Connected",
                               auto: Bool? = false) -> CGFloat {
            let row = HandoffProjectRow(label: name, path: "/Projects/Concertino", status: status,
                                        ready: status == "Connected", automatic: auto.map { .constant($0) }, open: {})
                .environment(\.appLanguage, .english)
                .frame(width: width)
            return NSHostingView(rootView: row).fittingSize.height
        }
        let single = height(480, name: "JP", auto: nil)
        try expect(single > 0 && single <= 32 && height(310) == single && height(310, auto: true) == single,
                   "A regular project, status and Auto switch should fit in one row")
        try expect(height(210) > single && height(310, name: "/Projects/Research and Planning/Concertino") > single,
                   "Narrow cards and duplicate project paths need room for a separate status line")
        try expect(height(210, status: "Codex · Hook trust verification required") > height(210),
                   "Long status messages should wrap without clipping")
        for lang in AppLanguage.allCases {
            let row = HandoffProjectRow(label: "A very long project name that should wrap",
                                        path: "/Projects/Review", status: lang.text("Hook trust verification required"),
                                        ready: false, automatic: .constant(false), compact: true, open: {})
                .environment(\.appLanguage, lang).frame(width: 300)
            let measured = NSHostingView(rootView: row).fittingSize.height
            try expect(measured + LiveLoopsCard.compactSpacing + LiveLoopsCard.compactRowHeight <= OverviewDisclosure.previewHeight,
                       "The project and handoff do not fit in the paired preview for \(lang)")
        }
    }

    static func dashboardStates() throws {
        let first = Project(path: "/first", agents: [.codex], sessions: [])
        let shared = Project(path: "/shared", agents: [.codex, .antigravity], sessions: [])
        func setup(_ connection: DesktopProjectConnection?, _ link: ProjectLinkStatus? = nil) -> HandoffSetup {
            var connections: [String: DesktopProjectConnection] = [first.path: .missing, "/removed": .connected("old")]
            connections[shared.path] = connection
            var links: [String: ProjectLinkStatus] = ["/removed": .connected]
            links[shared.path] = link
            return HandoffSetup(projects: [first, shared], connections: connections, links: links)
        }
        try expect(setup(nil) == .checking && setup(.missing) == .needsSharedFolder,
                   "Removed projects and folders without the other agent cannot be handoff targets")
        try expect(setup(.available("project")) == .project(path: shared.path, reason: "Connect a project"),
                   "The connection action must open the eligible project")
        try expect(setup(.connected("project"), .hookIssue(.needsTrust)) ==
                   .project(path: shared.path, reason: "Trust required", agent: .codex),
                   "A project awaiting hook approval must explain which agent needs trust")
        try expect(setup(.offline("project"), .connected) ==
                   .project(path: shared.path, reason: "Offline", agent: .antigravity),
                   "Old MCP state cannot mask a disconnected desktop project")
        try expect(setup(.connected("project"), .connected) == .ready, "A fully connected project should be usable")

        let measured = VPSRouteReading(name: "one", kind: "AnyTLS", port: 9443, downloads: [], uploads: [9], attempts: 4)
        let failed = VPSRouteReading(name: "two", kind: "VLESS", port: 443, downloads: [], uploads: [], attempts: 4)
        var run = VPSSample(id: Date(), pingLoss: 100, tcpMilliseconds: [], downloadMbps: nil, uploadMbps: nil,
                            transferIssue: nil, routes: [measured, failed])
        try expect(VPSTestSummary(run) == .byDirection(download: 0, upload: 1, total: 2),
                   "A measured upload must count even if ICMP and the other route time out")
        run.routeLookupIncomplete = true
        try expect(VPSTestSummary(run) == .partial(measured: 1),
                   "An incomplete route list must not imply a known total")
        run.routeLookupIncomplete = nil
        var both = measured
        both.downloads = [11]
        run.routes = [both, failed]
        try expect(VPSTestSummary(run) == .routes(measured: 1, total: 2),
                   "Symmetric route results should keep their compact summary")
        var downloadOnly = both
        downloadOnly.uploads = []
        run.routes = [both, downloadOnly]
        try expect(VPSTestSummary(run)?.display(in: .english).fallback == "Download 2/2 · Upload 1/2"
                   && run.measuredPingLoss == 100,
                   "A missing upload must not look like two fully measured routes")
        run.routes = [measured, downloadOnly]
        try expect(VPSTestSummary(run) == .byDirection(download: 1, upload: 1, total: 2),
                   "Opposite one-way successes must not be combined into two successful routes")
        let ssh = VPSSample(id: Date(), pingLoss: 100, tcpMilliseconds: [], downloadMbps: [22], uploadMbps: [], transferIssue: nil)
        try expect(VPSTestSummary(ssh) == .byDirection(download: 1, upload: 0, total: 1),
                   "A failed SSH upload must remain distinct from an older download-only log")
        run.routes = [failed]
        try expect(VPSTestSummary(run) == .noSpeeds, "No transfer data is distinct from missing routes")
        run.routes = nil
        try expect(VPSTestSummary(run) == .pingLoss(100), "A historical ping-only reading must retain its label")
        run.routeLookupFailed = true
        try expect(VPSTestSummary(run) == .noRoutes && VPSTestSummary(nil) == nil,
                   "Missing configuration must be distinct from an untested VPS")
    }

    static func forecasts() throws {
        let now = Date(timeIntervalSince1970: 1_797_000_000)
        func stale(_ minutes: Int, age: Double, cached: Bool = false) -> Bool {
            Quota(minutes: minutes, usedPercent: 15, resets: now.addingTimeInterval(3600), observed: now)
                .isLastKnown(at: now.addingTimeInterval(age), cached: cached)
        }
        try expect(!stale(300, age: 900) && stale(300, age: 901) && !stale(10080, age: 1800)
                   && stale(10080, age: 3601) && stale(10080, age: 0, cached: true) && stale(300, age: -1),
                   "Each quota window must independently mark stale, cached and future readings")
        func forecast(_ used: Double, remaining: Double, minutes: Int = 300, age: Double = 0,
                      cached: Bool = false) -> QuotaForecast {
            let q = Quota(minutes: minutes, usedPercent: used, resets: now.addingTimeInterval(remaining), observed: now)
            return QuotaForecast(q, at: now.addingTimeInterval(age), cached: cached)
        }
        let fast = forecast(30, remaining: 4 * 3600)
        guard case let .projection(hourly) = fast else { throw AppCheckFailure("Missing hourly projection") }
        try expect(hourly.pace == "Fast pace" && hourly.depletion == now.addingTimeInterval(8400)
                   && hourly.average == 30 && hourly.sustainable == 17.5,
                   "30% in the first hour must project two hours and 20 minutes left with a 17.5%/h budget")
        try expect(fast == forecast(30, remaining: 4 * 3600, age: 600),
                   "Time alone changed the pace of an unchanged observation")
        guard case let .projection(weekly) = forecast(20, remaining: 3 * 86400, minutes: 10080),
              case let .projection(balanced) = forecast(40, remaining: 3 * 3600) else {
            throw AppCheckFailure("Missing weekly or balanced projection")
        }
        try expect(weekly.pace == "Plenty left" && weekly.depletion == nil && weekly.remainingAtReset == 65
                   && weekly.average == 5 && abs(weekly.sustainable - 80 / 3.0) < 0.0001,
                   "Weekly budgets use days and must not project past a reset")
        try expect(balanced.pace == "On pace" && balanced.depletion == nil && balanced.remainingAtReset == 0,
                   "Depleting exactly at reset is on pace")
        try expect(forecast(30, remaining: 4 * 3600, cached: true) == .refresh
                   && forecast(30, remaining: 4 * 3600, age: 2 * 3600) == .refresh
                   && forecast(30, remaining: 0) == .refresh
                   && forecast(30, remaining: 4 * 3600, age: -1) == .refresh
                   && forecast(30, remaining: 6 * 3600) == .refresh
                   && forecast(99, remaining: 4 * 3600, age: 120) == .refresh
                   && forecast(30, remaining: 300, minutes: 120) == .refresh,
                   "Stale, cached, expired, unsupported and past predictions must never imply live usage")
        try expect(forecast(0, remaining: 3600) == .unused && forecast(100, remaining: 3599) == .exhausted
                   && QuotaForecast(Quota(minutes: 300, usedPercent: 2, resets: nil, observed: now),
                                    at: now, cached: false) == .refresh, "Quota boundaries and missing reset")
        let weeklyRemaining = 7.0 * 86400 - 4 * 3600
        guard case let .early(hourBudget, hourGate) = forecast(2, remaining: 17900),
              case let .early(dayBudget, weekGate) = forecast(24, remaining: weeklyRemaining, minutes: 10080) else {
            throw AppCheckFailure("A budget should be available before there is a reliable consumption trend")
        }
        try expect(hourGate == now.addingTimeInterval(800) && abs(hourBudget - 98 * 3600 / 17900.0) < 0.0001
                   && weekGate == now.addingTimeInterval(4 * 3600 + 24 * 60)
                   && abs(dayBudget - 76 * 86400 / weeklyRemaining) < 0.0001, "Budget and 5% threshold must use the same window")
        for minutes in [300, 10080] {
            let boundary = Double(minutes) * 60 * 0.95
            let before = forecast(10, remaining: boundary + 1, minutes: minutes)
            guard case .early = before, case .projection = forecast(10, remaining: boundary, minutes: minutes) else {
                throw AppCheckFailure("Forecast must start with a reading at the exact 5% boundary")
            }
            try expect(before == forecast(10, remaining: boundary + 1, minutes: minutes, age: 90)
                       && forecast(10, remaining: boundary + 1, minutes: minutes, cached: true) == .refresh,
                       "Waiting alone cannot turn an early sample into a trend or revive a stale budget")
        }
    }

    @MainActor static func activityColors() throws {
        var environment = EnvironmentValues()
        environment.colorScheme = .dark
        try expect(Color.black.chartTint(in: environment).resolve(in: environment).chartLuminance >= 0.299 &&
                   Color.white.chartTint(in: environment) == Color.white, "Lift dark marks without changing bright colors")
        environment.colorScheme = .light
        try expect(Color.black.chartTint(in: environment) == Color.black, "Keep the original swatch in light mode")
        try expect(ProfileAccent.Target.allCases == [.combinedActivity, .agent(.codex), .agent(.antigravity)],
                   "Settings should show combined activity first, followed by the agents in sidebar order")
        let suite = "io.github.idealstarry.concertino.tests.colors." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var codex = ProfileAccent(), antigravity = ProfileAccent()
        codex.select(.purple)
        antigravity.setCustom(0xE77531)
        codex.save(for: .codex, in: defaults)
        antigravity.save(for: .antigravity, in: defaults)
        let store = AppStore(defaults: defaults)
        try expect(store.combinedActivityColor == AppPalette.iris &&
                   store.profileAccent(for: .combinedActivity).preset == .indigo,
                   "Preserve the adaptive combined grid color on upgrade")
        var combined = store.profileAccent(for: .combinedActivity)
        combined.setCustom(0x018673)
        store.setProfileAccent(combined, for: .combinedActivity)
        try expect(store.combinedActivityColor == Color(profileRGB: 0x018673),
                   "The combined grid must immediately reflect a custom color")
        combined.select(.pink)
        store.setProfileAccent(combined, for: .combinedActivity)
        let reopened = AppStore(defaults: defaults)
        try expect(reopened.profileAccent(for: .agent(.codex)) == codex &&
                   reopened.profileAccent(for: .agent(.antigravity)) == antigravity &&
                   reopened.profileAccent(for: .combinedActivity) == combined,
                   "Reopening must keep all three color preferences independent")
        var restored = reopened.profileAccent(for: .combinedActivity)
        restored.select(.custom)
        try expect(restored.rgb == 0x018673, "The combined grid remembers its previous custom choice")
        defaults.set(Data("invalid".utf8), forKey: "profileAccent.combinedActivity")
        try expect(ProfileAccent.load(for: .combinedActivity, from: defaults).preset == .indigo,
                   "Invalid combined color data must fall back to indigo")
    }

    static func combinedUsage() throws {
        let now = Date()
        var library = Library(refreshed: now)
        var a = Profile(), b = Profile()
        try expect(CombinedUsage(library).dollars == nil, "Missing indexes must not imply $0")
        a.available = true
        b.available = true
        library.profiles = [.codex: a, .antigravity: b]
        try expect(CombinedUsage(library).dollars == 0, "A verified empty week has no cost")
        let event = UsageEvent(date: now, tokens: 80_000, requestID: "a", inputTokens: 40_000,
                               cachedTokens: 30_000, outputTokens: 10_000, model: "gpt-6.2-sol")
        let unknown = UsageEvent(date: now, tokens: 100, requestID: "b")
        b.events = [unknown]
        b.apiEstimate.add(unknown)
        library.profiles[.antigravity] = b
        try expect(CombinedUsage(library).dollars == nil, "Unknown cost mixed with an empty agent must not become $0")
        a.events = [event]
        a.apiEstimate.add(event)
        library.profiles[.codex] = a
        let mixed = CombinedUsage(library)
        try expect(mixed.today.count == 80_100 && mixed.week.count == 80_100 && mixed.partial
                   && mixed.entries.first(where: { $0.id == .antigravity })?.estimate?.unpricedTokens == 100
                   && abs((mixed.dollars ?? 0) - 0.183) < 0.000_001,
                   "Totals must include both agents while pricing includes only covered events")
        library.profiles.removeValue(forKey: .antigravity)
        let missing = CombinedUsage(library)
        try expect(missing.partial && missing.week.lowerBound && missing.today.lowerBound,
                   "An absent agent must mark aggregate readings as lower bounds")
        try expect(CombinedUsage.usd(0.00005) == "<$0.01" && CombinedUsage.usd(nil) == "—",
                   "Missing and tiny charges need distinct display values")
    }
}
