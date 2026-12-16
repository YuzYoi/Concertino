import Foundation
import ConcertinoCore

/// Persists only aggregate signals under opaque keys. A profile's fingerprint
/// already includes its random ID and the exact configured node definitions.
struct RouteHistory {
    struct Scope: Equatable, Sendable {
        let key: String
        init(profile: String, path: RoutePath, group: String, target: RouteTarget) {
            key = digest([profile, path.service, path.interface, path.router, group, target.rawValue] + path.addresses)
        }
        func id(_ node: String) -> String { digest([key, node]) }
    }

    static func digest(_ parts: [String]) -> String {
        MihomoFiles.digest(Data(parts.map { "\($0.utf8.count):\($0)" }.joined().utf8))
    }

    /// A restart may resume consent only on our own controller and the exact
    /// saved group. No pending observation, route name or address is saved.
    struct Intent: Codable {
        let profile, group, groupName: String
        let target: String
        var pinned: String?
        var pauseUntil: Date?

        init(profile: String, group: RouteSelector, target: RouteTarget, candidate: String, pauseUntil: Date? = nil) {
            self.profile = profile
            self.group = Self.membership(profile, group)
            self.groupName = digest([profile, group.name])
            self.target = target.rawValue
            self.pinned = candidate.isEmpty ? nil : digest([profile, candidate])
            self.pauseUntil = pauseUntil
        }

        // Concertino moves the saved selection to the front of the runtime
        // list before opening listeners. Only this persisted membership key
        // ignores order. Live preflight and verification still compare exactly.
        private static func membership(_ profile: String, _ group: RouteSelector) -> String {
            digest([profile, group.name] + group.routes.sorted())
        }

        func matchesName(_ name: String) -> Bool { digest([profile, name]) == groupName }

        func match(_ groups: [RouteSelector]) -> (group: RouteSelector, candidate: String)? {
            guard let found = groups.first(where: { matchesName($0.name) && Self.membership(profile, $0) == group })
            else { return nil }
            guard let pinned else { return (found, "") }
            guard let route = found.routes.first(where: { digest([profile, $0]) == pinned }),
                  route != found.selected else { return nil }
            return (found, route)
        }
    }

    private struct Rate: Codable {
        struct Sample: Codable {
            let value: Double
            let date: Date
            func valid(at now: Date) -> Bool {
                value.isFinite && (0.25...1_000_000).contains(value) && (0...1800).contains(now.timeIntervalSince(date))
            }
        }
        var values: [Sample] = []
        mutating func add(_ mbps: Double, now: Date) {
            let sample = Sample(value: mbps, date: now)
            guard sample.valid(at: now) else { return }
            values = Array(values.filter { $0.valid(at: now) }.suffix(7)) + [sample]
        }
        func estimate(at now: Date) -> Double? {
            let recent = values.filter { $0.valid(at: now) }
            guard (3...8).contains(recent.count) else { return nil }
            return VPSSample.median(recent.map(\.value))
        }
    }

    /// Active samples are comparable only when both routes were measured in
    /// one explicit VPS test on the same network. Passive rates never veto.
    private struct Test: Codable {
        let at: Date
        let down, up: Double
        var balanced: Double { 2 / (1 / down + 1 / up) }
        func valid(at now: Date) -> Bool {
            (0...1800).contains(now.timeIntervalSince(at)) &&
                [down, up].allSatisfy { $0.isFinite && (0.001...1_000_000).contains($0) }
        }
    }

    private struct Record: Codable {
        var updated = Date.distantPast
        var sampled = Date.distantPast
        var successes = 0.0
        var failures = 0.0
        var latency: Double?
        var down = Rate(), up = Rate()
        var test: Test?

        func weight(at now: Date) -> Double {
            let age = now.timeIntervalSince(sampled)
            return (0...RouteHistory.lifetime).contains(age) ? exp2(-age / 86400) : 0
        }

        mutating func observe(_ score: Int?, at now: Date) {
            let decay = weight(at: now)
            // At most twelve prior passes count. Old success cannot hide
            // sustained recent failures, and stale records lose influence.
            let scale = min(decay, 12 / max(1, successes + failures))
            successes = successes * scale + (score == nil ? 0 : 1)
            failures = failures * scale + (score == nil ? 1 : 0)
            if let score {
                let sample = Double(score)
                latency = decay > 0 ? (latency ?? sample) * 0.65 + sample * 0.35 : sample
            } else if decay == 0 { latency = nil }
            sampled = now
        }

        func failurePenalty(at now: Date) -> Double {
            let w = weight(at: now)
            return 0.5 * failures * w / (3 + (successes + failures) * w)
        }

        func speedBonus(at now: Date) -> Double {
            // Actual transfer volume is demand limited, not link capacity.
            // Bound its contribution to 8% and ignore idle or sparse readings.
            if let test, test.valid(at: now) { return 0.12 * test.balanced / (test.balanced + 10) }
            let download = down.estimate(at: now) ?? 0
            let upload = up.estimate(at: now) ?? 0
            return 0.04 * (download / (download + 10) + upload / (upload + 4))
        }
    }

    static let dataKey = "network.autoswitch.scores.v1"
    static let intentKey = "network.autoswitch.preference.v1"
    static let lifetime: TimeInterval = 7 * 86400
    private let defaults: UserDefaults?
    private var records: [String: Record] = [:]
    var intent: Intent? {
        didSet {
            if let intent { defaults?.set(try? JSONEncoder().encode(intent), forKey: Self.intentKey) }
            else { defaults?.removeObject(forKey: Self.intentKey) }
        }
    }

