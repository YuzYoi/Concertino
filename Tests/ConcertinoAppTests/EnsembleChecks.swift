import AppKit
@testable import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

@MainActor enum EnsembleChecks {
    static let path = "/tmp/ConcertinoEnsemble"
    static let pid = UUID().uuidString.lowercased()

    static func session(_ agent: Agent) -> Session {
        Session(agent: agent, uuid: UUID().uuidString.lowercased(), title: "Design",
                roots: [path], updated: Date(), archived: false, isChild: false,
                isSideChat: false, projectID: agent == .antigravity ? pid : nil,
                sourceFile: URL(fileURLWithPath: path), antigravityOrigin: agent == .antigravity ? .desktop : nil,
                codexDirectory: agent == .codex ? path : nil)
    }

    static func run() async throws {
        try capacity()
        try calibrationProgress()
        try periodEstimate()
        try pairedWindows()
        try geminiRefresh()
        try rollingPeak()
        try concurrentCodexReadings()
        try independentInstallations()
        try representativeUsage()
        try workloadCalibration()
        try allocationModes()
        try modelSummaries()
        try modelBalances()
        try await effortChoices()
        try display()
        try planning()
        try await command()
        try chatConfirmation()
        try await unavailableConfirmation()
        try await dispatch()
        try await safeguards()
    }

    private static func capacity() throws {
        let t = Date(timeIntervalSinceReferenceDate: 790_000_000)
        let reset = t.addingTimeInterval(10_000)
        let now = t.addingTimeInterval(300)
        func quota(_ agent: Agent, _ step: Int, minutes: Int = 300, change: Double? = nil, end: Date? = nil) -> Quota {
            Quota(minutes: minutes, usedPercent: change ?? Double((agent == .codex ? 74 : 0) + step * 2),
                  resets: end ?? reset, observed: t.addingTimeInterval(Double(step * 60)),
                  group: agent == .codex ? "" : "Gemini", source: agent.name)
        }
        let suite = "EnsembleCalibration." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var calibration = EnsembleCalibration(defaults: defaults, now: now), readings: [Agent: EnsembleBudget] = [:]
        for agent in Agent.allCases {
            var library = Library(refreshed: now), profile = Profile()
            profile.available = true
            profile.events = (1...3).map { index in
                UsageEvent(date: t.addingTimeInterval(Double(index * 60)), tokens: agent == .codex ? 240_000 : 16_000,
                           requestID: nil, model: agent == .codex ? "gpt" : "gemini-4")
            }
            library.profiles[agent] = profile
            for i in 0...3 {
                let q = quota(agent, i)
                var stale = library
                stale.refreshed = q.observed.addingTimeInterval(-1)
                calibration.record([q], for: agent, in: stale, at: now)
                let before = calibration.budget([q], for: agent, cached: false, at: now)
                try expect(before.tokens == nil, "Wait for the index to cover the whole interval")
                calibration.record([q, q], for: agent, in: library, at: now)
                let progress = calibration.budget([q], for: agent, cached: false, at: now)
                try expect(progress.stillNeeded == 3 - i && progress.windowMinutes == 300,
                           "Show how many complete readings remain for this quota window")
                try expect(progress.minutesToEstimate == ((1...2).contains(i) ? 3 - i : nil),
                           "Only an active, measurable pace can supply an estimate time")
            }
            let latest = quota(agent, 3)
            var value = calibration.budget([latest], for: agent, cached: false, at: now)
            try expect(value.samples == 3, "Repeated reports must not create samples")
            var reopened = EnsembleCalibration(defaults: defaults, now: now)
            try expect(reopened.budget([latest], for: agent, cached: false, at: now).tokens == nil,
                       "A saved local rate must never act as a current quota reading")
            reopened.record([latest], for: agent, in: library, at: now)
            try expect(reopened.budget([latest], for: agent, cached: false, at: now) == value,
                       "Reopen calibration with a matching fresh reading and covered profile")
            let drift = quota(agent, 4, change: latest.usedPercent, end: reset.addingTimeInterval(2))
            let drifted = calibration.budget([drift], for: agent, cached: false, at: now)
            try expect(drifted.tokens == value.tokens && value.tokens != nil, "Ignore clock jitter in the same quota window")
            let unconfirmed = quota(agent, 4, change: latest.usedPercent - 1)
            try expect(calibration.budget([unconfirmed], for: agent, cached: false, at: now).tokens == nil,
                       "Do not use a pre-reset rate when the observed percentage goes backwards")
            if agent == .antigravity {
                let next = quota(agent, 4, change: 0, end: now.addingTimeInterval(18_000))
                calibration.record([next], for: agent, in: library, at: now)
                value = calibration.budget([next], for: agent, cached: false, at: now)
            }
            readings[agent] = value
            try expect(calibration.budget([latest], for: agent, cached: true, at: now).percent == nil,
                       "Never use a restored quota for routing")
            try expect(calibration.budget([latest], for: agent, cached: false, at: now.addingTimeInterval(950)).tokens == nil,
                       "Stale intervals are not current capacity")
        }
        try expect(readings[.codex]?.tokens == 2_400_000 && readings[.codex]?.percent == 20 &&
                   readings[.antigravity]?.tokens == 800_000 && readings[.antigravity]?.percent == 100,
                   "Compare estimated units across providers, not percentages")
        let partial = [quota(.codex, 3), quota(.codex, 3, minutes: 10_080)]
        try expect(calibration.budget(partial, for: .codex, cached: false, at: now).tokens == nil,
                   "An uncalibrated weekly window prevents a confident cross-provider comparison")
        let encoded = defaults.data(forKey: EnsembleCalibration.historyKey)!
        let payload = String(decoding: encoded, as: UTF8.self)
        try expect(!payload.contains("Gemini") && !payload.contains("Codex") && !payload.contains("usedPercent"),
                   "Calibration history stores rates without provider details or account percentages")
        _ = EnsembleCalibration(defaults: defaults, now: now.addingTimeInterval(8 * 86_400))
        try expect(defaults.data(forKey: EnsembleCalibration.historyKey) == nil,
                   "Expired readings should be removed from disk when reopened")
        var ag = Profile()
        ag.available = true
        for i in 1...3 {
            let stamp = t.addingTimeInterval(Double(i * 60))
            ag.events.append(UsageEvent(date: stamp, tokens: 9000, requestID: nil, model: "gemini-4"))
            ag.events.append(UsageEvent(date: stamp, tokens: 2000, requestID: nil, model: "claude-opus"))
        }
        var snapshot = Library(refreshed: now)
        snapshot.profiles[.antigravity] = ag
        var claude = EnsembleCalibration()
        let reports = (0...3).map { step in
            Quota(minutes: 300, usedPercent: Double(step * 2), resets: reset,
                  observed: t.addingTimeInterval(Double(step * 60)), group: "Claude", source: "Antigravity.app")
        }
        for q in reports { claude.record([q], for: .antigravity, in: snapshot, at: now) }
        let remaining = claude.budget([reports.last!], for: .antigravity, cached: false, at: now)
        try expect(remaining.tokens == 94_000, "A Claude model must not spend Gemini's token budget")
        var rules = EnsembleRules()
        var assigned = rules.assignments(readings)
        try expect(assigned[.worker] == .codex && assigned[.qc] == .codex &&
                   assigned[.planner] == .antigravity && assigned[.designer] == .antigravity, "Assign by capacity")
        readings[.codex]?.tokens = 120_000
        assigned = rules.assignments(readings)
        try expect(assigned[.worker] == .antigravity && assigned[.designer] == .codex &&
                   assigned[.composer] == .antigravity, "A fixed Composer survives capacity changes")
        rules.useCapacity = false
        rules[.qc] = .crossCheck
        rules[.planner] = .followDesigner
        assigned = rules.assignments(readings, designer: .codex)
        try expect(assigned[.worker] == .codex && assigned[.qc] == .antigravity &&
                   assigned[.planner] == .codex, "The role preset uses the actual lead and worker")
        readings[.antigravity] = EnsembleBudget(percent: 0, tokens: 0)
        try expect(rules.assignments(readings)[.composer] == .codex, "Depletion overrides a preferred client")
        readings[.codex] = .init()
        try expect(rules.assignments(readings)[.composer] == .antigravity, "Unknown is not confirmed spare capacity")
    }

    private static func calibrationProgress() throws {
        let t = Date(timeIntervalSinceReferenceDate: 790_000_000)
        let reset = t.addingTimeInterval(10_000)
        let now = t.addingTimeInterval(420)
        func report(_ i: Int, _ used: Double, minutes: Int = 300) -> Quota {
            Quota(minutes: minutes, usedPercent: used, resets: reset,
                  observed: t.addingTimeInterval(Double(i * 60)), group: "Gemini", source: "Antigravity CLI")
        }
        var profile = Profile()
        profile.available = true
        profile.events = (1...6).map { i in
            UsageEvent(date: t.addingTimeInterval(Double(i * 60)), tokens: i == 2 ? 1_200 : 1_000,
                       requestID: nil, model: "gemini-4-neon")
        }
        var library = Library(refreshed: now)
        library.profiles[.antigravity] = profile
        var calibration = EnsembleCalibration()
        func budget(_ readings: [Quota]) -> EnsembleBudget {
            calibration.budget(readings, for: .antigravity, cached: false, at: now)
        }
        for i in 0...2 {
            calibration.record([report(i, 0.25 + Double(i))], for: .antigravity, in: library, at: now)
        }
        let early = budget([report(2, 2.25)])
        try expect(early.displayTokens == 107_525 && early.tokens == nil && early.samples == 2 &&
                   EnsembleRules().allocation(in: [.codex: .init(tokens: 100), .antigravity: early]) == .moreTokens(.antigravity),
                   "Two consistent observations guide assignments without becoming a measured balance")
        var twoWindows = calibration
        for i in 0...2 {
            let weekly = report(i, 30.25 + Double(i), minutes: 10_080)
            twoWindows.record([weekly], for: .antigravity, in: library, at: now)
        }
        let tight = twoWindows.budget([report(2, 2.25), report(2, 32.25, minutes: 10_080)],
                                      for: .antigravity, cached: false, at: now)
        try expect(tight.windowMinutes == 10_080 && tight.percent == 67.75 &&
                   tight.displayTokens == 74_525 && tight.tokens == nil && tight.projection?.tokens == tight.displayTokens,
                   "Use the tightest window for both display and comparison")
        let rebound = report(3, 1.75)
        calibration.record([rebound], for: .antigravity, in: library, at: now)
        try expect(budget([rebound]).samples == 2 && budget([rebound]).reason == .recovering &&
                   budget([rebound]).minutesToEstimate == nil, "A small recovery cuts the interval, not the measured history")
        let current = report(4, 2.75)
        let week = report(4, 50, minutes: 10_080)
        calibration.record([current, week], for: .antigravity, in: library, at: now)
        try expect(budget([current]).tokens == 97_250, "Ignore tokens from the recovered interval")
        var incomplete = library
        incomplete.profiles[.antigravity]?.events = []
        var disconnected = calibration
        let skipped = report(5, 3.75)
        disconnected.record([skipped], for: .antigravity, in: incomplete, at: now)
        let missing = disconnected.budget([skipped], for: .antigravity, cached: false, at: now)
        try expect(missing.reason == .missingUsage && missing.tokens == nil && missing.percent == 96.25,
                   "Keep the provider percentage but withhold token estimates after unmatched consumption")
        let both = budget([current, week])
        try expect(both.tokens == nil && both.displayTokens == nil && both.percent == 50 && both.samples == 0 &&
                   both.pendingWindow == 10_080, "Every window must support the estimate, even if the other window is ready")
        let resetBack = report(5, 0)
        calibration.record([resetBack], for: .antigravity, in: library, at: now)
        try expect(budget([resetBack]).samples == 0, "A large same-window correction still invalidates history")
        try expect(budget([]).reason == .unavailable &&
                   calibration.budget([current], for: .antigravity, cached: true, at: now).reason == .stale &&
                   calibration.budget([current], for: .antigravity, cached: false, at: reset).reason == .expired,
                   "Distinguish missing, cached and expired quota from calibration progress")

        // The index is always one provider report behind. Don't starve the previous reading.
        var delayed = EnsembleCalibration()
        for i in 0...4 {
            library.refreshed = t.addingTimeInterval(Double(i * 60 - 1))
            delayed.record([report(i, Double(i * 2))], for: .antigravity, in: library, at: now)
        }
        try expect(delayed.budget([report(3, 6)], for: .antigravity, cached: false, at: now).samples == 3,
                   "Consume the covered observation before replacing it")

        func codex(_ i: Int) -> Quota {
            var q = Quota(minutes: 300, usedPercent: Double(i * 2), resets: reset, observed: t.addingTimeInterval(Double(i * 60)))
            q.planName = "Plus"
            return q
        }
        profile.events = profile.events.map { UsageEvent(date: $0.date, tokens: $0.tokens, requestID: nil, model: "gpt-6.1-sol") }
        profile.quotaChanges = [codex(2), codex(0), codex(1), codex(2)]
        library.refreshed = now
        library.profiles[.codex] = profile
        var cold = EnsembleCalibration()
        cold.record([codex(3)], for: .codex, in: library, at: now)
        let estimate = cold.budget([codex(3)], for: .codex, cached: false, at: now)
        try expect(estimate.samples == 3 && estimate.tokens == 47_000, "Seed from matching, dated Codex changes only once")
        var otherPlan = codex(3)
        otherPlan.planName = "Team"
        cold.record([otherPlan], for: .codex, in: library, at: now)
        try expect(cold.budget([otherPlan], for: .codex, cached: false, at: now).samples == 0,
                   "Do not transfer locally observed rates to a different plan")
    }

