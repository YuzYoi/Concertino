import Foundation
@testable import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

enum RouteChecks {
    static let manual = RouteSelector(name: "Work", selected: "A", routes: ["A", "B", "C"])

    private static let path = RoutePath(service: "wifi", interface: "en0", router: "r1", addresses: ["a"])

    @MainActor private static func advisor(timing: RouteMonitor.Timing = .init()) -> RouteAdvisor {
        RouteAdvisor(timing: timing, readPath: { path })
    }

    private final class Link: @unchecked Sendable {
        private let lock = NSLock()
        private var value = path
        func read() -> RoutePath { lock.withLock { value } }
        func change() { lock.withLock { value.router = "r2" } }
    }

    private actor Mock: RouteController {
        enum Mode { case stable, lostGain, takeover, writeTimeout, partial, blocked, slowWrite, slowPreflight, pauseDuringCheck }
        var current = manual
        var reads: [String] = []
        var targets: [RouteTarget] = []
        var writes: [String] = []
        var preflight = false
        var hold = false
        let mode: Mode
        let didWrite: (@MainActor @Sendable () -> Void)?
        init(_ mode: Mode = .stable, didWrite: (@MainActor @Sendable () -> Void)? = nil) {
            self.mode = mode
            self.didWrite = didWrite
        }
        func selectors() async -> [RouteSelector] {
            if mode == .slowPreflight && reads.count == 56 && writes.isEmpty {
                if preflight { hold = true; try? await Task.sleep(for: .seconds(2)) }
                preflight = true
            }
            return [current]
        }
        func select(_ route: String, in group: String) async throws {
            try expect(group == current.name && current.routes.contains(route), "A different group was modified")
            writes.append(route)
            current = current.selecting(route)
            await didWrite?()
            if mode == .slowWrite && route == "B" { try await Task.sleep(for: .milliseconds(120)) }
            if mode == .writeTimeout && route == "B" { throw URLError(.timedOut) }
        }
        func externalEdit() { current = current.selecting("C") }
        func delay(route: String, target: RouteTarget) async -> Int? {
            reads.append(route)
            targets.append(target)
            if mode == .pauseDuringCheck && reads.count <= 2 { try? await Task.sleep(for: .milliseconds(60)) }
            if mode == .blocked { try? await Task.sleep(for: .seconds(2)) }
            if mode == .partial && reads.count == 1 { return nil }
            if !writes.isEmpty {
                if mode == .takeover { externalEdit() }
                if mode == .lostGain { return 140 }
            }
            return route == "A" ? 235 : 82
        }
    }

