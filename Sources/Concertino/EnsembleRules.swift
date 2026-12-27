import ConcertinoCore
import CryptoKit
import Foundation

enum EnsembleRole: String, CaseIterable, Codable, Identifiable, Sendable {
    case worker = "Worker", designer = "Designer", qc = "QC", planner = "Planner", composer = "Composer"
    var id: Self { self }

    var usesDesignEffort: Bool { self == .designer || self == .planner }

    var choices: [EnsembleRules.Choice] {
        var options: [EnsembleRules.Choice] = [.codex, .antigravity]
        if self != .composer { options.insert(.automatic, at: 0) }
        if self == .qc { options.append(.crossCheck) }
        if self == .worker || self == .planner || self == .qc { options.append(.followDesigner) }
        return options
    }

    var fallback: Agent { usesDesignEffort || self == .composer ? .antigravity : .codex }
}

struct EnsembleRules: Codable, Equatable, Sendable {
    enum Choice: String, Codable, Sendable {
        case automatic, codex, antigravity, crossCheck, followDesigner
    }

    enum Effort: String, Codable, CaseIterable, Sendable {
        case inherited, high, maximum
    }

    /// A selection belongs to a client. Never carry a model ID over to its
    /// peer on a quota handoff. Optional to preserve saved alpha.7 rules.
    struct ModelSetting: Codable, Equatable, Sendable {
        let id: String
        let title: String
        var effort: String?

        init(_ model: ReplyCatalog.Model, preferred: String? = nil) {
            id = model.id
            title = model.title
            effort = preferred.flatMap { model.efforts.contains($0) ? $0 : nil } ?? model.requiredEffort
        }

        func options(in catalog: ReplyCatalog) throws -> ReplyOptions {
            guard let current = catalog.models.first(where: { $0.id == id }),
                  effort.map(current.efforts.contains) ?? (current.requiredEffort == nil) else {
                throw EnsembleIssue("The selected model or effort is no longer available. Check Models & effort.")
            }
            return ReplyOptions(model: current.id, effort: effort)
        }
    }

    private(set) var models: [Agent: ModelSetting]?

    mutating func select(_ setting: ModelSetting?, for agent: Agent) {
        var choices = models ?? [:]
        choices[agent] = setting
        models = choices.isEmpty ? nil : choices
    }

    var usesClaude: Bool {
        models?[.antigravity]?.id.lowercased().hasPrefix("claude") == true
    }

    private var effortByAgent: [Agent: Effort]?

    func defaultEffort(for agent: Agent) -> Effort {
        effortByAgent?[agent] ?? effort
    }

    mutating func setEffort(_ level: Effort, for agent: Agent) {
        var values = effortByAgent ?? [:]
        values[agent] = level
        effortByAgent = values
    }

    var useCapacity = true
    var effort: Effort = .high
    private var overrides: [EnsembleRole: Choice] = [:]

    subscript(role: EnsembleRole) -> Choice {
        get {
            if let value = overrides[role], role.choices.contains(value) { return value }
            return role == .composer ? .antigravity : .automatic
        }
        set { if role.choices.contains(newValue) { overrides[role] = newValue } }
    }

    /// The explanation in Preferences and the two dispatch paths must use
    /// the same decision. Percentages alone aren't comparable across clients.
    enum Allocation: Equatable {
        case roles, awaitingEstimates, equal, moreTokens(Agent)
    }

    func allocation(in budgets: [Agent: EnsembleBudget]) -> Allocation {
        guard useCapacity else { return .roles }
        guard let left = budgets[.codex], let right = budgets[.antigravity],
              !left.depleted, !right.depleted,
              let a = left.tokens ?? left.projection?.tokens, a > 0,
              let b = right.tokens ?? right.projection?.tokens, b > 0 else { return .awaitingEstimates }
        // A missing window can only lower a client's usable capacity. Its
        // known limit can rule it out, but cannot make it the winner.
        guard (a >= b ? left : right).projection?.partial != true else { return .awaitingEstimates }
        // Avoid moving roles on small fluctuations in a projected balance.
        if left.projection != nil || right.projection != nil {
            guard Double(max(a, b)) >= Double(min(a, b)) * 1.25 else { return .equal }
        }
        guard a != b else { return .equal }
        return .moreTokens(a > b ? .codex : .antigravity)
    }

    /// Keep preferences separate from the assignment for a specific run. A
    /// confirmed outage may move pending work but never an in-flight message.
    func assignments(_ budgets: [Agent: EnsembleBudget], designer: Agent? = nil,
                     transferIfEmpty: Bool = true) -> [EnsembleRole: Agent] {
        let allocation = allocation(in: budgets)
        var result: [EnsembleRole: Agent] = [:]
        for role in [EnsembleRole.designer, .worker, .planner, .qc, .composer] {
            if role == .designer, let designer {
                result[role] = transferIfEmpty ? Self.available(designer, in: budgets) : designer
                continue
            }
            switch self[role] {
            case .codex: result[role] = .codex
            case .antigravity: result[role] = .antigravity
            case .followDesigner: result[role] = result[.designer]
            case .crossCheck: result[role] = result[.worker] == .codex ? .antigravity : .codex
            case .automatic:
                if case .moreTokens(let larger) = allocation {
                    result[role] = role.usesDesignEffort ? (larger == .codex ? .antigravity : .codex) : larger
                } else {
                    result[role] = role.fallback
                }
            }
            if transferIfEmpty, let agent = result[role] { result[role] = Self.available(agent, in: budgets) }
        }
        return result
    }

