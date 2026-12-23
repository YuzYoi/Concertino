import ConcertinoCore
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

    /// Keep preferences separate from the assignment for a specific run. A
    /// confirmed outage may move pending work but never an in-flight message.
    func assignments(_ budgets: [Agent: EnsembleBudget], designer: Agent? = nil,
                     transferIfEmpty: Bool = true) -> [EnsembleRole: Agent] {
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
                let a = budgets[.codex]?.tokens, b = budgets[.antigravity]?.tokens
                if useCapacity, let a, let b, a > 0, b > 0, a != b {
                    result[role] = (role.usesDesignEffort ? a < b : a > b) ? .codex : .antigravity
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
struct EnsembleBudget: Equatable, Sendable {
    var percent: Double?
    var tokens: Int?
    var samples = 0
    var depleted: Bool { percent == 0 || tokens == 0 }
}

struct EnsembleCalibration {
    private struct Key: Hashable {
        let agent: Agent
        let minutes: Int
        let group: String

        init(_ agent: Agent, _ q: Quota) {
            self.agent = agent
            minutes = q.minutes
            group = q.group.lowercased()
        }
    }

    private struct Window {
        var baseline: Quota
        var latest: Quota
        var samples: [(end: Date, rate: Double)] = []

        // The same window can be reported with a few seconds of clock drift.
        private func sameReset(_ q: Quota) -> Bool {
            guard let next = q.resets, let previous = latest.resets else { return false }
            return abs(next.timeIntervalSince(previous)) <= 5
        }

        func estimate(for q: Quota, at now: Date) -> EnsembleBudget {
            let pct = q.remainingPercent
            let rates = samples.filter { now.timeIntervalSince($0.end) <= 7 * 86400 }.map(\.rate).sorted()
            let n = rates.count
            var budget = EnsembleBudget(percent: pct, tokens: nil, samples: n)
            guard n >= 3, q.source == latest.source, q.planName == latest.planName,
                  q.observed >= latest.observed, q.usedPercent >= latest.usedPercent,
                  sameReset(q) else { return budget }
            let median = (rates[n / 2] + rates[(n - 1) / 2]) / 2
            guard rates.filter({ (median / 2...median * 2).contains($0) }).count * 4 >= 3 * n,
                  let tokens = Int(exactly: (median * pct).rounded()) else { return budget }
            budget.tokens = max(1, tokens)
            return budget
        }

        mutating func record(_ q: Quota, for agent: Agent, profile: Profile) {
            guard q.observed > latest.observed else { return }
            let elapsed = q.observed.timeIntervalSince(baseline.observed)
            if q.source != latest.source || q.planName != latest.planName ||
                q.usedPercent < latest.usedPercent || !sameReset(q) || elapsed > 3600 {
                // A different provider, account, reset boundary or missing span
                // must never supply the denominator for the next interval.
                if q.source != latest.source || q.planName != latest.planName ||
                    (q.usedPercent < latest.usedPercent && sameReset(q)) {
                    samples.removeAll()
                }
                baseline = q
                latest = q
                return
            }
            latest = q
            let points = q.usedPercent - baseline.usedPercent
            guard points >= 2 else { return }
            let start = baseline.observed
            baseline = q
            guard !profile.hasIncompleteUsage(since: start, through: q.observed) else { return }

            // LocalIndex publishes date-sorted events. Visit the interval only,
            // not a year of history on every refresh.
            let events = profile.events
            var low = 0, high = events.count
            while low < high {
                let mid = low + (high - low) / 2
                if events[mid].date <= start { low = mid + 1 } else { high = mid }
            }
            var tokens = 0.0
            for event in events[low...] {
                if event.date > q.observed { break }
                guard event.tokens >= 0 else { return }
                if agent == .antigravity {
                    guard let model = event.model, !model.isEmpty else { return }
                    if !model.lowercased().contains("gemini") { continue }
                }
                tokens += Double(event.tokens)
            }
            guard tokens > 0, tokens.isFinite else { return }
            samples.append((q.observed, tokens / points))
            if samples.count > 24 { samples.removeFirst(samples.count - 24) }
        }
    }

    private var windows: [Key: Window] = [:]
    private var pending: [Key: Quota] = [:]

    /// Quota requests and library scans complete independently. Defer sampling
    /// until the token index covers the entire observed interval.
    mutating func record(_ readings: [Quota], for agent: Agent, in library: Library, at now: Date) {
        windows = windows.filter { now.timeIntervalSince($0.value.latest.observed) <= 7 * 86400 }
        pending = pending.filter { valid($0.value, for: $0.key.agent, at: now) }
        for q in readings where valid(q, for: agent, at: now) && q.resets != nil {
            let key = Key(agent, q)
            if let newer = pending[key], newer.observed >= q.observed { continue }
            pending[key] = q
        }
        for (key, q) in pending where key.agent == agent && q.observed <= library.refreshed {
            pending[key] = nil
            guard let profile = library.profiles[agent], profile.available else { continue }
            windows[key, default: Window(baseline: q, latest: q)].record(q, for: agent, profile: profile)
        }
    }

    func budget(_ readings: [Quota], for agent: Agent, cached: Bool, at now: Date) -> EnsembleBudget {
        let relevant = readings.filter { eligible($0, for: agent) && !$0.hasEnded(at: now) }
        guard !cached, !relevant.isEmpty else { return .init() }
        let fresh = relevant.filter { valid($0, for: agent, at: now) }
        if fresh.contains(where: { $0.remainingPercent == 0 }) { return .init(percent: 0, tokens: 0) }
        guard fresh.count == relevant.count, Set(fresh.map(\.displayGroup)).count == 1 else { return .init() }
        let estimates = fresh.map { q in
            windows[Key(agent, q)]?.estimate(for: q, at: now) ?? .init(percent: q.remainingPercent)
        }
        if estimates.contains(where: { $0.tokens == nil }) {
            return .init(percent: fresh.map(\.remainingPercent).min())
        }
        return estimates.min { ($0.tokens ?? .max) < ($1.tokens ?? .max) } ?? .init()
    }

    private func eligible(_ q: Quota, for agent: Agent) -> Bool {
        [300, 10_080].contains(q.minutes) && (agent == .codex || Quota.isGeminiGroup(q.group))
    }

    private func valid(_ q: Quota, for agent: Agent, at now: Date) -> Bool {
        eligible(q, for: agent) && (0...100).contains(q.usedPercent) &&
            !q.isLastKnown(at: now, cached: false) && !q.hasEnded(at: now)
    }
}
