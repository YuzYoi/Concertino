import Foundation
@testable import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

enum AutoSwitchChecks {
    private static let group = RouteSelector(name: "Private group", selected: "Primary", routes: ["Primary", "Spare"])
    private static let link = RoutePath(service: "wifi", interface: "interface", router: "router", addresses: ["local"])

    private actor Controller: RouteController {
        enum Fault { case dead, oneSite, shared, badBackup, recovered, backupLost, takeover }
        var fault: Fault
        var selection = group
        var reads = 0
        var writes = [String]()
        init(_ fault: Fault) { self.fault = fault }
        func selectors() -> [RouteSelector] { [selection] }
        func select(_ route: String, in name: String) throws {
            try expect(group.name == name, "Wrong policy group")
            writes.append(route)
            selection = selection.selecting(route)
        }
        func delay(route: String, target: RouteTarget) -> Int? {
            reads += 1
            if !writes.isEmpty {
                if fault == .takeover { selection = selection.selecting("Manual") }
                if fault == .backupLost { return route == "Primary" ? 80 : nil }
            }
            if fault == .shared { return nil }
            if route == "Spare" { return fault == .badBackup && target == .google ? nil : 56 }
            if fault == .oneSite && target == .google { return 41 }
            if fault == .recovered && reads > 8 { return 45 }
            return nil
        }
    }

    @MainActor static func run() async throws {
        try thresholds()
        try coverage()
        try await screening()
        try history()
        try traffic()
        try await outages()
    }

    private static func thresholds() throws {
        func result(_ ms: Int, _ candidate: Int, _ control: Int = 50) -> RouteComparison {
            .init(group: group, candidate: "Spare", target: .cloudflare, measuredAt: Date(),
                  rounds: Array(repeating: .init(current: ms, candidate: candidate), count: 9),
                  referenceRounds: Array(repeating: .init(current: 50, candidate: control), count: 5))
        }
        for ms in 13...3500 {
            let required = result(ms, 1).requiredGain!
            try expect(required == max(12, Int(ceil(Double(ms) / 5))), "Incorrect low-latency floor")
        }
        try expect(result(61, 48).outcome == .trial && result(61, 49).outcome == .similar &&
                   result(50, 38).outcome == .trial && result(50, 39).outcome == .similar &&
                   result(61, 40, 70).outcome == .referenceSlower &&
                   result(61, 40).confirms(result(61, 41)), "Low-latency decision boundaries")
        let jitter = RouteComparison(group: group, candidate: "Spare", target: .cloudflare, measuredAt: Date(),
            rounds: [30, 48, 60, 42, 26, 52, 60, 29, 38].map { .init(current: 61, candidate: $0) },
            referenceRounds: result(61, 40).referenceRounds)
        try expect(jitter.outcome != .trial, "Unstable gains must not switch a low-latency node")
    }

    private static func coverage() throws {
        for count in Array(1...128) + [499, 1000, 4097] {
            let alternatives = (0..<count).map { "Relay \($0)" }
            let item = RouteSelector(name: "Group", selected: "A", routes: ["A"] + alternatives)
            let width = item.shortlist.count
            let lanes = width > 4 ? width - 2 : width
            var seen = Set<String>()
            for pass in 0..<((count + lanes - 1) / lanes) {
                let preferred = [alternatives.last!, alternatives[pass % count]]
                let batch = item.shortlist(pass: pass, preferred: preferred)
                try expect(batch.count <= 16 && batch.count == width && !batch.contains("A") &&
                           Set(batch).count == width, "Invalid screening batch")
                seen.formUnion(batch)
            }
            try expect(seen == Set(alternatives), "Historical favourites starved routes in a group of \(count)")
        }
    }