    static func available(_ preferred: Agent, in budgets: [Agent: EnsembleBudget]) -> Agent {
        let other: Agent = preferred == .codex ? .antigravity : .codex
        guard budgets[preferred]?.depleted == true, let spare = budgets[other], !spare.depleted,
              let left = spare.percent, left > 0 else { return preferred }
        return other
    }
}

/// Estimates are local observations, never a conversion supplied by either
/// provider. Never route by comparing raw percentages across subscriptions.
struct EnsembleBudget: Equatable, Codable, Sendable {
    var percent: Double?
    var tokens: Int?
    static let minimumSamples = 3
    var samples = 0
    var windowMinutes: Int?
    var minutesToEstimate: Int?
    // Keep measured balances distinct from projections in both clients.
    struct Projection: Equatable, Codable, Sendable {
        let tokens: Int
        let partial: Bool
    }
    var projection: Projection?
    enum Reason: Equatable, Sendable {
        case unavailable, stale, expired, noReset, indexing, missingUsage, variable, recovering
    }
    var reason: Reason?
    var referenceTokens: Int?
    var basedOnPeriod = false
    var basedOnRatio = false
    var basedOnWorkload = false
    var displayTokens: Int? { tokens ?? referenceTokens }
    var pendingWindow: Int?
    private enum CodingKeys: CodingKey { case percent, tokens, samples, windowMinutes, minutesToEstimate, projection }
    var stillNeeded: Int { max(0, Self.minimumSamples - samples) }
    var depleted: Bool { percent == 0 || tokens == 0 }
}

struct EnsembleCalibration {
    static let historyKey = "ensemble.calibration.v1"
    private static let lifetime: TimeInterval = 7 * 86_400

    // Keep only observed rates and times. Never restore a quota, account,
    // project, token log or message from this cache.
    private struct Sample: Codable, Equatable {
        let end: Date
        let rate: Double
        let seconds: TimeInterval
        // nil identifies rate-only samples (including Codex log replay).
        // Zero excludes a weekly interval after a reset or clipped counter.
        var shortShare: Double?

        var start: Date { end.addingTimeInterval(-seconds) }

        func valid(at now: Date) -> Bool {
            (0...EnsembleCalibration.lifetime).contains(now.timeIntervalSince(end)) &&
                rate > 0 && rate.isFinite && seconds > 0 && seconds <= 3600
        }
    }

    // Both counters must describe the very same spend. A five-hour window
    // may consume several measurable intervals before the weekly one ticks.
    private static func companion(of quota: Quota, in readings: [Quota]) -> Quota? {
        readings.first {
            $0.minutes == (quota.minutes == 300 ? 10_080 : 300) &&
            $0.observed == quota.observed && $0.displayGroup == quota.displayGroup &&
            $0.source == quota.source && $0.planName == quota.planName &&
            $0.resets != nil && !$0.hasEnded(at: quota.observed) && (0...100).contains($0.usedPercent)
        }
    }

    private struct Key: Hashable {
        let agent: Agent
        let minutes: Int
        let group: String

        init(_ agent: Agent, _ q: Quota) {
            self.agent = agent
            minutes = q.minutes
            group = q.displayGroup.lowercased()
        }

        func historyID(for q: Quota) -> String {
            let parts = [agent.rawValue, String(minutes), group, q.source, q.planName ?? ""]
            return Data(SHA256.hash(data: Data(parts.joined(separator: "\u{1f}").utf8))).base64EncodedString()
        }
    }

    // Predict the volume of work possible at the recent request mix. The
    // provider's observed percentage drops are the ONLY measure of capacity.
    // Relative weights cancel between a sample and the target mix.
    private struct WorkloadFit {
        let rate: Double
        let count: Int
        let oldest: Date

        init?(_ samples: [Sample], snapshots: [Date: TokenWorkload], target: Double) {
            func median(_ values: [Double]) -> Double {
                let sorted = values.sorted()
                return (sorted[sorted.count / 2] + sorted[(sorted.count - 1) / 2]) / 2
            }
            var raw = [Double](), weighted = [Double](), drops = [Double]()
            var rawErrors = [Double](), weightedErrors = [Double]()
            var through = Date.distantPast
            for sample in samples {
                guard sample.start.timeIntervalSince(through) >= -0.0001,
                      let before = snapshots[sample.start], let after = snapshots[sample.end],
                      let units = after.unitsPerToken(since: before) else { continue }
                let drop = (after.tokens - before.tokens) / sample.rate
                guard (0.9999...100.0001).contains(drop) else { continue }
                through = sample.end
                drops.append(drop)
                // Replay in time order. The next interval's composition and
                // quota drop must both be unknown at prediction time.
                if raw.count >= 2, let prefix = before.unitsPerToken() {
                    rawErrors.append(abs(median(raw) / sample.rate - 1))
                    weightedErrors.append(abs(median(weighted) / prefix / sample.rate - 1))
                }
                raw.append(sample.rate)
                weighted.append(sample.rate * units)
            }
            guard let first = samples.first, weighted.count >= 2, weighted.count * 4 >= samples.count * 3 else { return nil }
            // With enough holdouts, reject a correction that fails to beat
            // the flat model. Sparse fits only fill a missing display value.
            if rawErrors.count >= 3, median(weightedErrors) >= median(rawErrors) { return nil }
            let center = median(weighted)
            // Tiny counter movements have the greatest relative rounding
            // error. Require agreement on most of the observed spend as
            // well as a majority of independent intervals.
            let inliers = weighted.indices.filter { weighted[$0] >= center / 2 && weighted[$0] <= center * 2 }
            guard center.isFinite, center > 0, inliers.count * 2 > weighted.count,
                  inliers.map({ drops[$0] }).reduce(0, +) >= 0.75 * drops.reduce(0, +) else { return nil }
            rate = median(inliers.map { weighted[$0] }) / target
            count = inliers.count
            oldest = first.end
        }
    }

