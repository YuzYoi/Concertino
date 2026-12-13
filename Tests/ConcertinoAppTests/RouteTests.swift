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
        func test(_ candidates: [Int?], _ now: Date = Date(), current: Int = 300) -> RouteComparison {
            RouteComparison(group: manual, candidate: "B", target: .cloudflare, measuredAt: now,
                            rounds: candidates.map { .init(current: current, candidate: $0) })
        }
        try expect(test([240, 240, 240]).outcome == .trial && test([241, 241, 230]).outcome == .similar &&
                   test([40, 40, 40], current: 85).outcome == .similar &&
                   test([20, 125, 305]).outcome == .similar && test([350, 390, 420]).outcome == .keep &&
                   test([30, nil, 45]).outcome == .incomplete, "Both thresholds and all three paired probes are required")
        let now = Date()
        try expect(!test([25, 30, 35], now).isFresh(at: now.addingTimeInterval(120)) &&
                   !test([25, 30, 35], now).isFresh(at: now.addingTimeInterval(-1)), "Invalid comparison age")
        let stable = Mock(), advisor = RouteAdvisor()
        advisor.configure(stable, groups: [manual])
        await advisor.compare(applyIfFaster: false)?.value
        try expect(advisor.comparison?.outcome == .trial && !advisor.busy, "A comparison should show a recommendation")
        try expect(await stable.writes.isEmpty, "Read-only comparison must never switch")
        try expect(await stable.reads == ["A","B","B","A","A","B"], "Order should alternate to reduce bias")
        await advisor.applyConfirmed()?.value
        try expect(advisor.undo != nil && advisor.verification?.outcome == .trial && advisor.group?.selected == "B",
                   "Recheck before reporting success and allow undo")
        await advisor.restore()?.value
        try expect(advisor.undo == nil && advisor.group?.selected == "A", "Undo returns to the original route")
        try expect(await stable.writes == ["B", "A"], "Only the intended changes should be applied")
        for mode in [Mock.Mode.lostGain, .writeTimeout, .takeover, .partial] {
            let mock = Mock(mode), view = RouteAdvisor()
            view.configure(mock, groups: [manual])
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
        let pending = advisor.compare(applyIfFaster: true)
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
        sample.routeLookupIncomplete = true
        try expect(TransferAdvice(sample: sample, use: .download) == .insufficient, "Avoid a winner for incomplete configurations")
    }
}