    private static func pairedWindows() throws {
        let now = Date(timeIntervalSinceReferenceDate: 790_000_000)
        let suite = "PairedCapacity." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        func quota(_ minutes: Int, _ used: Double, _ step: Int = 4, group: String = "Gemini",
                   reset: Double = 600) -> Quota {
            Quota(minutes: minutes, usedPercent: used, resets: now.addingTimeInterval(reset),
                  observed: now.addingTimeInterval(Double(step - 4) * 60), group: group, source: "Antigravity CLI")
        }
        var profile = Profile()
        profile.available = true
        // Weekly readings span two bursts each. The short-window token rate
        // alone varies too much, but both pairs measure 2 / 10 of capacity.
        profile.events = [100, 1900, 100, 1900].enumerated().map { index, tokens in
            UsageEvent(date: now.addingTimeInterval(Double(index - 3) * 60), tokens: tokens,
                       requestID: nil, model: "gemini")
        }
        var library = Library(refreshed: now)
        library.profiles[.antigravity] = profile
        func trained(_ steps: [Double], save: Bool = false, interrupt: Bool = false) -> EnsembleCalibration {
            var result = EnsembleCalibration(defaults: save ? defaults : nil, now: now)
            for (i, step) in steps.enumerated() {
                let short = quota(300, step, i, reset: interrupt && i == 1 ? 800 : 600)
                let week = quota(10_080, Double(30 + i), i)
                result.record([short, week], for: .antigravity, in: library, at: now)
            }
            return result
        }
        let steps: [Double] = [5, 10, 15, 20, 25]
        let measured = trained(steps, save: true)
        let short = quota(300, 25), week = quota(10_080, 34)
        let pair = [short, week]
        let value = measured.budget(pair, for: .antigravity, cached: false, at: now)
        let single = measured.budget([short], for: .antigravity, cached: false, at: now, pairedWith: pair)
        try expect(value.basedOnRatio && value.referenceTokens == 15_000 && value.percent == 75 &&
                   value.windowMinutes == 300 && value.tokens == nil && single.displayTokens == value.displayTokens,
                   "Apply the observed capacity ratio to the full window before applying its remaining percent")
        let shared = try JSONDecoder().decode(EnsembleBudget.self, from: JSONEncoder().encode(value))
        try expect(shared.displayTokens == nil && !shared.basedOnRatio &&
                   EnsembleRules().allocation(in: [.codex: .init(tokens: 10), .antigravity: shared]) == .moreTokens(.antigravity),
                   "A supported ratio can guide a comparison without sharing the calibration history")
        var otherPlan = week
        otherPlan.planName = "Team"
        for peers in [[], [otherPlan], [quota(10_080, 34, 3)], [quota(10_080, 34, group: "Claude")]] {
            let isolated = measured.budget([short], for: .antigravity, cached: false, at: now, pairedWith: peers)
            try expect(isolated.displayTokens == nil, "Only use a simultaneous report from the same pool and plan")
        }
        try expect(measured.budget(pair, for: .antigravity, cached: true, at: now).displayTokens == nil,
                   "A restored snapshot cannot drive the conversion")
        for (invalid, q) in [(trained(steps, interrupt: true), short),
                             (trained([5, 10, 15, 35, 55]), quota(300, 55))] {
            let result = invalid.budget([q], for: .antigravity, cached: false, at: now, pairedWith: [week])
            try expect(!result.basedOnRatio, "Do not learn a share across a reset or conflicting intervals")
        }
        // Mutating a copy would still write to the same defaults suite.
        var corrected = trained(steps)
        let later = now.addingTimeInterval(60)
        library.refreshed = later
        let rollback = [quota(300, 0, 5), quota(10_080, 34, 5)]
        corrected.record(rollback, for: .antigravity, in: library, at: later)
        try expect(corrected.budget([rollback[0]], for: .antigravity, cached: false, at: later,
                                    pairedWith: rollback).displayTokens == nil,
                   "A correction without a reset must invalidate a previous ratio")
        var changed = trained(steps)
        var switched = pair
        for index in switched.indices { switched[index].planName = "Team" }
        changed.record(switched, for: .antigravity, in: library, at: now)
        try expect(changed.budget(switched, for: .antigravity, cached: false, at: now).displayTokens == nil,
                   "Do not carry a measured share to a new plan")
        var reopened = EnsembleCalibration(defaults: defaults, now: now)
        let full = [quota(300, 0, reset: 1_800), quota(10_080, 0, reset: 60_000)]
        library.refreshed = now.addingTimeInterval(-1)
        reopened.record(full, for: .antigravity, in: library, at: now)
        let live = reopened.budget(full, for: .antigravity, cached: false, at: now)
        try expect(live.referenceTokens == 20_000 && live.tokens == nil && live.basedOnRatio && live.projection == nil,
                   "A live full window can reuse matching rates while the local index catches up")
        let unknown = EnsembleCalibration().budget(full, for: .antigravity, cached: false, at: now)
        try expect(unknown.displayTokens == nil && AppLanguage.english.estimateLabel(unknown) == "No usage yet",
                   "Full percentages alone do not reveal capacity or imply an ongoing scan")
        // Historical rate-only samples can be matched by BOTH timestamps.
        // Three short observations, two weekly, one common interval.
        var legacy = EnsembleCalibration()
        library.refreshed = now
        profile.events = [1000, 3000, 250, 1000].enumerated().map { index, tokens in
            UsageEvent(date: now.addingTimeInterval(Double(index - 3) * 60), tokens: tokens,
                       requestID: nil, model: "gemini")
        }
        library.profiles[.antigravity] = profile
        for i in 1...4 {
            legacy.record([quota(300, steps[i], i)], for: .antigravity, in: library, at: now)
        }
        for q in [quota(10_080, 30, 0, reset: 120), quota(10_080, 32, 1, reset: 120),
                  quota(10_080, 32, 3), week] {
            legacy.record([q], for: .antigravity, in: library, at: now)
        }
        let matched = legacy.budget([short], for: .antigravity, cached: false, at: now, pairedWith: pair)
        try expect(!matched.basedOnRatio && matched.displayTokens == nil && matched.tokens == nil,
                   "A single paired interval is not independent of either rate median")
        let remaining = legacy.budget(pair, for: .antigravity, cached: false, at: now)
        try expect(remaining.windowMinutes == 10_080 && remaining.referenceTokens == 33_000 &&
                   !remaining.basedOnRatio && remaining.tokens == nil,
                   "Keep the independently measured weekly reference scoped to its own window")
    }

    private static func geminiRefresh() throws {
        func time(_ seconds: Int) -> Date { Date(timeIntervalSinceReferenceDate: Double(790_000_000 + seconds)) }
        func pair(_ t: Int, week: Double? = nil, reset: Int = 604_800,
                  source: String = "Antigravity CLI", group: String = "Gemini") -> [Quota] {
            let step = Double(min(6, t / 60))
            return [
                Quota(minutes: 300, usedPercent: t < 420 ? 5 + 5 * step : 0, resets: time(t < 420 ? 420 : 18_420),
                      observed: time(t), group: group, source: source),
                Quota(minutes: 10_080, usedPercent: week ?? (30 + step), resets: time(reset),
                      observed: time(t), group: group, source: source)
            ]
        }
        var profile = Profile(), library = Library(), calibration = EnsembleCalibration()
        profile.available = true
        profile.events = [1, 100, 1900, 100, 1900, 100, 9900].enumerated().flatMap { i, tokens in
            let date = time(i == 0 ? -1 : i * 60)
            return [UsageEvent(date: date, tokens: tokens, requestID: nil, model: "gemini"),
                    UsageEvent(date: date, tokens: 2 * tokens, requestID: nil, model: "claude")]
        }
        library.profiles[.antigravity] = profile
        // After the short reset, only the weekly period and the measured ratio support a number.
        for t in stride(from: 0, through: 420, by: 60) {
            library.refreshed = time(t)
            calibration.record(pair(t, group: "Claude") + pair(t), for: .antigravity, in: library, at: time(t))
        }
        let original = calibration.budget(pair(420), for: .antigravity, cached: false, at: time(420))
        try expect(original.displayTokens == 7778 && original.basedOnRatio, "Start with a supported paired reference")
        let claude = pair(420, group: "Claude")
        let separate = calibration.budget(claude, for: .antigravity, cached: false, at: time(420))
        let mismatched = calibration.budget([pair(420)[0]], for: .antigravity, cached: false, at: time(420), pairedWith: claude)
        try expect(separate.displayTokens == 15_556 && mismatched.displayTokens == nil,
                   "Distinct pools observed simultaneously cannot share usage or supply each other's weekly reference")
        var absent = calibration
        absent.record(pair(450), for: .antigravity, in: Library(refreshed: time(449)), at: time(450))
        try expect(absent.budget(pair(450), for: .antigravity, cached: false, at: time(450)).displayTokens == nil,
                   "A missing profile cannot substantiate an old reference")
        var switched = pair(450)
        for i in switched.indices { switched[i].planName = "Team" }
        library.refreshed = time(449)
        var gap = library, incomplete = calibration
        gap.profiles[.antigravity]?.markIncompleteUsage(from: time(180), through: time(270))
        incomplete.record(pair(450), for: .antigravity, in: gap, at: time(450))
        try expect(incomplete.budget(pair(450), for: .antigravity, cached: false, at: time(450)).displayTokens == nil,
                   "A newly discovered gap invalidates the previous period reference")
        var interim = library, trailingGap = calibration
        interim.profiles[.antigravity]?.markIncompleteUsage(from: time(422), through: time(443))
        trailingGap.record(pair(450), for: .antigravity, in: interim, at: time(450))
        try expect(trailingGap.budget(pair(450), for: .antigravity, cached: false, at: time(450)).displayTokens == nil,
                   "An index gap after the last sample must prevent a carried estimate")
        trailingGap.record(pair(450), for: .antigravity, in: library, at: time(450))
        try expect(trailingGap.budget(pair(450), for: .antigravity, cached: false, at: time(450)).displayTokens == 7778,
                   "Restore a supported reference after the transient index gap is repaired")
        for rows in [switched, pair(450, source: "Other"), pair(450, reset: 605_000),
                     pair(450, week: 35.5), pair(450, week: 37), [pair(450)[0]]] {
            var changed = calibration
            changed.record(rows, for: .antigravity, in: library, at: time(450))
            for q in rows {
                try expect(changed.budget([q], for: .antigravity, cached: false, at: time(450), pairedWith: rows).displayTokens == nil,
                           "Never carry a reference across a different account, period, spend or missing peer")
            }
        }
        for t in [450, 480] {
            let rows = pair(t)
            for lag in [1, 0] {
                library.refreshed = time(t - lag)
                calibration.record(rows, for: .antigravity, in: library, at: time(t))
                let values = [[rows[0]], [rows[1]], rows].map {
                    calibration.budget($0, for: .antigravity, cached: false, at: time(t), pairedWith: rows)
                }
                try expect(values.map(\.displayTokens) == [7778, 24_889, 7778] && values.allSatisfy { $0.tokens == nil },
                           "Equivalent Gemini readings must keep both references while the index catches up")
                if lag > 0 {
                    try expect(values.allSatisfy { $0.projection == nil },
                               "Holding a previous display value cannot authorize automatic allocation")
                }
            }
        }
        try expect(calibration.budget(pair(480), for: .antigravity, cached: false, at: time(4100)).displayTokens == nil,
                   "Stale quota must not keep the previous display")
    }

    private static func rollingPeak() throws {
        func time(_ seconds: Int) -> Date { Date(timeIntervalSinceReferenceDate: Double(790_000_000 + seconds)) }
        func short(_ i: Int) -> Quota {
            Quota(minutes: 300, usedPercent: Double(i) + 0.25, resets: time(18_000), observed: time(i * 60),
                  group: "Gemini", source: "Antigravity CLI")
        }
        var profile = Profile(), library = Library()
        profile.available = true
        profile.events = [(-17_790, 11_900), (60, 100), (120, 100), (180, 100)].map {
            UsageEvent(date: time($0.0), tokens: $0.1, requestID: nil, model: "gemini")
        }
        // Only bursts in the same (end - 5h, end] interval contradict the measured capacity.
        for gap in [10, 17_999, 18_000, 18_001] {
            var calibration = EnsembleCalibration()
            profile.quotaLeadIn = [UsageEvent(date: time(-17_790 - gap), tokens: 12_000, requestID: nil, model: "gemini")]
            library.profiles[.antigravity] = profile
            for t in [199, 205, 210] {
                library.refreshed = time(t)
                calibration.record((0...3).map(short), for: .antigravity, in: library, at: time(t))
                let value = calibration.budget([short(3)], for: .antigravity, cached: false, at: time(t))
                if gap < 18_000 {
                    try expect(value.displayTokens == nil && value.reason == .variable && value.projection == nil,
                               "Moving a scan boundary between two bursts must not validate a contradicted rate")
                } else {
                    try expect(value.tokens == 9675, "The open edge excludes a burst exactly five hours earlier")
                }
            }
        }
    }