    private struct RecentUsage {
        let refreshed: Date
        let series: [String: [Sample]]
        var fits = [String: WorkloadFit]()
        var weekly = 0.0
        var peakFiveHours = 0.0

        init(profile: Profile, agent: Agent, group: String, refreshed: Date, series: [String: [Sample]]) {
            self.refreshed = refreshed
            self.series = series
            let start = refreshed.addingTimeInterval(-EnsembleCalibration.lifetime)
            let shortDuration: TimeInterval = 5 * 3600
            var buckets = [Double](repeating: 0, count: Int(ceil(EnsembleCalibration.lifetime / shortDuration)))
            // Prefix totals at the interval boundaries give exact (start, end]
            // matches in one pass. Keep no event or request IDs in this cache.
            let boundaries = Set(series.values.flatMap { $0.flatMap { [$0.start, $0.end] } })
                .filter { $0 >= start && $0 <= refreshed }.sorted()
            var snapshots = [Date: TokenWorkload]()
            var index = 0, workload = TokenWorkload()
            func snapshot(before date: Date) {
                while index < boundaries.count && boundaries[index] < date {
                    snapshots[boundaries[index]] = workload
                    index += 1
                }
            }
            for events in [profile.quotaLeadIn, profile.events] {
                for event in events where event.date > start && event.date <= refreshed && event.tokens > 0 {
                    if agent == .antigravity && !Self.matches(event.model, group: group) {
                        if event.model?.isEmpty != false && !boundaries.isEmpty {
                            snapshot(before: event.date)
                            workload.add(event) // unknown pool, never a matched interval
                        }
                        continue
                    }
                    if !boundaries.isEmpty {
                        snapshot(before: event.date)
                        workload.add(event)
                    }
                    let slot = Int(refreshed.timeIntervalSince(event.date) / shortDuration)
                    buckets[slot] += Double(event.tokens)
                    weekly += Double(event.tokens)
                }
            }
            peakFiveHours = buckets.max() ?? 0
            guard !profile.hasIncompleteUsage(since: start, through: refreshed),
                  let target = workload.unitsPerToken() else { return }
            snapshot(before: .distantFuture)
            for (id, samples) in series {
                fits[id] = WorkloadFit(samples, snapshots: snapshots, target: target)
            }
        }

        static func matches(_ model: String?, group: String) -> Bool {
            guard let name = model?.lowercased() else { return false }
            if group == "Gemini" { return name.contains("gemini") }
            return name.contains("claude") || (group == "Claude + GPT" && name.contains("gpt"))
        }

        func contradicts(_ tokens: Int, quota: Quota) -> Bool {
            // Even a window-length slice can span a reset. Allow two full
            // allowances before vetoing an extrapolation. Never inflate it.
            let recent = quota.minutes == 300 ? peakFiveHours : weekly
            let full = Double(tokens) * 100 / quota.remainingPercent
            return recent > 2 * full
        }
    }

    private struct Window {
        var baseline: Quota
        var latest: Quota
        var samples: [Sample] = []
        var reason: EnsembleBudget.Reason?
        var periodRate: Double?
        var periodInterrupted = false
        var shortAtBaseline: Quota?
        var previousShort: Quota?

        // Integer readings include rounding noise at both ends. A fractional
        // observation can resolve a smaller change without counting a refresh.
        private func minimumDrop(to q: Quota) -> Double {
            func fractional(_ value: Double) -> Bool { abs(value.rounded() - value) > 0.0001 }
            return fractional(baseline.usedPercent) || fractional(q.usedPercent) ? 1 : 2
        }

        // The same window can be reported with a few seconds of clock drift.
        private func sameReset(_ q: Quota) -> Bool {
            guard let next = q.resets, let previous = latest.resets else { return false }
            return abs(next.timeIntervalSince(previous)) <= 5
        }

        func estimate(for q: Quota, at now: Date) -> EnsembleBudget {
            let pct = q.remainingPercent
            var budget = EnsembleBudget(percent: pct, windowMinutes: q.minutes)
            guard q.source == latest.source, q.planName == latest.planName,
                  q.observed >= latest.observed, q.usedPercent >= latest.usedPercent,
                  sameReset(q) else {
                budget.reason = q.resets == nil ? .noReset : .indexing
                return budget
            }
            let valid = samples.filter { $0.valid(at: now) }
            let n = valid.count
            budget.samples = n
            budget.reason = reason
            guard reason != .missingUsage else { return budget }
            if n >= 2 {
                let rates = valid.map(\.rate).sorted()
                let median = (rates[n / 2] + rates[(n - 1) / 2]) / 2
                let consistent = rates.filter { (median / 2...median * 2).contains($0) }
                guard consistent.count * 4 >= 3 * n,
                      let low = consistent.first, let high = consistent.last,
                      high <= low * 2 || n > EnsembleBudget.minimumSamples,
                      let tokens = Int(exactly: (median * pct).rounded()) else {
                    budget.reason = .variable
                    return budget
                }
                if n >= EnsembleBudget.minimumSamples {
                    budget.tokens = max(1, tokens)
                    budget.reason = nil
                    return budget
                }
                if reason == nil { budget.referenceTokens = max(1, tokens) }
            } else if reason == nil, let periodRate,
                      let tokens = Int(exactly: (periodRate * pct).rounded()) {
                budget.referenceTokens = max(1, tokens)
                budget.basedOnPeriod = true
            }
            // Stop projecting a time during idle periods or close to a reset.
            guard reason == nil, let last = valid.last, let reset = q.resets,
                  last.end >= reset.addingTimeInterval(-Double(q.minutes) * 60),
                  now.timeIntervalSince(last.end) <= max(300, 2 * last.seconds) else { return budget }
            let step = minimumDrop(to: q)
            let partial = min(1, max(0, (q.usedPercent - baseline.usedPercent) / step))
            let needed = Double(budget.stillNeeded) - partial
            let seconds = valid.map(\.seconds).reduce(0, +) / Double(n) * needed
            if needed > 0, pct >= needed * step, reset.timeIntervalSince(now) > seconds {
                budget.minutesToEstimate = max(1, Int(ceil(seconds / 60)))
            }
            return budget
        }