    @MainActor static func run() async throws {
        let catalog = Data(#"""
        {"proxies":{
          "Work":{"type":"Selector","now":"A","all":["A","B","C","A","deny","auto","DIRECT","..","../A","global"]},
          "A":{"type":"Vless"},"B":{"type":"AnyTLS"},"C":{"type":"Trojan"},
          "deny":{"type":"Reject"},"DIRECT":{"type":"Direct"},"..":{"type":"Vless"},"../A":{"type":"Vless"},
          "auto":{"type":"URLTest","all":["A","B"],"now":"A"},
          "GLOBAL":{"type":"Selector","all":["A","B"],"now":"A"},
          "hidden":{"type":"Selector","hidden":true,"all":["A","B"],"now":"A"},
          "composite":{"type":"Selector","all":["auto","A","B"],"now":"auto"}
        }}
        """#.utf8)
        try expect(try MihomoController.catalog(catalog) == [manual], "Only selectable pairs of actual leaf routes are eligible")
        try expect(try MihomoController.catalog(catalog, global: true).isEmpty,
                   "A global leaf selection must not authorize writes to a dormant policy group")
        try expect(MihomoController.local(configured: "http://localhost") == nil, "Reject remote paths")
        func test(_ candidates: [Int?], _ now: Date = Date(), current: Int = 300, reference: Int = 90) -> RouteComparison {
            RouteComparison(group: manual, candidate: "B", target: .cloudflare, measuredAt: now,
                            rounds: (0..<9).map { .init(current: current, candidate: candidates[$0 % candidates.count]) },
                            referenceRounds: Array(repeating: .init(current: 100, candidate: reference), count: 5))
        }
        try expect(test([240]).requiredGain == 60 && test([40], current: 85).requiredGain == 17 &&
                   test([80], current: 301).requiredGain == 61, "Show the threshold used to decide a switch")
        try expect(test([240]).outcome == .trial && test([241, 241, 230]).outcome == .similar &&
                   test([40], current: 85).outcome == .trial &&
                   test([20, 125, 305]).outcome == .variable && test([350, 390, 420]).outcome == .keep &&
                   test([30, nil, 45]).outcome == .incomplete, "Magnitude, relative gain and completeness must all qualify")
        try expect(test([100,100,100,100,400,100,100,101,99]).outcome == .variable &&
                   test([130, 200, 238]).outcome == .variable &&
                   test([70], reference: 132).outcome == .referenceSlower &&
                   test([100,100,100,100,305,100,100,101,99]).outcome == .trial,
                   "Block tail regressions, noisy gains and slower controls, tolerate one small reversal")
        try expect(test([100, 100, 100, 100, 100, 100, 100, 296, 299]).outcome == .variable,
                   "Two final near ties must not be hidden by seven early wins")
        let transient = test([120, 120, 120], current: 400)
        let shifted = test([400, 400, 400], current: 800)
        try expect(transient.outcome == .trial && shifted.outcome == .trial && !shifted.confirms(transient),
                   "A new network baseline must not confirm a previous apparent gain")
        let spikes = RouteComparison(group: manual, candidate: "B", target: .cloudflare, measuredAt: Date(),
            rounds: (0..<9).map { .init(current: $0 == 0 ? 650 : 300, candidate: $0 == 7 ? 500 : 80) },
            referenceRounds: transient.referenceRounds)
        try expect(spikes.outcome == .variable && spikes.primary.tailWorse,
                   "Unrelated maxima must not hide a paired stall")
        for i in 0..<9 {
            var failing = Array<Int?>(repeating: 50, count: 9)
            failing[i] = nil
            try expect(test(failing).outcome == .incomplete, "A single timeout must block a switch")
        }
        // Enumerate every placement of strong wins and near ties. A fast
        // median alone should not authorize switching, even with nine wins.
        for mask in 0..<(1 << RouteComparison.primaryCount) {
            let fast = (0..<9).filter { (mask & (1 << $0)) != 0 }
            let samples: [Int?] = (0..<9).map { fast.contains($0) ? 120 : 299 }
            let sustained = [0, 3, 6].allSatisfy { start in
                fast.filter { (start..<(start + 3)).contains($0) }.count >= 2
            }
            try expect((test(samples).outcome == .trial) == (fast.count >= 7 && sustained),
                       "Unexpected decision for sustained wins in \(fast)")
        }
        for index in 0..<RouteComparison.pairCount {
            for bad in [nil, 0, -1, 3501] as [Int?] {
                for current in [false, true] {
                    let pair = RouteComparison.Round(current: current ? bad : 300, candidate: current ? 90 : bad)
                    var main = transient.rounds, control = transient.referenceRounds
                    if index < main.count { main[index] = pair }
                    else { control[index - main.count] = pair }
                    let incomplete = RouteComparison(group: manual, candidate: "B", target: .cloudflare,
                        measuredAt: Date(), rounds: main, referenceRounds: control)
                    try expect(incomplete.outcome == .incomplete && !incomplete.confirms(transient),
                               "Invalid sample at pair \(index) must reject either side of the comparison")
                }
            }
        }
        let bothFailed = RouteComparison(group: manual, candidate: "B", target: .github, measuredAt: Date(),
                                        rounds: [], referenceRounds: Array(repeating: .init(current: nil, candidate: nil), count: 2))
        try expect(bothFailed.outcome == .unreachable, "A shared failure gives no reason to change routes")
        let big = RouteSelector(name: "Many", selected: "A", routes: ["A","B","C","D","E","F","G","H"])
        try expect(big.shortlist == ["B","D","F","H"], "Keep screening bounded across long lists")
        let now = Date()
        try expect(!test([25, 30, 35], now).isFresh(at: now.addingTimeInterval(120)) &&
                   !test([25, 30, 35], now).isFresh(at: now.addingTimeInterval(-1)), "Invalid comparison age")
        let stable = Mock(), advisor = Self.advisor()
        advisor.configure(stable, groups: [manual])
        try expect(!advisor.automatic && advisor.applyConfirmed() == nil, "Switching requires fresh evidence and consent")
        await advisor.compare()?.value
        try expect(advisor.comparison?.outcome == .trial && !advisor.busy, "A comparison should show a recommendation")
        try expect(await stable.writes.isEmpty, "Read-only comparison must never switch")
        let reads = await stable.reads, targets = await stable.targets
        try expect(advisor.comparison?.candidate == "B" && reads.count == 34 && targets.suffix(28).filter { $0 == .google }.count == 10,
                   "Screening results must be discarded before comparing 9 primary and 5 reference pairs")
        for i in stride(from: 6, to: reads.count, by: 2) {
            try expect(Set(reads[i...i+1]) == ["A", "B"] && targets[i] == targets[i+1],
                       "Each pair must measure the two routes at the same site")
        }
        await advisor.applyConfirmed()?.value
        try expect(advisor.undo != nil && advisor.verification?.outcome == .trial && advisor.group?.selected == "B",
                   "Recheck before reporting success and allow undo")
        let personal = RouteSelector(name: "Personal", selected: "A", routes: manual.routes)
        advisor.acceptCatalog(stable, groups: [manual.selecting("B"), personal], sameSource: true)
        advisor.groupName = personal.name
        try expect(advisor.undo == nil && advisor.restore() == nil, "Undo must never act on another policy group")
        advisor.groupName = manual.name
        try expect(advisor.undo != nil, "Returning to the original group lost its undo action")
        await advisor.restore()?.value
        try expect(advisor.undo == nil && advisor.group?.selected == "A", "Undo returns to the original route")
        try expect(await stable.writes == ["B", "A"], "Only the intended changes should be applied")
        let edited = Mock()
        let policy = Self.advisor()
        policy.configure(edited, groups: [manual, personal])
        await policy.compare()?.value
        await policy.applyConfirmed()?.value
        policy.groupName = personal.name
        await edited.externalEdit()
        policy.acceptCatalog(edited, groups: [manual.selecting("C"), personal], sameSource: true)
        policy.acceptCatalog(edited, groups: [manual.selecting("B"), personal], sameSource: true)
        policy.groupName = manual.name
        try expect(policy.undo == nil && policy.restore() == nil, "A manual change must permanently invalidate stale undo")
        for mode in [Mock.Mode.lostGain, .writeTimeout, .takeover, .partial] {
            let mock = Mock(mode), view = Self.advisor()
            view.configure(mock, groups: [manual])
            view.candidate = "B"
            await view.compare()?.value
            await view.applyConfirmed()?.value
            let writes = await mock.writes
            switch mode {
            case .takeover:
                try expect(writes == ["B"] && view.groups.isEmpty, "A later manual change must not be overwritten")
                await view.restore()?.value
                try expect(await mock.writes == ["B"], "Even explicit undo must respect external changes")
            case .partial: try expect(writes.isEmpty, "Incomplete samples must block changes")
            default: try expect(writes == ["B", "A"] && view.undo == nil, "Restore after uncertain writes and lost gains")
            }
        }
        let changed = Mock()
        await changed.externalEdit()
        do {
            _ = try await test([25, 26, 28]).apply(using: changed)
            throw AppCheckFailure("Should stop if the controller changed")
        } catch RouteComparison.Failure.changed {}
        do {
            _ = try await test([25, 26, 28], now.addingTimeInterval(-123)).apply(using: stable)
            throw AppCheckFailure("Stale measurements must not switch")
        } catch RouteComparison.Failure.insufficient {}
        let blocked = Mock(.blocked)
        advisor.configure(blocked, groups: [manual])
        let pending = advisor.compare()
        advisor.updateSource(VPNPreferences(source: .system))
        await pending?.value
        try expect(!advisor.busy && advisor.groups.isEmpty, "Stop when leaving a data source")
        try expect(await blocked.writes.isEmpty, "Cancellation cannot write to the controller")
        try expect(test([70, 70, 70, 70, 70, 72, 296, 294, 295]).outcome == .variable,
                   "Six fast readings masked a weak last third")
        let sliding = (0...big.routes.count).flatMap { big.shortlist(pass: $0) }
        try expect(Set(sliding) == Set(big.routes.dropFirst()), "Rotation skipped a candidate")
        let link = Link(), gated = Mock()
        let moved = RouteAdvisor(timing: .init(interval: 5, confirmation: 0.08), readPath: { link.read() })
        moved.configure(gated, groups: [manual])
        moved.candidate = "B"
        await moved.startAutomatic()?.value
        link.change()
        for _ in 0..<200 where moved.automatic { try await Task.sleep(for: .milliseconds(5)) }
        try expect(!moved.automatic && moved.comparison == nil, "Network changed during confirmation")
        try expect(await gated.writes.isEmpty, "A new network must not inherit a pending switch")
        let stopped = Mock()
        do {
            _ = try await transient.apply(using: stopped, stillValid: { false })
            throw AppCheckFailure("A changed path passed the final write gate")
        } catch RouteComparison.Failure.changed {}
        try expect(await stopped.writes.isEmpty, "A cancelled write reached the controller")
        let handover = Link()
        let old = handover.read()
        let during = Mock(.slowWrite)
        let changing = Task { try await transient.apply(using: during) { old == handover.read() } }
        for _ in 0..<200 where await during.writes.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
        handover.change()
        guard case .restored = try await changing.value else {
            throw AppCheckFailure("A network change during verification did not restore the previous route")
        }
        try expect(await during.writes == ["B", "A"], "Unexpected writes after a path change")
        try await monitoring()
        try await AutoSwitchChecks.run()
        try transfers()
    }

    @MainActor private static func monitoring() async throws {
        let instant = ContinuousClock.now, date = Date()
        func good(_ seconds: Double, _ candidate: String = "B") -> RouteComparison {
            RouteComparison(group: manual, candidate: candidate, target: .github,
                            measuredAt: date.addingTimeInterval(seconds),
                            rounds: Array(repeating: .init(current: 200, candidate: 50), count: 9),
                            referenceRounds: Array(repeating: .init(current: 85, candidate: 95), count: 5))
        }
        var policy = RouteMonitor()
        func consider(_ seconds: Double, _ candidate: String = "B") -> Bool {
            let time = instant.advanced(by: .seconds(seconds))
            return policy.consider(good(seconds, candidate), started: time, ended: time,
                                   date: date.addingTimeInterval(seconds))
        }
        try expect(policy.retryInterval == 300 && !consider(0) && policy.retryInterval == 30 &&
                   !consider(1) && !consider(32, "C") && !consider(63) && consider(94),
                   "A single pass, a quick retry or a different candidate authorized a switch")
        policy.hold(at: instant.advanced(by: .seconds(94)))
        try expect(!consider(395) && !consider(696) && policy.contender == nil && !consider(1000),
                   "Cooldown did not suppress an immediate reversal")
        try expect(!consider(1150) && policy.contender == "B", "Confirmation cannot reuse stale evidence")
        policy.missed()
        try expect(!consider(1200), "A failed check did not reset the confirmation")
        for _ in 0..<6 { policy.missed() }
        try expect(policy.retryInterval == 1200, "Controller retries must back off with an upper bound")

        let resumed = Self.advisor(), saved = Mock()
        resumed.configure(saved, groups: [manual])
        resumed.selectTarget(.github)
        await resumed.startAutomatic(resuming: .google)?.value
        resumed.selectTarget(.chatgpt)
        try expect(resumed.awaitingConfirmation && resumed.target == .google && resumed.comparison?.target == .google,
                   "A pending confirmation must stay on the saved group's site")
        resumed.stopAutomatic()
        try expect(resumed.target == .github && resumed.nextCheck == nil && resumed.monitor.contender == nil &&
                   resumed.comparison == nil && resumed.applyConfirmed() == nil,
                   "Stopping must restore the manual site without reusing another site's evidence")
        await resumed.compare()?.value
        try expect(resumed.comparison?.target == .github, "Resuming a group overwrote the manual comparison site")
        try expect(await saved.writes.isEmpty, "Stopping before confirmation must not switch nodes")

        let live = Self.advisor(timing: .init(interval: 0.25, confirmation: 0.12, cooldown: 60))
        let stable = Mock(.pauseDuringCheck)
        live.configure(stable, groups: [manual])
        live.selectTarget(.chatgpt)
        let checking = live.startAutomatic(resuming: .google)
        try expect(live.automatic && live.busy && live.compare() == nil && live.startAutomatic() == nil,
                   "Starting the switch must schedule one and only one immediate diagnostic")
        live.cancelRead() // The page disappeared.
        await checking?.value
        try expect(live.automatic && live.nextCheck != nil && live.monitor.contender == "B",
                   "Hiding the page cancelled the scheduled confirmation")
        try expect(await stable.writes.isEmpty, "The initial sample alone changed the proxy")
        let next = live.nextCheck
        try expect(live.awaitingConfirmation && live.compare() == nil && live.nextCheck == next,
                   "A manual run restarted the automatic confirmation window")
        live.acceptCatalog(stable, groups: [manual], sameSource: true)
        try expect(live.nextCheck == next && live.comparison != nil, "Reload discarded evidence or changed the timer")
        for _ in 0..<300 where live.undo == nil { try await Task.sleep(for: .milliseconds(5)) }
        try expect(live.automatic && live.group?.selected == "B" && live.verification?.target == .google && live.nextCheck != nil,
                   "A second background pass should switch, verify and reschedule")
        try expect(await stable.writes == ["B"], "An autonomous switch ran more than once")
        guard case .check(.switched) = live.journal.entries.last?.kind else {
            throw AppCheckFailure("Only a verified switch should be logged")
        }
        await live.restore()?.value
        try expect(!live.automatic && live.nextCheck == nil && live.group?.selected == "A" &&
                   live.target == .chatgpt && live.verification == nil, "Undo must stop monitoring and restore the manual site")
        guard case .check(.restored) = live.journal.entries.last?.kind else {
            throw AppCheckFailure("A manual undo should be logged as a restoration")
        }
        let count = await stable.reads.count
        try await Task.sleep(for: .milliseconds(310))
        try expect(await stable.reads.count == count, "A delayed task fired after undo")

        let finishing = Self.advisor(timing: .init(interval: 10, confirmation: 0.01))
        let writing = Mock { [weak finishing] in
            if let finishing, finishing.automatic { finishing.stopAutomatic() }
        }
        finishing.configure(writing, groups: [manual])
        finishing.selectTarget(.github)
        finishing.candidate = "B"
        await finishing.startAutomatic(resuming: .google)?.value
        for _ in 0..<300 where finishing.automatic || finishing.busy { try await Task.sleep(for: .milliseconds(5)) }
        try expect(finishing.target == .github && finishing.verification == nil && finishing.undo?.target == .google,
                   "A late verification must preserve undo without displaying it under the manual site")
        await finishing.restore()?.value
        try expect(await writing.writes == ["B", "A"], "Stopping during verification broke undo")

        let changed = Self.advisor(timing: .init(interval: 10, confirmation: 0.08)), external = Mock()
        changed.configure(external, groups: [manual])
        changed.candidate = "B"
        await changed.startAutomatic()?.value
        await external.externalEdit()
        for _ in 0..<300 where changed.automatic || changed.busy { try await Task.sleep(for: .milliseconds(5)) }
        try expect(!changed.automatic && changed.group?.selected == "C" && changed.nextCheck == nil,
                   "A manual route change left automatic writes armed")
        try expect(await external.writes.isEmpty, "Another client's route was overwritten")
        let off = Self.advisor(), blocked = Mock(.blocked)
        off.configure(blocked, groups: [manual])
        let read = off.startAutomatic()
        off.stopAutomatic()
        await read?.value
        try expect(!off.busy && !off.automatic && off.nextCheck == nil, "Switch off failed to cancel a read")
        try expect(await blocked.writes.isEmpty, "A cancelled pass wrote to the controller")
        let pending = off.startAutomatic()
        off.updateSource(VPNPreferences(source: .system))
        await pending?.value
        try expect(!off.automatic && off.group == nil, "Changing data sources retained automatic consent")

        for mode in [Mock.Mode.slowWrite, .slowPreflight, .lostGain, .takeover] {
            let proxy = Mock(mode)
            let watcher = Self.advisor(timing: .init(interval: 10, confirmation: 0.01, cooldown: 60))
            watcher.configure(proxy, groups: [manual])
            watcher.candidate = "B"
            await watcher.startAutomatic()?.value
            for _ in 0..<300 {
                if mode == .slowPreflight, await proxy.hold { break }
                if mode == .slowWrite, await !proxy.writes.isEmpty { break }
                if (mode == .takeover || mode == .lostGain) && watcher.message != nil { break }
                try await Task.sleep(for: .milliseconds(5))
            }
            let cleanup = watcher.shutdown()
            await cleanup?.value
            try expect(!watcher.automatic && !watcher.busy && watcher.nextCheck == nil && watcher.startAutomatic() == nil,
                       "Shutdown left background tasks armed")
            let writes = await proxy.writes
            switch mode {
            case .slowWrite: try expect(writes == ["B"] && watcher.verification != nil, "Quit interrupted a committed change")
            case .slowPreflight: try expect(writes.isEmpty && cleanup != nil, "Quit let a preflight commit")
            case .takeover: try expect(writes == ["B"] && watcher.groups.isEmpty, "Rollback clobbered a later selection")
            default: try expect(writes == ["B", "A"] && watcher.undo == nil, "Failed verification did not restore the route")
            }
        }
    }

    private static func transfers() throws {
        let a = VPSRouteReading(name: "a", kind: "A", port: 1, downloads: [18, 18, 18, 500], uploads: [5, 5, 5, 5], attempts: 4)
        var b = VPSRouteReading(name: "b", kind: "B", port: 2, downloads: [11, 11, 11, 11], uploads: [24, 24, 24, 24], attempts: 4)
        var sample = VPSSample(id: Date(), pingLoss: 100, tcpMilliseconds: [], downloadMbps: nil, uploadMbps: nil,
                               transferIssue: nil, routes: [a, b])
        try expect(TransferAdvice(sample: sample, use: .download) == .prefer("A:1") &&
                   TransferAdvice(sample: sample, use: .upload) == .prefer("B:2") &&
                   TransferAdvice(sample: sample, use: .balanced) == .prefer("B:2"), "Different workloads have different winners")
        b.uploads = [200]
        b.downloads = [22, 22, 22]
        sample.routes = [a, b]
        try expect(TransferAdvice(sample: sample, use: .upload) == .insufficient &&
                   TransferAdvice(sample: sample, use: .download) == .similar &&
                   TransferAdvice(sample: sample, use: .balanced) == .insufficient, "One lucky response is not representative")
        b.downloads = [1, 5, 110, 140]
        sample.routes = [a, b]
        try expect(TransferAdvice(sample: sample, use: .download) == .unstable, "No winner from a split distribution")
        b.downloads = [10, 21, 25, 32]
        sample.routes = [a, b]
        try expect(TransferAdvice(sample: sample, use: .download) == .unstable, "Reject overlapping speed ranges")
        b.downloads = [30, 32, 28, 31]
        sample.routes = [a, b]
        try expect(TransferAdvice(sample: sample, use: .download) == .prefer("B:2"), "A clear lead should remain actionable")
        sample.routeLookupIncomplete = true
        try expect(TransferAdvice(sample: sample, use: .download) == .insufficient, "Avoid a winner for incomplete configurations")
    }
}
