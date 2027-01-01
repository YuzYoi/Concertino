import AppKit
import Foundation
import SwiftUI
@testable import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

enum VPSTrafficChecks {
    @MainActor private static func profileTraffic(_ day: ProxyTrafficHistory.Volume) throws {
        typealias Volume = ProxyTrafficHistory.Volume
        typealias Reading = ProxyTrafficHistory.ProfileTraffic
        try expect(day.traffic(for: "first") == Reading(bytes: 1150, download: 1100) &&
                   day.traffic(for: "next")?.upload == 1 && day.traffic(for: "missing") == nil,
                   "A profile shows both directions and a missing day stays empty")
        func old(_ profiles: [String: UInt64]) throws -> Volume {
            let data = try JSONSerialization.data(withJSONObject: ["download": 80, "upload": 20, "profiles": profiles])
            return try JSONDecoder().decode(Volume.self, from: data)
        }
        var one = try old(["a": 100])
        try expect(one.traffic(for: "a")?.download == 80, "A sole source accounts for the entire previous day")
        one.add(Volume(download: 1, upload: 3), profile: "b")
        try expect(one.traffic(for: "a")?.upload == 20 && one.traffic(for: "b")?.upload == 3,
                   "Preserve an older split before switching profiles")
        var mixed = try old(["a": 75, "b": 25])
        mixed.add(Volume(download: 2, upload: 3), profile: "a")
        let partial = try old(["a": 90])
        try expect(partial.traffic(for: "a")?.upload == nil && mixed.traffic(for: "a") == Reading(bytes: 80, download: nil),
                   "Do not guess how a shared day or an unscoped controller contributed")
        try expect(Reading.sum([nil, one.traffic(for: "b"), one.traffic(for: "a")])?.upload == 23 &&
                   Reading.sum([one.traffic(for: "a"), mixed.traffic(for: "a")]) == Reading(bytes: 180, download: nil) &&
                   Reading.sum([nil]) == nil, "Seven-day totals never present partial splits as complete")
        try expect(trafficBytes(1 << 30, in: .english) == "1 GiB" && trafficBytes(0, in: .english) == "0 B" &&
                   trafficBytes(.max, in: .english).hasSuffix(" EiB"), "Binary thresholds need binary units")
    }