        // Local Codex token reports already carry quota changes. Replay only
        // the current reset, with a known matching plan and no duplicate span.
        // A live reading covered by the index is still required to get here.
        static func start(_ q: Quota, for agent: Agent, profile: Profile, saved: [Sample]) -> Window {
            let empty = Window(baseline: q, latest: q, samples: saved)
            guard agent == .codex, q.planName != nil, let reset = q.resets,
                  saved.count < EnsembleBudget.minimumSamples else { return empty }
            let start = max(saved.last?.end ?? .distantPast, reset.addingTimeInterval(-Double(q.minutes) * 60))
            let changes = profile.quotaChanges.filter {
                $0.minutes == q.minutes && $0.observed >= start && $0.observed < q.observed &&
                $0.source == q.source && $0.group == q.group && $0.planName == q.planName &&
                abs(($0.resets ?? .distantPast).timeIntervalSince(reset)) <= 5 &&
                (0...100).contains($0.usedPercent)
            }.sorted { $0.observed < $1.observed }
            guard let first = changes.first else { return empty }
            var window = Window(baseline: first, latest: first, samples: saved)
            for change in changes.dropFirst() { window.record(change, for: agent, profile: profile) }
            return window
        }

        mutating func record(_ q: Quota, for agent: Agent, profile: Profile, short: Quota? = nil) {
            if q == baseline {
                shortAtBaseline = short
                previousShort = short
            }
            guard q.observed > latest.observed else { return }
            if let previousShort, let short, let reset = short.resets, let previous = previousShort.resets {
                if abs(reset.timeIntervalSince(previous)) > 5 || short.usedPercent < previousShort.usedPercent {
                    shortAtBaseline = nil
                }
            } else {
                shortAtBaseline = nil
            }
            defer {
                previousShort = short
                if baseline == q { shortAtBaseline = short }
            }
            let elapsed = q.observed.timeIntervalSince(baseline.observed)
            let changed = q.source != latest.source || q.planName != latest.planName
            let recovery = latest.usedPercent - q.usedPercent
            if changed || recovery > 0 || !sameReset(q) || elapsed > 3600 {
                // A different provider, account, reset boundary or missing span
                // must never supply the denominator for the next interval.
                // Gemini can gradually return fractions of a point while idle.
                // End the interval, but don't erase a week of measured rates.
                let gradual = agent == .antigravity && recovery > 0 && recovery <= 1 &&
                    !changed && sameReset(q) && minimumDrop(to: q) == 1
                if changed || (recovery > 0 && sameReset(q) && !gradual) {
                    samples.removeAll()
                }
                periodInterrupted = sameReset(q) && (periodInterrupted || changed || recovery > 0)
                reason = gradual ? .recovering : nil
                baseline = q
                latest = q
                return
            }
            latest = q
            let points = q.usedPercent - baseline.usedPercent
            if points == 0, (profile.events.last?.date ?? .distantPast) <= baseline.observed {
                baseline = q
            }
            guard points + 0.0001 >= minimumDrop(to: q) else { return }
            let start = baseline.observed
            baseline = q
            reason = .missingUsage
            guard let tokens = Self.usage(for: agent, profile: profile, from: start, to: q, wholePeriod: false)
            else { return }
            reason = nil
            var sample = Sample(end: q.observed, rate: tokens / points, seconds: elapsed,
                                shortShare: short == nil ? nil : 0)
            if let short, let initial = shortAtBaseline, initial.observed == start,
               short.usedPercent < 100, q.usedPercent < 100 {
                let shortPoints = short.usedPercent - initial.usedPercent
                // Equal work costs a larger fraction of the smaller window.
                // Ignore tiny, rounded changes and counters clipped at zero.
                if shortPoints >= max(2, points) { sample.shortShare = points / shortPoints }
            }
            samples.append(sample)
            if samples.count > 24 { samples.removeFirst(samples.count - 24) }
        }

        // The provider gives us the end of its own window. Use the matching
        // consumption since that window began, never the chart's calendar week.
        // This is a display estimate only. It creates no calibration samples.
        mutating func updatePeriodRate(for agent: Agent, profile: Profile) {
            periodRate = nil
            let q = latest
            guard (samples.count < 2 || agent == .antigravity), reason == nil, !periodInterrupted,
                  let end = q.resets, q.usedPercent >= 5, q.remainingPercent > 0 else { return }
            let start = end.addingTimeInterval(-Double(q.minutes) * 60)
            guard start < q.observed,
                  let earliest = profile.quotaLeadIn.first?.date ?? profile.events.first?.date,
                  earliest <= start else { return }
            if agent == .codex {
                guard let plan = q.planName, !profile.quotaChanges.contains(where: {
                    $0.minutes == q.minutes && $0.observed >= start && $0.observed <= q.observed &&
                    ($0.planName != plan || abs(($0.resets ?? .distantPast).timeIntervalSince(end)) > 5)
                }) else { return }
            }
            if let tokens = Self.usage(for: agent, profile: profile, from: start, to: q, wholePeriod: true) {
                periodRate = tokens / q.usedPercent
            }
        }