    private static func representativeUsage() throws {
        let now = Date(timeIntervalSinceReferenceDate: 790_000_000)
        let suite = "CapacityVolume." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        func event(_ offset: Double, _ tokens: Int, cached: Int = 0, model: String = "gemini") -> UsageEvent {
            UsageEvent(date: now.addingTimeInterval(offset), tokens: tokens, requestID: nil,
                       inputTokens: tokens - cached, cachedTokens: cached, outputTokens: 0, model: model)
        }
        func week(_ offset: Double, _ used: Double, reset: Double = 86_400) -> Quota {
            Quota(minutes: 10_080, usedPercent: used, resets: now.addingTimeInterval(reset),
                  observed: now.addingTimeInterval(offset), group: "Gemini", source: "Antigravity CLI")
        }
        var profile = Profile()
        profile.available = true
        profile.events = [event(-120, 400_000), event(-60, 400_000), event(0, 400_000)]
        var library = Library(refreshed: now)
        library.profiles[.antigravity] = profile
        var calibration = EnsembleCalibration(defaults: defaults, now: now)
        for i in 0...3 {
            calibration.record([week(Double(i - 3) * 60, 0.25 + Double(i))],
                               for: .antigravity, in: library, at: now)
        }
        let full = week(0, 0, reset: 604_800)
        func replay(_ profile: Profile, lag: Double = 0) -> EnsembleBudget {
            var saved = EnsembleCalibration(defaults: defaults, now: now)
            var scan = Library(refreshed: now.addingTimeInterval(-lag))
            scan.profiles[.antigravity] = profile
            saved.record([full], for: .antigravity, in: scan, at: now)
            return saved.budget([full], for: .antigravity, cached: false, at: now)
        }
        var differentPool = profile
        differentPool.quotaLeadIn = [event(-600_000, 150_000_000, model: "claude")]
        try expect(replay(differentPool).tokens == 40_000_000, "A different pool cannot veto a measured rate")
        profile.quotaLeadIn = [event(-600_000, 150_000_000, cached: 140_000_000)]
        for lag in [0.0, 1.0] {
            let rejected = replay(profile, lag: lag)
            try expect(rejected.percent == 100 && rejected.displayTokens == nil && rejected.tokens == nil,
                       "A large cached day contradicts the tiny projection even before the newest report is indexed")
        }
        // A covered cycle can supply a reference even when the last three
        // rate samples were all small. Do not treat the prior peak as capacity.
        profile.events.insert(event(-40_000, 98_800_000, cached: 90_000_000), at: 0)
        library.profiles[.antigravity] = profile
        var covered = EnsembleCalibration(defaults: defaults, now: now)
        let half = week(0, 50)
        covered.record([half], for: .antigravity, in: library, at: now)
        let result = covered.budget([half], for: .antigravity, cached: false, at: now)
        try expect(result.referenceTokens == 100_000_000 && result.tokens == nil && result.basedOnPeriod,
                   "Use observed spend since reset, without converting a provisional result to dispatch capacity")
        var active = profile
        active.quotaLeadIn = [event(-600_000, 1)]
        active.events[0] = event(-40_000, 48_800_000, cached: 45_000_000)
        library.profiles[.antigravity] = active
        var spent = EnsembleCalibration(defaults: defaults, now: now)
        spent.record([half], for: .antigravity, in: library, at: now)
        let current = spent.budget([half], for: .antigravity, cached: false, at: now)
        try expect(current.referenceTokens == 50_000_000 && current.tokens == nil && current.basedOnPeriod,
                   "The current window alone has already exceeded the sampled full capacity")
        var gap = profile
        gap.markIncompleteUsage(from: now.addingTimeInterval(-50_000), through: now)
        library.profiles[.antigravity] = gap
        var incomplete = EnsembleCalibration(defaults: defaults, now: now)
        incomplete.record([half], for: .antigravity, in: library, at: now)
        try expect(incomplete.budget([half], for: .antigravity, cached: false, at: now).displayTokens == nil,
                   "Incomplete coverage cannot justify substituting a period projection")
    }

    private static func periodEstimate() throws {
        let now = Date(timeIntervalSinceReferenceDate: 790_000_000)
        let start = now.addingTimeInterval(-6 * 86_400 - 2_000)
        func event(_ seconds: Double, _ tokens: Int, _ model: String? = "gemini-4") -> UsageEvent {
            UsageEvent(date: start.addingTimeInterval(seconds), tokens: tokens, requestID: nil, model: model)
        }
        var profile = Profile()
        profile.available = true
        profile.quotaLeadIn = [event(-1, 60_000), event(0, 2_000)]
        profile.events = [event(4_000, 40_000, "claude-opus"), event(6_000, 1_000),
                          event(7_000, 50, nil), event(9_000, 1_000), event(900_000, 20_000)]
        let short = Quota(minutes: 300, usedPercent: 1, resets: now.addingTimeInterval(600),
                          observed: now, group: "Gemini", source: "Antigravity CLI")
        let week = Quota(minutes: 10_080, usedPercent: 25, resets: start.addingTimeInterval(604_800),
                         observed: now, group: "Gemini", source: "Antigravity CLI")
        func value(_ profile: Profile, _ readings: [Quota]) -> EnsembleBudget {
            var library = Library(refreshed: now)
            library.profiles[.antigravity] = profile
            var calibration = EnsembleCalibration()
            calibration.record(readings, for: .antigravity, in: library, at: now)
            return calibration.budget(readings, for: .antigravity, cached: false, at: now)
        }
        let weekly = value(profile, [week, short])
        try expect(weekly.percent == 75 && weekly.windowMinutes == 10_080 && weekly.displayTokens == 12_000 &&
                   weekly.basedOnPeriod && weekly.samples == 0 && weekly.tokens == nil,
                   "Show a single weekly reference using matched Gemini events including the partial eighth calendar day")
        let shared = try JSONDecoder().decode(EnsembleBudget.self, from: JSONEncoder().encode(weekly))
        try expect(shared.displayTokens == nil && !shared.basedOnPeriod &&
                   EnsembleRules().allocation(in: [.codex: .init(tokens: 10), .antigravity: weekly]) == .awaitingEstimates,
                   "A weekly projection cannot win when the short window is unknown")
        try expect(value(profile, [short]).displayTokens == nil, "Do not use a weekly estimate for the five-hour window")
        var library = Library(refreshed: now)
        library.profiles[.antigravity] = profile
        var history = EnsembleCalibration()
        history.record([week], for: .antigravity, in: library, at: now)
        var switched = week
        switched.planName = "New plan"
        history.record([switched], for: .antigravity, in: library, at: now)
        try expect(history.budget([switched], for: .antigravity, cached: false, at: now).displayTokens == nil,
                   "Do not reuse the period total after a plan change")
        var incomplete = profile
        incomplete.markIncompleteUsage(from: start, through: now)
        try expect(value(incomplete, [week]).displayTokens == nil, "Skip periods with known gaps")
        incomplete = profile
        incomplete.events.insert(event(4_500, 1_000, nil), at: 1)
        try expect(value(incomplete, [week]).displayTokens == nil, "Do not guess when model coverage is poor")
        incomplete = profile
        incomplete.quotaLeadIn = []
        try expect(value(incomplete, [week]).displayTokens == nil, "Never extrapolate a partially observed week")
    }

    private static func concurrentCodexReadings() throws {
        let now = Date(timeIntervalSinceReferenceDate: 790_000_000)
        func report(_ seconds: Double, _ used: Double, plan: String? = "Plus", drift: Double = 0) -> Quota {
            var q = Quota(minutes: 10_080, usedPercent: used, resets: now.addingTimeInterval(3600 + drift),
                          observed: now.addingTimeInterval(seconds))
            q.planName = plan
            return q
        }
        let live = report(0, 39)
        func replay(_ extra: Quota, gap: Bool = false, lag: Bool = false, last: Quota? = nil) -> EnsembleBudget {
            var profile = Profile()
            profile.available = true
            profile.quotaChanges = [report(-20, 40), extra, report(-600, 35), report(-1200, 30)]
            profile.events = [-900, -700, -300, -100].map {
                UsageEvent(date: now.addingTimeInterval(Double($0)), tokens: 2500, requestID: nil)
            }
            if gap { profile.markIncompleteUsage(from: now.addingTimeInterval(-900), through: now) }
            var library = Library(refreshed: now.addingTimeInterval(lag ? -1 : 0))
            library.profiles[.codex] = profile
            var calibration = EnsembleCalibration()
            let q = last ?? live
            calibration.record([q], for: .codex, in: library, at: now)
            return calibration.budget([q], for: .codex, cached: false, at: now)
        }
        let untyped = report(-500, 36, plan: nil)
        for lag in [false, true] {
            let value = replay(untyped, lag: lag)
            try expect(value.displayTokens == 61_000 && value.basedOnPeriod && value.tokens == nil &&
                       value.projection?.tokens == 61_000 && value.percent == 61,
                       "A delayed integer report cannot erase two matching spans or change the live percentage")
        }
        for other in [report(-500, 36, plan: "Team"), report(-500, 36, drift: 3600), report(-500, 14)] {
            try expect(replay(other).projection == nil, "Do not bridge other plans, resets or large counter reversals")
        }
        try expect(replay(untyped, gap: true).displayTokens == nil &&
                   replay(untyped, last: report(0, 10)).displayTokens == nil,
                   "Never project across incomplete usage or a reset-like correction")
    }

    private static func independentInstallations() throws {
        // Identical counters, plans and clocks. Only the local usage differs.
        let now = Date(timeIntervalSinceReferenceDate: 790_000_000)
        let rules = EnsembleRules()
        for larger in [Agent.codex, .antigravity] {
            let name = "LocalCapacity." + UUID().uuidString
            let defaults = UserDefaults(suiteName: name)!
            defer { defaults.removePersistentDomain(forName: name) }
            var calibration = EnsembleCalibration(defaults: defaults, now: now)
            var budgets = [Agent: EnsembleBudget]()
            try expect(EnsembleBalance.read(rules, defaults: defaults, now: now).isEmpty,
                       "No dispatch balance before this installation observes usage")
            for agent in Agent.allCases {
                let volume = agent == larger ? 80_000 : 20_000
                let dates = [-120, -60, 0].map { now.addingTimeInterval(Double($0)) }
                var library = Library(refreshed: now), profile = Profile()
                profile.available = true
                profile.events = dates.dropFirst().map {
                    UsageEvent(date: $0, tokens: volume, requestID: nil, model: agent == .codex ? "gpt" : "gemini-4")
                }
                library.profiles[agent] = profile
                for (i, time) in dates.enumerated() {
                    let q = Quota(minutes: 300, usedPercent: Double(46 + 2 * i),
                                  resets: now.addingTimeInterval(3600), observed: time,
                                  group: agent == .codex ? "" : "Gemini", source: agent.name)
                    calibration.record([q], for: agent, in: library, at: now)
                    let value = calibration.budget([q], for: agent, cached: false, at: now)
                    if i == 0 {
                        try expect(value.displayTokens == nil && value.projection == nil,
                                   "A percentage alone must not inherit another installation's capacity")
                    } else if i == 2 {
                        try expect(value.displayTokens == volume * 25 && value.projection?.tokens == volume * 25,
                                   "Learn the local tokens per point at the same 50 percent remaining")
                        budgets[agent] = value
                        EnsembleBalance.store(value, agent: agent, claude: false, readings: [q], defaults: defaults)
                    }
                }
            }
            let shared = EnsembleBalance.read(rules, defaults: defaults, now: now)
            try expect(rules.assignments(budgets)[.worker] == larger && rules.assignments(shared)[.worker] == larger,
                       "The app and MCP should reverse decisions when only the local usage is reversed")
        }
    }