    private actor ScreeningController: RouteController {
        let policy: RouteSelector
        var peak = 0
        var active = 0
        var seen = Set<String>()
        init(_ policy: RouteSelector) { self.policy = policy }
        func selectors() -> [RouteSelector] { [policy] }
        func select(_ route: String, in name: String) throws { throw AppCheckFailure("Screening wrote a selection") }
        func delay(route: String, target: RouteTarget) async -> Int? {
            seen.insert(route)
            active += 1
            peak = max(peak, active)
            defer { active -= 1 }
            try? await Task.sleep(for: .milliseconds(route == "First" ? 6 : 1))
            if route == "No reference" && target == .google { return nil }
            if route == "Rejected" { return 3501 }
            return 50
        }
    }

    private static func screening() async throws {
        let options = ["First", "No reference", "Rejected", "Tie", "A", "B", "C", "D", "E", "F", "G"]
        let policy = RouteSelector(name: "Screen", selected: "Primary", routes: ["Primary"] + options)
        let api = ScreeningController(policy)
        let items = try await RouteComparison.screen(using: api, group: policy, target: .cloudflare,
                                                     pass: 0, preferred: ["No reference", "Rejected"])
        let peak = await api.peak, seen = await api.seen
        try expect((1...4).contains(peak) && seen == Set(items.map(\.name)) && !seen.contains("Primary"),
                   "Live screening must be bounded and skip the current selection")
        try expect(Set(items.filter { $0.score == nil }.map(\.name)) == ["No reference", "Rejected"] &&
                   items.first?.name == "First" && items.first?.score == 150,
                   "Incomplete candidates qualified or completion order affected ranking")
        let winner = try await RouteComparison.shortlistWinner(using: api, group: policy, target: .cloudflare)
        try expect(winner == "First", "A tie must not depend on which task completed first")
        let only = try await RouteComparison.shortlistWinner(using: ScreeningController(group), group: group, target: .google)
        try expect(only == "Spare", "Single candidate path changed")
    }