    init(defaults: UserDefaults? = nil, now: Date = Date()) {
        self.defaults = defaults
        if let data = defaults?.data(forKey: Self.intentKey), data.count < 2048 {
            intent = try? JSONDecoder().decode(Intent.self, from: data)
        }
        if let data = defaults?.data(forKey: Self.dataKey), data.count <= 524288,
           let items = try? JSONDecoder().decode([String: Record].self, from: data) {
            records = items.filter { id, record in
                id.count == 64 && id.allSatisfy(\.isHexDigit) &&
                (0...Self.lifetime).contains(now.timeIntervalSince(record.updated)) &&
                (0...13).contains(record.successes) && (0...13).contains(record.failures) &&
                (1...10500).contains(record.latency ?? 1) && record.down.values.count <= 8 && record.up.values.count <= 8
            }
            if records.count != items.count { save(at: now) }
        }
    }

    mutating func save(at now: Date = Date()) {
        records = records.filter { (0...Self.lifetime).contains(now.timeIntervalSince($0.value.updated)) }
        if records.count > 512 {
            let keep = records.sorted { $0.value.updated > $1.value.updated }.prefix(512)
            records = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        guard let defaults else { return }
        while let data = try? JSONEncoder().encode(records) {
            if data.count <= 524288 {
                defaults.set(data, forKey: Self.dataKey)
                break
            }
            let oldest = records.sorted { $0.value.updated < $1.value.updated }.prefix(64)
            for (id, _) in oldest { records[id] = nil }
        }
    }

    mutating func observe(_ readings: [RouteComparison.Screen], in scope: Scope, at now: Date = Date()) {
        // A shared failure says nothing about which node to prefer.
        guard readings.contains(where: { $0.score != nil }) else { return }
        for reading in readings {
            let key = scope.id(reading.name)
            records[key, default: Record()].observe(reading.score, at: now)
            records[key]?.updated = now
        }
    }

    mutating func observe(_ rates: [String: VPSByteRate], in scope: Scope, at now: Date = Date()) {
        for (node, rate) in rates {
            let down = rate.download / 125000, up = rate.upload / 125000
            guard down >= 0.25 || up >= 0.25 else { continue }
            let key = scope.id(node)
            records[key, default: Record()].down.add(down, now: now)
            records[key]?.up.add(up, now: now)
            records[key]?.updated = now
        }
    }

    mutating func observe(_ routes: [VPSRouteReading], in scope: Scope, at now: Date) {
        func speed(_ samples: [Double]?) -> Double? {
            guard let samples, (3...VPSSample.attempts).contains(samples.count),
                  samples.allSatisfy({ $0.isFinite && $0 > 0 }),
                  let mid = VPSSample.median(samples),
                  samples.filter({ abs($0 - mid) <= 0.4 * mid }).count >= 3 else { return nil }
            return mid * Double(samples.count) / Double(VPSSample.attempts)
        }
        for route in routes where route.attempts == VPSSample.attempts && route.unavailable != true {
            guard let down = speed(route.downloads), let up = speed(route.uploads) else { continue }
            let test = Test(at: now, down: down, up: up)
            guard test.valid(at: now) else { continue }
            let key = scope.id(route.name)
            records[key, default: Record()].test = test
            records[key]?.updated = now
        }
    }

    /// Only these bounded, anonymized scores leave the store. Computing the
    /// per-node digests for a large subscription runs off the UI thread.
    struct Ranking: Sendable {
        let scores: [String: Double]
        func preferred(_ routes: [String], in scope: Scope) -> [String] {
            guard !scores.isEmpty else { return [] }
            var ranked: [(node: String, score: Double)] = []
            for node in routes {
                guard !Task.isCancelled else { return [] }
                if let score = scores[scope.id(node)] { ranked.append((node, score)) }
            }
            return ranked.sorted { $0.score < $1.score }.prefix(2).map(\.node)
        }
    }

    func ranking(at now: Date = Date()) -> Ranking {
        Ranking(scores: records.compactMapValues { item in
            guard let latency = item.latency, item.successes * item.weight(at: now) >= 1.5 else { return nil }
            return latency * (1 + item.failurePenalty(at: now) - item.speedBonus(at: now))
        })
    }

    func best(_ screens: [RouteComparison.Screen], in scope: Scope?, current: String? = nil,
              at now: Date = Date()) -> String? {
        var winner: (name: String, score: Double)?, fallback: (name: String, score: Double)?
        for sample in screens {
            guard let value = sample.score else { continue }
            let item = scope.flatMap { records[$0.id(sample.name)] } ?? Record()
            let score = Double(value) * (1 + item.failurePenalty(at: now) - item.speedBonus(at: now))
            // A severe transfer regression should not keep winning the batch
            // when another node works. Never discard the only viable backup.
            if let scope, let current, regression(from: current, to: sample.name, in: scope, at: now) {
                if score < (fallback?.score ?? .infinity) { fallback = (sample.name, score) }
                continue
            }
            if score < (winner?.score ?? .infinity) { winner = (sample.name, score) }
        }
        return winner?.name ?? fallback?.name
    }

    func regression(from current: String, to alternative: String, in scope: Scope, at now: Date = Date()) -> Bool {
        guard let a = records[scope.id(current)]?.test, let b = records[scope.id(alternative)]?.test,
              a.valid(at: now), b.valid(at: now), a.at == b.at else { return false }
        return b.balanced < a.balanced * 0.65 || b.down < a.down * 0.5 || b.up < a.up * 0.5
    }
}
