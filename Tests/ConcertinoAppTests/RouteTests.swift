import Foundation
@testable import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

enum RouteChecks {
    static let manual = RouteSelector(name: "Work", selected: "A", routes: ["A", "B", "C"])

    private actor Mock: RouteController {
        enum Mode { case stable, lostGain, takeover, writeTimeout, partial, blocked }
        var current = manual
        var reads: [String] = []
        var targets: [RouteTarget] = []
        var writes: [String] = []
        let mode: Mode
        init(_ mode: Mode = .stable) { self.mode = mode }
        func selectors() -> [RouteSelector] { [current] }
        func select(_ route: String, in group: String) throws {
            try expect(group == current.name && current.routes.contains(route), "A different group was modified")
            writes.append(route)
            current = current.selecting(route)
            if mode == .writeTimeout && route == "B" { throw URLError(.timedOut) }
        }
        func externalEdit() { current = current.selecting("C") }
        func delay(route: String, target: RouteTarget) async -> Int? {
            reads.append(route)
            targets.append(target)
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
        try expect(MihomoController.local(configured: "http://localhost", automatic: false) == nil, "Reject remote paths")
        func test(_ candidates: [Int?], _ now: Date = Date(), current: Int = 300, reference: Int = 90) -> RouteComparison {
            RouteComparison(group: manual, candidate: "B", target: .cloudflare, measuredAt: now,
                            rounds: (0..<9).map { .init(current: current, candidate: candidates[$0 % candidates.count]) },
                            referenceRounds: Array(repeating: .init(current: 100, candidate: reference), count: 5))
        }
        try expect(test([240]).outcome == .trial && test([241, 241, 230]).outcome == .similar &&
                   test([40], current: 85).outcome == .similar &&
                   test([20, 125, 305]).outcome == .variable && test([350, 390, 420]).outcome == .keep &&
                   test([30, nil, 45]).outcome == .incomplete, "Magnitude, relative gain and completeness must all qualify")
        try expect(test([100,100,100,100,400,100,100,101,99]).outcome == .variable &&
                   test([130, 200, 238]).outcome == .variable &&
                   test([70], reference: 132).outcome == .referenceSlower &&
                   test([100,100,100,100,305,100,100,101,99]).outcome == .trial,
                   "Block tail regressions, noisy gains and slower controls, tolerate one small reversal")
        let bothFailed = RouteComparison(group: manual, candidate: "B", target: .github, measuredAt: Date(),
                                        rounds: [], referenceRounds: Array(repeating: .init(current: nil, candidate: nil), count: 2))
        try expect(bothFailed.outcome == .unreachable, "A shared failure gives no reason to change routes")
        let big = RouteSelector(name: "Many", selected: "A", routes: ["A","B","C","D","E","F","G","H"])
        try expect(big.shortlist == ["B","D","F","H"], "Keep screening bounded across long lists")
        let now = Date()
        try expect(!test([25, 30, 35], now).isFresh(at: now.addingTimeInterval(120)) &&
                   !test([25, 30, 35], now).isFresh(at: now.addingTimeInterval(-1)), "Invalid comparison age")
        let stable = Mock(), advisor = RouteAdvisor()
        advisor.configure(stable, groups: [manual])
        try expect(advisor.compare(applyIfFaster: true) == nil, "Automatic screening cannot authorize a write")
        await advisor.compare(applyIfFaster: false)?.value
        try expect(advisor.comparison?.outcome == .trial && !advisor.busy, "A comparison should show a recommendation")
        try expect(await stable.writes.isEmpty, "Read-only comparison must never switch")
        let reads = await stable.reads, targets = await stable.targets
        try expect(advisor.screened == 2 && reads.count == 34 && targets.suffix(28).filter { $0 == .google }.count == 10,
                   "Screening results must be discarded before comparing 9 primary and 5 reference pairs")
        for i in stride(from: 6, to: reads.count, by: 2) {
            try expect(Set(reads[i...i+1]) == ["A", "B"] && targets[i] == targets[i+1],
                       "Each pair must measure the two routes at the same site")
        }
        await advisor.applyConfirmed()?.value
        try expect(advisor.undo != nil && advisor.verification?.outcome == .trial && advisor.group?.selected == "B",
                   "Recheck before reporting success and allow undo")
        await advisor.restore()?.value
        try expect(advisor.undo == nil && advisor.group?.selected == "A", "Undo returns to the original route")
        try expect(await stable.writes == ["B", "A"], "Only the intended changes should be applied")
        for mode in [Mock.Mode.lostGain, .writeTimeout, .takeover, .partial] {
            let mock = Mock(mode), view = RouteAdvisor()
            view.configure(mock, groups: [manual])
            view.candidate = "B"
            await view.compare(applyIfFaster: true)?.value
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
        let pending = advisor.compare(applyIfFaster: false)
        advisor.updateSource(VPNPreferences(source: .system))
        await pending?.value
        try expect(!advisor.busy && advisor.groups.isEmpty, "Stop when leaving a data source")
        try expect(await blocked.writes.isEmpty, "Cancellation cannot write to the controller")
        try transfers()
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