        // Parallel Codex sessions can report a slightly older integer counter
        // after a newer one. Keep routing strict, but use two independently
        // measured stretches of this cycle for a projection.
        static func codexReference(_ q: Quota, profile: Profile, indexedThrough: Date) -> Double? {
            guard let plan = q.planName, let reset = q.resets, q.usedPercent >= 10,
                  q.remainingPercent > 0, !profile.quotaChanges.isEmpty else { return nil }
            let start = reset.addingTimeInterval(-Double(q.minutes) * 60)
            let end = min(indexedThrough, q.observed)
            var points = profile.quotaChanges.filter {
                $0.minutes == q.minutes && $0.group == q.group &&
                $0.observed >= start && $0.observed <= end
            }
            if q.observed <= end { points.append(q) }
            points.sort { $0.observed < $1.observed }
            var anchors = [Quota]()
            for point in points {
                let drift = abs((point.resets ?? .distantPast).timeIntervalSince(reset))
                guard point.source == q.source, point.planName == nil || point.planName == plan,
                      drift <= 60 else {
                    anchors.removeAll(keepingCapacity: true)
                    continue
                }
                // Untyped and imprecisely dated readings cannot anchor a rate.
                guard point.planName == plan, drift <= 5, (0...100).contains(point.usedPercent) else { continue }
                if let last = anchors.last {
                    let delayed = point.observed.timeIntervalSince(last.observed) <= 120
                    if point.usedPercent + 2 < last.usedPercent || (!delayed && point.usedPercent < last.usedPercent) {
                        anchors.removeAll(keepingCapacity: true)
                    } else if point.usedPercent <= last.usedPercent || point.observed <= last.observed {
                        continue
                    }
                }
                anchors.append(point)
            }
            guard let first = anchors.first, let last = anchors.last,
                  abs(last.usedPercent - q.usedPercent) <= 2,
                  !profile.hasIncompleteUsage(since: first.observed, through: q.observed) else { return nil }
            // Five points on each side keeps integer rounding noise small.
            let center = (first.usedPercent + last.usedPercent) / 2
            guard let middle = anchors.min(by: { abs($0.usedPercent - center) < abs($1.usedPercent - center) }),
                  middle.usedPercent - first.usedPercent >= 5, last.usedPercent - middle.usedPercent >= 5,
                  let early = usage(for: .codex, profile: profile, from: first.observed, to: middle, wholePeriod: false),
                  let late = usage(for: .codex, profile: profile, from: middle.observed, to: last, wholePeriod: false)
            else { return nil }
            let a = early / (middle.usedPercent - first.usedPercent)
            let b = late / (last.usedPercent - middle.usedPercent)
            guard max(a, b) <= 2 * min(a, b) else { return nil }
            return (early + late) / (last.usedPercent - first.usedPercent)
        }

        private static func usage(for agent: Agent, profile: Profile, from start: Date, to q: Quota,
                                  wholePeriod: Bool) -> Double? {
            guard !profile.hasIncompleteUsage(since: start, through: q.observed, includingStart: wholePeriod)
            else { return nil }
            let group = q.displayGroup
            var tokens = 0.0, unidentified = 0.0, count = 0
            for events in [profile.quotaLeadIn, profile.events] {
                var low = 0, high = events.count
                while low < high {
                    let mid = low + (high - low) / 2
                    let date = events[mid].date
                    if date < start || (!wholePeriod && date == start) { low = mid + 1 } else { high = mid }
                }
                for event in events[low...] {
                    if event.date > q.observed { break }
                    guard event.tokens >= 0 else { return nil }
                    if agent == .antigravity {
                        guard let name = event.model, !name.isEmpty else {
                            if !wholePeriod { return nil }
                            unidentified += Double(event.tokens)
                            continue
                        }
                        if !RecentUsage.matches(name, group: group) { continue }
                    }
                    tokens += Double(event.tokens)
                    if event.tokens > 0 { count += 1 }
                }
            }
            // Never assign unlabelled tokens to a pool. Suppress the reference
            // if missing models could materially change it or usage is sparse.
            if wholePeriod && (count < 3 || unidentified > tokens * 0.05) { return nil }
            return tokens > 0 && tokens.isFinite ? tokens : nil
        }
    }

    private let defaults: UserDefaults?
    private var history: [String: [Sample]] = [:]
    private var windows: [Key: Window] = [:]
    private var pending: [Key: Quota] = [:]
    private var recent: [Agent: [String: RecentUsage]] = [:]
    private var codexReferences: [Key: (reading: Quota, refreshed: Date, rate: Double?)] = [:]

    init(defaults: UserDefaults? = nil, now: Date = Date()) {
        self.defaults = defaults
        guard let data = defaults?.data(forKey: Self.historyKey) else { return }
        guard data.count < 128 * 1024,
              let stored = try? JSONDecoder().decode([String: [Sample]].self, from: data) else {
            defaults?.removeObject(forKey: Self.historyKey)
            return
        }
        history = stored
        prune(at: now)
        if history != stored { persist() }
    }

