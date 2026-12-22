import Foundation
@testable import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

enum VPSTrafficChecks {
    static func proxyTrafficHistory() throws {
        var history = ProxyTrafficHistory()
        func observe(_ time: Double, up: Any, down: Any, afterSleep: Double = 0) throws {
            let data = try JSONSerialization.data(withJSONObject: [
                "connections": NSNull(), "uploadTotal": up, "downloadTotal": down
            ])
            guard let snapshot = VPSApplicationSnapshot(data: data, sockets: nil, time: time,
                    sampledAt: Date(timeIntervalSince1970: time + afterSleep)) else {
                throw AppCheckFailure("An invalid traffic counter broke the connection list")
            }
            history.record(snapshot.totals)
        }
        try observe(0, up: 300, down: 100)
        try expect(history.totals?.upload == 300 && history.totals?.download == 100 && history.samples.isEmpty,
                   "Show both totals immediately, even before the first rate")
        try observe(2.5, up: 325, down: 5100)
        try expect(history.samples.last?.rate.upload == 10 && history.samples.last?.rate.download == 2_000 &&
                   history.nearest(to: 0.9) == nil && history.nearest(to: 1)?.rate.download == 2_000,
                   "Use elapsed time and full totals even when every connection has already closed")
        try observe(4.5, up: 0, down: 5300)
        try expect(history.totals?.upload == 0 && history.totals?.download == 5300 && history.samples.isEmpty,
                   "Respect controller resets without inventing a rate or carrying over old totals")
        try observe(6.5, up: 0, down: 5300)
        try expect(history.samples.last?.rate == VPSByteRate() && history.ceiling > 0, "Represent idle traffic as zero")
        try observe(8.5, up: 200, down: 6000, afterSleep: 30)
        try expect(history.samples.isEmpty, "A sleeping Mac must not produce a phantom transfer")
        try observe(10.5, up: 400, down: 6500, afterSleep: 30)
        try observe(25, up: 500, down: 7000, afterSleep: 30)
        try expect(history.samples.isEmpty, "Do not join across a missed polling interval")
        for value in [NSNull() as Any, -1, "unknown"] {
            try observe(27, up: value, down: 7020)
            try expect(history.totals == nil, "Missing or invalid totals should hide the graph only")
        }
        for t in stride(from: 100, through: 1_000, by: 2) {
            try observe(Double(t), up: t * 1500, down: t * 72)
        }
        try expect(history.samples.count == 31 && history.nearest(to: 0)?.uptime == 940 &&
                   history.nearest(to: 0.51)?.uptime == 970 && history.nearest(to: 1)?.uptime == 1_000 &&
                   history.ceiling >= 1500, "Keep a bounded minute and use one scale for both directions")
        history.record(nil)
        try expect(history.totals == nil && history.samples.isEmpty, "Remove stale totals when the source disconnects")
        try observe(1_002, up: 8_000_000, down: 9_000_000)
        try expect(history.samples.isEmpty && history.totals?.upload == 8_000_000 && history.totals?.download == 9_000_000,
                   "Use the full controller counters after reconnecting, independent of the one-minute sample window")
    }

    static func outletOrder() throws {
        func app(_ name: String, sending: Bool = false) -> VPSApplicationRate {
            var rate = VPSByteRate()
            if sending { rate.upload = 100 }
            return VPSApplicationRate(bundlePath: name, rate: rate)
        }
        let first = [app("B", sending: true), app("D")]
        let next = VPSOutletOrder.arrange([app("A"), app("B"), app("D", sending: true)], previous: first.map(\.id))
        try expect(next.map(\.id) == ["B", "D", "A"] && next[0].rate.activity.isEmpty
                   && next[1].rate.activity.contains(.sending), "Adding a branch moved older apps or preserved stale traffic")
        let replaced = VPSOutletOrder.arrange([app("C"), app("A"), app("D")], previous: next.map(\.id))
        try expect(replaced.map(\.id) == ["C", "D", "A"], "A new app must fill the vacated row")
        let fewer = VPSOutletOrder.arrange([app("D"), app("A")], previous: replaced.map(\.id))
        try expect(fewer.map(\.id) == ["A", "D"] && VPSOutletOrder.arrange([], previous: fewer.map(\.id)).isEmpty,
                   "Removed apps must not leave ghost branches")
    }