    private static func history() throws {
        let suite = "tests.concertino.routes." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date()
        let scope = RouteHistory.Scope(profile: "fingerprint", path: link, group: group.name, target: .cloudflare)
        var data = RouteHistory(defaults: defaults, now: now)
        data.intent = .init(profile: "fingerprint", group: group, target: .cloudflare, candidate: "Spare")
        let tests: [RouteComparison.Screen] = [.init(name: "Primary", score: 100), .init(name: "Spare", score: 102)]
        let bad: [RouteComparison.Screen] = [.init(name: "Primary", score: nil), .init(name: "Spare", score: 102)]
        for _ in 0..<4 { data.observe(bad, in: scope, at: now) }
        data.save(at: now)
        let read = RouteHistory(defaults: defaults, now: now)
        try expect(read.best(tests, in: scope, at: now) == "Spare" &&
                   read.best(bad.reversed(), in: scope, at: now) == "Spare" &&
                   read.ranking(at: now).preferred(group.routes, in: scope) == ["Spare"], "Recent reliability was lost")
        try expect(read.best([.init(name: "Spare", score: nil)], in: scope, at: now) == nil,
                   "History cannot qualify a dead route")
        let alternate = RouteHistory.Scope(profile: "other", path: link, group: group.name, target: .cloudflare)
        var changed = link
        changed.router = "Another router"
        let second = RouteHistory.Scope(profile: "fingerprint", path: changed, group: group.name, target: .cloudflare)
        try expect(read.best(tests, in: alternate, at: now) == "Primary" &&
                   read.best(tests, in: second, at: now) == "Primary", "Evidence crossed a profile or network")
        let reordered = RouteSelector(name: group.name, selected: group.selected, routes: group.routes.reversed())
        try expect(read.intent?.match([group])?.candidate == "Spare" &&
                   read.intent?.match([reordered])?.candidate == "Spare" &&
                   read.intent?.match([group.selecting("Spare")]) == nil &&
                   read.intent?.match([.init(name: group.name, selected: "Primary", routes: group.routes + ["X"])]) == nil,
                   "Saved consent followed an invalid selection or changed membership")
        for key in [RouteHistory.dataKey, RouteHistory.intentKey] {
            let bytes = defaults.data(forKey: key)!
            let saved = String(decoding: bytes, as: UTF8.self)
            try expect(![group.name, "Primary", "Spare", link.router, link.addresses[0]].contains(where: saved.contains),
                       "A raw group name, node or network identifier was persisted")
        }
        let late = now.addingTimeInterval(RouteHistory.lifetime + 1)
        data = RouteHistory(defaults: defaults, now: late)
        try expect(data.ranking(at: late).preferred(group.routes, in: scope).isEmpty, "History did not expire")
        data.intent = nil
        try expect(RouteHistory(defaults: defaults).intent == nil, "An explicit opt-out did not persist")
        defaults.set(Data("broken".utf8), forKey: RouteHistory.dataKey)
        defaults.set(Data("broken".utf8), forKey: RouteHistory.intentKey)
        data = RouteHistory(defaults: defaults)
        try expect(data.intent == nil && data.best(tests, in: scope) == "Primary", "Damaged state was trusted")

        var rate = VPSByteRate()
        rate.download = 4_000_000; rate.upload = 2_000_000
        let rates = ["Spare": rate]
        for _ in 0..<2 { data.observe(rates, in: scope, at: now) }
        try expect(data.best(tests, in: scope, at: now) == "Primary", "Sparse traffic biased the ranking")
        data.observe(rates, in: scope, at: now)
        try expect(data.best(tests, in: scope, at: now) == "Spare" &&
                   !data.regression(from: "Spare", to: "Primary", in: scope, at: now),
                   "Passive traffic should influence close scores without vetoing")
        try expect(data.best(tests, in: scope, at: now.addingTimeInterval(1801)) == "Primary", "Stale rates leaked")
        data.observe(rates, in: scope, at: now.addingTimeInterval(1799))
        try expect(data.best(tests, in: scope, at: now.addingTimeInterval(1801)) == "Primary",
                   "One recent transfer must not revive stale observations")
        func reading(_ name: String, _ down: [Double], _ up: [Double]) -> VPSRouteReading {
            .init(name: name, kind: "HTTP", port: 1080, downloads: down, uploads: up, attempts: 4)
        }
        let fast = reading("Primary", [30, 29, 31, 400], [8, 9, 8, 7])
        let slow = reading("Spare", [60, 58, 59, 76], [2, 2, 2, 3])
        data.observe([fast], in: scope, at: now)
        data.observe([slow], in: scope, at: now.addingTimeInterval(1))
        try expect(!data.regression(from: "Primary", to: "Spare", in: scope, at: now.addingTimeInterval(5)),
                   "Different VPS tests cannot veto a choice")
        data.observe([fast, slow], in: scope, at: now)
        try expect(data.regression(from: "Primary", to: "Spare", in: scope, at: now) &&
                   !data.regression(from: "Primary", to: "Spare", in: scope, at: now.addingTimeInterval(1801)),
                   "Ignore stale speeds but catch a major upload regression")
        let options: [RouteComparison.Screen] = [.init(name: "Spare", score: 100), .init(name: "Next", score: 120)]
        try expect(data.best(options, in: scope, current: "Primary", at: now) == "Next" &&
                   data.best([options[0]], in: scope, current: "Primary", at: now) == "Spare",
                   "Prefer a healthy alternative without dropping the only working fallback")
    }