    private mutating func prune(at now: Date) {
        history = history.compactMapValues { entries in
            let recent = entries.filter { $0.valid(at: now) }.sorted { $0.end < $1.end }
            return recent.isEmpty ? nil : Array(recent.suffix(24))
        }
        if history.count > 16 {
            let recent = history.sorted { ($0.value.last?.end ?? .distantPast) > ($1.value.last?.end ?? .distantPast) }
            history = Dictionary(uniqueKeysWithValues: recent.prefix(16).map { ($0.key, $0.value) })
        }
    }

    private func persist() {
        guard let defaults else { return }
        if history.isEmpty {
            defaults.removeObject(forKey: Self.historyKey)
        } else if let data = try? JSONEncoder().encode(history) {
            defaults.set(data, forKey: Self.historyKey)
        }
    }

    /// Quota requests and library scans complete independently. Defer sampling
    /// until the token index covers the entire observed interval.
    mutating func record(_ readings: [Quota], for agent: Agent, in library: Library, at now: Date) {
        let previous = history
        prune(at: now)
        windows = windows.filter { (0...Self.lifetime).contains(now.timeIntervalSince($0.value.latest.observed)) }
        pending = pending.filter { valid($0.value, for: $0.key.agent, at: now) }
        // A newer quota report may arrive just ahead of every index scan.
        // Consume the covered pending report before queueing its replacement.
        let queued = pending.filter { $0.key.agent == agent && $0.value.observed <= library.refreshed }
        for key in queued.keys { pending[key] = nil }
        let candidates = Array(queued.values) + readings
        for q in candidates.sorted(by: { $0.observed < $1.observed })
            where valid(q, for: agent, at: now) && q.resets != nil {
            let key = Key(agent, q)
            guard q.observed <= library.refreshed else {
                if q.observed > (pending[key]?.observed ?? .distantPast) { pending[key] = q }
                continue
            }
            guard let profile = library.profiles[agent], profile.available else {
                windows[key] = nil
                continue
            }
            if let current = windows[key], current.latest == q { continue }
            let id = key.historyID(for: q)
            var window = windows[key] ?? Window.start(q, for: agent, profile: profile, saved: history[id] ?? [])
            guard q.observed >= window.latest.observed else { continue }
            let oldID = key.historyID(for: window.latest)
            if oldID != id {
                history[oldID] = nil
                // A mid-window source or plan switch invalidates the period
                // total even if the new report happens to have the same reset.
                window = Window(baseline: q, latest: q, periodInterrupted: true)
            }
            window.samples.removeAll { !$0.valid(at: now) }
            let short = q.minutes == 10_080 ? Self.companion(of: q, in: candidates) : nil
            window.record(q, for: agent, profile: profile, short: short)
            window.updatePeriodRate(for: agent, profile: profile)
            windows[key] = window
            history[id] = window.samples.isEmpty ? nil : window.samples
        }
        // The two windows share one pass over the indexed pool. Include
        // pending full readings so a newly reset window can use its history.
        if let profile = library.profiles[agent], profile.available {
            // Some clients deliver each counter in a separate callback.
            let active = (windows.filter { $0.key.agent == agent }.map { $0.value.latest }
                + pending.filter { $0.key.agent == agent }.map { $0.value })
                .filter { valid($0, for: agent, at: now) }
            for (group, quotas) in Dictionary(grouping: active, by: \.displayGroup) {
                if agent == .codex {
                    for q in quotas {
                        let key = Key(agent, q)
                        guard (pending[key] ?? windows[key]?.latest) == q else { continue }
                        if let previous = codexReferences[key], previous.reading == q,
                           previous.refreshed == library.refreshed { continue }
                        let rate = Window.codexReference(q, profile: profile, indexedThrough: library.refreshed)
                        codexReferences[key] = (q, library.refreshed, rate)
                    }
                }
                var series = [String: [Sample]]()
                for q in quotas {
                    let id = Key(agent, q).historyID(for: q)
                    if let saved = history[id], saved.count >= 2 { series[id] = saved }
                }
                if let last = recent[agent]?[group], last.refreshed == library.refreshed,
                   last.series == series { continue }
                recent[agent, default: [:]][group] = RecentUsage(profile: profile, agent: agent, group: group,
                                                                 refreshed: library.refreshed, series: series)
            }
        } else {
            recent[agent] = nil
            if agent == .codex { codexReferences.removeAll() }
        }
        if history != previous { persist() }
    }

