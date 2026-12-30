import Foundation
@testable import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

@MainActor enum QuotaWorkloadChecks {
    static func run() throws {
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
        try modelPools()
    }

    private static func modelPools() throws {
        let member = AntigravityModelFamily.classifier(for: "Gemini")
        try expect(member("gemini-3") == true && member("claude") == false &&
                   member("Gemini + Claude") == nil && member("pseudogemini") == nil &&
                   member("Gemini + Claude") == nil, "Classify distinct families exactly, including repeated unknowns")
        let claude = AntigravityModelFamily.classifier(for: "Claude")
        let shared = AntigravityModelFamily.classifier(for: "Claude + GPT")
        try expect(claude("gpt-5") == false && shared("gpt-5") == true &&
                   shared("provider-claude-sonnet") == true && shared("Gemini") == false,
                   "Only a shared pool can count both Claude and GPT requests")

        let now = Date(timeIntervalSinceReferenceDate: 790_000_000)
        let calibration = QuotaCalibration()
        let short = Quota(minutes: 300, usedPercent: 30, resets: now.addingTimeInterval(1),
                          observed: now, group: "Claude + GPT")
        let week = Quota(minutes: 10_080, usedPercent: 100, resets: now.addingTimeInterval(200),
                         observed: now, group: "Claude + GPT")
        for rows in [[short, week], [week, short]] {
            let later = now.addingTimeInterval(2)
            let expired = calibration.budget(short, for: .antigravity, cached: false, at: later, pairedWith: rows)
            let exhausted = calibration.budget(week, for: .antigravity, cached: false, at: later, pairedWith: rows)
            try expect(expired.reason == .expired && expired.displayTokens == nil &&
                       exhausted.tokens == 0 && exhausted.percent == 0 && exhausted.windowMinutes == week.minutes,
                       "An expired short window leaves the independent weekly limit intact in either order")
            try expect(calibration.budget(week, for: .antigravity, cached: false, at: now.addingTimeInterval(200),
                                          pairedWith: rows).reason == .expired,
                       "A depleted weekly window expires at its own reset")
        }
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
        let suite = "QuotaCalibration." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var calibration = QuotaCalibration(defaults: defaults, now: now), readings: [Agent: QuotaBudget] = [:]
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
                let before = calibration.budget(q, for: agent, cached: false, at: now)
                try expect(before.tokens == nil, "Wait for the index to cover the whole interval")
                calibration.record([q, q], for: agent, in: library, at: now)
                let progress = calibration.budget(q, for: agent, cached: false, at: now)
                try expect(progress.stillNeeded == 3 - i && progress.windowMinutes == 300,
                           "Show how many complete readings remain for this quota window")
                try expect(progress.minutesToEstimate == ((1...2).contains(i) ? 3 - i : nil),
                           "Only an active, measurable pace can supply an estimate time")
            }
            let latest = quota(agent, 3)
            var value = calibration.budget(latest, for: agent, cached: false, at: now)
            try expect(value.samples == 3, "Repeated reports must not create samples")
            var reopened = QuotaCalibration(defaults: defaults, now: now)
            try expect(reopened.budget(latest, for: agent, cached: false, at: now).tokens == nil,
                       "A saved local rate must never act as a current quota reading")
            reopened.record([latest], for: agent, in: library, at: now)
            try expect(reopened.budget(latest, for: agent, cached: false, at: now) == value,
                       "Reopen calibration with a matching fresh reading and covered profile")
            let drift = quota(agent, 4, change: latest.usedPercent, end: reset.addingTimeInterval(2))
            let drifted = calibration.budget(drift, for: agent, cached: false, at: now)
            try expect(drifted.tokens == value.tokens && value.tokens != nil, "Ignore clock jitter in the same quota window")
            let unconfirmed = quota(agent, 4, change: latest.usedPercent - 1)
            try expect(calibration.budget(unconfirmed, for: agent, cached: false, at: now).tokens == nil,
                       "Do not use a pre-reset rate when the observed percentage goes backwards")
            if agent == .antigravity {
                let next = quota(agent, 4, change: 0, end: now.addingTimeInterval(18_000))
                calibration.record([next], for: agent, in: library, at: now)
                value = calibration.budget(next, for: agent, cached: false, at: now)
            }
            readings[agent] = value
            try expect(calibration.budget(latest, for: agent, cached: true, at: now).percent == nil,
                       "Never use a restored quota for a live estimate")
            try expect(calibration.budget(latest, for: agent, cached: false, at: now.addingTimeInterval(950)).tokens == nil,
                       "Stale intervals are not current capacity")
        }
        try expect(readings[.codex]?.tokens == 2_400_000 && readings[.codex]?.percent == 20 &&
                   readings[.antigravity]?.tokens == 800_000 && readings[.antigravity]?.percent == 100,
                   "The same observed percentage changes produce independent per-provider estimates")
        let week = quota(.codex, 3, minutes: 10_080)
        try expect(calibration.budget(week, for: .codex, cached: false, at: now,
                                      pairedWith: [quota(.codex, 3), week]).tokens == nil,
                   "A measured short window cannot supply an uncalibrated weekly balance")
        guard let encoded = defaults.data(forKey: "ensemble.calibration.v1") else {
            throw AppCheckFailure("The original local quota history key must remain readable")
        }
        let payload = String(decoding: encoded, as: UTF8.self)
        try expect(!payload.contains("Gemini") && !payload.contains("Codex") && !payload.contains("usedPercent"),
                   "Calibration history stores rates without provider details or account percentages")
        _ = QuotaCalibration(defaults: defaults, now: now.addingTimeInterval(8 * 86_400))
        try expect(defaults.data(forKey: QuotaCalibration.historyKey) == nil,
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
        var claude = QuotaCalibration()
        let reports = (0...3).map { step in
            Quota(minutes: 300, usedPercent: Double(step * 2), resets: reset,
                  observed: t.addingTimeInterval(Double(step * 60)), group: "Claude", source: "Antigravity.app")
        }
        for q in reports { claude.record([q], for: .antigravity, in: snapshot, at: now) }
        let remaining = claude.budget(reports.last!, for: .antigravity, cached: false, at: now)
        try expect(remaining.tokens == 94_000, "A Claude model must not spend Gemini's token budget")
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
        var calibration = QuotaCalibration()
        func budget(_ reading: Quota) -> QuotaBudget {
            calibration.budget(reading, for: .antigravity, cached: false, at: now)
        }
        for i in 0...2 {
            calibration.record([report(i, 0.25 + Double(i))], for: .antigravity, in: library, at: now)
        }
        let early = budget(report(2, 2.25))
        try expect(early.displayTokens == 107_525 && early.tokens == nil && early.samples == 2,
                   "A two-sample estimate remains provisional")
        var twoWindows = calibration
        for i in 0...2 {
            let weekly = report(i, 30.25 + Double(i), minutes: 10_080)
            twoWindows.record([weekly], for: .antigravity, in: library, at: now)
        }
        let pair = [report(2, 2.25), report(2, 32.25, minutes: 10_080)]
        let weekly = twoWindows.budget(pair[1], for: .antigravity, cached: false, at: now, pairedWith: pair)
        try expect(weekly.windowMinutes == 10_080 && weekly.percent == 67.75 &&
                   weekly.displayTokens == 74_525 && weekly.tokens == nil,
                   "The weekly estimate uses its own percentage when the short counter is present")
        let rebound = report(3, 1.75)
        calibration.record([rebound], for: .antigravity, in: library, at: now)
        try expect(budget(rebound).samples == 2 && budget(rebound).reason == .recovering &&
                   budget(rebound).minutesToEstimate == nil, "A small recovery cuts the interval, not the measured history")
        let current = report(4, 2.75)
        let week = report(4, 50, minutes: 10_080)
        calibration.record([current, week], for: .antigravity, in: library, at: now)
        try expect(budget(current).tokens == 97_250, "Ignore tokens from the recovered interval")
        var incomplete = library
        incomplete.profiles[.antigravity]?.events = []
        var disconnected = calibration
        let skipped = report(5, 3.75)
        disconnected.record([skipped], for: .antigravity, in: incomplete, at: now)
        let missing = disconnected.budget(skipped, for: .antigravity, cached: false, at: now)
        try expect(missing.reason == .missingUsage && missing.tokens == nil && missing.percent == 96.25,
                   "Keep the provider percentage but withhold token estimates after unmatched consumption")
        let waiting = calibration.budget(week, for: .antigravity, cached: false, at: now, pairedWith: [current, week])
        try expect(waiting.displayTokens == nil && waiting.percent == 50 && waiting.samples == 0 &&
                   waiting.windowMinutes == 10_080, "Keep the weekly window pending while the short one has a figure")
        let resetBack = report(5, 0)
        calibration.record([resetBack], for: .antigravity, in: library, at: now)
        try expect(budget(resetBack).samples == 0, "A large same-window correction still invalidates history")
        try expect(budget(report(4, 2.75, minutes: 60)).reason == .unavailable &&
                   calibration.budget(current, for: .antigravity, cached: true, at: now).reason == .stale &&
                   calibration.budget(current, for: .antigravity, cached: false, at: reset).reason == .expired,
                   "Distinguish unsupported, cached and expired quota from calibration progress")

        // The index is always one provider report behind. Don't starve the previous reading.
        var delayed = QuotaCalibration()
        for i in 0...4 {
            library.refreshed = t.addingTimeInterval(Double(i * 60 - 1))
            delayed.record([report(i, Double(i * 2))], for: .antigravity, in: library, at: now)
        }
        try expect(delayed.budget(report(3, 6), for: .antigravity, cached: false, at: now).samples == 3,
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
        var cold = QuotaCalibration()
        cold.record([codex(3)], for: .codex, in: library, at: now)
        let estimate = cold.budget(codex(3), for: .codex, cached: false, at: now)
        try expect(estimate.samples == 3 && estimate.tokens == 47_000, "Seed from matching, dated Codex changes only once")
        var otherPlan = codex(3)
        otherPlan.planName = "Team"
        cold.record([otherPlan], for: .codex, in: library, at: now)
        try expect(cold.budget(otherPlan, for: .codex, cached: false, at: now).samples == 0,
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
        func trained(_ steps: [Double], save: Bool = false, interrupt: Bool = false) -> QuotaCalibration {
            var result = QuotaCalibration(defaults: save ? defaults : nil, now: now)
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
        let value = measured.budget(short, for: .antigravity, cached: false, at: now, pairedWith: pair)
        try expect(value.basedOnRatio && value.referenceTokens == 15_000 && value.percent == 75 &&
                   value.windowMinutes == 300 && value.tokens == nil && value.displayTokens == 15_000,
                   "Apply the observed capacity ratio to the full window before applying its remaining percent")
        var otherPlan = week
        otherPlan.planName = "Team"
        for peers in [[], [otherPlan], [quota(10_080, 34, 3)], [quota(10_080, 34, group: "Claude")]] {
            let isolated = measured.budget(short, for: .antigravity, cached: false, at: now, pairedWith: peers)
            try expect(isolated.displayTokens == nil, "Only use a simultaneous report from the same pool and plan")
        }
        try expect(measured.budget(short, for: .antigravity, cached: true, at: now, pairedWith: pair).displayTokens == nil,
                   "A restored snapshot cannot drive the conversion")
        for (invalid, q) in [(trained(steps, interrupt: true), short),
                             (trained([5, 10, 15, 35, 55]), quota(300, 55))] {
            let result = invalid.budget(q, for: .antigravity, cached: false, at: now, pairedWith: [week])
            try expect(!result.basedOnRatio, "Do not learn a share across a reset or conflicting intervals")
        }
        // Mutating a copy would still write to the same defaults suite.
        var corrected = trained(steps)
        let later = now.addingTimeInterval(60)
        library.refreshed = later
        let rollback = [quota(300, 0, 5), quota(10_080, 34, 5)]
        corrected.record(rollback, for: .antigravity, in: library, at: later)
        try expect(corrected.budget(rollback[0], for: .antigravity, cached: false, at: later,
                                    pairedWith: rollback).displayTokens == nil,
                   "A correction without a reset must invalidate a previous ratio")
        var changed = trained(steps)
        var switched = pair
        for index in switched.indices { switched[index].planName = "Team" }
        changed.record(switched, for: .antigravity, in: library, at: now)
        try expect(changed.budget(switched[0], for: .antigravity, cached: false, at: now, pairedWith: switched).displayTokens == nil,
                   "Do not carry a measured share to a new plan")
        var reopened = QuotaCalibration(defaults: defaults, now: now)
        let full = [quota(300, 0, reset: 1_800), quota(10_080, 0, reset: 60_000)]
        library.refreshed = now.addingTimeInterval(-1)
        reopened.record(full, for: .antigravity, in: library, at: now)
        let live = reopened.budget(full[0], for: .antigravity, cached: false, at: now, pairedWith: full)
        try expect(live.referenceTokens == 20_000 && live.tokens == nil && live.basedOnRatio && live.awaitingIndex,
                   "A live full window can reuse matching rates while the local index catches up")
        let unknown = QuotaCalibration().budget(full[0], for: .antigravity, cached: false, at: now, pairedWith: full)
        try expect(unknown.displayTokens == nil && AppLanguage.english.estimateLabel(unknown) == "No usage yet",
                   "Full percentages alone do not reveal capacity or imply an ongoing scan")
        // Historical rate-only samples can be matched by BOTH timestamps.
        // Three short observations, two weekly, one common interval.
        var legacy = QuotaCalibration()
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
        let matched = legacy.budget(short, for: .antigravity, cached: false, at: now, pairedWith: pair)
        try expect(!matched.basedOnRatio && matched.displayTokens == nil && matched.tokens == nil,
                   "A single paired interval is not independent of either rate median")
        let remaining = legacy.budget(week, for: .antigravity, cached: false, at: now, pairedWith: pair)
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
        var profile = Profile(), library = Library(), calibration = QuotaCalibration()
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
        func short(_ calibration: QuotaCalibration, _ t: Int, at measured: Int? = nil) -> QuotaBudget {
            let rows = pair(t)
            return calibration.budget(rows[0], for: .antigravity, cached: false, at: time(measured ?? t),
                                      pairedWith: rows)
        }
        let original = short(calibration, 420)
        try expect(original.displayTokens == 7778 && original.basedOnRatio, "Start with a supported paired reference")
        let claude = pair(420, group: "Claude")
        let separate = calibration.budget(claude[0], for: .antigravity, cached: false, at: time(420), pairedWith: claude)
        let mismatched = calibration.budget(pair(420)[0], for: .antigravity, cached: false, at: time(420), pairedWith: claude)
        try expect(separate.displayTokens == 15_556 && mismatched.displayTokens == nil,
                   "Distinct pools observed simultaneously cannot share usage or supply each other's weekly reference")
        var absent = calibration
        absent.record(pair(450), for: .antigravity, in: Library(refreshed: time(449)), at: time(450))
        try expect(short(absent, 450).displayTokens == nil,
                   "A missing profile cannot substantiate an old reference")
        var switched = pair(450)
        for i in switched.indices { switched[i].planName = "Team" }
        library.refreshed = time(449)
        var gap = library, incomplete = calibration
        gap.profiles[.antigravity]?.markIncompleteUsage(from: time(180), through: time(270))
        incomplete.record(pair(450), for: .antigravity, in: gap, at: time(450))
        try expect(short(incomplete, 450).displayTokens == nil,
                   "A newly discovered gap invalidates the previous period reference")
        var interim = library, trailingGap = calibration
        interim.profiles[.antigravity]?.markIncompleteUsage(from: time(422), through: time(443))
        trailingGap.record(pair(450), for: .antigravity, in: interim, at: time(450))
        try expect(short(trailingGap, 450).displayTokens == nil,
                   "An index gap after the last sample must prevent a carried estimate")
        trailingGap.record(pair(450), for: .antigravity, in: library, at: time(450))
        try expect(short(trailingGap, 450).displayTokens == 7778,
                   "Restore a supported reference after the transient index gap is repaired")
        for rows in [switched, pair(450, source: "Other"), pair(450, reset: 605_000),
                     pair(450, week: 35.5), pair(450, week: 37), [pair(450)[0]]] {
            var changed = calibration
            changed.record(rows, for: .antigravity, in: library, at: time(450))
            for q in rows {
                try expect(changed.budget(q, for: .antigravity, cached: false, at: time(450), pairedWith: rows).displayTokens == nil,
                           "Never carry a reference across a different account, period, spend or missing peer")
            }
        }
        for t in [450, 480] {
            let rows = pair(t)
            for lag in [1, 0] {
                library.refreshed = time(t - lag)
                calibration.record(rows, for: .antigravity, in: library, at: time(t))
                let values = rows.map {
                    calibration.budget($0, for: .antigravity, cached: false, at: time(t), pairedWith: rows)
                }
                try expect(values.map(\.displayTokens) == [7778, 24_889] && values.allSatisfy { $0.tokens == nil },
                           "Equivalent Gemini readings must keep both references while the index catches up")
                if lag > 0 {
                    try expect(values.allSatisfy { $0.awaitingIndex },
                               "References held while the index catches up remain provisional")
                }
            }
        }
        try expect(short(calibration, 480, at: 4100).displayTokens == nil,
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
            var calibration = QuotaCalibration()
            profile.quotaLeadIn = [UsageEvent(date: time(-17_790 - gap), tokens: 12_000, requestID: nil, model: "gemini")]
            library.profiles[.antigravity] = profile
            for t in [199, 205, 210] {
                library.refreshed = time(t)
                calibration.record((0...3).map(short), for: .antigravity, in: library, at: time(t))
                let value = calibration.budget(short(3), for: .antigravity, cached: false, at: time(t))
                if gap < 18_000 {
                    try expect(value.displayTokens == nil && value.reason == .variable,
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
        var calibration = QuotaCalibration(defaults: defaults, now: now)
        for i in 0...3 {
            calibration.record([week(Double(i - 3) * 60, 0.25 + Double(i))],
                               for: .antigravity, in: library, at: now)
        }
        let full = week(0, 0, reset: 604_800)
        func replay(_ profile: Profile, lag: Double = 0) -> QuotaBudget {
            var saved = QuotaCalibration(defaults: defaults, now: now)
            var scan = Library(refreshed: now.addingTimeInterval(-lag))
            scan.profiles[.antigravity] = profile
            saved.record([full], for: .antigravity, in: scan, at: now)
            return saved.budget(full, for: .antigravity, cached: false, at: now)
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
        var covered = QuotaCalibration(defaults: defaults, now: now)
        let half = week(0, 50)
        covered.record([half], for: .antigravity, in: library, at: now)
        let result = covered.budget(half, for: .antigravity, cached: false, at: now)
        try expect(result.referenceTokens == 100_000_000 && result.tokens == nil && result.basedOnPeriod,
                   "Use observed spend since reset, without converting a provisional result to dispatch capacity")
        var active = profile
        active.quotaLeadIn = [event(-600_000, 1)]
        active.events[0] = event(-40_000, 48_800_000, cached: 45_000_000)
        library.profiles[.antigravity] = active
        var spent = QuotaCalibration(defaults: defaults, now: now)
        spent.record([half], for: .antigravity, in: library, at: now)
        let current = spent.budget(half, for: .antigravity, cached: false, at: now)
        try expect(current.referenceTokens == 50_000_000 && current.tokens == nil && current.basedOnPeriod,
                   "The current window alone has already exceeded the sampled full capacity")
        var gap = profile
        gap.markIncompleteUsage(from: now.addingTimeInterval(-50_000), through: now)
        library.profiles[.antigravity] = gap
        var incomplete = QuotaCalibration(defaults: defaults, now: now)
        incomplete.record([half], for: .antigravity, in: library, at: now)
        try expect(incomplete.budget(half, for: .antigravity, cached: false, at: now).displayTokens == nil,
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
        func value(_ profile: Profile, _ readings: [Quota]) -> QuotaBudget {
            var library = Library(refreshed: now)
            library.profiles[.antigravity] = profile
            var calibration = QuotaCalibration()
            calibration.record(readings, for: .antigravity, in: library, at: now)
            return calibration.budget(readings[0], for: .antigravity, cached: false, at: now, pairedWith: readings)
        }
        let weekly = value(profile, [week, short])
        try expect(weekly.percent == 75 && weekly.windowMinutes == 10_080 && weekly.displayTokens == 12_000 &&
                   weekly.basedOnPeriod && weekly.samples == 0 && weekly.tokens == nil,
                   "Show a single weekly reference using matched Gemini events including the partial eighth calendar day")
        try expect(value(profile, [short, week]).displayTokens == nil,
                   "The short window cannot borrow an unrelated weekly reference")
        try expect(value(profile, [short]).displayTokens == nil, "Do not use a weekly estimate for the five-hour window")
        var library = Library(refreshed: now)
        library.profiles[.antigravity] = profile
        var history = QuotaCalibration()
        history.record([week], for: .antigravity, in: library, at: now)
        var switched = week
        switched.planName = "New plan"
        history.record([switched], for: .antigravity, in: library, at: now)
        try expect(history.budget(switched, for: .antigravity, cached: false, at: now).displayTokens == nil,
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
        func replay(_ extra: Quota, gap: Bool = false, lag: Bool = false, last: Quota? = nil) -> QuotaBudget {
            var profile = Profile()
            profile.available = true
            profile.quotaChanges = [report(-20, 40), extra, report(-600, 35), report(-1200, 30)]
            profile.events = [-900, -700, -300, -100].map {
                UsageEvent(date: now.addingTimeInterval(Double($0)), tokens: 2500, requestID: nil)
            }
            if gap { profile.markIncompleteUsage(from: now.addingTimeInterval(-900), through: now) }
            var library = Library(refreshed: now.addingTimeInterval(lag ? -1 : 0))
            library.profiles[.codex] = profile
            var calibration = QuotaCalibration()
            let q = last ?? live
            calibration.record([q], for: .codex, in: library, at: now)
            return calibration.budget(q, for: .codex, cached: false, at: now)
        }
        let untyped = report(-500, 36, plan: nil)
        for lag in [false, true] {
            let value = replay(untyped, lag: lag)
            try expect(value.displayTokens == 61_000 && value.basedOnPeriod && value.tokens == nil &&
                       value.percent == 61,
                       "A delayed integer report cannot erase two matching spans or change the live percentage")
        }
        for other in [report(-500, 36, plan: "Team"), report(-500, 36, drift: 3600), report(-500, 14)] {
            try expect(replay(other).displayTokens == nil, "Do not bridge other plans, resets or large counter reversals")
        }
        try expect(replay(untyped, gap: true).displayTokens == nil &&
                   replay(untyped, last: report(0, 10)).displayTokens == nil,
                   "Never project across incomplete usage or a reset-like correction")
    }

    private static func independentInstallations() throws {
        // Identical counters, plans and clocks. Only the local usage differs.
        let now = Date(timeIntervalSinceReferenceDate: 790_000_000)
        for larger in [Agent.codex, .antigravity] {
            let name = "LocalCapacity." + UUID().uuidString
            let defaults = UserDefaults(suiteName: name)!
            defer { defaults.removePersistentDomain(forName: name) }
            var calibration = QuotaCalibration(defaults: defaults, now: now)
            try expect(defaults.data(forKey: QuotaCalibration.historyKey) == nil,
                       "A new installation must not inherit another installation’s history")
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
                    let value = calibration.budget(q, for: agent, cached: false, at: now)
                    if i == 0 {
                        try expect(value.displayTokens == nil,
                                   "A percentage alone must not inherit another installation's capacity")
                    } else if i == 2 {
                        try expect(value.displayTokens == volume * 25 && value.tokens == nil,
                                   "Learn the local tokens per point at the same 50 percent remaining")
                    }
                }
            }
        }
    }

    private static func workloadCalibration() throws {
        let now = Date(timeIntervalSinceReferenceDate: 790_000_000)
        let neon = "Gemini Neon (High)"
        func request(_ offset: Int, input: Int = 0, cached: Int = 0, output: Int = 0,
                     model: String? = "Gemini Neon") -> UsageEvent {
            UsageEvent(date: now.addingTimeInterval(Double(offset)), tokens: input + cached + output,
                       requestID: nil, inputTokens: input, cachedTokens: cached, outputTokens: output, model: model)
        }
        // All samples end exactly on a reading. The event at the initial
        // boundary contributes to the reference mix, never to the first drop.
        func replay(_ context: [UsageEvent], requests: [UsageEvent], minutes: Int = 10_080,
                    agent: Agent = .antigravity, lag: Bool = false, gap: Bool = false,
                    changePlan: Bool = false) -> QuotaBudget {
            var profile = Profile()
            profile.available = true
            profile.quotaLeadIn = context
            profile.events = requests
            if gap { profile.markIncompleteUsage(from: now.addingTimeInterval(-200), through: now) }
            var library = Library(refreshed: now)
            library.profiles[agent] = profile
            var calibration = QuotaCalibration()
            let group = agent == .antigravity ? "Gemini" : ""
            for step in 0...requests.count {
                let time = now.addingTimeInterval(Double(step - requests.count) * 60)
                let measured = Quota(minutes: minutes, usedPercent: Double(step * 2), resets: now.addingTimeInterval(1),
                                     observed: time, group: group, source: agent.name)
                calibration.record([measured], for: agent, in: library, at: now)
            }
            let reset = now.addingTimeInterval(60)
            var reading = Quota(minutes: minutes, usedPercent: 0, resets: reset.addingTimeInterval(Double(minutes * 60)),
                                observed: reset, group: group, source: agent.name)
            if changePlan { reading.planName = "Different plan" }
            library.refreshed = lag ? now : reset
            calibration.record([reading], for: agent, in: library, at: reset)
            return calibration.budget(reading, for: agent, cached: false, at: reset)
        }
        for agent in [Agent.codex, .antigravity] {
            let model = agent == .codex ? "GPT-6.3 Astra" : neon
            for scale in [1, 47] {
                let cold = [-120, -60, 0].map { request($0, input: 2_000 * scale, model: model) }
                let recent = [request(-180, cached: 820_000 * scale, model: model)]
                // Per 2 points, 2k fresh. Recent mix costs the same as
                // 6k fresh + 820k cache reads at 5% of fresh.
                let expected = Int((100_000.0 * Double(scale) * 826 / 47).rounded())
                for minutes in [300, 10_080] {
                    for lag in [true, false] {
                        let value = replay(recent, requests: cold, minutes: minutes, agent: agent, lag: lag)
                        try expect(value.basedOnWorkload && value.referenceTokens == expected && value.tokens == nil,
                                   "Apply relative mix and scale, including immediately after reset")
                    }
                }
                try expect(replay([], requests: cold, agent: agent).tokens == 100_000 * scale,
                           "Do not disturb a directly measured flat rate")
                try expect(replay(recent, requests: cold, agent: agent, changePlan: true).displayTokens == nil,
                           "Never import an estimate into another plan")
            }
        }

        let mixed = [request(-120, input: 2_000), request(-60, cached: 40_000), request(0, output: 400)]
        let result = replay([], requests: mixed)
        try expect(result.basedOnWorkload && result.displayTokens == 706_667,
                   "Equal work across input, cache and output should not look like volatile capacity")
        let otherPool = [request(-300, output: 1_000_000, model: "Claude Sonnet 5.5")]
        try expect(replay(otherPool, requests: mixed) == result, "Other pools cannot shift the target mix")
        let cheaper = [request(-300, input: 6_000, model: "Gemini Helium")]
        try expect(replay(cheaper, requests: mixed).displayTokens == 537_778,
                   "Account for different models in the same pool")
        let unknown = [request(-300, input: 300_000, model: nil)]
        try expect(replay(unknown, requests: mixed).displayTokens == nil, "Do not assign unclassified activity")
        try expect(replay([], requests: mixed, gap: true).displayTokens == nil, "Do not learn across missing data")
        var invalid = mixed
        invalid[1] = UsageEvent(date: mixed[1].date, tokens: 40_000, requestID: nil, inputTokens: 1,
                                cachedTokens: 40_000, outputTokens: 0, model: neon)
        try expect(replay([], requests: invalid).displayTokens == nil, "Never normalize inconsistent counters")
        let flat = (-4...0).map { request($0 * 60, input: 2_000) }
        // Earlier usage contradicts the raw full projection but the five
        // matched intervals disprove extrapolation from the old cache mix.
        try expect(replay([request(-400, cached: 800_000)], requests: flat).displayTokens == nil,
                   "Reject a correction that performs worse in rolling holdouts")
    }
}