    private static func traffic() throws {
        func sample(_ time: Double, _ rows: [(String, String, Int)]) throws -> RouteTraffic {
            let values = rows.map { id, name, n in
                ["id": id, "chains": [name, group.name], "upload": n, "download": n * 5] as [String: Any]
            }
            return try RouteTraffic(data: JSONSerialization.data(withJSONObject: ["connections": values]),
                                    group: group.name, time: time)
        }
        let initial = try sample(10, [("a", "A", 10), ("b", "A", 10), ("c", "A", 10)])
        let next = try sample(20, [("a", "A", 30), ("b", "B", 2000), ("c", "A", 5), ("d", "B", 3000)])
        let rates = next.rates(since: initial)
        try expect(rates.count == 1 && rates["A"]?.upload == 2 && rates["A"]?.download == 10 &&
                   next.rates(since: next).isEmpty, "New, moved and reset counters created phantom speed")
        try expect(try sample(56, [("a", "A", 300)]).rates(since: initial).isEmpty, "Do not sample across sleep")
        try expect(try sample(20, [("a", "A", 30), ("a", "A", 50)]).rates(since: initial).isEmpty,
                   "Ambiguous connection IDs must be ignored")
    }

    @MainActor private static func outages() async throws {
        let dead = Controller(.dead)
        let first = try await RouteComparison.measure(using: dead, group: group, candidate: "Spare", target: .cloudflare)
        try expect(first.outcome == .failover && first.rounds.count == 2 && first.referenceRounds.count == 2,
                   "Require two independent failures per site with a working alternative")
        for previous in [nil, first] as [RouteComparison?] {
            do {
                _ = try await first.apply(using: dead, confirming: previous)
                throw AppCheckFailure("A single failed comparison authorized a switch")
            } catch RouteComparison.Failure.notConfirmed {}
        }
        try expect(await dead.writes.isEmpty, "A single failure wrote to the controller")
        let now = Date(), start = ContinuousClock.now
        func outage(_ t: Double) -> RouteComparison {
            .init(group: group, candidate: "Spare", target: .cloudflare, measuredAt: now.addingTimeInterval(t),
                  rounds: first.rounds, referenceRounds: first.referenceRounds)
        }
        var monitor = RouteMonitor()
        monitor.hold(at: start)
        func decision(_ seconds: Double) -> Bool {
            let time = start.advanced(by: .seconds(seconds))
            return monitor.consider(outage(seconds), started: time, ended: time, date: now.addingTimeInterval(seconds))
        }
        try expect(!decision(0) && monitor.retryInterval == 5 && !decision(4) && decision(5),
                   "A confirmed outage may bypass normal cooldown, but never a single bad run")
        monitor.hold(at: start, rescue: true)
        try expect(!decision(5) && !decision(15) && !decision(61) && decision(66), "Emergency reversal cooldown")
        for _ in 0..<5 { monitor.missed() }
        try expect(monitor.alarmInterval == 120, "Repeated failures should slow down emergency scans")
        monitor.declined()
        try expect(monitor.retryInterval == 300 && monitor.alarmInterval == 30 && monitor.contender == nil,
                   "Declining a slowdown should not count as a failure")
        for kind in [Controller.Fault.dead, .oneSite, .shared, .badBackup, .recovered, .backupLost, .takeover] {
            let api = Controller(kind)
            let live = RouteAdvisor(timing: .init(interval: 60, confirmation: 0.03, cooldown: 90), readPath: { link })
            live.configure(api, groups: [group])
            await live.startAutomatic()?.value
            try expect(await api.writes.isEmpty, "One pass selected a backup")
            for _ in 0..<300 where live.busy || live.awaitingConfirmation { try await Task.sleep(for: .milliseconds(5)) }
            let writes = await api.writes
            switch kind {
            case .dead:
                try expect(writes == ["Spare"] && live.group?.selected == "Spare" && live.undo != nil &&
                           live.automatic, "A proven two-site outage did not fail over and verify")
            case .backupLost:
                try expect(writes == ["Spare", "Primary"] && live.undo == nil, "A recovered original was not restored")
            case .takeover:
                try expect(writes == ["Spare"] && !live.automatic, "An external selection was overwritten")
            default:
                try expect(writes.isEmpty, "Shared, partial or transient failure selected a backup")
            }
            live.stopAutomatic()
        }
    }
}