    private func direct(_ q: Quota, for agent: Agent, at now: Date) -> EnsembleBudget {
        let value = sampled(q, for: agent, at: now)
        // A fully indexed period is tied to this reset. Unrelated usage
        // before it can veto a short sample, not the measured period itself.
        if value.basedOnPeriod { return value }
        guard let usage = recent[agent]?[q.displayGroup] else {
            return .init(percent: q.remainingPercent, windowMinutes: q.minutes, reason: value.reason ?? .missingUsage)
        }
        let contradicted = value.displayTokens.map { usage.contradicts($0, quota: q) } ?? false
        if agent == .codex, value.reason != .missingUsage, value.displayTokens == nil || contradicted,
           let reference = codexReferences[Key(agent, q)], reference.reading == q,
           let rate = reference.rate, let tokens = Int(exactly: (rate * q.remainingPercent).rounded()), tokens > 0 {
            return .init(percent: q.remainingPercent, samples: value.samples, windowMinutes: q.minutes,
                         referenceTokens: tokens, basedOnPeriod: true)
        }
        // Prefer a covered reset-to-date measurement over a sparse or
        // unrepresentative sample. It must match this exact quota snapshot.
        if let window = windows[Key(agent, q)], window.latest == q, let rate = window.periodRate,
           let tokens = Int(exactly: (rate * q.remainingPercent).rounded()), tokens > 0 {
            let spent = rate * q.usedPercent
            let exceedsCapacity = value.tokens.map { spent > Double($0) * 100 / q.remainingPercent } ?? false
            if contradicted || exceedsCapacity || value.reason == .variable || value.referenceTokens != nil {
                return .init(percent: q.remainingPercent, samples: value.samples, windowMinutes: q.minutes,
                             referenceTokens: tokens, basedOnPeriod: true)
            }
        }
        // Never replace a healthy measurement. Require the same source,
        // plan and quota window.
        let key = Key(agent, q)
        if (contradicted || value.reason == .variable), windows[key]?.periodInterrupted != true,
           let fit = usage.fits[key.historyID(for: q)], now.timeIntervalSince(fit.oldest) <= Self.lifetime,
           let tokens = Int(exactly: (fit.rate * q.remainingPercent).rounded()), tokens > 0,
           !usage.contradicts(tokens, quota: q) {
            return .init(percent: q.remainingPercent, samples: fit.count, windowMinutes: q.minutes,
                         referenceTokens: tokens, basedOnWorkload: true)
        }
        if contradicted {
            return .init(percent: q.remainingPercent, samples: value.samples, windowMinutes: q.minutes, reason: .variable)
        }
        return value
    }

    // A live, newly reset counter is often newer than the local index.
    // Recent measured rates can still inform the display. Never promote
    // these estimates to a balance until the index covers the observation.
    private func sampled(_ q: Quota, for agent: Agent, at now: Date) -> EnsembleBudget {
        let key = Key(agent, q)
        let current = windows[key]
        var value = current?.estimate(for: q, at: now) ??
            EnsembleBudget(percent: q.remainingPercent, windowMinutes: q.minutes,
                           reason: q.resets == nil ? .noReset : .indexing)
        guard value.reason == .indexing, pending[key] == q, q.usedPercent == 0 else { return value }
        if let current {
            guard current.latest.observed < q.observed, current.latest.hasEnded(at: q.observed),
                  current.latest.source == q.source, current.latest.planName == q.planName else { return value }
        }
        let saved = history[key.historyID(for: q)] ?? []
        value = Window(baseline: q, latest: q, samples: saved).estimate(for: q, at: now)
        value.referenceTokens = value.displayTokens
        value.tokens = nil
        return value
    }

    // For a matched interval, Δweekly / Δ5h = capacity5h / capacityWeekly.
    // Older samples store only tokens per percentage point. The tokens
    // cancel only when BOTH ends of their time intervals match.
    private func shortShare(short: Quota, week: Quota, agent: Agent, at now: Date) -> Double? {
        func samples(_ q: Quota) -> [Sample] {
            (history[Key(agent, q).historyID(for: q)] ?? []).filter { $0.valid(at: now) }
        }
        func median(_ values: [Double]) -> Double {
            let sorted = values.sorted()
            return (sorted[sorted.count / 2] + sorted[(sorted.count - 1) / 2]) / 2
        }
        let hours = samples(short), weeks = samples(week)
        var shares: [Double] = []
        var lastEnd = Date.distantPast
        for sample in weeks {
            guard sample.end.timeIntervalSince(lastEnd) + 0.0001 >= sample.seconds else { continue }
            let ratio = sample.shortShare ?? hours.first {
                $0.end == sample.end && $0.seconds == sample.seconds
            }.map { $0.rate / sample.rate }
            guard let ratio, ratio > 0, ratio <= 1 else { continue }
            shares.append(ratio)
            lastEnd = sample.end
        }
        // The two rate medians include the matched interval itself. They
        // cannot independently validate a single pair.
        guard shares.count >= 2, let latest = shares.last else { return nil }
        let ratio = median(shares)
        let band = (ratio * 0.8)...(ratio * 1.2)
        guard band.contains(latest),
              shares.filter(band.contains).count * 4 >= shares.count * 3 else { return nil }
        return ratio
    }

    private func estimate(_ q: Quota, for agent: Agent, peers: [Quota], at now: Date) -> EnsembleBudget {
        var value = direct(q, for: agent, at: now)
        guard value.displayTokens == nil, value.reason == nil || value.reason == .variable,
              windows[Key(agent, q)]?.periodInterrupted != true,
              let other = Self.companion(of: q, in: peers), valid(other, for: agent, at: now),
              other.remainingPercent > 0, windows[Key(agent, other)]?.periodInterrupted != true,
              case let otherBudget = direct(other, for: agent, at: now),
              !otherBudget.basedOnWorkload, let anchor = otherBudget.displayTokens, anchor > 0,
              let share = shortShare(short: q.minutes == 300 ? q : other, week: q.minutes == 300 ? other : q,
                                     agent: agent, at: now) else { return value }
        // Scale *capacity*, then apply this window's own remaining percentage.
        // Never recursively cross-calibrate or count the result as a reading.
        let rate = Double(anchor) / other.remainingPercent * (q.minutes == 300 ? share : 1 / share)
        guard let tokens = Int(exactly: (rate * q.remainingPercent).rounded()), tokens > 0,
              let usage = recent[agent]?[q.displayGroup], !usage.contradicts(tokens, quota: q) else { return value }
        value.referenceTokens = tokens
        value.basedOnRatio = true
        value.reason = nil
        value.minutesToEstimate = nil
        return value
    }