    @MainActor private static func routedTraffic() throws {
        let catalog = Data(#"""
        {"proxies":{"node":{"type":"Shadowsocks"},"alias":{"type":"Direct"},
          "group":{"type":"Selector","all":["node","DIRECT"]},"blocked":{"type":"Reject"},
          "foreign":{"type":"Socks5"}}}
        """#.utf8)
        let nodes: Set<String> = ["node", "alias", "blocked", "group"]
        var meter = try RouteMeter(catalog: catalog, nodes: nodes)
        let start = Calendar.current.startOfDay(for: Date()).addingTimeInterval(3_600)
        let day = Calendar.current.startOfDay(for: start)
        let sampleDate = Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(start.addingTimeInterval(0.4))
        func frame(_ t: Int, _ down: Int, _ up: Int, _ items: String) -> RouteMeter.Frame {
            let json = #"{"downloadTotal":\#(down),"uploadTotal":\#(up),"connections":[\#(items)]}"#
            return .init(data: Data(json.utf8), date: start.addingTimeInterval(Double(t)), uptime: Double(500 + t))
        }
        let old = #"{"id":"old","chains":["node","group"],"download":500,"upload":80,"metadata":{"host":"private.test"}}"#
        let first = frame(0, 1_000, 200, old)
        let second = frame(1, 1_200, 300, #"""
        {"id":"old","chains":["node","group"],"download":531,"upload":100},
        {"id":"new","start":"\#(sampleDate)","chains":["node"],"download":9,"upload":1},
        {"id":"local","start":"\#(sampleDate)","chains":["DIRECT","group"],"download":80,"upload":2},
        {"id":"named","start":"\#(sampleDate)","chains":["alias"],"download":5,"upload":3},
        {"id":"foreign","start":"\#(sampleDate)","chains":["foreign"],"download":6,"upload":3},
        {"id":"blocked","start":"\#(sampleDate)","chains":["blocked"],"download":7,"upload":3},
        {"id":"group","start":"\#(sampleDate)","chains":["group"],"download":1,"upload":2},
        {"id":"unknown","start":"\#(sampleDate)","chains":[],"download":1,"upload":2}
        """#)
        // A legacy unclassified record on the very same day must stay in All only.
        var oldDay = ProxyTrafficHistory.Volume()
        oldDay.add(.init(download: 750, upload: 250), profile: "A")
        var history = ProxyTrafficHistory(restoring: .init(source: "managed", days: [day: oldDay]), now: start)
        history.select("managed", profile: "A")
        try expect(oldDay.proxyTraffic(for: "A") == nil && history.filtered(.proxy).days.isEmpty,
                   "Do not label pre-upgrade usage as proxied")
        guard let initial = meter.read(first), let tick = meter.read(second) else { throw AppCheckFailure("Missing route samples") }
        history.record(initial)
        history.record(tick)
        history.record(tick)
        let routed = history.filtered(.proxy), direct = history.filtered(.direct)
        try expect(history.days[day]?.bytes == 1300 && routed.days[day]?.bytes == 61 &&
                   direct.days[day]?.bytes == 90 && history.days[day]?.proxyTraffic(for: "A")?.download == 40 &&
                   history.days[day]?.proxyTraffic(for: "A")?.upload == 21,
                   "Count real leaf byte deltas once. Do not assign unobserved short connections to a subscription")
        try expect(routed.live?.download == 40 && routed.live?.upload == 21 && routed.recentVolume?.bytes == 61 &&
                   direct.live?.download == 85 && direct.live?.upload == 5 && direct.samples.count == 1,
                   "Filter both directions and the live trace without changing global history")
        let saved = try PropertyListEncoder().encode(history.archive)
        let loaded = try PropertyListDecoder().decode(ProxyTrafficHistory.Archive.self, from: saved)
        let restored = ProxyTrafficHistory(restoring: loaded, now: start.addingTimeInterval(2))
        try expect(restored.days == history.days && restored.filtered(.direct).recentVolume?.bytes == 90 &&
                   !String(decoding: saved, as: UTF8.self).contains("private.test"),
                   "Persist only route aggregates, never connection metadata")
        var switched = try RouteMeter(catalog: catalog, nodes: nodes, since: start)
        _ = switched.read(first)
        try expect(switched.read(second)?.routes?.proxyDown == 9, "Do not charge an old stream to the next profile")
        guard let reset = meter.read(frame(2, 3, 1, old)), let tail = meter.read(frame(3, 4, 1, "")) else {
            throw AppCheckFailure("Counter reset")
        }
        history.record(reset)
        history.record(tail)
        try expect(reset.routes == nil && tail.routes?.proxyDown == 0 && history.days[day]?.bytes == 1301 &&
                   history.days[day]?.proxyTraffic(for: "A")?.bytes == 61,
                   "A reset establishes a baseline, and a closed connection has no inferred route")
        var invalid = try RouteMeter(catalog: catalog, nodes: nodes)
        _ = invalid.read(first)
        try expect(invalid.read(frame(1, 1001, 201, #"{"id":"old","chains":["node"],"download":560,"upload":86}"#))?.routes == nil,
                   "An inconsistent snapshot cannot inflate the subscription meter")
        for (bytes, count) in [([UInt8](arrayLiteral: 129, 2, 123, 125), 2),
                               ([129, 126, 0, 126] + Array(repeating: 0, count: 126), 126),
                               ([129, 127, 0, 0, 0, 0, 1, 0, 0, 0], 0), ([129, 3, 1], 0)] {
            let pipe = Pipe()
            try pipe.fileHandleForWriting.write(contentsOf: Data(bytes))
            try pipe.fileHandleForWriting.close()
            let decoded = try RouteMeter.nextFrame(pipe.fileHandleForReading)
            try expect((decoded?.count ?? 0) == count, "Bounded local traffic frame decoding")
        }
    }

    @MainActor static func proxyTrafficHistory() throws {
        try routedTraffic()
        var history = ProxyTrafficHistory()
        history.select("managed", profile: "first")
        for suffix in [#""upTotal":"?", "downTotal":20"#, #""upTotal":-1, "downTotal":20"#, #""downTotal":0"#] {
            let partial = MihomoController.trafficReading("{\"up\":4,\"down\":2," + suffix + "}")
            try expect(partial?.rate.upload == 4 && partial?.totals == nil,
                       "Live rates survive missing or invalid counters without inventing totals")
        }
        let base = Calendar.current.startOfDay(for: Date()).addingTimeInterval(3_600)
        func observe(_ t: Double, _ up: UInt64, _ down: UInt64, sleep: Double = 0) throws {
            let line = "{\"up\":12,\"down\":45,\"upTotal\":\(up),\"downTotal\":\(down)}"
            guard let row = MihomoController.trafficReading(line, date: base.addingTimeInterval(t + sleep), uptime: t)
            else { throw AppCheckFailure("Valid local speed stream") }
            history.record(row)
        }
        try observe(0, 300, 5100)
        try expect(history.live?.download == 45 && history.days.isEmpty && history.totals?.upload == 300 &&
                   history.nearest(to: 0)?.download == 45 && history.nearest(to: 1)?.download == 45,
                   "Fill the first measured interval without booking earlier traffic")
        try observe(1, 320, 6100)
        try observe(2, 350, 6200)
        try expect(history.days.values.first?.download == 1100 && history.days.values.first?.upload == 50 &&
                   history.days.values.first?.profiles?["first"] == 1150,
                   "Daily bytes come from exact counter differences, not plotted rates")
        history.select("managed", profile: "next")
        try observe(3, 1, 1)
        try observe(4, 2, 4)
        try expect(history.days.values.first?.bytes == 1154 &&
                   history.days.values.first?.profiles == ["first": 1150, "next": 4],
                   "A switch must not transfer earlier traffic to another subscription")
        guard let day = history.days.values.first else { throw AppCheckFailure("Missing traffic day") }
        try profileTraffic(day)
        try observe(5, 4, 8, sleep: 30)
        try expect(history.nearest(to: 0.5) == nil && history.samples.count == 6,
                   "A sleeping Mac leaves a gap while earlier measurements remain available")
        history.disconnect()
        try expect(history.live == nil && history.totals == nil && history.samples.count == 6,
                   "Keep recorded samples but never show stale readings as live")
        let before = history.days
        try observe(38, 9000, 32000)
        try expect(history.days == before, "Do not charge downtime to a reconnect")
        for i in 39...1_000 { try observe(Double(i), UInt64(i + 9000), UInt64(i + 32000)) }
        try expect(history.samples.count == 300 && history.bounds?.lowerBound == base.addingTimeInterval(700) &&
                   history.nearest(to: 0.5)?.date == base.addingTimeInterval(850) && history.ceiling >= 45,
                   "Keep five minutes, use the actual time scale and bound memory")
        let files = MihomoFiles(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: files.root) }
        let file = ProxyTrafficFile(files: files)
        file.save(history.archive)
        guard let saved = file.load() else { throw AppCheckFailure("Failed to restore saved speeds") }
        try expect(saved.days.values.first?.traffic(for: "first") == .init(bytes: 1150, download: 1100),
                   "Keep the per-profile split in the private archive")
        var restored = ProxyTrafficHistory(restoring: saved, now: base.addingTimeInterval(1_001))
        try expect(restored.samples.count == 299 && restored.days == history.days && restored.live == nil &&
                   restored.totals == nil, "Never treat persisted bytes as a live baseline")
        let attrs = try FileManager.default.attributesOfItem(atPath: file.url.path)
        try expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600 &&
                   (attrs[.size] as? NSNumber)?.intValue ?? Int.max < 64 * 1024, "Small private traffic archive")
        restored.select("other")
        try expect(restored.samples.isEmpty && restored.days == history.days,
                   "Do not mix controller curves, preserve the Mac-wide seven-day measurement")
        history.select("managed", profile: "first")
        let sums = history.days.values.first?.profiles
        try observe(1002, 800000, 900000)
        try expect(history.days.values.first?.profiles == sums, "Ignore bytes from the prior profile even on a shared socket")
        try observe(1003, 1, 3)
        try observe(1004, 2, 5)
        try expect(history.days.values.first?.profiles?["first"] == 1153, "Recover after a counter reset")
        history.select("custom")
        try observe(1005, 10, 10)
        try observe(1006, 12, 15)
        try expect(history.days.values.first?.profiles?["first"] == 1153,
                   "A custom controller cannot add to any managed subscription")
        history.setHistorySaving(false)
        try observe(1007, 22, 25)
        try observe(1008, 32, 35)
        try expect(history.days.isEmpty && history.samples.count == 2 && history.live?.download == 45,
                   "Opting out keeps the live display working without recording daily totals")
        history.setHistorySaving(true)
        try observe(1009, 42, 45)
        try expect(history.days.isEmpty && history.archive.samples.count == 1 &&
                   history.archive.samples.first?.date == base.addingTimeInterval(1009),
                   "Opting back in cannot persist samples or counter changes from the opt-out period")
        let tiny = ProxyTrafficHistory.Sample(start: base.addingTimeInterval(-1), date: base,
                                             download: Double.leastNonzeroMagnitude, upload: 0)
        let recovered = ProxyTrafficHistory(restoring: .init(samples: [tiny]), now: base)
        try expect(recovered.ceiling.isFinite && recovered.ceiling > 0,
                   "A damaged rate must never produce invalid chart coordinates")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let start = calendar.date(from: DateComponents(year: 2026, month: 3, day: 4, hour: 10))!
        history = ProxyTrafficHistory()
        history.select("managed", profile: "dst")
        for offset in 0..<10 {
            let day = calendar.date(byAdding: .day, value: offset, to: start)!
            for t in [0, 1] {
                let i = 100 + offset * 2 + t
                let row = MihomoController.trafficReading("{\"up\":0,\"down\":0,\"upTotal\":\(i),\"downTotal\":\(i)}",
                                                          date: day.addingTimeInterval(Double(t)), uptime: Double(i))!
                history.record(row, calendar: calendar)
            }
            history.disconnect()
        }
        let now = calendar.date(byAdding: .day, value: 9, to: start)!.addingTimeInterval(2)
        try expect(history.days.keys.sorted() == TokenActivity.lastSevenDays(through: now, calendar: calendar) &&
                   history.days.values.allSatisfy { $0.upload == 1 && $0.download == 1 && $0.profiles?["dst"] == 2 },
                   "Use seven local days even across a daylight-saving transition")
        history.prune(at: now.addingTimeInterval(301), calendar: calendar)
        try expect(history.samples.isEmpty && history.days.count == 7, "Trace expiry is independent of daily totals")
        history.prune(at: now.addingTimeInterval(8 * 86_400), calendar: calendar)
        try expect(history.archive.isEmpty, "Clean up idle history without requiring new traffic")
        let monitor = ProxyTrafficMonitor(files: files)
        var workspace = WorkspacePreferences()
        workspace.keepTrafficHistory = false
        monitor.configure(workspace: workspace, managed: nil)
        monitor.finish()
        try expect(!FileManager.default.fileExists(atPath: file.url.path) && !monitor.saving,
                   "Disabling storage clears the private archive, including pending writes")
        try files.write(Data("broken".utf8), to: file.url)
        try expect(file.load() == nil, "Malformed traffic files are ignored")
        var legacy = ProxyTrafficHistory()
        func snapshot(_ t: Double, up: Any, down: Any, sleep: Double = 0) throws {
            let data = try JSONSerialization.data(withJSONObject: [
                "connections": NSNull(), "uploadTotal": up, "downloadTotal": down
            ])
            let snapshot = VPSApplicationSnapshot(data: data, sockets: nil, time: t, sampledAt: base.addingTimeInterval(t + sleep))
            guard let snapshot else { throw AppCheckFailure("An invalid traffic counter broke the connection list") }
            if let totals = snapshot.totals { legacy.recordSnapshot(totals) }
            else { legacy.disconnect() }
        }
        try snapshot(0, up: 300, down: 100)
        try snapshot(2.5, up: 325, down: 5100)
        try expect(legacy.live?.upload == 10 && legacy.live?.download == 2_000, "Fallback for counter-only clients")
        try snapshot(1, up: 310, down: 2100)
        try snapshot(3.5, up: 335, down: 5500)
        try expect(legacy.days.values.first?.bytes == 5_435 && legacy.live?.download == 400,
                   "A late snapshot cannot rewind the counter or duplicate bytes")
        try snapshot(4.5, up: 0, down: 5300)
        try expect(legacy.live == nil && legacy.totals?.download == 5300, "A reset must not produce a rate")
        try snapshot(6.5, up: 0, down: 5300)
        try expect(legacy.live == VPSByteRate() && legacy.ceiling > 0, "Represent idle traffic as zero")
        try snapshot(8.5, up: 200, down: 6000, sleep: 30)
        try expect(legacy.live == nil, "Do not infer a rate across sleep")
        for value in [NSNull() as Any, -1, "unknown"] {
            try snapshot(27, up: value, down: 7020)
            try expect(legacy.totals == nil, "Missing counters hide stale totals")
        }
        try checkTrafficPanel(files)
    }

    @MainActor private static func checkTrafficPanel(_ files: MihomoFiles) throws {
        for lang in AppLanguage.allCases {
            func details(download: UInt64?) -> CGSize {
                let traffic = ProxyTrafficHistory.ProfileTraffic(bytes: UInt64(1023.99 * 1_048_576), download: download)
                let view = ProfileTrafficDetails(today: traffic, week: traffic)
                    .environment(\.appLanguage, lang).environment(\.locale, lang.locale)
                return NSHostingView(rootView: view).fittingSize
            }
            let full = details(download: UInt64(1023.45 * 1_048_576))
            let partial = details(download: nil)
            try expect(full.width <= 400 && partial.width == full.width &&
                       partial.height > full.height && partial.height <= 340,
                       "Traffic notes must wrap below complete units, including older totals-only records")
            func heading(_ bytes: UInt64, width: CGFloat) -> CGSize {
                let view = ProfileTrafficHeading(value: trafficBytes(bytes, in: lang))
                    .environment(\.appLanguage, lang).environment(\.locale, lang.locale)
                return NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: width, height: 100))
            }
            let regular = heading(0, width: 156)
            let example = heading(UInt64(450.46 * 1_048_576), width: 156)
            let narrow = heading(UInt64(1023.99 * 1_048_576), width: 122)
            try expect(example.width <= 156 && example.height == regular.height &&
                       narrow.width <= 122 && narrow.height > regular.height,
                       "Keep the full MiB reading inline when possible and move Today above it at narrow widths")
        }
        let now = Date()
        let sample = ProxyTrafficHistory.Sample(start: now.addingTimeInterval(-1), date: now, download: 200, upload: 80)
        let file = ProxyTrafficFile(files: files)
        file.save(.init(source: "managed", samples: [sample],
                        days: [Calendar.current.startOfDay(for: now): .init(download: 200, upload: 80)]))
        file.flush()
        let meter = ProxyTrafficMonitor(files: files)
        var workspace = WorkspacePreferences()
        workspace.keepTrafficHistory = true
        workspace.vpn.source = .system
        meter.configure(workspace: workspace, managed: nil)
        defer { meter.finish() }
        try expect(!meter.history.samples.isEmpty && !meter.history.days.isEmpty, "Exercise both traffic tabs")
        func height(_ width: CGFloat, _ height: CGFloat, weekly: Bool) -> CGFloat {
            meter.weekly = weekly
            let layout = DetailLayout(viewport: CGSize(width: width + 2 * DetailLayout.pageInset, height: height))
            let panel = ProxyTrafficPanel(monitor: meter)
                .environment(\.detailLayout, layout).frame(width: width)
            return NSHostingView(rootView: panel).fittingSize.height
        }
        let compact = height(675, 880, weekly: false)
        let tall = height(1200, 1080, weekly: false)
        try expect(compact > 0 && compact == height(675, 880, weekly: true) &&
                   compact == height(1200, 714, weekly: true) && tall > compact &&
                   tall == height(1200, 1080, weekly: true),
                   "Only grow traffic plots when both dimensions allow. Switching periods keeps the card stable")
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
            guard let apps = VPSApplicationSnapshot(data: data, sockets: nil, time: time, kinds: ["route": .proxy]),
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
        try await embeddedCardSamples(defaults: defaults, log: dir.appendingPathComponent("samples.json"), revision: revision)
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
        let applications: [String: Set<String>] = ["B": ["ChatGPT"], "subscription": ["Safari", "ChatGPT"],
                                                    "A": ["Safari"], "empty": []]
        let retry = await store.resolveRoutes(store.routeLookups, using: probe)
        let resolved = [server, second].compactMap { endpoint -> String? in
            guard case .proxy(let routes, _) = store.cachedRoutes(for: endpoint, source: store.traffic.source(for: endpoint))
                else { return nil }
            return routes.first?.name
        }
        try expect(!retry && resolved == ["A", "B"], "Offscreen VPS panels did not resolve their own routes")
        let groups = VPNRoute.group(applications)
        try expect(groups.map(\.name) == ["A", "B", "subscription"] && groups.last?.apps == ["ChatGPT", "Safari"],
                   "Keep active routes and their apps in a stable order independently of saved servers")
    }

    @MainActor private static func embeddedCardSamples(defaults: UserDefaults, log: URL,
                                                       revision: VPSRouteProfileRevision) async throws {
        let address = "192.0.2.11"
        let server = try VPSEndpoint(host: "Sample")
        let store = VPSStore(defaults: defaults, logURL: log, peerLookup: { _ in (address, [address]) })
        defer { store.setPageVisible(false) }
        try expect(store.save(server) && store.liveTargets == nil, "A hidden VPS must not sample traffic")
        func targets() async throws -> VPSStore.LiveTargets {
            for _ in 0..<100 {
                if let value = store.liveTargets { return value }
                try await Task.sleep(for: .milliseconds(10))
            }
            throw AppCheckFailure("Missing visible VPS targets")
        }
        store.setPageVisible(true)
        let first = try await targets()
        try expect(first.peers == [address], "Proxy should request just the resolved VPS peer")
        let row = ",state,bytes_in,bytes_out,\ntcp4 192.0.2.1:50000<->\(address):9443,Established,0,10,\n"
        guard let sockets = VPSSocketSnapshot(table: row, addresses: first.peers) else {
            throw AppCheckFailure("Invalid shared connection fixture")
        }
        store.observe(first, profile: revision, sockets: sockets, applications: nil)
        try expect(store.traffic.connections[server.id]?[9443] != nil, "The route diagram must receive shared socket samples")
        store.setPageVisible(false)
        try expect(store.liveTargets == nil && store.traffic.connections.isEmpty && store.routeLookups.isEmpty,
                   "Moving the VPS card out of view must end live monitoring")
        store.setPageVisible(true)
        let next = try await targets()
        store.observe(first, profile: revision, sockets: sockets, applications: nil)
        try expect(first.id != next.id && store.traffic.connections.isEmpty, "A previous page's result crossed a visibility change")
        store.observe(next, profile: revision, sockets: sockets, applications: nil)
        try expect(store.traffic.connections[server.id]?[9443] != nil && store.remove(server),
                   "A fresh sample and removal must still work")
        store.observe(next, profile: revision, sockets: sockets, applications: nil)
        try expect(store.liveTargets == nil && store.traffic.connections.isEmpty && store.servers.isEmpty,
                   "Removing the last server must discard pending readings")
    }
}
