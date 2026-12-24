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
        guard let a = budgets[.codex]?.tokens, a > 0,
              let b = budgets[.antigravity]?.tokens, b > 0 else { return .awaitingEstimates }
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

        func valid(at now: Date) -> Bool {
            (0...EnsembleCalibration.lifetime).contains(now.timeIntervalSince(end)) &&
                rate > 0 && rate.isFinite && seconds > 0 && seconds <= 3600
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

    private struct Window {
        var baseline: Quota
        var latest: Quota
        var samples: [Sample] = []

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
                  sameReset(q) else { return budget }
            let valid = samples.filter { $0.valid(at: now) }
            let n = valid.count
            budget.samples = n
            guard n >= EnsembleBudget.minimumSamples else {
                // Estimate time at the recent pace only while actively consuming
                // quota. A pause or an imminent reset invalidates that projection.
                guard let last = valid.last, let reset = q.resets,
                      last.end >= reset.addingTimeInterval(-Double(q.minutes) * 60),
                      now.timeIntervalSince(last.end) <= max(300, 2 * last.seconds) else { return budget }
                let partial = min(1, max(0, (q.usedPercent - baseline.usedPercent) / 2))
                let needed = Double(budget.stillNeeded) - partial
                let seconds = valid.map(\.seconds).reduce(0, +) / Double(n) * needed
                if needed > 0, pct >= needed * 2, reset.timeIntervalSince(now) > seconds {
                    budget.minutesToEstimate = max(1, Int(ceil(seconds / 60)))
                }
                return budget
            }
            let rates = valid.map(\.rate).sorted()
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
                    let name = model.lowercased()
                    if Quota.isGeminiGroup(q.group) {
                        if !name.contains("gemini") { continue }
                    } else if !name.contains("claude") && !(q.group == "Claude + GPT" && name.contains("gpt")) {
                        continue
                    }
                }
                tokens += Double(event.tokens)
            }
            guard tokens > 0, tokens.isFinite else { return }
            samples.append(Sample(end: q.observed, rate: tokens / points, seconds: elapsed))
            if samples.count > 24 { samples.removeFirst(samples.count - 24) }
        }
    }

    private let defaults: UserDefaults?
    private var history: [String: [Sample]] = [:]
    private var windows: [Key: Window] = [:]
    private var pending: [Key: Quota] = [:]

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
        for q in readings where valid(q, for: agent, at: now) && q.resets != nil {
            let key = Key(agent, q)
            if let newer = pending[key], newer.observed >= q.observed { continue }
            pending[key] = q
        }
        for (key, q) in pending where key.agent == agent && q.observed <= library.refreshed {
            pending[key] = nil
            guard let profile = library.profiles[agent], profile.available else { continue }
            let id = key.historyID(for: q)
            var window = windows[key] ?? Window(baseline: q, latest: q, samples: history[id] ?? [])
            guard q.observed >= window.latest.observed else { continue }
            let oldID = key.historyID(for: window.latest)
            if oldID != id {
                history[oldID] = nil
                window = Window(baseline: q, latest: q)
            }
            window.samples.removeAll { !$0.valid(at: now) }
            window.record(q, for: agent, profile: profile)
            windows[key] = window
            history[id] = window.samples.isEmpty ? nil : window.samples
        }
        if history != previous { persist() }
    }

    func budget(_ readings: [Quota], for agent: Agent, cached: Bool, at now: Date) -> EnsembleBudget {
        let relevant = readings.filter { eligible($0, for: agent) && !$0.hasEnded(at: now) }
        guard !cached, !relevant.isEmpty else { return .init() }
        let fresh = relevant.filter { valid($0, for: agent, at: now) }
        if let empty = fresh.first(where: { $0.remainingPercent == 0 }) {
            return .init(percent: 0, tokens: 0, windowMinutes: empty.minutes)
        }
        guard fresh.count == relevant.count, Set(fresh.map(\.displayGroup)).count == 1 else { return .init() }
        let estimates = fresh.map { q in
            windows[Key(agent, q)]?.estimate(for: q, at: now) ?? .init(percent: q.remainingPercent, windowMinutes: q.minutes)
        }
        let pending = estimates.filter { $0.tokens == nil }
        if let limiting = fresh.min(by: { $0.remainingPercent < $1.remainingPercent }), !pending.isEmpty {
            // A first estimate needs every active window, even if the
            // smallest known percentage happens to belong to a different one.
            let times = pending.compactMap(\.minutesToEstimate)
            let eta = times.count == pending.count ? times.max() : nil
            return .init(percent: limiting.remainingPercent, samples: pending.map(\.samples).min() ?? 0,
                         windowMinutes: limiting.minutes, minutesToEstimate: eta)
        }
        return estimates.min { ($0.tokens ?? .max) < ($1.tokens ?? .max) } ?? .init()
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
        let next = Self(observed: observed, reset: readings.compactMap(\.resets).min(), budget: budget)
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