    @MainActor static func missedSamples() async throws {
        let live = VPSLiveTraffic()
        let host = "192.0.2.12", app = "/Applications/ChatGPT.app"
        let addresses = ["fixture": Set([host])]
        func observe(_ time: Double, _ bytes: Int) throws {
            let row: [String: Any] = ["id": "1", "chains": ["route"], "upload": bytes, "download": 0,
                                      "metadata": ["processPath": app + "/Contents/MacOS/ChatGPT"]]
            let data = try JSONSerialization.data(withJSONObject: ["connections": [row]])
            let table = ",state,bytes_in,bytes_out,\ntcp4 192.0.2.1:50000<->\(host):9443,Established,0,\(bytes),\n"
            guard let apps = VPSApplicationSnapshot(data: data, sockets: nil, time: time),
                  let sockets = VPSSocketSnapshot(table: table, addresses: [host], sampledAt: time) else {
                throw AppCheckFailure("Invalid traffic fixture")
            }
            live.observeApplications(apps)
            live.observeSockets(sockets, addresses: addresses)
        }
        func check(_ direction: VPSActivity) throws {
            try expect(live.applications?["route"]?[app]?.activity == direction, "Unexpected application activity")
            try expect(live.connections["fixture"]?[9443] == direction, "Unexpected protocol activity")
        }
        func miss() {
            live.observeApplications(nil)
            live.observeSockets(nil, addresses: addresses)
        }
        func status(_ ports: [UInt16] = [9443]) -> VPSLiveTraffic.Status {
            live.status(for: "fixture", ports: ports, apps: nil)
        }
        try expect(status() == .unavailable, "No traffic sample must not imply an idle server")
        try observe(10, 30)
        try expect(status() == .idle, "A first snapshot has no measured traffic delta")
        try observe(12, 50)
        try check(.sending)
        try expect(status() == .live && status([443]) == .idle, "Only the server's own routes can mark it live")
        try expect(status([9443, 9443]) != .live, "A shared port must not imply unambiguous activity")
        let apps = VPSApplicationRate.matching(["route"], in: live.applications ?? [:])
        try expect(live.status(for: "fixture", ports: [], apps: apps) == .live,
                   "Traffic for a matched application alone should mark its server live")
        miss()
        try check(.connected)
        try expect(status() == .unavailable && live.status(for: "fixture", ports: [], apps: apps) == .unavailable,
                   "A missed poll cannot use old samples for live status")
        try observe(16, 500)
        try check(.connected)
        try observe(18, 504)
        try check(.sending)
        try expect(live.applications?["route"]?[app]?.upload == 2, "The recovered rate must use only the latest delta")
        miss()
        miss()
        try expect(live.applications == nil && live.connections.isEmpty, "Repeated misses should clear unavailable branches")
        try observe(20, 510)
        try observe(22, 540)
        try check(.sending)
        live.expireAfterMissedPolls(after: .milliseconds(10))
        for _ in 0..<100 {
            if live.connections["fixture"]?[9443] == .connected { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        try check(.connected)
        try expect(status() == .unavailable, "Expired samples must not display a current state")
        try observe(42, 950)
        try check(.connected)
        try observe(44, 955)
        try check(.sending)
    }

    @MainActor static func changedAlias() async throws {
        let suite = "io.github.idealstarry.concertino.check." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { throw AppCheckFailure("Missing fixture suite") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }
        let profile = dir.appendingPathComponent("profile.yaml")
        try """
            proxies:
              - {name: A, type: anytls, server: 192.0.2.11, port: 9443}
              - {name: B, type: vless, server: 192.0.2.12, port: 443}
            """.write(to: profile, atomically: true, encoding: .utf8)
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let probe = VPSRouteProbe(script: root.appendingPathComponent("Sources/Concertino/Probe/vps_routes.rb"),
                                  engine: dir.appendingPathComponent("no-engine"), profile: profile)
        let revision = await VPSDiagnostics.routeProfileRevision(probe, after: nil)
        let store = VPSStore(defaults: defaults, logURL: dir.appendingPathComponent("log.json"))
        let server = try VPSEndpoint(host: "MyBox")
        try expect(store.save(server), "Failed to save test server")
        store.traffic.updateProfile(revision)
        for (host, name) in [("192.0.2.11", "A"), ("192.0.2.12", "B")] {
            store.traffic.updateHosts([server.id: host])
            guard let source = store.traffic.source(for: server) else { throw AppCheckFailure("Missing route context") }
            try expect(store.cachedRoutes(for: server, source: source) == nil, "A prior alias target supplied stale routes")
            guard case .proxy(let routes, false) = await store.configuredRoutes(server, source: source, using: probe) else {
                throw AppCheckFailure("Expected one proxy route for this target")
            }
            try expect(routes.map(\.name) == [name], "Alias change reused the wrong profile entry")
            let apps = ["A": ["/Applications/ChatGPT.app": VPSByteRate()],
                        "B": ["/Applications/Gemini.app": VPSByteRate()]]
            let matches = VPSApplicationRate.matching(Set(routes.map(\.name)), in: apps)
            try expect(matches.map(\.bundlePath) == [name == "A" ? "/Applications/ChatGPT.app" : "/Applications/Gemini.app"],
                       "An unrelated VPN application appeared on the VPS")
        }
        let second = try VPSEndpoint(host: "AnotherBox")
        try expect(store.save(second), "Failed to add an offscreen VPS")
        store.traffic.updateHosts([server.id: "192.0.2.11", second.id: "192.0.2.12"])
        let applications = ["A", "B", "subscription"].reduce(into: [String: [String: VPSByteRate]]()) {
            $0[$1] = ["/Applications/ChatGPT.app": VPSByteRate()]
        }
        let retry = await store.resolveRoutes(store.routeLookups, using: probe)
        let resolved = [server, second].compactMap { endpoint -> String? in
            guard case .proxy(let routes, _) = store.cachedRoutes(for: endpoint, source: store.traffic.source(for: endpoint))
                else { return nil }
            return routes.first?.name
        }
        try expect(!retry && resolved == ["A", "B"], "Offscreen VPS panels did not resolve their own routes")
        try expect(VPNRoute.group(applications).map(\.name) == ["A", "B", "subscription"],
                   "VPN should list every active proxy route independently of saved servers")
    }
}