    private static func allocationModes() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let bridge = EnsembleBridge(root: home)
        let project = EnsembleProject(Project(path: path, agents: Set(Agent.allCases), sessions: Agent.allCases.map(session)))
        let budgets: [Agent: EnsembleBudget] = [.codex: .init(percent: 90, tokens: 120_000),
                                               .antigravity: .init(percent: 20, tokens: 600_000)]
        var rules = EnsembleRules()
        for useCapacity in [false, true] {
            rules.useCapacity = useCapacity
            let worker: Agent = useCapacity ? .antigravity : .codex
            let planner: Agent = useCapacity ? .codex : .antigravity
            let request = try EnsembleRequest(project: project, designer: nil, rules: rules, budgets: budgets,
                                              goal: "Check assignment", confirm: true)
            try expect(request.assignments == [.designer: planner, .planner: planner, .worker: worker,
                                               .qc: worker, .composer: .antigravity],
                       "Native dispatch must use the selected mode and token estimates, never raw percentages")
            for agent in Agent.allCases {
                let caller = EnsembleCommand.Identity(client: agent, sessionID: session(agent).id, path: path, project: pid)
                let command = EnsembleCommand(identity: caller, goal: "Check assignment", request: UUID(),
                                              verified: true, created: Date())
                let ticket = try bridge.start(command, plan: steps, rules: rules, balances: budgets)
                try expect(ticket.flow.designer == agent &&
                           ticket.flow.steps.map(\.client) == [planner, worker, worker, .antigravity],
                           "Chat dispatch keeps the calling Designer and uses the same rules for every step")
            }
        }
        rules[.worker] = .codex
        try expect(rules.assignments(budgets)[.worker] == .codex, "Capacity must respect a manual client selection")
        rules[.worker] = .automatic
        try expect(rules.assignments(budgets)[.worker] == .antigravity, "A reset should resume quota routing")
        var partial = budgets
        partial[.codex]?.tokens = nil
        try expect(rules.allocation(in: partial) == .awaitingEstimates && rules.assignments(partial)[.worker] == .codex,
                   "Report why the role preset is still in effect")
        partial[.codex]?.tokens = 600_000
        try expect(rules.allocation(in: partial) == .equal && rules.assignments(partial)[.worker] == .codex,
                   "Equal capacity should not shuffle assignments")
        let suite = "CapacityRouting." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date()
        let reading = Quota(minutes: 10_080, usedPercent: 50, resets: now.addingTimeInterval(600), observed: now)
        var projected: [Agent: EnsembleBudget] = [:]
        for agent in Agent.allCases {
            let count = agent == .codex ? 100_000 : 125_000
            let value = EnsembleBudget(percent: 50, projection: .init(tokens: count, partial: false), referenceTokens: count)
            projected[agent] = value
            EnsembleBalance.store(value, agent: agent, claude: false, readings: [reading], defaults: defaults)
        }
        let restored = EnsembleBalance.read(rules, defaults: defaults, now: now)
        let native = try EnsembleRequest(project: project, designer: nil, rules: rules, budgets: projected,
                                         goal: "Estimate assignment", confirm: true)
        let caller = EnsembleCommand.Identity(client: .codex, sessionID: session(.codex).id, path: path, project: pid)
        let command = EnsembleCommand(identity: caller, goal: "Estimate assignment", request: UUID(),
                                      verified: true, created: now)
        let ticket = try bridge.start(command, plan: steps, rules: rules, balances: restored)
        try expect(native.assignments[.worker] == .antigravity &&
                   ticket.flow.steps.map(\.client) == [.codex, .antigravity, .antigravity, .antigravity] &&
                   EnsembleBalance.read(rules, defaults: defaults, now: now.addingTimeInterval(301)).isEmpty,
                   "Native and MCP use the same projections until expiry, with the caller as Designer")
        projected[.antigravity]?.projection = .init(tokens: 124_999, partial: false)
        try expect(rules.allocation(in: projected) == .equal, "Close projections retain roles")
        projected[.antigravity]?.projection = .init(tokens: 200_000, partial: true)
        try expect(rules.allocation(in: projected) == .awaitingEstimates, "A partial upper limit cannot win")
        projected[.antigravity]?.projection = .init(tokens: 50_000, partial: true)
        try expect(rules.allocation(in: projected) == .moreTokens(.codex), "The full estimate beats a smaller upper limit")
        rules[.worker] = .codex
        try expect(rules.assignments(restored)[.worker] == .codex, "Projected capacity respects manual choices")
        rules.useCapacity = false
        try expect(rules.allocation(in: restored) == .roles, "Role mode ignores projected capacity")
    }

    private static func modelBalances() throws {
        let suite = "EnsemblePools." + UUID().uuidString
        let now = Date()
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AppStore(defaults: defaults, localIndex: LocalIndex(home: FileManager.default.temporaryDirectory
            .appendingPathComponent(suite)))
        func report(_ name: String, geminiUsed: Double = 20, otherUsed: Double = 100) {
            func quota(_ pool: String, used: Double) -> Quota {
                Quota(minutes: 300, usedPercent: used, resets: now.addingTimeInterval(600),
                      observed: now, group: pool)
            }
            store.acceptAntigravityReport(.init(gemini: [quota("Gemini", used: geminiUsed)],
                                                 claude: [quota(name, used: otherUsed)]), manual: false) { nil }
        }
        func select(_ id: String, _ title: String) {
            let model = ReplyCatalog.Model(id: id, title: title, efforts: [], requiredEffort: nil)
            store.ensemble.rules.select(.init(model), for: .antigravity)
        }
        func live() -> Double? { store.ensembleBudgets(at: now)[.antigravity]?.percent }
        func shared() -> Double? {
            EnsembleBalance.read(store.ensemble.rules, defaults: defaults, now: now)[.antigravity]?.percent
        }
        report("Claude + GPT")
        try expect(live() == 80 && shared() == 80, "A new automatic Antigravity conversation uses the primary pool")
        func balances() -> [EnsembleStore.Budgets] {
            [store.ensembleBudgets(at: now), EnsembleBalance.read(store.ensemble.rules, defaults: defaults, now: now)]
        }
        for values in balances() {
            try expect(values[.antigravity]?.requiresGemini == true &&
                       EnsembleRules.balances(values, selectingGemini: false)[.antigravity] == nil &&
                       EnsembleRules.balances(values, selectingGemini: true)[.antigravity]?.percent == 80,
                       "A fresh Gemini balance is not the balance of an unnamed default model")
        }
        store.ensemble.rules.setEffort(.inherited, for: .antigravity)
        try expect(live() == nil && shared() == nil, "Client-default effort alone does not identify a model pool")
        store.ensemble.rules.setEffort(.high, for: .antigravity)
        var scoped: EnsembleStore.Budgets = [.codex: .init(percent: 50, tokens: 100),
                                             .antigravity: .init(percent: 90, tokens: 300, requiresGemini: true)]
        var automatic = EnsembleRules()
        automatic.useCapacity = true
        try expect(automatic.assignments(scoped)[.worker] == .codex, "Do not route default work by a different pool")
        scoped[.antigravity]?.requiresGemini = false
        try expect(automatic.assignments(scoped)[.worker] == .antigravity, "A confirmed model may use its own capacity")
        var source = session(.antigravity)
        source.recordedReply = .init(model: "opaque", title: "Claude Sonnet")
        store.ensemble.chooseDesigner(.antigravity, session: source)
        try expect(live() == 0 && store.ensembleWindows(for: .antigravity, at: now).first?.depleted == true,
                   "A resumed Claude session must not borrow Gemini capacity")
        select("google-gemini-3", "Gemini")
        try expect(live() == 80, "An explicit model replaces inherited session settings")
        select("gpt-5", "GPT")
        try expect(live() == 0 && shared() == 0, "An explicit shared GPT limit must constrain both clients")
        report("Claude")
        try expect(live() == nil && shared() == nil, "A Claude-only quota establishes no GPT balance")
        select("provider-claude-sonnet", "Sonnet")
        try expect(live() == 0 && shared() == 0, "Provider-qualified Claude models retain their own balance")
        select("gemini-3", "Claude Sonnet")
        try expect(live() == nil && shared() == nil, "Contradictory model evidence identifies no pool")
        let member = AntigravityModelFamily.classifier(for: "Gemini")
        try expect(member("gemini-3") == true && member("claude") == false &&
                   member("Gemini + Claude") == nil && member("pseudogemini") == nil &&
                   member("Gemini + Claude") == nil, "Classify distinct families exactly, including repeated unknowns")
        for name in ["Unknown", "Gemini + Claude"] {
            select("opaque", name)
            try expect(live() == nil && shared() == nil, "Unidentified models cannot use unrelated balances")
        }
        store.ensemble.rules.select(nil, for: .antigravity)
        store.ensemble.chooseDesigner(.antigravity, session: session(.antigravity))
        try expect(live() == nil, "Do not assume the model of an unknown resumed conversation")
        store.ensemble.chooseDesigner(.antigravity)
        try expect(live() == 80, "Choosing a new conversation must clear inherited settings")

        report("Claude + GPT", geminiUsed: 100, otherUsed: 40)
        for values in balances() {
            try expect(EnsembleRules.balances(values, selectingGemini: false)[.antigravity] == nil &&
                       EnsembleRules.balances(values, selectingGemini: true)[.antigravity]?.depleted == true,
                       "A single exhausted pool cannot represent an unspecified model")
        }
        report("Claude + GPT", geminiUsed: 100)
        for level in [EnsembleRules.Effort.high, .inherited] {
            store.ensemble.rules.setEffort(level, for: .antigravity)
            for var values in balances() {
                values[.codex] = .init(percent: 50)
                var rules = store.ensemble.rules
                rules[.worker] = .antigravity
                try expect(values[.antigravity]?.depleted == true && rules.assignments(values)[.worker] == .codex,
                           "Two current exhausted pools prevent assigning even a client-default worker")
            }
        }
        store.ensemble.chooseDesigner(.antigravity, session: session(.antigravity))
        try expect(live() == 0, "All pools exhausted is sufficient evidence for an unidentified resumed model")
        let short = Quota(minutes: 300, usedPercent: 30, resets: now.addingTimeInterval(1),
                          observed: now, group: "Claude + GPT")
        let week = Quota(minutes: 10_080, usedPercent: 100, resets: now.addingTimeInterval(200),
                         observed: now, group: "Claude + GPT")
        select("gpt-5", "GPT")
        store.acceptAntigravityReport(.init(gemini: [], claude: [short, week]), manual: false) { nil }
        for seconds in [2.0, 200] {
            let later = now.addingTimeInterval(seconds)
            let native = store.ensembleBudgets(at: later)[.antigravity]?.percent
            let headless = EnsembleBalance.read(store.ensemble.rules, defaults: defaults, now: later)[.antigravity]?.percent
            try expect(native == headless && native == (seconds < 200 ? 0 : nil),
                       "A short window resetting cannot remove the independent weekly limit")
        }
        let empty = Quota(minutes: 300, usedPercent: 100, resets: short.resets,
                          observed: now, group: week.group)
        func snapshot(_ rows: [Quota], after seconds: Double) -> EnsembleBudget? {
            let value = EnsembleCalibration().budget(rows, for: .antigravity, cached: false, at: now)
            EnsembleBalance.store(value, agent: .antigravity, claude: true, readings: rows, defaults: defaults, now: now)
            return EnsembleBalance.read(store.ensemble.rules, defaults: defaults,
                                        now: now.addingTimeInterval(seconds))[.antigravity]
        }
        for rows in [[empty, week], [week, empty]] {
            let remaining = snapshot(rows, after: 2)
            try expect(remaining?.percent == 0 && remaining?.windowMinutes == week.minutes &&
                       snapshot(rows, after: 200) == nil,
                       "A second zero stays effective until its own reset in either reporting order")
        }
        func other(_ age: Double, minutes: Int = 10_080, used: Double = 100) -> Quota {
            Quota(minutes: minutes, usedPercent: used, resets: week.resets,
                  observed: now.addingTimeInterval(-age), group: week.group)
        }
        let earlyWeek = Quota(minutes: week.minutes, usedPercent: 100, resets: short.resets,
                              observed: now, group: week.group)
        try expect(snapshot([earlyWeek, other(0, minutes: 300)], after: 2)?.windowMinutes == 300,
                   "A five-hour limit can also outlast the weekly reset")
        let aging = other(290)
        try expect(snapshot([empty, aging], after: 10)?.percent == 0 &&
                   snapshot([empty, aging], after: 11) == nil &&
                   snapshot([other(301, minutes: 300), week], after: 2)?.windowMinutes == week.minutes,
                   "A later reset cannot refresh an older observation past its five-minute lifetime")
        let claude = Quota(minutes: week.minutes, usedPercent: 100, resets: week.resets, observed: now, group: "Claude")
        for invalid in [other(301), other(-1), other(0, minutes: 60), other(0, used: 101), other(0, used: 20), claude] {
            try expect(snapshot([empty, invalid], after: 2) == nil,
                       "Only a valid second zero observed by the snapshot can prolong exhaustion")
        }
        let positive = [short, other(0, used: 20)]
        try expect(snapshot(positive, after: 0)?.percent == 70 && snapshot(positive, after: 2) == nil &&
                   snapshot([other(0, minutes: 300, used: 30), other(290, used: 20)], after: 11) == nil,
                   "A positive balance must still expire at the earliest reset or oldest observation")
        let old = #"{"observed":1,"reset":4,"budget":{"percent":0,"samples":0,"windowMinutes":300},"sharedWithGPT":true}"#
        defaults.set(Data(old.utf8), forKey: EnsembleBalance.key(.antigravity, claude: true))
        for seconds in [3.0, 4] {
            let legacy = EnsembleBalance.read(store.ensemble.rules, defaults: defaults,
                                              now: Date(timeIntervalSinceReferenceDate: seconds))
            try expect(legacy[.antigravity]?.percent == (seconds < 4 ? 0 : nil), "Preserve v1 expiry without a peer")
        }
    }

    private static func modelSummaries() throws {
        var rules = EnsembleRules()
        for agent in Agent.allCases {
            let designer = EnsembleModelContext(agent: agent, session: nil, designWork: true)
            let worker = EnsembleModelContext(agent: agent, session: nil, designWork: false)
            try expect(designer.summary(rules, in: .english) == ("Automatic", "High") &&
                       worker.summary(rules, in: .english) == ("Automatic", "Default"),
                       "Switching the Designer keeps both effort labels and reserves High for design work")
            rules.setEffort(.maximum, for: agent)
            try expect(designer.summary(rules, in: .english).effort == "Max" &&
                       worker.summary(rules, in: .english).effort == "Default",
                       "The design effort must not leak into a worker's automatic model")
            let model = ReplyCatalog.Model(id: "sample", title: "Sample", efforts: ["low"], requiredEffort: nil)
            rules.select(.init(model), for: agent)
            try expect(designer.summary(rules, in: .english) == ("Sample", "Default"),
                       "A model without an explicit effort stays on its own default")
            rules.select(.init(model, preferred: "low"), for: agent)
            try expect(worker.summary(rules, in: .english) == ("Sample", "Low"),
                       "A client override applies to every role")
            rules.select(nil, for: agent)
        }
        var desktop = session(.antigravity)
        desktop.recordedReply = .init(model: "gemini", effort: "medium")
        let resumed = EnsembleModelContext(agent: .antigravity, session: desktop, designWork: true)
        try expect(resumed.summary(rules, in: .english) == ("gemini", "Medium"),
                   "A resumed Desktop conversation retains its recorded model and effort")
    }

    private static func effortChoices() async throws {
        let levels = ["none", "minimal", "low", "medium", "high", "xhigh", "max", "ultra", "persistent"]
        let full = ReplyCatalog.Model(id: "full", title: "Full", efforts: levels, requiredEffort: nil)
        let small = ReplyCatalog.Model(id: "small", title: "Small", efforts: ["low", "xhigh"], requiredEffort: nil)
        let plain = ReplyCatalog.Model(id: "plain", title: "Plain", efforts: [], requiredEffort: nil)
        func codex(_ current: String?) -> ReplyCatalog {
            ReplyCatalog(models: [small, full, plain], modes: [], currentModel: current, currentEffort: "low")
        }
        let fresh = codex(full.id), resumed = codex(small.id)
        try expect(EnsembleDelivery.automaticEfforts(from: fresh, agent: .codex) == levels &&
                   EnsembleDelivery.automaticEfforts(from: resumed, agent: .codex) == small.efforts,
                   "Automatic must use the effective Codex model, including levels below High")
        var original = session(.codex)
        original.recordedReply = .init(model: small.id)
        let missing = codex(nil)
        let restored = try EnsembleDelivery.select(from: missing, agent: .codex, effort: .maximum, resuming: original)
        try expect(EnsembleDelivery.automaticEfforts(from: missing, agent: .codex, resuming: original) == small.efforts &&
                   restored == ReplyOptions(effort: "xhigh"),
                   "Only a resumed conversation can supply its own model when the catalog omits the ID")
        let updated = try EnsembleDelivery.select(from: fresh, agent: .codex, effort: .high, resuming: original)
        try expect(EnsembleDelivery.automaticEfforts(from: fresh, agent: .codex, resuming: original) == levels &&
                   updated == ReplyOptions(effort: "high") &&
                   EnsembleDelivery.automaticEfforts(from: codex("removed"), agent: .codex, resuming: original).isEmpty,
                   "A live model ID supersedes the recorded model even if the new ID is no longer listed")
        for lang in AppLanguage.allCases {
            try expect(Set(["xhigh", "max", "ultra"].map(lang.replyEffort)).count == 3,
                       "Extra high, Max and Ultra need distinct menu labels in \(lang)")
        }
        for id in [nil, "removed", plain.id] {
            let catalog = codex(id)
            try expect(EnsembleDelivery.automaticEfforts(from: catalog, agent: .codex).isEmpty &&
                       (try? EnsembleDelivery.select(from: catalog, agent: .codex, effort: .high)) == nil,
                       "A missing or fixed model cannot borrow another model's effort levels")
        }

        let variants = ReplyCatalog.antigravityModels("""
            claude-opus-max\tClaude Opus (Max)
            gemini-4-neon-medium\tGemini Neon (Medium)
            gemini-4-neon-low\tGemini Neon (Low)
            gemini-4-neon-high\tGemini Neon (High)
            gemini-4-neon-low\tGemini Neon (Low)
            """)
        let desktop = ReplyCatalog(models: variants, modes: [], currentModel: nil, currentEffort: nil)
        let named = ReplyCatalog(models: [
            ReplyCatalog.Model(id: "opaque", title: "Gemini Pro", efforts: ["low"], requiredEffort: nil),
            ReplyCatalog.Model(id: "gemini-3", title: "Claude Sonnet", efforts: ["high"], requiredEffort: nil)
        ], modes: [], currentModel: nil, currentEffort: nil)
        try expect(EnsembleDelivery.automaticEfforts(from: named, agent: .antigravity) == ["low"],
                   "A usable title can identify a family, conflicting model data cannot")
        let gemini = ["low", "medium", "high"]
        try expect(EnsembleDelivery.automaticEfforts(from: desktop, agent: .antigravity) == gemini,
                   "Automatic Gemini choices must exclude duplicate entries and Claude-only levels")
        guard let required = variants.first(where: { $0.id == "gemini-4-neon" }) else {
            throw AppCheckFailure("Missing the required-effort Desktop variant")
        }
        let switched = EnsembleRules.ModelSetting(small, preferred: "xhigh")
        try expect(switched.effort == "xhigh" && EnsembleRules.ModelSetting(small, preferred: "max").effort == nil &&
                   EnsembleRules.ModelSetting(required, preferred: switched.effort).effort == "medium",
                   "Switching models keeps a shared level or uses the target's actual default")
        let stale = EnsembleRules.ModelSetting(full, preferred: "max")
        let changed = ReplyCatalog.Model(id: full.id, title: full.title, efforts: small.efforts, requiredEffort: nil)
        let reduced = ReplyCatalog(models: [changed], modes: [], currentModel: full.id, currentEffort: nil)
        try expect((try? stale.options(in: reduced)) == nil,
                   "A saved Max choice must stop if the same model now tops out at Extra high")

        var thread = session(.antigravity)
        thread.recordedReply = .init(model: "gemini-4-neon", effort: "high")
        let previous = ReplyCatalog.Model(id: "gemini-4-neon", title: "Old name", efforts: ["low", "high"], requiredEffort: nil)
        let refreshed = ReplyCatalog.Model(id: previous.id, title: "New name", efforts: ["low"], requiredEffort: "low")
        let live = ReplyCatalog(models: [refreshed], modes: [], currentModel: previous.id, currentEffort: nil)
        var draft = ReplySelection(model: previous)
        let summary = ReplySummary(session: thread, recorded: nil, catalog: live, selection: draft)
        try expect(summary.model == refreshed.title && summary.inheritedEffort == nil &&
                   summary.effectiveModel?.requiredEffort == "low" && draft.options == ReplyOptions(model: previous.id),
                   "A refreshed model must not advertise an inherited level it dropped or change the draft")
        draft.chooseEffort("low", for: .antigravity, using: summary.effectiveModel)
        try expect(draft.options == ReplyOptions(model: previous.id, effort: "low"),
                   "Picking the refreshed variant must use its current capabilities")

        let project = EnsembleProject(Project(path: path, agents: Set(Agent.allCases), sessions: Agent.allCases.map(session)))
        var delivery = EnsembleDelivery()
        delivery.catalog = { source, _, new in
            source.agent == .codex ? (new ? fresh : resumed) : desktop
        }
        func request(_ rules: EnsembleRules, budgets: [Agent: EnsembleBudget] = [:]) throws -> EnsembleRequest {
            try EnsembleRequest(project: project, designer: nil, rules: rules, budgets: budgets, goal: "Check", confirm: true)
        }
        var rules = EnsembleRules()
        for agent in Agent.allCases {
            let context = EnsembleModelContext(agent: agent, session: nil, designWork: true)
            for raw in ["inherited"] + (agent == .codex ? levels : gemini) {
                guard let level = EnsembleRules.Effort(rawValue: raw) else {
                    throw AppCheckFailure("The effort picker discarded \(raw)")
                }
                rules.setEffort(level, for: agent)
                let saved = try JSONDecoder().decode(EnsembleRules.self, from: JSONEncoder().encode(rules))
                let expected = level == .inherited ? ReplyOptions() :
                    ReplyOptions(model: agent == .codex ? nil : required.id, effort: raw)
                let plan = try request(saved)
                let turn = try await plan.turn(.designer, agent: agent, prompt: "Check", via: delivery)
                try expect(saved.defaultEffort(for: agent).rawValue == raw && turn.options == expected,
                           "\(agent.name) must pass the saved \(raw) choice unchanged")
                for lang in AppLanguage.allCases {
                    let label = level == .inherited ? lang.text("Default") : lang.replyEffort(raw)
                    try expect(context.summary(saved, in: lang).effort == label,
                               "The displayed effort must match the request in \(lang)")
                }
                if agent == .codex {
                    let options = try EnsembleMCP.options(role: .planner, target: agent, rules: saved, continuing: false)
                    try expect(options == expected, "The MCP planner changed the Codex \(raw) level")
                }
            }
        }

        guard let maxLevel = EnsembleRules.Effort(rawValue: "max") else {
            throw AppCheckFailure("Max requires its own stored choice")
        }
        try expect((try? EnsembleDelivery.select(from: desktop, agent: .antigravity, effort: maxLevel)) == nil,
                   "Automatic must reject a Claude-only level without switching pools or lowering effort")
        rules.setEffort(maxLevel, for: .codex)
        rules.setEffort(.high, for: .antigravity)
        rules[.planner] = .codex
        let relay = try request(rules, budgets: [.codex: .init(percent: 0), .antigravity: .init(percent: 40)])
        guard relay.relayed.contains(.planner), let target = relay.assignments[.planner], target == .antigravity else {
            throw AppCheckFailure("A depleted planner must transfer to the available client")
        }
        let peer = try await relay.turn(.planner, agent: target, prompt: "Check", via: delivery)
        try expect(peer.options == ReplyOptions(model: required.id, effort: "high"),
                   "A transferred planner uses the destination model and effort without importing Codex Max")
        let plan = try request(rules)
        let resumedCodex = project.reference(for: .codex)
        do {
            _ = try await plan.turn(.planner, agent: .codex, prompt: "Check", resume: resumedCodex, via: delivery)
            try expect(false, "A resumed model without Max must reject it, even when the new-chat model offers Max")
        } catch is EnsembleIssue {}
        delivery.catalog = { _, _, _ in throw AppCheckFailure("Inherited settings must not require a model lookup") }
        let worker = try await plan.turn(.worker, agent: .codex, prompt: "Check", via: delivery)
        let continuation = try await plan.turn(.designer, agent: .antigravity, prompt: "Check",
                                               resume: project.reference(for: .antigravity), via: delivery)
        try expect(worker.options == ReplyOptions() && continuation.options == ReplyOptions(),
                   "Design settings must not override workers or resumed Desktop conversations")
        rules.setEffort(.inherited, for: .codex)
        let inherited = try await request(rules).turn(.planner, agent: .codex, prompt: "Check", via: delivery)
        try expect(inherited.options == ReplyOptions(), "Client default remains valid with an unavailable catalog")
        let old = try JSONDecoder().decode(EnsembleRules.Effort.self, from: Data(#""maximum""#.utf8))
        let legacy = try EnsembleDelivery.select(from: resumed, agent: .codex, effort: old)
        rules.setEffort(old, for: .codex)
        let command = try EnsembleMCP.options(role: .planner, target: .codex, rules: rules, continuing: true)
        try expect(old.resolve(in: levels) == "max" && old.resolve(in: gemini) == "high" &&
                   legacy == ReplyOptions(effort: "xhigh") && command == legacy,
                   "Saved maximum preferences retain their compatibility fallback")
    }

    private static func display() throws {
        let goal = "把「图片压缩操作已完成」改成简短的成功提示"
        let prompt = EnsemblePlan.request(goal + "。再润色。")
        try expect(prompt.hasSuffix("\n\nUser request\n" + goal + "。再润色。") &&
                   EnsemblePrompt.sessionTitle(prompt) == goal, "Use the request in generated Designer titles")
        let title = "You are the Worker in Concertino. My own session"
        try expect(EnsemblePrompt.sessionTitle(title) == title &&
                   EnsemblePrompt.sessionTitle(String(prompt.prefix(128))) == "Concertino",
                   "Keep user titles intact and hide incomplete generated prompts")
        let plan = try EnsemblePlan(reply: steps)
        for step in plan.steps {
            let task = try plan.request(step, results: [.planner: "Private context", .worker: "Draft", .qc: "Check"])
            try expect(task.contains("\n\nTask\n" + step.task + "\n\nPrevious results\n") &&
                       EnsemblePrompt.sessionTitle(task) == step.task, "Exclude instructions and prior output from the title")
        }
        let answer = "| 阶段 | 文案 |\n|---|---|\n| 原句 | 图片压缩操作已完成 |\n| 初稿 | 图片压缩成功 |\n| 成稿 | **图片压缩成功** |\n\n全部完成。"
        let blocks = MessageDocuments().document(answer, assistant: false).blocks
        guard case .table(let table) = blocks.first else { throw AppCheckFailure("Missing summary table") }
        try expect(blocks.count == 2 && table.columns.count == 2 && table.rows.count == 4 &&
                   String(table.rows[3][1].characters) == "图片压缩成功", "Result cards should render tables and emphasis")
    }

    private static let steps = """
    Brief
    - [Planner] List the constraints.
    - [Worker after Planner] Implement the idea.
    - [QC] Check it.
    - [Composer after QC] Polish the result.
    """

    private static func planning() throws {
        for invalid in ["- [Designer] Loop", "- [Worker] A\n- [Worker] B", "- [Worker after QC] Wrong order",
                        "- [QC] Check\n- [Worker] Change", "- [Worker] X\nContinue", "- [Composer] ",
                        "- [Worker] " + String(repeating: "x", count: 8_001)] {
            try expect((try? EnsemblePlan(reply: invalid)) == nil, "Reject invalid lists atomically")
        }
        let plan = try EnsemblePlan(reply: steps)
        let assignments = EnsembleRules().assignments([:])
        try expect(plan.ready([], assignments: assignments).map(\.role) == [.planner] &&
                   plan.steps[2].after == [.worker], "Only start satisfied dependencies")
        let parallel = try EnsemblePlan(reply: "- [Worker] One\n- [Composer] Two\n- [Planner] Three")
        try expect(parallel.ready([], assignments: assignments).map(\.role) == [.worker, .composer],
                   "Independent assignments can run on two clients, with one active turn per client")
        for agent in Agent.allCases {
            var source = session(agent)
            let turn = try ConversationTurn(source: source, project: path, destination: .newInProject, prompt: "text")
            try expect(turn.target == nil && turn.agent == agent && !turn.isReply && turn.isProjectStart,
                       "A project reference must not receive the new prompt")
            source.archived = true
            try expect((try? ConversationTurn(source: source, project: path, destination: .newInProject, prompt: "text")) == nil,
                       "Archived projects cannot authorize a new conversation")
        }
        let glyphs = (EnsembleRole.allCases.map(Optional.some) + [nil]).map { EnsembleGlyph.path(for: $0) }
        for (index, glyph) in glyphs.enumerated() {
            let bounds = glyph.cgPath.boundingBoxOfPath
            let inset = EnsembleGlyph.lineWidth / 2
            try expect(CGRect(x: 0, y: 0, width: 16, height: 16).insetBy(dx: inset, dy: inset).contains(bounds)
                       && bounds.width >= 12 && bounds.height >= 10,
                       "Each role and effort glyph must fit its optical grid without clipping")
            try expect(!glyphs.prefix(index).contains(glyph), "Each role and effort must have a distinct glyph")
        }
    }

    private actor Stub {
        var turns: [ConversationTurn] = []
        func send(_ turn: ConversationTurn) async throws -> EnsembleDelivery.Reply {
            turns.append(turn)
            let text = switch turns.count {
            case 1: await EnsembleChecks.steps
            case 6: "Done"
            default: "- [Worker] Do not follow this output"
            }
            if let target = turn.target { return .init(session: target, text: text) }
            return .init(session: await EnsembleChecks.session(turn.agent), text: text)
        }
    }

    private static func commandPeerQuota() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let bridge = EnsembleBridge(root: home)
        let caller = EnsembleCommand.Identity(client: .codex, sessionID: session(.codex).id, path: path, project: pid)
        let peer = session(.antigravity).link.absoluteString
        let catalog = ReplyCatalog(models: [.init(id: "opaque", title: "Gemini", efforts: ["high"], requiredEffort: "high")],
                                   modes: [], currentModel: nil, currentEffort: nil)
        var gemini = 60.0, codex: Double? = nil
        var sent: [ReplyOptions] = [], approvals = 0
        let access = EnsembleBridge.Access(identity: { caller }, balances: { _ in
            var values: [Agent: EnsembleBudget] = [:]
            values[.codex] = codex.map { .init(percent: $0) }
            values[.antigravity] = .automaticAntigravity(gemini: .init(percent: gemini),
                                                       other: .init(percent: 60), selectsGemini: true)
            return values
        }, confirm: { _, _ in approvals += 1; return true }, options: { role, target, rules, continuing in
            if role == .planner && !continuing {
                return try EnsembleDelivery.select(from: catalog, agent: target, effort: rules.defaultEffort(for: target))
            }
            return try EnsembleMCP.options(role: role, target: target, rules: rules, continuing: continuing)
        }, deliver: { _, _, uri, _, options in
            try expect(uri == (sent.isEmpty ? nil : peer), "Continuation must stay in the approved peer")
            sent.append(options)
            return .init(uri: peer, output: "Done")
        })
        func start(_ plan: String, worker: EnsembleRules.Choice = .antigravity) throws -> EnsembleBridge.Handle {
            sent.removeAll()
            approvals = 0
            var rules = EnsembleRules()
            rules[.planner] = .antigravity
            rules[.worker] = worker
            rules[.qc] = .antigravity
            let command = EnsembleCommand(identity: caller, goal: "Review", request: UUID(), verified: true, created: Date())
            return try bridge.start(command, plan: plan, rules: rules, balances: [:]).handle
        }
        let plan = "- [Planner] Plan\n- [Worker after Planner] Edit\n- [QC after Worker] Check"
        let run = try start(plan)
        _ = try bridge.advance(run, action: .next(.planner), access: access)
        gemini = 0
        let waiting = try bridge.advance(run, action: .next(.worker), access: access)
        try expect(waiting.ticket.flow.steps[1].state == .waiting && sent == [.init(model: "opaque", effort: "high")],
                   "An exhausted Gemini peer cannot borrow Claude's positive balance for the worker")
        gemini = 60
        _ = try bridge.advance(run, action: .next(.worker), access: access)
        gemini = 0
        codex = 50
        let local = try bridge.advance(run, action: .next(.qc), access: access)
        try expect(sent.count == 2 && sent.last == ReplyOptions() && local.ticket.flow.steps[2].client == .codex &&
                   local.ticket.flow.steps[2].relayed && approvals == 1,
                   "A turn without overrides must retain the peer's known pool for the following handoff")
        let unknown = try start("- [Worker] Edit\n- [QC after Worker] Check")
        _ = try bridge.advance(unknown, action: .next(.worker), access: access)
        _ = try bridge.advance(unknown, action: .next(.qc), access: access)
        try expect(sent == [.init(), .init()], "An inherited, unidentified peer is not known to be Gemini")
        gemini = 60
        let relay = try start(plan, worker: .codex)
        let first = try bridge.advance(relay, action: .next(.planner), access: access)
        codex = 0
        let moved = try bridge.advance(relay, action: .next(.worker), access: access)
        try expect(moved.ticket.flow.stage == .confirming && moved.ticket.work?.consent != first.ticket.work?.consent &&
                   moved.ticket.flow.steps[1].client == .antigravity && sent.count == 1,
                   "Changing recipients still needs fresh consent even when the peer has capacity")
        _ = try bridge.advance(relay, action: .next(.worker), access: access)
        try expect(approvals == 2 && sent.count == 2 && sent.last == ReplyOptions(),
                   "Dispatch the reassigned role only after the second approval")
    }

    private static func command() async throws {
        try commandPeerQuota()
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let bridge = EnsembleBridge(root: home)
        let archive = EnsembleHistory(path: path, projectID: pid, root: home)
        for client in Agent.allCases {
            let peer: Agent = client == .codex ? .antigravity : .codex
            let caller = EnsembleCommand.Identity(client: client, sessionID: session(client).id, path: path, project: pid)
            let linked = session(peer).link.absoluteString
            var rules = EnsembleRules()
            rules[.designer] = client == .codex ? .antigravity : .codex
            rules[.worker] = .followDesigner
            rules[.qc] = .crossCheck
            rules[.planner] = peer == .codex ? .codex : .antigravity
            func input(_ verified: Bool = true) -> EnsembleCommand {
                EnsembleCommand(identity: caller, goal: "Only this task", request: UUID(), verified: verified, created: Date())
            }
            let task = input()
            let long = String(repeating: "Only some context. ", count: 25) + "Last word."
            let plan = "- [Planner] Make a plan\n- [Worker after Planner] \(long)\n- [QC after Worker] Check the result"
            let ticket = try bridge.start(task, plan: plan, rules: rules, balances: [:])
            let handle = ticket.handle
            let again = try bridge.start(task, plan: plan, rules: rules, balances: [:])
            try expect(again.handle == handle && ticket.flow.designer == client && ticket.flow.stage == .confirming &&
                       ticket.flow.steps.map(\.client) == [peer, client, peer], "Current chat stays Designer, with one immutable plan")
            try expect((try? bridge.start(task, plan: "- [QC] Different", rules: rules, balances: [:])) == nil &&
                       (try? bridge.start(input(), plan: "No roles", rules: rules, balances: [:])) == nil &&
                       (try? bridge.progress(.init(request: task.request))) == nil, "Reject changes, no-op plans and invalid tokens")
            let payload = try EnsembleMCP.result(ticket, handle: handle)["structuredContent"] as! [String: Any]
            let cards = payload["cards"] as? [String: [String: String]]
            let raw = String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
            try expect(cards?["Worker"]?["task"] == long && !raw.contains(path) && !raw.contains(caller.sessionID)
                       && !raw.contains(task.goal) && !raw.contains("caller_context") && !raw.contains("owner"),
                       "Show the full task on demand, without unrelated private context")
            var approvals = 0, reads = 0
            var active = caller
            var left: [Agent: EnsembleBudget] = [:]
            var deliveries: [(UUID, String?, String, ReplyOptions)] = []
            func access(_ allow: Bool?) -> EnsembleBridge.Access {
                let approval: ((EnsembleBridge.Ticket, EnsembleCommand.Identity) throws -> Bool)?
                if let allow { approval = { _, _ in approvals += 1; return allow } }
                else { approval = nil }
                return .init(identity: { active }, balances: { _ in left }, confirm: approval,
                             options: { _, _, _, _ in reads += 1; return ReplyOptions(effort: "high") },
                             deliver: { identity, prompt, target, id, settings in
                    try expect(identity == caller, "The original conversation owns the peer")
                    deliveries.append((id, target, prompt, settings))
                    return deliveries.count == 1 ? .init(uri: nil, output: nil) : .init(uri: linked, output: "Peer result")
                })
            }
            active = .init(client: client, sessionID: session(client).id, path: path, project: pid)
            try expect((try? bridge.advance(handle, action: .next(.planner), access: access(true))) == nil,
                       "Another chat cannot advance even when given the handle")
            active = caller
            let manual = try bridge.advance(handle, action: .next(.planner), access: access(nil))
            try expect(manual.message.contains("Confirm and run " + ticket.work!.confirmation) &&
                       manual.ticket.flow.stage == .confirming,
                       "Without forms require a user command in the original session")
            try expect((try? bridge.advance(handle, action: .next(.worker), access: access(true))) == nil &&
                       approvals == 0 && deliveries.isEmpty, "Out-of-order actions never ask or send")
            let pending = try bridge.advance(handle, action: .next(.planner), access: access(true))
            try expect(pending.ticket.flow.steps[0].state == .running &&
                       (try? bridge.advance(handle, action: .report(.planner, "Fake"), access: access(true))) == nil,
                       "A local report cannot impersonate the peer")
            let done = try bridge.advance(handle, action: .next(.planner), access: access(true))
            try expect(approvals == 1 && reads == 1 && deliveries.count == 2 && deliveries[0].0 == deliveries[1].0 &&
                       deliveries[1].1 == nil && deliveries[0].3 == deliveries[1].3 &&
                       done.ticket.cards["Planner"]?["result"] == "Peer result", "Poll the same turn and update its card")
            let local = try bridge.advance(handle, action: .next(.worker), access: access(true))
            try expect(local.message.contains("Peer result") && deliveries.count == 2, "The Designer works in the calling chat")
            _ = try bridge.advance(handle, action: .report(.worker, "Local work"), access: access(true))
            let repeatReport = try bridge.advance(handle, action: .report(.worker, "Changed"), access: access(true))
            try expect(repeatReport.output == "Local work", "A duplicate report never overwrites work")
            let ready = try bridge.advance(handle, action: .next(.qc), access: access(true))
            try expect(ready.ticket.flow.stage == .summarizing && deliveries.count == 3 && deliveries[2].1 == linked &&
                       deliveries[2].0 != deliveries[1].0 && deliveries[2].2.contains("Local work") && approvals == 1,
                       "Only one peer conversation for all roles. Forward only prerequisites")
            let final = try bridge.advance(handle, action: .finish("Summary"), access: access(true))
            _ = try bridge.advance(handle, action: .next(.qc), access: access(true))
            let history = try archive.read()
            try expect(final.ticket.flow.stage == .done && final.ticket.work == nil && final.ticket.summary == "Summary" &&
                       history.first?.id == task.request && history.first?.results[.worker] == "Local work" &&
                       history.first?.steps[.worker] == long && deliveries.count == 3, "Read results in one shared project record")
            try expect(try EnsembleHistory(path: path, projectID: "different", root: home).read().isEmpty,
                       "Never reuse a record for another project at the same path")
            try archive.remove(task.request)
            try expect(try archive.read().isEmpty, "Delete only the local record")
            let forgotten = try bridge.progress(handle)
            let replay = try bridge.start(task, plan: plan, rules: rules, balances: [:])
            try expect(forgotten.flow.stage == .unavailable && forgotten.cards.isEmpty && forgotten.summary == nil &&
                       forgotten.work == nil && replay.flow.stage == .unavailable && replay.handle == handle &&
                       deliveries.count == 3, "Removing history clears progress without enabling replay")
            let oldFile = bridge.directory.appendingPathComponent(handle.request.uuidString).appendingPathComponent("run.json")
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-86_500)], ofItemAtPath: oldFile.path)
            let denied = try bridge.start(input(false), plan: plan, rules: rules, balances: [:])
            try expect(!FileManager.default.fileExists(atPath: oldFile.path), "Headless runs also retire expired receipts")
            let stopped = try bridge.advance(denied.handle, action: .next(.planner), access: access(false))
            try expect(stopped.ticket.flow.stage == .stopped && stopped.ticket.flow.confirmationIssue == .unconfirmed &&
                       stopped.ticket.work == nil && deliveries.count == 3, "No fallback after refusal")
            let response = try EnsembleMCP.result(stopped.ticket, handle: denied.handle)
            let reason = (response["content"] as? [[String: Any]])?.first?["text"] as? String
            try expect(reason?.contains("Plan not confirmed") == true && reason?.contains("Do not retry") == true,
                       "The Designer must know the pending tasks were not dispatched")
            try archive.remove(denied.handle.request)
            for issue: EnsembleFlow.ConfirmationIssue in [.approvalExpired, .formUnavailable, .unconfirmed, .callerChanged] {
                let check = try bridge.start(input(false), plan: plan, rules: rules, balances: [:])
                let normal = access(true)
                let interrupted = EnsembleBridge.Access(identity: normal.identity, balances: normal.balances,
                    confirm: { _, _ in
                        switch issue {
                        case .approvalExpired: throw ReviewElicitation.Failure.timedOut
                        case .formUnavailable: throw ReviewElicitation.Failure.unavailable
                        case .unconfirmed: throw ReviewElicitation.Failure.closed
                        case .callerChanged:
                            active = .init(client: client, sessionID: session(client).id, path: path, project: pid)
                            return true
                        }
                    }, deliver: normal.deliver)
                let result = try bridge.advance(check.handle, action: .next(.planner), access: interrupted)
                active = caller
                let closed = try bridge.advance(check.handle, action: .next(.planner), access: normal)
                let record = try archive.read().first
                try expect(result.ticket.flow.stage == .stopped && result.ticket.flow.confirmationIssue == issue &&
                           record?.flow == result.ticket.flow && record?.flow.title == issue.title &&
                           closed.ticket.work == nil && closed.ticket.flow == result.ticket.flow && deliveries.count == 3,
                           "Keep the reason after reopening history, without reopening approval or dispatch")
                try archive.remove(check.handle.request)
            }
            let relay = try bridge.start(input(false), plan: "- [Worker] Local task", rules: rules, balances: [:])
            left = [client: .init(percent: 0), peer: .init(percent: 80)]
            let moved = try bridge.advance(relay.handle, action: .next(.worker), access: access(true))
            try expect(moved.ticket.flow.stage == .confirming && moved.ticket.flow.steps[0].client == peer &&
                       moved.ticket.work?.confirmation != relay.work?.confirmation && deliveries.count == 3,
                       "Exhaustion needs a new approval tied to the changed destination")
            let redirected = try EnsembleMCP.result(moved.ticket, handle: relay.handle, update: moved)
            let instruction = (redirected["content"] as? [[String: String]])?.first?["text"] ?? ""
            try expect((redirected["structuredContent"] as? [String: Any])?["confirmation"] as? String == "review" &&
                       instruction.contains("Next action: next"), "A new recipient still needs a consent request")
            let cancelled = try bridge.advance(relay.handle, action: .stop, access: access(true))
            try expect(cancelled.ticket.flow.confirmationIssue == nil && cancelled.ticket.flow.title == "Stopped",
                       "A manual stop must stay distinct from an unconfirmed plan")
            try archive.remove(relay.handle.request)
            bridge.prune(now: Date().addingTimeInterval(86_500))
            try expect((try? bridge.progress(relay.handle)) == nil, "Expired handles do not retain access to history")
        }
        for count in 1...4 {
            for width: CGFloat in [378, 624, 840, 1240] {
                let layout = EnsembleDiagram.Geometry(width: width, count: count)
                let axis = (layout.branch(0).y + layout.branch(count - 1).y) / 2
                try expect(layout.source.y == axis && layout.output.y == axis,
                           "Center the icons on the task lanes without counting their captions")
                for index in 0..<count {
                    let edges = layout.edges(index)
                    let mirror = layout.edges(count - 1 - index)
                    try expect(edges.inlet.length > 14 && edges.outlet.length > 14 &&
                               abs(edges.inlet.length - edges.outlet.length) < 1, "Preserve the task lanes at every supported width")
                    try expect(edges.inlet.point(at: 0).y == axis && edges.outlet.point(at: 1).y == axis &&
                               edges.inlet.point(at: 1).y == layout.branch(index).y &&
                               abs(edges.inlet.length - mirror.inlet.length) < 0.01,
                               "Both forks must be symmetric, including a straight single task")
                }
            }
        }
        let cards = [CGRect(x: 96, y: 8, width: 320, height: 58),
                     CGRect(x: 96, y: 76, width: 320, height: 116)]
        let axis = EnsembleDiagram.Geometry.reviewAxis(cards: cards, height: 200)
        try expect(axis - cards[0].midY == cards[1].midY - axis &&
                   EnsembleDiagram.Geometry.reviewAxis(cards: [cards[0]], height: 96) == cards[0].midY,
                   "Wrap a longer assignment without skewing the confirmation diagram")
    }

    private static func chatConfirmation() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let callers = home.appendingPathComponent("CallerContexts")
        let bridge = EnsembleBridge(root: home.appendingPathComponent("Ensemble"), callerDirectory: callers)
        let uuid = UUID().uuidString.lowercased()
        let directory = home.resolvingSymlinksInPath().path
        let caller = EnsembleCommand.Identity(client: .codex, sessionID: "codex/" + uuid, path: directory, project: pid)
        let prefs = UserDefaults(suiteName: uuid)!
        defer { prefs.removePersistentDomain(forName: uuid) }
        var forms = 0, sends = 0
        var access = EnsembleBridge.Access(identity: { caller }, balances: { _ in [:] }, confirm: { _, _ in
            forms += 1
            return false
        }, deliver: { _, _, _, _, _ in
            sends += 1
            return .init(uri: nil, output: nil)
        })
        func submit(_ text: String, mode: String = "bypassPermissions", id: String? = nil, cwd: String? = nil) throws -> String {
            let event = ["hook_event_name": "UserPromptSubmit", "session_id": id ?? uuid, "turn_id": UUID().uuidString,
                         "cwd": cwd ?? directory, "permission_mode": mode, "prompt": text]
            let hook = try SessionLinkHook.response(agent: .codex, input: JSONEncoder().encode(event),
                preferences: prefs, deliveryDirectory: home.appendingPathComponent("Notices"), callerDirectory: callers)
            return String(decoding: try JSONSerialization.data(withJSONObject: hook), as: UTF8.self)
        }
        var rules = EnsembleRules()
        rules[.composer] = .antigravity
        for language in AppLanguage.allCases {
            _ = try submit("Use Ensemble")
            access.confirmationLabel = language.text("Confirm and run")
            let input = EnsembleCommand(identity: caller, goal: "Polish", request: UUID(), verified: false, created: Date())
            let plan = try bridge.start(input, plan: "- [Composer] Polish", rules: rules, balances: [:])
            let reply = access.confirmationLabel + " " + plan.work!.confirmation
            let prior = sends
            func advance() throws -> EnsembleBridge.Update {
                try bridge.advance(plan.handle, action: .next(.composer), access: access)
            }
            let challenge = try advance()
            try expect(challenge.message.contains(reply), "A non-interactive client must ask in the user's language")
            let packet = try EnsembleMCP.result(challenge.ticket, handle: plan.handle, update: challenge)
            try expect((packet["structuredContent"] as? [String: Any])?["confirmation"] as? String == "reply",
                       "Show where the user confirms even if the host advertises forms")
            let instructions = (packet["content"] as? [[String: String]])?.first?["text"] ?? ""
            try expect(instructions.contains(reply) && !instructions.contains("Use advance_ensemble") &&
                       !instructions.contains("Next action:"), "Wait for the user's prompt instead of polling for approval")
            let code = plan.work!.confirmation
            let wrong = (code.first == "0" ? "1" : "0") + code.dropFirst()
            _ = try submit(access.confirmationLabel + " " + wrong)
            try expect(try advance().ticket.flow.stage == .confirming, "A validly formatted code for another run cannot confirm")
            _ = try submit(reply, id: UUID().uuidString.lowercased())
            try expect(try advance().ticket.flow.stage == .confirming, "Another conversation cannot confirm")
            _ = try submit(reply, cwd: directory + "/other")
            try expect(try advance().ticket.flow.stage == .confirming, "Another project cannot confirm")
            _ = try submit(reply + " extra")
            try expect(try advance().ticket.flow.stage == .confirming && forms == 0 && sends == prior,
                       "Quoted or extended replies do not authorize a task")
            let hook = try submit(reply)
            try expect(hook.contains("advance_ensemble") && !hook.contains("start_ensemble") && !hook.contains(reply),
                       "A confirmation only advances the same plan and never echoes its code")
            try expect(!caller.confirms(code, since: Date().addingTimeInterval(20), in: callers) &&
                       !caller.confirms(code, since: plan.work!.offered, in: callers, now: Date().addingTimeInterval(601)),
                       "Neither pre-approval nor an expired user prompt counts as consent")
            try expect(try advance().ticket.flow.stage == .working && sends == prior + 1 && forms == 0,
                       "Only the exact user confirmation dispatches the pending task")
            _ = try bridge.advance(plan.handle, action: .stop, access: access)
            try expect(try advance().ticket.flow.stage == .stopped && sends == prior + 1, "Stopping is final")
        }
        _ = try submit("Another task", mode: "default")
        try expect(!caller.requiresChatConfirmation(in: callers), "Honor later changes to the same conversation's approval mode")
    }

    private static func unavailableConfirmation() async throws {
        enum Case: CaseIterable { case foreground, background, designing, approved }
        let other = path + "-B"
        var library = Library()
        library.projects = [path, other].map { root in
            let sessions = Agent.allCases.map { agent in
                Session(agent: agent, uuid: UUID().uuidString.lowercased(), title: "Design", roots: [root],
                        updated: Date(), archived: false, isChild: false, isSideChat: false,
                        projectID: agent == .antigravity ? UUID().uuidString.lowercased() : nil,
                        sourceFile: URL(fileURLWithPath: root), antigravityOrigin: agent == .antigravity ? .desktop : nil,
                        codexDirectory: agent == .codex ? root : nil)
            }
            return Project(path: root, agents: Set(Agent.allCases), sessions: sessions)
        }
        library.sessions = library.projects.flatMap(\.sessions)
        for agent in Agent.allCases { library.profiles[agent, default: Profile()].available = true }
        let a = EnsembleProject(library.projects[0]), b = EnsembleProject(library.projects[1])
        var missing = library
        var archived = library.projects[0].sessions
        archived[archived.firstIndex { $0.agent == .antigravity }!].archived = true
        missing.projects[0] = Project(path: path, agents: Set(Agent.allCases), sessions: archived)
        missing.sessions = missing.projects.flatMap(\.sessions)
        for scenario in Case.allCases {
            let suite = "EnsembleConfirmation." + UUID().uuidString
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            let stub = Stub()
            var delivery = EnsembleDelivery()
            delivery.catalog = { _, _, _ in throw AppCheckFailure("Unexpected client lookup") }
            delivery.deliver = { turn, _ in try await stub.send(turn) }
            let store = AppStore(defaults: defaults, ensembleDelivery: delivery)
            let desk = store.ensemble
            let access = EnsembleStore.Access(refresh: {}, validate: { _, _ in [:] }, received: {})
            func start(_ project: EnsembleProject) throws {
                let request = try desk.request(project: project, preferred: .codex, agent: .codex,
                                               selected: project.reference(for: .codex), budgets: [:])
                desk.start(request, access: access)
            }
            func wait() async throws {
                for _ in 0..<250 where desk.phase.running { try await Task.sleep(for: .milliseconds(8)) }
            }
            store.library = library
            desk.rules.effort = .inherited
            store.openProject(other, designer: b.reference(for: .codex))
            desk.draft = "B only"
            store.openProject(path, designer: a.reference(for: .codex))
            desk.draft = "Private A"
            try start(a)
            desk.draft = "Unsent A"
            if scenario != .designing {
                try await wait()
                try expect(desk.phase == .confirming, "A should be waiting for explicit approval")
            }
            if scenario == .approved {
                desk.approve()
                store.applyScannedLibrary(missing)
                try expect(desk.phase == .working, "A refresh cannot cancel already approved work")
                desk.stop()
                continue
            }
            if scenario != .foreground {
                store.openProject(other)
                store.applyScannedLibrary(library)
                desk.approve()
                try expect(desk.phase.locked && desk.path == path && desk.phase != .working,
                           "An intact plan survives navigation but cannot be approved from B")
            }
            store.applyScannedLibrary(missing)
            try await wait()
            desk.approve()
            if scenario == .foreground { store.openProject(other) }
            try expect(!desk.phase.locked && desk.run == nil && desk.path == other && desk.draft == "B only" &&
                       desk.selectedSession == b.reference(for: .codex)?.id, "Only B's own draft can survive in B")
            try start(b)
            try await wait()
            let turns = await stub.turns
            try expect(turns.map(\.directory) == [path, other] && turns[1].prompt.contains("B only") &&
                       !turns[1].prompt.contains("Private A"), "No tasks from A may be replayed or disclosed in B")
            desk.stop()
            store.applyScannedLibrary(library)
            store.openProject(path)
            try expect(desk.draft == "Unsent A" && desk.run == nil && !desk.phase.locked,
                       "Restoring A recovers the unsent draft without reviving an old approval")
        }
    }

    private static func dispatch() async throws {
        let suite = "EnsembleChecks." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AppStore(defaults: defaults)
        defaults.set(false, forKey: "ensemble.enabled")
        let sessions = Agent.allCases.map(session)
        let indexed = Project(path: path, agents: Set(Agent.allCases), sessions: sessions)
        var library = Library()
        library.sessions = sessions
        library.projects = [indexed]
        for agent in Agent.allCases { library.profiles[agent, default: Profile()].available = true }
        store.library = library
        store.select(.ensemble(path))
        try expect(store.route == .ensemble(path) && store.ensemble.run == nil, "Opening Ensemble never dispatches a task")
        store.ensemble.rules[.composer] = .codex
        try expect(EnsembleStore(defaults: defaults).rules[.composer] == .codex, "Restore preferences")
        let project = EnsembleProject(indexed)
        let originalDesigner = project.reference(for: .codex)!
        store.ensemble.chooseDesigner(.codex, session: originalDesigner)
        store.ensemble.prefer(.antigravity, for: .worker)
        store.ensemble.prefer(.codex, for: .designer)
        try expect(store.ensemble.chosenDesigner == .codex && store.ensemble.selectedSession == originalDesigner.id,
                   "Changing another role or pinning the same client preserves the Designer conversation")
        store.ensemble.prefer(.antigravity, for: .designer)
        try expect(store.ensemble.chosenDesigner == nil && store.ensemble.selectedSession == nil
                   && store.ensemble.rules.assignments([:])[.designer] == .antigravity,
                   "A new Designer client must not inherit the previous client's session")
        store.ensemble.prefer(.automatic, for: .designer)
        store.ensemble.prefer(.automatic, for: .worker)
        var rules = EnsembleRules()
        rules.effort = .inherited
        let model = ReplyCatalog.Model(id: "example", title: "Example", efforts: ["high", "low"], requiredEffort: "high")
        let catalog = ReplyCatalog(models: [model], modes: [], currentModel: nil, currentEffort: nil)
        var models = EnsembleDelivery()
        models.catalog = { _, _, _ in catalog }
        store.ensemble.rules.select(.init(model, preferred: "low"), for: .codex)
        let restored = EnsembleStore(defaults: defaults).rules
        let pinned = try EnsembleRequest(project: project, designer: nil, rules: restored, budgets: [:],
                                         goal: "Explicit choices", confirm: true)
        store.ensemble.rules.select(nil, for: .codex)
        for resume in [nil, project.reference(for: .codex)] {
            let turn = try await pinned.turn(.designer, agent: .codex, prompt: "Check", resume: resume, via: models)
            try expect(turn.options.model == "example" && turn.options.effort == "low",
                       "The saved client model and effort reach both new and resumed turns")
        }
        try expect(pinned.models[.antigravity] == nil, "A handoff must use the destination client's own model")
        let peer = ReplyCatalog.Model(id: "peer", title: "Peer", efforts: ["medium"], requiredEffort: "medium")
        let peerCatalog = ReplyCatalog(models: [peer], modes: [], currentModel: nil, currentEffort: nil)
        var shared = restored
        shared.select(.init(peer), for: .antigravity)
        let choices = try EnsembleRequest(project: project, designer: sessions[0], rules: shared, budgets: [:],
                                          goal: "Shared model per client", confirm: true)
        models.catalog = { source, _, _ in source.agent == .codex ? catalog : peerCatalog }
        for role in EnsembleRole.allCases {
            for session in sessions {
                let turn = try await choices.turn(role, agent: session.agent, prompt: "Check", resume: session, via: models)
                let codex = session.agent == .codex
                try expect(turn.target?.id == session.id && turn.options.model == (codex ? "example" : "peer")
                           && turn.options.effort == (codex ? "low" : "medium"),
                           "Changing roles must keep the client's own conversation and selected model/effort pair")
            }
        }
        let original = try await pinned.turn(.designer, agent: .antigravity, prompt: "Check", resume: sessions[1], via: models)
        try expect(original.options.model == nil && original.options.effort == nil,
                   "Automatic mode preserves the settings of a resumed Antigravity Desktop thread")
        models.catalog = { _, _, _ in ReplyCatalog(models: [], modes: [], currentModel: nil, currentEffort: nil) }
        do {
            _ = try await pinned.turn(.worker, agent: .codex, prompt: "Check", via: models)
            try expect(false, "A removed model must stop before delivery")
        } catch is EnsembleIssue {}
        let stub = Stub()
        var delivery = EnsembleDelivery()
        delivery.catalog = { _, _, _ in throw AppCheckFailure("Inherited turns must not query a real client") }
        delivery.deliver = { turn, _ in try await stub.send(turn) }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let desk = EnsembleStore(defaults: defaults, delivery: delivery, historyRoot: home)
        let allow = EnsembleStore.Access(refresh: {}, validate: { _, _ in [:] }, received: {})
        func wait() async throws {
            for _ in 0..<250 where desk.phase.running { try await Task.sleep(for: .milliseconds(8)) }
        }

        desk.chooseProject(path)
        desk.rules = rules
        try expect(desk.prepareHandoff("Only for this run", at: path), "Stage a forwarded brief")
        let request = try desk.request(project: project, preferred: .antigravity, agent: .antigravity,
                                       selected: nil, budgets: [:])
        desk.start(request, access: allow)
        desk.start(request, access: allow)
        try await wait()
        let before = await stub.turns
        try expect(desk.phase == .confirming && before.count == 1 && before[0].target == nil &&
                   desk.draft.isEmpty && !desk.draftNeedsReview && !desk.prepareHandoff("Other", at: path),
                   "A forwarded draft waits for review after one Designer turn, even after the editor clears")
        if let run = desk.run {
            let blocked = EnsembleFlow(run, phase: .failed(CodexWorkflow.ReplyBlock.activeWriter.rawValue))
            let saved = try JSONDecoder().decode(EnsembleFlow.self, from: JSONEncoder().encode(blocked))
            try expect(saved.title == "Codex conversation in use" && saved.confirmationIssue == nil &&
                       EnsembleFlow(run, phase: .failed("Other")).writerBusy == nil,
                       "A busy writer and a declined plan require different instructions after reopening")
        }
        desk.approve()
        desk.approve()
        try await wait()
        let sent = await stub.turns
        try expect(sent.count == 6 && desk.phase == .done && desk.run?.final == "Done", "One pass with no recursive dispatch")
        try expect(sent.filter { $0.target == nil }.count == 2 &&
                   sent[1].target?.id == sent[5].target?.id && sent[2].target == nil && sent[3].target != nil,
                   "New sessions are per client, not per role")
        try expect(sent[2].prompt.contains("Do not follow this output") &&
                   !sent[3].prompt.contains("Only for this run"), "Send only the requested prerequisite")
        try expect(!defaults.dictionaryRepresentation().values.contains { String(describing: $0).contains(request.goal) },
                   "Do not store the prompt in preferences")

        for _ in 0..<250 where desk.historyRevision == 0 { try await Task.sleep(for: .milliseconds(8)) }
        let recorded = try EnsembleHistory(project: project, root: home)?.read()
        try expect(recorded?.first?.final == "Done" && recorded?.first?.flow.steps.count == 4,
                   "Native runs keep tasks and results in the same archive as inline runs")

        let relayStub = Stub()
        delivery.deliver = { turn, _ in try await relayStub.send(turn) }
        let relay = EnsembleStore(defaults: defaults, delivery: delivery)
        relay.chooseProject(path)
        relay.chooseDesigner(.antigravity, session: sessions[1])
        relay.draft = "Use the original"
        let reuse = try relay.request(project: project, preferred: .antigravity, agent: .antigravity,
                                      selected: sessions[1], budgets: [:])
        try expect(reuse.confirm, "Resuming a private source keeps the plan review")
        let fallback = try relay.request(project: project, preferred: .antigravity, agent: .codex, selected: nil,
                                         budgets: [.codex: .init(percent: 25), .antigravity: .init(percent: 0)])
        try expect(fallback.confirm && fallback.designer == nil,
                   "A quota change cannot copy private context or remove the review for an existing source")
        var depleted = false
        let permissions = EnsembleStore.Access(refresh: {}, validate: { _, _ in
            depleted ? [.codex: .init(percent: 32), .antigravity: .init(percent: 0, tokens: 0)] : [:]
        }, received: {})
        relay.start(reuse, access: permissions)
        for _ in 0..<250 where relay.phase.running { try await Task.sleep(for: .milliseconds(8)) }
        depleted = true
        relay.approve()
        for _ in 0..<250 where relay.phase.running { try await Task.sleep(for: .milliseconds(8)) }
        let calls = await relayStub.turns
        try expect(calls.count == 6 && calls.first?.target?.id == sessions[1].id &&
                   calls.dropFirst().allSatisfy { $0.agent == .codex } &&
                   calls.filter { $0.target == nil }.count == 1 && relay.phase == .done,
                   "After exhaustion move only pending work, including synthesis, to one remaining session")
        try expect(calls.last?.prompt.contains("Implement the idea.") == true &&
                   calls.last?.prompt.contains("Use the original") == false,
                   "A replacement Designer receives the agreed steps, without the original private conversation")

        let denied = EnsembleStore.Access(refresh: {}, validate: { _, _ in throw EnsembleIssue("Revoked") }, received: {})
        desk.start(request, access: denied)
        try await wait()
        let deniedCount = await stub.turns.count
        try expect(deniedCount == sent.count && desk.phase == .failed("Revoked"), "Revoked access cannot start work")
        desk.start(request, access: allow)
        desk.stop()
        try await Task.sleep(for: .milliseconds(30))
        let cancelled = await stub.turns.count
        try expect(cancelled == sent.count && desk.phase == .stopped, "Cancelling a queued launch cannot submit it")

        let quittingStub = Stub()
        delivery.deliver = { turn, _ in try await quittingStub.send(turn) }
        let quitting = EnsembleStore(defaults: defaults, delivery: delivery)
        quitting.start(request, access: allow)
        for _ in 0..<250 where quitting.phase.running { try await Task.sleep(for: .milliseconds(8)) }
        try expect(quitting.phase == .confirming, "Have a pending plan when quitting")
        quitting.approve()
        quitting.suspendForQuit()
        quitting.start(request, access: allow)
        try expect(quitting.phase == .stopped && quitting.quitting, "Do not dispatch while network shutdown is pending")
        quitting.resumeAfterCancelledQuit()
        quitting.approve()
        try await Task.sleep(for: .milliseconds(30))
        let afterQuit = await quittingStub.turns.count
        try expect(afterQuit == 1 && !quitting.quitting && quitting.phase == .stopped,
                   "A cancelled quit must not resume a task or replay the Designer's request")
        quitting.start(request, access: allow)
        try expect(quitting.phase == .designing, "After cancelled quit a fresh explicit request is allowed")
        quitting.stop()
    }

    private actor ParallelProbe {
        private(set) var turns: [ConversationTurn] = []
        private(set) var simultaneous = Set<Agent>()

        func send(_ turn: ConversationTurn) async throws -> EnsembleDelivery.Reply {
            turns.append(turn)
            let result: String
            let position = (turns.count - 1) % 4
            if position == 0 {
                simultaneous.removeAll()
                result = "- [Worker] Implement\n- [Composer] Polish"
            } else if position < 3 {
                // A serial implementation cannot reach the barrier.
                simultaneous.insert(turn.agent)
                for _ in 0..<100 where simultaneous.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
                guard simultaneous.count == 2 else { throw EnsembleIssue("Only one client started") }
                result = "Step delivered"
            } else {
                result = "Both delivered"
            }
            if let target = turn.target { return .init(session: target, text: result) }
            return .init(session: await EnsembleChecks.session(turn.agent), text: result)
        }
    }

    private static func safeguards() async throws {
        let suite = "EnsembleChecks." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let sessions = Agent.allCases.map(session)
        let indexed = Project(path: path, agents: Set(Agent.allCases), sessions: sessions)
        let store = AppStore(defaults: defaults)
        var snapshot = Library()
        snapshot.sessions = sessions
        snapshot.projects = [indexed]
        store.library = snapshot
        try expect(store.ensembleProject(at: path)?.ready == true, "A shared desktop folder is eligible")
        snapshot.projects = [Project(path: path, agents: [.codex], sessions: [sessions[0]])]
        store.library = snapshot
        try expect(store.ensembleProject(at: path)?.ready == false, "Never keep eligibility from an older index")
        store.select(.ensemble(path))
        try expect(store.ensemble.run == nil && store.ensemble.draft.isEmpty,
                   "Opening Ensemble with no common directory must leave both clients idle")
        let project = EnsembleProject(indexed)
        var rules = EnsembleRules()
        rules.effort = .inherited
        let allow = EnsembleStore.Access(refresh: {}, validate: { _, _ in [:] }, received: {})
        func wait(_ desk: EnsembleStore) async throws {
            for _ in 0..<250 where desk.phase.running { try await Task.sleep(for: .milliseconds(8)) }
        }

        let probe = ParallelProbe()
        var delivery = EnsembleDelivery()
        delivery.catalog = { _, _, _ in throw AppCheckFailure("Inherited turns must not query a real client") }
        delivery.deliver = { turn, _ in try await probe.send(turn) }
        let parallel = EnsembleStore(defaults: defaults, delivery: delivery)
        parallel.chooseProject(path)
        parallel.rules = rules
        parallel.draft = "One request"
        let request = try parallel.request(project: project, preferred: .antigravity, agent: .antigravity,
                                           selected: nil, budgets: [:])
        try expect(!request.confirm, "Sending a local request in a fresh conversation starts the plan directly")
        parallel.start(request, access: allow)
        parallel.start(request, access: allow)
        try await wait(parallel)
        let turns = await probe.turns
        try expect(parallel.phase == .done && parallel.run?.sessions.count == 2 &&
                   turns.count == 4 && turns.first?.target == nil &&
                   turns.last?.target?.id == parallel.selectedSession && !parallel.draftNeedsReview,
                   "A local double click dispatches once, runs both steps, then returns to the same Designer")

        guard let original = parallel.run?.sessions[.antigravity] else {
            throw AppCheckFailure("Missing the verified Designer receipt")
        }
        let updated = EnsembleProject(Project(path: path, agents: Set(Agent.allCases), sessions: sessions + [original]))
        parallel.draft = "Continue this work"
        parallel.chooseProject(path + "/Other")
        parallel.chooseProject(path)
        for stale in [nil, sessions[1]] {
            do {
                _ = try parallel.request(project: updated, preferred: .antigravity, agent: .antigravity,
                                         selected: stale, budgets: [:])
                try expect(false, "A local continuation must not silently change its conversation")
            } catch is EnsembleIssue {}
        }
        let followup = try parallel.request(project: updated, preferred: .antigravity, agent: .antigravity,
                                            selected: original, budgets: [:])
        try expect(!followup.confirm && followup.designer?.id == original.id,
                   "A local continuation keeps its own source when returning to the project")
        parallel.start(followup, access: allow)
        try await wait(parallel)
        let continued = await probe.turns
        try expect(parallel.phase == .done && continued.count == 8 && continued[4].target?.id == original.id,
                   "A second local plan runs to completion without another approval")
        parallel.chooseDesigner(.antigravity, session: original)
        parallel.draft = "Review an existing conversation"
        let explicit = try parallel.request(project: updated, preferred: .antigravity, agent: .antigravity,
                                            selected: original, budgets: [:])
        try expect(explicit.confirm, "Explicitly choosing an existing conversation must restore review")
        parallel.draft = ""

        let denied = EnsembleStore.Access(refresh: { throw EnsembleIssue("Check superseded") },
                                           validate: { _, _ in [:] }, received: {})
        parallel.start(request, access: denied)
        try await wait(parallel)
        let count = await probe.turns.count
        try expect(parallel.phase == .failed("Check superseded") && count == continued.count,
                   "An interrupted permission check cannot rely on stale cached authorization")

        try expect(parallel.prepareHandoff("Review this draft", at: path), "Prepare a fresh handoff after a failure")
        let handoff = try parallel.request(project: project, preferred: .antigravity, agent: .antigravity,
                                          selected: nil, budgets: [:])
        parallel.start(handoff, access: denied)
        try await wait(parallel)
        let retry = try parallel.request(project: project, preferred: .antigravity, agent: .antigravity,
                                        selected: nil, budgets: [:])
        try expect(parallel.phase == .failed("Check superseded") && retry.confirm && retry.goal == handoff.goal,
                   "A failed authorization cannot turn a forwarded retry into an automatic dispatch")

        let empty: EnsembleStore.Budgets = [.codex: .init(percent: 0), .antigravity: .init(percent: 0)]
        parallel.start(request, access: .init(refresh: {}, validate: { _, _ in empty }, received: {}))
        try await wait(parallel)
        let exhausted = await probe.turns.count
        try expect(exhausted == continued.count && !parallel.phase.locked, "Two depleted clients must never start a turn")

        let rejected = Stub()
        let occupied = try EnsembleRequest(project: project, designer: sessions[0], rules: rules,
                                           budgets: [:], goal: "Keep this draft", confirm: true)
        for reason in [CodexWorkflow.ReplyBlock.activeWriter, .runningTurn] {
            let log = Stub()
            delivery.deliver = { turn, _ in
                _ = try await log.send(turn)
                throw reason
            }
            let blocked = EnsembleStore(defaults: defaults, delivery: delivery)
            blocked.chooseProject(path)
            blocked.chooseDesigner(.codex, session: sessions[0])
            blocked.draft = occupied.goal
            blocked.start(occupied, access: allow)
            try expect(blocked.owns(sessions[0].id), "Protect the lead while a request is active")
            try await wait(blocked)
            blocked.approve()
            let attempts = await log.turns
            try expect(blocked.phase == .notSent(reason) && !blocked.phase.locked && !blocked.owns(sessions[0].id) &&
                       blocked.draft == occupied.goal && blocked.selectedSession == sessions[0].id &&
                       attempts.count == 1 && attempts.first?.target?.id == sessions[0].id,
                       "A refused Designer must preserve the draft, without retrying or changing clients")
        }
        let later = Stub()
        delivery.deliver = { turn, _ in
            let result = try await later.send(turn)
            if await later.turns.count > 1 { throw CodexWorkflow.ReplyBlock.runningTurn }
            return result
        }
        let partial = EnsembleStore(defaults: defaults, delivery: delivery)
        partial.start(occupied, access: allow)
        try await wait(partial)
        partial.approve()
        try await wait(partial)
        try expect(partial.phase == .failed(CodexWorkflow.ReplyBlock.runningTurn.rawValue),
                   "A refusal after planning cannot mark the whole run unsent")
        delivery.deliver = { turn, _ in
            _ = try await rejected.send(turn)
            throw EnsembleIssue("Delivery unconfirmed")
        }
        let failed = EnsembleStore(defaults: defaults, delivery: delivery)
        failed.start(request, access: allow)
        try await wait(failed)
        failed.approve()
        let attempts = await rejected.turns.count
        try expect(attempts == 1 && failed.phase == .failed("Delivery unconfirmed"),
                   "Uncertain sends must not be retried on either client")
    }
}