    func budget(_ readings: [Quota], for agent: Agent, cached: Bool, at now: Date,
                pairedWith peers: [Quota] = []) -> EnsembleBudget {
        let supported = readings.filter { eligible($0, for: agent) }
        guard !supported.isEmpty else { return .init(reason: .unavailable) }
        let relevant = supported.filter { !$0.hasEnded(at: now) }
        guard !relevant.isEmpty else { return .init(reason: .expired) }
        guard !cached else { return .init(reason: .stale) }
        let fresh = relevant.filter { valid($0, for: agent, at: now) }
        if let empty = fresh.first(where: { $0.remainingPercent == 0 }) {
            return .init(percent: 0, tokens: 0, windowMinutes: empty.minutes)
        }
        guard fresh.count == relevant.count else { return .init(reason: .stale) }
        guard Set(fresh.map(\.displayGroup)).count == 1 else { return .init(reason: .unavailable) }
        let estimates = fresh.map { estimate($0, for: agent, peers: peers.isEmpty ? fresh : peers, at: now) }
        let pending = estimates.filter { $0.tokens == nil }
        guard let waiting = pending.min(by: { $0.samples < $1.samples }) else {
            return estimates.min { ($0.tokens ?? .max) < ($1.tokens ?? .max) } ?? .init()
        }
        // If every window has a figure, show the token bottleneck. Otherwise
        // scope the reference to the ring's own window, never its neighbour.
        let allEstimated = estimates.allSatisfy { $0.displayTokens != nil }
        let limiting = estimates.min {
            if allEstimated { return ($0.displayTokens ?? .max) < ($1.displayTokens ?? .max) }
            return ($0.percent ?? 100) < ($1.percent ?? 100)
        } ?? waiting
        var result = waiting
        // An unverified pending reading must not become a measured balance.
        // Only compare supported estimates, using the tightest active window.
        let limits = estimates.compactMap { estimate -> Int? in
            guard estimate.reason == nil,
                  estimate.tokens != nil || estimate.basedOnPeriod || estimate.basedOnWorkload ||
                  estimate.basedOnRatio || estimate.samples >= 2 else { return nil }
            return estimate.displayTokens
        }
        if let limit = limits.min(), limit > 0 {
            result.projection = .init(tokens: limit, partial: limits.count < estimates.count)
        }
        result.percent = limiting.percent
        result.windowMinutes = limiting.windowMinutes
        result.referenceTokens = limiting.displayTokens
        result.basedOnPeriod = limiting.basedOnPeriod
        result.basedOnRatio = limiting.basedOnRatio
        result.basedOnWorkload = limiting.basedOnWorkload
        if limiting.displayTokens != nil {
            result.reason = nil
            result.pendingWindow = nil
        } else {
            result.pendingWindow = pending.count == 1 ? waiting.windowMinutes : nil
            let times = pending.compactMap(\.minutesToEstimate)
            result.minutesToEstimate = times.count == pending.count ? times.max() : nil
        }
        return result
    }

    private func eligible(_ q: Quota, for agent: Agent) -> Bool {
        [300, 10_080].contains(q.minutes) &&
            (agent == .codex || Quota.isGeminiGroup(q.group) || ["Claude", "Claude + GPT"].contains(q.group))
    }

    private func valid(_ q: Quota, for agent: Agent, at now: Date) -> Bool {
        eligible(q, for: agent) && (0...100).contains(q.usedPercent) &&
            !q.isLastKnown(at: now, cached: false) && !q.hasEnded(at: now)
    }
}

/// The headless MCP server has no app timer. Share only short-lived numeric
/// estimates, never plan names, account data, or expired provider readings.
struct EnsembleBalance: Equatable, Codable {
    let observed: Date
    let reset: Date?
    let budget: EnsembleBudget

    static func key(_ agent: Agent, claude: Bool) -> String {
        "ensemble.liveBalance.v1." + agent.rawValue + (claude ? ".claude" : "")
    }

    static func store(_ budget: EnsembleBudget, agent: Agent, claude: Bool, readings: [Quota], defaults: UserDefaults) {
        let key = key(agent, claude: claude)
        guard budget.percent != nil, let observed = readings.map(\.observed).min() else {
            if defaults.data(forKey: key) != nil { defaults.removeObject(forKey: key) }
            return
        }
        // Compare like for like. Local diagnostics are intentionally absent
        // when the shared balance is decoded, even if its values are unchanged.
        let shared = EnsembleBudget(percent: budget.percent, tokens: budget.tokens, samples: budget.samples,
                                    windowMinutes: budget.windowMinutes, minutesToEstimate: budget.minutesToEstimate,
                                    projection: budget.projection)
        let next = Self(observed: observed, reset: readings.compactMap(\.resets).min(), budget: shared)
        if let bytes = defaults.data(forKey: key), (try? JSONDecoder().decode(Self.self, from: bytes)) == next { return }
        defaults.set(try? JSONEncoder().encode(next), forKey: key)
    }

    static func read(_ rules: EnsembleRules, defaults: UserDefaults, now: Date = Date()) -> [Agent: EnsembleBudget] {
        var balances: [Agent: EnsembleBudget] = [:]
        for agent in Agent.allCases {
            let key = key(agent, claude: agent == .antigravity && rules.usesClaude)
            if let raw = defaults.data(forKey: key), let value = try? JSONDecoder().decode(Self.self, from: raw),
               (0...300).contains(now.timeIntervalSince(value.observed)), (value.reset ?? .distantFuture) > now {
                balances[agent] = value.budget
            }
        }
        return balances
    }
}
