import SwiftUI
import AppKit
import ServiceManagement
import Darwin
@testable import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

/// No live profile, controller, provider, Authorization Services or network
/// settings are touched. Test the on-disk, UI and rollback boundaries separately.
@MainActor enum NetworkProxyChecks {
    static func run() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let files = MihomoFiles(root: folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        try profiles()
        try await ruleSearch()
        try editedRules(files: MihomoFiles(root: folder.appendingPathComponent("edit-rules")))
        try await connections()
        try managedSelectors()
        try usage()
        try await refreshUsage(MihomoFiles(root: folder.appendingPathComponent("usage", isDirectory: true)))
        try hiddenGroups(files)
        try system()
        try ProxyBackgroundChecks.run(profile: profile("Background"))
        try await ProxyBackgroundChecks.delayedChecks()
        try existingPort(MihomoFiles(root: folder.appendingPathComponent("port-test", isDirectory: true)))
        try await settings(MihomoFiles(root: folder.appendingPathComponent("settings", isDirectory: true)))
        try handoff()
        try await coreUpdateHandoff()
        try updateTransfer(MihomoFiles(root: folder.appendingPathComponent("relay", isDirectory: true)))
        try await RelaunchChecks.run(in: folder.appendingPathComponent("app-replacement"))
        try await updateReadiness()
        try await updateCrash(MihomoFiles(root: folder.appendingPathComponent("crash", isDirectory: true)))
        try relayExitRecord(MihomoFiles(root: folder.appendingPathComponent("recovery", isDirectory: true)))
        try await latency()
        try tunnel(files)
        try await TunnelServiceChecks.run(files)
        try await socketRecovery(files)
        try updateGuards(MihomoFiles(root: folder.appendingPathComponent("updates", isDirectory: true)))
        try await optionalCore(MihomoFiles(root: folder.appendingPathComponent("optional", isDirectory: true)))
        try await menu(files)
    }

    private static func optionalCore(_ files: MihomoFiles) async throws {
        for lang in AppLanguage.allCases {
            let alert = MihomoDownload.alert(in: lang)
            try expect(alert.messageText.contains(MihomoFiles.version) && alert.informativeText.contains("MetaCubeX") &&
                       alert.informativeText.contains("SHA-256") && alert.informativeText.contains("TUN") &&
                       alert.buttons.map(\.title) == [lang.text("Download and verify"), lang.text("Cancel")] &&
                       alert.buttons.last?.keyEquivalent == "\u{1b}", "Offer an explicit download with a working Cancel")
            if lang != .english {
                for key in ["Download Mihomo", "Hide Network", "Download and verify", "Optional download", "Verified",
                            ProxyFailure.coreRequired.message, NetworkProxy.CorePhase.downloading.rawValue,
                            NetworkProxy.CorePhase.verifying.rawValue] {
                    try expect(lang.text(key) != key, "Missing localized core action in \(lang)")
                }
            }
        }
        let access = NetworkProxy.Access(enable: { _, _ in throw ProxyFailure.authorization },
            resume: { _, _, _ in throw ProxyFailure.authorization }, restore: { _ in throw ProxyFailure.authorization },
            checkTunnel: { throw ProxyFailure.tunnelService }, installTunnel: { throw ProxyFailure.tunnelSetup },
            startTunnel: { _, _, _ in throw ProxyFailure.tunnel })
        var prompts = 0
        func makeProxy() -> NetworkProxy {
            let proxy = NetworkProxy(files: files, script: files.root, access: access) { _ in }
            proxy.confirmCoreDownload = { prompts += 1; return false }
            return proxy
        }
        let empty = makeProxy()
        try expect(empty.launchIfRequested() == nil && !FileManager.default.fileExists(atPath: files.root.path),
                   "Opening an empty library must not create an install or request a download")
        let first = empty.installCore()
        try expect(first != nil && empty.installCore() == nil, "Overlapping clicks cannot queue multiple dialogs")
        await first?.value
        try expect(prompts == 1 && !empty.active && empty.failure == nil && empty.corePhase == nil &&
                   !FileManager.default.fileExists(atPath: files.binary.path), "Cancel is not an install error")

        var library = ProxyLibrary()
        library.update(try profile("Local", imported: false))
        try files.save(library)
        let saved = try Data(contentsOf: files.library)
        let original = Data("unrecognized".utf8)
        try files.write(original, to: files.binary)
        let proxy = makeProxy()
        await proxy.launchIfRequested()?.value
        try expect(proxy.failure == .coreRequired && prompts == 1 && !proxy.running,
                   "A missing or unverified core at login must wait for a user action")
        let command = NetworkProxy.$offerCoreDownload.withValue(false) { proxy.start() }
        await command?.value
        try expect(command != nil && proxy.failure == .coreRequired && prompts == 1 && !proxy.running,
                   "A control request cannot open a second prompt to install an executable")
        await proxy.start()?.value
        await proxy.testNodes()?.value
        await proxy.system(true)?.value
        await proxy.tunnel(true, setup: true)?.value
        try expect(prompts == 5 && proxy.failure == nil && !proxy.active && proxy.corePhase == nil &&
                   !proxy.tunEnabled && !proxy.ownsSystemProxy, "Each explicit retry may ask once and must stop before OS setup")
        do {
            try await files.installArchive(Data("invalid archive".utf8))
            throw AppCheckFailure("A corrupt archive must fail before extraction")
        } catch ProxyFailure.binary {}
        try expect(try Data(contentsOf: files.binary) == original && Data(contentsOf: files.library) == saved &&
                   !FileManager.default.fileExists(atPath: files.receipt.path), "A declined or corrupt install must preserve local state")
    }

    private static func profile(_ name: String, imported: Bool = true,
                                changes: [String: Any] = [:]) throws -> ProxyProfile {
        let names = imported ? ["Alpha", "Beta"] : ["Alpha", "Gamma"]
        let nodes = names.map { ["name": $0, "server": "example.org", "port": 8080, "type": "http"] as [String: Any] }
        var groups: [[String: Any]] = [["name": "Routes", "type": "select", "proxies": names]]
        if imported { groups.insert(["name": "Linked", "type": "select", "proxies": ["Routes"]], at: 0) }
        var config: [String: Any] = [
            "proxies": nodes, "proxy-groups": groups, "mixed-port": 80, "allow-lan": true, "mode": "rule",
            "external-controller": "0.0.0.0:8000", "secret": "example", "external-ui": "ui",
            "dns": ["listen": "0.0.0.0:53", "enable": false], "tun": ["enable": true],
            "listeners": [["name": "extra"]], "script": "example", "rules": [imported ? "MATCH,Linked" : "MATCH,DIRECT"]
        ]
        config.merge(changes) { _, value in value }
        var value: [String: Any] = ["profile": config]
        if imported {
            value["metadata"] = [
                "name": name, "baseGroups": ["Routes"], "url": "https://example.org/profile",
                "selected": [["name": "Routes", "now": "Beta"], ["name": "Missing", "now": "Beta"]]
            ] as [String: Any]
        }
        return try ProxyProfile(imported: JSONSerialization.data(withJSONObject: value), name: name)
    }

    private static func editedRules(files: MihomoFiles) throws {
        let repeated = "DOMAIN,same.test,Routes", domain = "DOMAIN,news.test,REJECT"
        let extra = "DOMAIN,local.test,Routes", first = "DOMAIN,first.test,DIRECT"
        var item = try profile("Rules", changes: ["rules": [repeated, domain, repeated, "MATCH,DIRECT"]])
        item.keepRules = false
        try item.editRules(.add(extra, priority: false))
        try item.editRules(.add(first, priority: true))
        try item.editRules(.remove(4))
        try item.editRules(.remove(3))
        try expect(item.effectiveRules == [first, extra, repeated, "MATCH,DIRECT"],
                   "Remove just the chosen occurrence, preserving priority and local rules")
        try files.prepare()
        try files.save(ProxyLibrary(profiles: [item], currentID: item.id))
        var loaded = try files.load().current!
        let fresh = try profile("Fresh", changes: ["rules": ["DOMAIN,other.test,DIRECT", repeated, repeated, domain, "MATCH,DIRECT"]])
        try loaded.refresh(from: fresh)
        let rendered = try loaded.render(port: 17897, socket: "/tmp/rules-check.sock")
        let object = try JSONSerialization.jsonObject(with: rendered) as? [String: Any]
        try expect(object?["rules"] as? [String] == [first, extra, "DOMAIN,other.test,DIRECT", repeated, "MATCH,DIRECT"],
                   "Refresh must apply exact exclusions to the rendered core configuration")
        for rule in loaded.removedRules ?? [] { try loaded.editRules(.restore(rule)) }
        try loaded.editRules(.remove(1))
        try loaded.editRules(.remove(0))
        try expect(loaded.effectiveRules == fresh.rules && loaded.removedRules == nil,
                   "Restoring and removing custom entries must recover original subscription order")
        var single = try profile("Only")
        do {
            try single.editRules(.remove(0))
            try expect(false, "Removing the last effective rule must fail")
        } catch ProxyFailure.invalid {}
    }

    private static func ruleSearch() async throws {
        let duplicate = "DOMAIN-SUFFIX,docs.example.org,Routes"
        var source = try profile("Rules", changes: ["rules": [duplicate, "MATCH,Linked"]])
        source.overrides = ["DOMAIN,例子.test,DIRECT", duplicate]
        let all = ProxyRuleQuery(source, filter: "")
        try expect(all.count == source.ruleCount && (0..<all.count).map { all[$0] } == source.effectiveRules,
                   "Displayed indices must match Mihomo's exact priority and base rule order")
        try expect(await all.filteredIndices() == nil, "Unfiltered pages must not scan the entire profile")
        let query = ProxyRuleQuery(source, filter: "DoCs")
        try expect(await query.filteredIndices() == [1, 2], "Duplicate priority and base rules keep their original numbers")
        try expect(await ProxyRuleQuery(source, filter: "例子").filteredIndices() == [0],
                   "Priority rule search supports non-Latin text")
        source.keepRules = false
        try source.refresh(from: profile("Fresh"))
        let refreshed = ProxyRuleQuery(source, filter: "DoCs")
        try expect(refreshed != query, "Changed rules under the same profile ID must invalidate the search")
        try expect(await refreshed.filteredIndices() == [1], "Results from a previous subscription must not be reused")
        source.overrides = []
        let edited = ProxyRuleQuery(source, filter: "DoCs")
        try expect(edited != refreshed, "Editing priority rules must invalidate the search")
        try expect(await edited.filteredIndices() == [], "An empty result must not be mistaken for a pending search")
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await query.filteredIndices()
        }
        try expect(await cancelled.value == nil, "A cancelled filter must not publish partial results")
    }

    private static func connections() async throws {
        func item(_ id: String, _ outbound: [String], _ host: String) -> [String: Any] {
            ["id": id, "chains": outbound, "metadata": ["host": host, "processPath": "/Applications/Reader.app/Contents/MacOS/Reader"],
             "upload": 0, "download": 0]
        }
        let catalog = Data(#"""
        {"proxies":{"Asia | 01":{"type":"Shadowsocks"},"Local break":{"type":"Direct"},
                    "No access":{"type":"Reject"},"Auto":{"type":"Selector","all":["Asia | 01"]}}}
        """#.utf8)
        let meter = try RouteMeter(catalog: catalog, nodes: nil)
        let data = try JSONSerialization.data(withJSONObject: ["connections": [
            item("a", ["Asia | 01", "Auto"], "video.example.org"), item("b", ["DIRECT"], "www.example.org"),
            item("c", [], "api.example.org"), item("d", ["REJECT"], "video.example.net"),
            item("e", ["Local break", "Auto"], "docs.example.org"), item("f", ["No access"], "test.example.org"),
            item("g", ["Not in catalog"], "news.example.org"), item("h", ["Auto"], "news.example.com")
        ]])
        guard let rows = VPSApplicationSnapshot(data: data, sockets: nil, includeDetails: true, kinds: meter.leaves)?.details,
              let summary = VPSApplicationSnapshot(data: data, sockets: nil, kinds: meter.leaves),
              let missingCatalog = VPSApplicationSnapshot(data: data, sockets: nil, includeDetails: true) else {
            throw ProxyFailure.invalid
        }
        func ids(_ scope: ConnectionScope, _ query: String, _ lang: AppLanguage = .english) -> [String] {
            scope.filtered(rows, query: query, language: lang).map(\.id)
        }
        try expect(ids(.all, " ") == ["a", "b", "c", "d", "e", "f", "g", "h"] && ids(.proxy, "") == ["a"] &&
                   ids(.direct, "") == ["b", "e"], "Use the meter's outbound types for renamed routes and unknowns")
        try expect(summary.applicationsByRoute == ["Asia | 01": ["/Applications/Reader.app"]] &&
                   missingCatalog.applicationsByRoute.isEmpty && missingCatalog.details?.first?.kind == .other,
                   "Unclassified, direct and rejected connections must not appear in proxy app traffic")
        try expect(ids(.proxy, "  viDEO ") == ["a"] && ids(.direct, "video") == [] &&
                   ids(.all, "video") == ["a", "d"] && ids(.all, "Asia |") == ["a"],
                   "connection search and route filters apply together")
        for lang in AppLanguage.allCases {
            try expect(ids(.direct, lang.text("Direct"), lang) == ["b"], "search should find the displayed action")
        }
        let system = await VPNPreferences(source: .system).applications(sockets: nil, controller: nil, includeDetails: true)
        let missing = await VPNPreferences().applications(sockets: nil, controller: nil, managed: true, includeDetails: true)
        let unsafe = await VPNPreferences(source: .mihomo, socket: "https://example.org").applications(
            sockets: nil, controller: nil, includeDetails: true)
        try expect(system == nil && missing == nil && unsafe == nil,
                   "system-only, unavailable managed and non-local sources must not discover another client")
    }

    private static func managedSelectors() throws {
        typealias Group = MihomoController.Group
        var item = try profile("Selectors", changes: ["proxy-groups": [
            ["name": "Routes", "type": "select", "proxies": ["Alpha", "Beta"]],
            ["name": "Hidden", "type": "select", "proxies": ["Beta"], "hidden": true],
            ["name": "Linked", "type": "select", "proxies": ["Routes"]]
        ] as [[String: Any]]])
        let routes = Group(name: "Routes", selected: "Alpha", options: ["Beta", "Foreign", "Alpha", "Beta"])
        let all = Group(name: "GLOBAL", selected: "Routes", options: ["Hidden", "Routes", "Foreign", "Alpha", "DIRECT"])
        let valid = ManagedSelectors(item, groups: [routes, all, .init(name: "Extra", selected: "Beta", options: ["Beta"])])
        try expect(valid.manual.map(\.name) == ["Routes"] && valid.manual.first?.proxies == ["Beta", "Alpha"] &&
                   valid.global == nil && valid.selected == ["Routes": "Alpha"],
                   "Only declared, live members in visible groups may be offered and saved")
        let other = Group(name: "Linked", selected: "Beta", options: ["Beta", "Routes"])
        let stale = Group(name: "Routes", selected: "Alpha", options: ["Beta"])
        let filtered = ManagedSelectors(item, groups: [other, stale])
        try expect(filtered.manual.map(\.proxies) == [["Beta"], ["Routes"]] && filtered.selected.isEmpty,
                   "Never select a filtered-out node or a local node belonging to another group")
        let empty = ManagedSelectors(item, groups: [])
        try expect(empty.manual.isEmpty && item.selected.merging(empty.selected) { _, live in live } == ["Routes": "Beta"],
                   "A successful empty read must not restore absent groups or erase saved choices")
        item.mode = .global
        let global = ManagedSelectors(item, groups: [routes, all])
        let bad = ManagedSelectors(item, groups: [.init(name: "GLOBAL", selected: "Foreign", options: all.options)])
        try expect(global.global?.proxies == ["Routes", "Alpha", "DIRECT"] && global.selected["GLOBAL"] == "Routes" &&
                   bad.selected["GLOBAL"] == nil && ManagedSelectors(item, groups: [routes]).global == nil,
                   "Global mode also excludes hidden groups, unlisted policies and missing selectors")
    }

    private static func profiles() throws {
        for (raw, expected) in [("Global", ProxyMode.global), (" DIRECT ", .direct), ("Rule", .rule)] {
            let imported = try profile("Mode", changes: ["mode": raw])
            let data = try imported.render(port: 17897, socket: "/private/tmp/example.sock")
            let rendered = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            try expect(imported.mode == expected && rendered?["mode"] as? String == expected.rawValue,
                       "A supplied mode must round-trip into the running core's configuration")
        }
        for unsupported: Any in ["Future mode", false] {
            do {
                _ = try profile("Invalid", changes: ["mode": unsupported])
                throw AppCheckFailure("Unknown modes must not silently become rule mode")
            } catch ProxyFailure.invalid {}
        }
        var item = try profile("A")
        let oldID = item.id
        let mixed = ProxyGroup(name: "All", type: "select", proxies: ["Linked", "DIRECT", "Alpha", "Beta", "Routes"])
        let rows = ProxyNodeList(profile: item, group: mixed, measured: [])
        try expect(rows.policies == ["Linked", "DIRECT", "Routes"] && rows.names == ["Alpha", "Beta"] &&
                   rows.outside.isEmpty && rows.selectable == Set(item.nodes),
                   "Collapse policies separately from the list of measurable nodes")
        let forwarding = ProxyNodeList(profile: item, group: item.groups.first, measured: [])
        try expect(forwarding.selectable.isEmpty && forwarding.policies == ["Routes"] &&
                   forwarding.outside == Set(item.nodes), "A forwarding group cannot select its child group's nodes")
        let small = ProxyGroup(name: "Some", type: "select", proxies: ["Beta", "DIRECT", "Beta"])
        let all = ProxyNodeList(profile: item, group: small, measured: Set(item.nodes))
        let direct = ProxyNodeList(profile: item, group: nil, measured: [])
        try expect(all.names == ["Beta", "Alpha"] && all.outside == ["Alpha"] && all.selectable == ["Beta"] &&
                   direct.names == item.nodes && direct.selectable.isEmpty && direct.policies.isEmpty,
                   "Expose other latency results without adding routes to a group or changing direct mode")
        try expect(item.keepRules && item.selected == ["Routes": "Beta"], "Only restore a real option in its original group")
        let data = try item.render(port: 17897, socket: "/private/tmp/example.sock")
        let body = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let groups = body?["proxy-groups"] as? [[String: Any]]
        try expect(body?["mixed-port"] as? Int == 17897 && body?["allow-lan"] as? Bool == false &&
            body?["bind-address"] as? String == "127.0.0.1" &&
            body?["external-controller-unix"] as? String == "/private/tmp/example.sock" &&
            (body?["tun"] as? [String: Bool])?["enable"] == false &&
            (body?["dns"] as? [String: Any])?["listen"] == nil &&
            ["listeners", "script", "secret", "external-controller", "external-ui"].allSatisfy { body?[$0] == nil } &&
            (groups?.last?["proxies"] as? [String])?.first == "Beta",
            "A subscription must not start listeners, route other apps, or override the controller")
        item.overrides = ["DOMAIN,example.org,DIRECT"]
        item.mode = .global
        let updated = try profile("Fresh", imported: false)
        try item.refresh(from: updated)
        try expect(item.id == oldID && item.name == "A" && item.mode == .global && item.nodes == ["Alpha", "Gamma"] &&
            item.selected.isEmpty && item.groups.map(\.name) == ["Linked", "Routes"] &&
            item.effectiveRules == ["DOMAIN,example.org,DIRECT", "MATCH,Linked"], "Pin merged policy, drop stale node choices")
        item.keepRules = false
        try item.refresh(from: updated)
        try expect(item.effectiveRules == ["DOMAIN,example.org,DIRECT", "MATCH,DIRECT"] && item.groups == updated.groups,
                   "Unpinned profiles should follow the feed and retain priority rules")
        for value in ["http://example.org", "https://user@example.org", "https://example.org/#secret", "file:///tmp/a"] {
            try expect((try? ProxyProfile.subscriptionURL(value)) == nil, "Insecure subscription URL accepted")
        }
        for key in ["proxy-providers", "rule-providers", "sub-rules"] {
            try expect((try? profile("Unsupported", changes: [key: ["x": "value"]])) == nil, "Incomplete route import")
        }
    }

    private static func refreshUsage(_ files: MihomoFiles) async throws {
        let url = try ProxyProfile.subscriptionURL("https://example.org/usage")
        var item = try profile("Subscription")
        item.subscription = url
        item.interval = 120
        item.updated = Date(timeIntervalSince1970: 1_700_000_000)
        item.quota = ProxyQuota(header: "upload=2;download=6;total=100")
        item.quotaUpdated = item.updated
        item.overrides = ["DOMAIN,local.example,DIRECT"]
        var saved = ProxyLibrary()
        saved.update(item)
        let other = try profile("Local")
        saved.update(other)
        try files.save(saved)
        let proxy = NetworkProxy(files: files, script: files.root) { _ in
            preconditionFailure("A usage check must not start, reconfigure or stop the core")
        }
        func check(_ id: UUID, _ read: @escaping (URL) async throws -> ProxyQuota?) async throws -> Bool {
            guard let work = proxy.refreshUsage(id, using: read) else { throw ProxyFailure.changed }
            return try await work.value
        }
        let originalUpdate = item.updated
        let fresh = ProxyQuota(header: "upload=20;download=30;total=100")
        let openingProfiles = Task {
            let request = proxy.refreshUsage(item.id) { requested in
                try expect(requested == url && !proxy.locked && proxy.refreshingUsage == item.id,
                           "Read only the active feed without blocking routing")
                try expect(proxy.refreshUsage(item.id) { _ in throw AppCheckFailure("Duplicate usage request") } == nil,
                           "A second click during refresh must not issue another request")
                try expect(proxy.refresh(item.id) == nil && proxy.refresh(other.id) == nil && !proxy.busy,
                           "Scheduled and manual node refreshes must wait for a pending usage response")
                return fresh
            }
            try expect(proxy.usagePhase(for: item.id) == .loading, "A newly opened Profiles page must see pending usage")
            // SwiftUI cancels the outgoing page as soon as Profiles opens.
            withUnsafeCurrentTask { $0?.cancel() }
            return request
        }
        guard let request = try await openingProfiles.value else { throw AppCheckFailure("Usage refresh did not start") }
        let didRefresh = try await request.value
        guard let current = proxy.current, let timestamp = current.usageRefreshedAt else {
            throw AppCheckFailure("Missing usage timestamp")
        }
        item.quota = fresh
        item.quotaUpdated = nil
        item.usageRefreshedAt = timestamp
        saved.update(item)
        try expect(didRefresh && current.quota?.remainingBytes == 50 && proxy.library == saved &&
                   proxy.refreshingUsage == nil && !proxy.running && proxy.revision == 0,
                   "Refreshing usage may only change the allowance and its timestamp")
        try expect(proxy.usagePhase(for: item.id) == .updated && proxy.usagePhase(for: other.id) == .idle &&
                   proxy.library.profiles.first?.quota == current.quota && current.updated == originalUpdate,
                   "Profiles and Proxy must share the same balance without delaying the next subscription update")
        for lang in AppLanguage.allCases {
            let reported = lang.compactDateOrTime(timestamp, relativeTo: timestamp)
            let details = current.updateDetails(in: lang)
            try expect(current.updateLabel(in: lang, now: timestamp) == lang.text("Usage updated %@", reported) &&
                       details.contains(lang.timestamp(timestamp)) && details.contains(lang.timestamp(originalUpdate)),
                       "The card must show the usage refresh time and distinguish the profile date")
        }
        try expect(try files.load() == saved && !FileManager.default.fileExists(atPath: files.config.path),
                   "Refreshing usage must not write a runtime configuration")
        let bytes = try Data(contentsOf: files.library)
        for partial in [nil, ProxyQuota(header: "expire=1801353600"), ProxyQuota(header: "total=10;upload=5"),
                        ProxyQuota(header: "upload=0;download=5"), ProxyQuota(header: "upload=9223372036854775807;download=2;total=5")] {
            let reported = try await check(item.id) { _ in partial }
            try expect(!reported && proxy.library == saved && proxy.usagePhase(for: item.id) == .unavailable, "Incomplete usage must not erase the cached balance")
            var incoming = try profile("Replacement", imported: false)
            incoming.quota = partial
            incoming.updated = timestamp.addingTimeInterval(30)
            var refreshed = item
            try refreshed.refresh(from: incoming)
            let copy = try JSONDecoder().decode(ProxyProfile.self, from: JSONEncoder().encode(refreshed))
            try expect(copy.quota == fresh && copy.quotaUpdated == timestamp &&
                       copy.nodes == incoming.nodes && copy.updated == incoming.updated,
                       "An automatic node refresh may update nodes but not replace valid usage with incomplete headers")
        }
        do {
            _ = try await check(item.id) { _ in throw ProxyFailure.download }
            throw AppCheckFailure("Network failure looked like a successful refresh")
        } catch ProxyFailure.download {}
        try expect(proxy.usagePhase(for: item.id) == .failed && proxy.current?.usageRefreshedAt == timestamp,
                   "Failed refreshes must preserve the last real report and show that the attempt failed")
        do {
            _ = try await check(other.id) { _ in throw AppCheckFailure("Local profile made a request") }
            throw AppCheckFailure("Wrong profile accepted")
        } catch ProxyFailure.changed {}
        try expect(try Data(contentsOf: files.library) == bytes && proxy.refreshingUsage == nil,
                   "A failed request must leave the saved profile untouched")
        let id = item.id
        let cancelled = Task {
            try await check(id) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return fresh
            }
        }
        do {
            _ = try await cancelled.value
            throw AppCheckFailure("A cancelled usage request was committed")
        } catch is CancellationError {}
        try expect(try Data(contentsOf: files.library) == bytes && proxy.refreshingUsage == nil,
                   "Explicit cancellation must not change the saved profile")
        try await delayedUsage(proxy, files: files, id: id)
        var changed = saved
        changed.update(try profile("Added elsewhere"))
        do {
            _ = try await check(id) { _ in
                try files.save(changed)
                return fresh
            }
            throw AppCheckFailure("A usage request overwrote changes on disk")
        } catch ProxyFailure.changed {}
        try expect(try files.load() == changed && proxy.library == saved && proxy.refreshingUsage == nil,
                   "An external edit must survive a late usage response")
        try files.save(saved)
        try await stagedUsage(files, saved: saved, changed: changed)
        try item.refresh(from: profile("No report"))
        try expect(item.quota == fresh && item.quotaUpdated == timestamp,
                   "A later subscription update must preserve the actual last usage report date")
        try expect(item.updateLabel(in: .english, now: timestamp) == AppLanguage.english.text("Updated %@", AppLanguage.english.timestamp(item.updated)),
                   "A newer profile with no new counters must not appear as a fresh usage reading")
        let newURL = try ProxyProfile.subscriptionURL("https://example.org/new")
        do {
            _ = try await check(item.id) { _ in
                await proxy.edit(item.id, name: item.name, subscription: newURL, interval: 90, keepRules: false)?.value
                return fresh
            }
            throw AppCheckFailure("A delayed reply overwrote the new subscription")
        } catch ProxyFailure.changed {}
        try expect(proxy.current?.subscription == newURL && proxy.current?.quota == nil && proxy.usagePhase(for: id) == .idle &&
                   proxy.current?.usageRefreshedAt == nil && proxy.refreshingUsage == nil,
                   "Reports belong only to the subscription that supplied them")
        _ = try await check(id) { _ in fresh }
        await proxy.edit(id, name: item.name, subscription: url, interval: 90, keepRules: false)?.value
        try expect(proxy.usagePhase(for: id) == .idle && proxy.current?.quota == nil,
                   "Do not show the success notice for an old feed after changing its address")
        guard let source = proxy.current, let group = proxy.selectors.first(where: { $0.name == "Routes" }) else {
            throw AppCheckFailure("Missing adjustable group")
        }
        let concurrent = proxy.refreshUsage(id, timeout: MenuRefresh.subscriptionTimeout) { _ in
            try expect(proxy.choose("Alpha", in: group, from: source) != nil && proxy.busy,
                       "A user choice can start while the usage response is in flight")
            return fresh
        }
        try expect(try await concurrent?.value == true && proxy.current?.selected[group.name] == "Alpha" &&
                   proxy.usagePhase(for: id) == .updated && files.load() == proxy.library,
                   "Keep both the user's new node and the response, without reporting a failure")
        let shuttingDown = proxy.refreshUsage(id, timeout: MenuRefresh.subscriptionTimeout) { _ in
            try await Task.sleep(for: .seconds(30))
            return fresh
        }
        try expect(shuttingDown != nil && !proxy.active && proxy.needsShutdown,
                   "An idle core must not let the app exit mid-save")
        let ready = await proxy.shutdown()
        try expect(ready && !proxy.needsShutdown && proxy.usagePhase(for: id) == .idle,
                   "Wait for usage cancellation and clear notices before ending the app")
        do {
            _ = try await shuttingDown?.value
            throw AppCheckFailure("Usage request survived shutdown")
        } catch is CancellationError {}
    }

    private static func delayedUsage(_ proxy: NetworkProxy, files: MihomoFiles, id: UUID) async throws {
        let original = proxy.library
        let bytes = try Data(contentsOf: files.library)
        // Model a transport which ignores cancellation and returns after the retry.
        let (replies, reply) = AsyncStream<Void>.makeStream()
        let late = Task {
            for await _ in replies { break }
            return ProxyQuota(header: "upload=1;download=2;total=100")
        }
        let (done, finish) = AsyncStream<Bool>.makeStream()
        let fallback = Task {
            try await Task.sleep(for: .seconds(2))
            reply.finish()
            finish.finish()
        }
        defer { reply.finish(); finish.finish(); fallback.cancel() }
        let started = ContinuousClock.now
        let pending = proxy.refreshUsage(id, timeout: .milliseconds(60)) { _ in
            let value = await late.value
            finish.yield(Task.isCancelled)
            finish.finish()
            return value
        }
        do {
            _ = try await pending?.value
            throw AppCheckFailure("An overdue usage request succeeded")
        } catch ProxyFailure.download {}
        try expect(try started.duration(to: .now) < .seconds(1) && proxy.refreshingUsage == nil &&
                   proxy.usagePhase(for: id) == .failed && proxy.library == original &&
                   Data(contentsOf: files.library) == bytes, "Release the menu on time and retain the last good balance and timestamp")
        let retry = proxy.refreshUsage(id, timeout: MenuRefresh.subscriptionTimeout) { _ in nil }
        try expect(try await retry?.value == false, "Accept another check immediately after timeout")
        reply.finish()
        var results = done.makeAsyncIterator()
        try expect(await results.next() == true, "Cancel the expired transfer even when it ignores cancellation")
        try expect(try proxy.library == original && proxy.usagePhase(for: id) == .unavailable &&
                   Data(contentsOf: files.library) == bytes, "A late reply must not replace the retry or change the last good balance")
    }

    private static func stagedUsage(_ files: MihomoFiles, saved: ProxyLibrary, changed: ProxyLibrary) async throws {
        func contents() throws -> Set<String> {
            Set(try FileManager.default.contentsOfDirectory(atPath: files.root.path))
        }
        let original = try contents()
        func replaceWhileSaving() async throws {
            let commit = try await files.prepareUsageSave(changed, replacing: saved)
            let temporary = try contents().subtracting(original)
            guard temporary.count == 1, let file = temporary.first else { throw AppCheckFailure("Missing staged usage") }
            var info = stat()
            try expect(lstat(files.root.appendingPathComponent(file).path, &info) == 0 &&
                       info.st_mode & 0o777 == 0o600, "Staged subscriptions must be private")
            // A newer writer can restore the same data. The stale commit must still lose.
            try files.save(saved)
            do {
                try commit()
                throw AppCheckFailure("Staged usage overwrote a newer on-disk revision")
            } catch ProxyFailure.changed {}
        }
        try await replaceWhileSaving()
        try expect(try contents() == original && files.load() == saved, "Discard superseded staging files")
        let cancelled = Task {
            let commit = try await files.prepareUsageSave(changed, replacing: saved)
            withUnsafeCurrentTask { $0?.cancel() }
            try commit()
        }
        do {
            try await cancelled.value
            throw AppCheckFailure("Staged usage ignored cancellation")
        } catch is CancellationError {}
        try expect(try contents() == original && files.load() == saved, "Discard cancelled staging files")
    }

    private static func usage() throws {
        let quota = ProxyQuota(header: " Upload = 2; download=4; total=100; expire=-5")
        try expect(quota.total == 100 && quota.usedBytes == 6 && quota.remainingBytes == 94 &&
                   quota.fractionLeft == 0.94 && quota.expiration == nil && quota.reported,
                   "Use uploaded plus downloaded bytes reported by the subscription")
        let incomplete = ProxyQuota(header: "download=4; total=0; expire=0")
        let invalid = ProxyQuota(header: "upload=9223372036854775807;download=1;total=1;expire=9223372036854775807")
        let over = ProxyQuota(header: "upload=0;download=11;total=10;expire=1801353600")
        try expect(!incomplete.reported && incomplete.remainingBytes == nil && incomplete.fractionLeft == nil &&
                   invalid.usedBytes == nil && invalid.fractionLeft == nil && invalid.expiration == nil &&
                   over.fractionLeft == 0 && over.usedBytes == 11 && over.expiration?.timeIntervalSince1970 == 1801353600,
                   "Never report invented usage for partial, malformed, or over-quota plans")
        var saved = try profile("Quota")
        saved.quota = quota
        let timestamp = saved.updated
        var fresh = try profile("Replacement", imported: false)
        fresh.updated = timestamp.addingTimeInterval(3600)
        try saved.refresh(from: fresh)
        fresh.quota = incomplete
        try saved.refresh(from: fresh)
        try expect(saved.quota == quota && saved.quotaUpdated == timestamp && saved.updated == fresh.updated,
                   "A missing report must keep the original quota timestamp across multiple refreshes")
        fresh.quota = over
        try saved.refresh(from: fresh)
        try expect(saved.quota == over && saved.quotaUpdated == nil, "A new provider report replaces the cached balance")
        let metered = ProxyQuota(header: "upload=2;download=4")
        try expect(!incomplete.canReplace(metered) && !invalid.canReplace(metered) && metered.canReplace(nil)
                   && !metered.canReplace(over) && over.canReplace(metered),
                   "Accept measured usage without a cap only when it does not erase a known balance")
    }

    private static func hiddenGroups(_ files: MihomoFiles) throws {
        let entries: [[String: Any]] = [
            ["name": "Routes", "type": "select", "proxies": ["Alpha", "Beta"], "hidden": true],
            ["name": "Visible", "type": "select", "proxies": ["Alpha", "Beta"]]
        ]
        var profile = try profile("Internal", changes: ["proxy-groups": entries, "rules": ["MATCH,Routes"]])
        try expect(profile.manual.map(\.name) == ["Visible"] && profile.selected["Routes"] == "Beta",
                   "Keep hidden routes operational without making them selectable")
        let data = try profile.render(port: 17897, socket: files.socket)
        let config = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let groups = config?["proxy-groups"] as? [[String: Any]]
        try expect(groups?.first?["hidden"] as? Bool == true &&
                   (groups?.first?["proxies"] as? [String])?.first == "Beta",
                   "Preserve the hidden group's active route in the core configuration")

        var library = ProxyLibrary()
        library.update(profile)
        let saved = try JSONEncoder().encode(library)
        var legacy = try JSONSerialization.jsonObject(with: saved) as! [String: Any]
        var profiles = legacy["profiles"] as! [[String: Any]]
        let cached = profiles[0]["groups"] as! [[String: Any]]
        profiles[0]["groups"] = cached.map { $0.filter { $0.key != "hidden" } }
        legacy["profiles"] = profiles
        let bytes = try JSONSerialization.data(withJSONObject: legacy)
        try files.write(bytes, to: files.library)
        defer { try? FileManager.default.removeItem(at: files.library) }
        let client = NetworkProxy(files: files, script: files.root) { _ in }
        try expect(client.library == library && client.selector(named: "Routes")?.name == "Visible" &&
                   client.selectors.count == 1 && !client.active, "Recover hidden groups from older profiles on load")
        try expect(try Data(contentsOf: files.library) == bytes, "Recovery must not rewrite a user's profile")
        profile.mode = .global
        library.update(profile)
        try files.save(library)
        let global = NetworkProxy(files: files, script: files.root) { _ in }
        try expect(global.selectors.first?.proxies.contains("Routes") == false &&
                   global.selectors.first?.proxies.contains("Visible") == true,
                   "Do not synthesize hidden groups in the global selector")
    }

    private static func system() throws {
        let original: [String: Any] = ["HTTPEnable": 1, "HTTPProxy": "example.org", "HTTPPort": 3128,
                                       "ProxyAutoConfigEnable": 1, "ExceptionsList": ["localhost"]]
        let record = try SystemProxy.capture(original, service: "example", enabled: true, port: 17897)
        var changed = SystemProxy.applying(to: original, port: 17897)
        try expect(SystemProxy.matches(changed, port: 17897) && !SystemProxy.matches(changed, port: 17898),
                   "Only report the managed loopback listener")
        let copy = try SystemProxy.restored(changed, receipt: record)
        try expect(NSDictionary(dictionary: copy ?? [:]).isEqual(to: original), "Exact per-service proxy rollback")
        changed["ExceptionsList"] = ["localhost", "example.org"]
        changed["HTTPPort"] = 3129
        let partial = try SystemProxy.restored(changed, receipt: record)
        try expect(partial?["HTTPPort"] as? Int == 3129 && partial?["HTTPSPort"] == nil && partial?["SOCKSProxy"] == nil &&
            partial?["ExceptionsList"] as? [String] == ["localhost", "example.org"] &&
            !SystemProxy.matches(changed, port: 17897), "Restoring must respect third-party edits")
        try expect(try SystemProxy.restored(original, receipt: record) == nil, "Do not touch an unrelated setup")
    }

    private static func existingPort(_ files: MihomoFiles) throws {
        let profile = try profile("Keep local port")
        let data = try profile.render(port: 17897, socket: "/tmp/private.sock", extraPort: 7897)
        let body = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let listeners = body?["listeners"] as? [[String: Any]]
        try expect(listeners?.count == 1 && listeners?.first?["listen"] as? String == "127.0.0.1" &&
                   listeners?.first?["port"] as? Int == 7897 && body?["mixed-port"] as? Int == 17897 &&
                   body?["allow-lan"] as? Bool == false, "Keep a local compatibility port independent of the primary listener")
        var library = ProxyLibrary()
        library.update(profile)
        try expect(library.additionalPort == nil && library.resumeService == nil, "Profiles cannot request local listeners")
        library.additionalPort = 7897
        library.resumeService = UUID().uuidString
        try files.save(library)
        let saved = try files.load()
        try expect(saved == library, "The second listener must not change the system endpoint")
        try expect(MihomoRuntime.ownedListener("p200\nR150\nf8\n", worker: 150) &&
                   !MihomoRuntime.ownedListener("p200\nR777\nf8\n", worker: 150) &&
                   !MihomoRuntime.ownedListener("p200\nR150\nf8\np250\nR150\nf1\n", worker: 150) &&
                   !MihomoRuntime.ownedListener("", worker: 150), "Require one listener belonging to the current worker")
        var prior = try JSONSerialization.jsonObject(with: Data(contentsOf: files.library)) as! [String: Any]
        prior.removeValue(forKey: "additionalPort")
        func readOld(_ options: [String: Any]) throws -> ProxyLibrary? {
            prior["existingProxy"] = options
            try files.write(JSONSerialization.data(withJSONObject: prior), to: files.library)
            return try? files.load()
        }
        let old: [String: Any] = ["service": UUID().uuidString, "port": 7897, "keepLocal": true, "resume": false]
        try expect(try readOld(old) == library, "Preserve the opted-in local address and independent startup choice")
        try files.save(library)
        let next = try JSONSerialization.jsonObject(with: Data(contentsOf: files.library)) as? [String: Any]
        try expect(next?["existingProxy"] == nil, "Do not persist a reference to a previous client")
        var priorOptions = old
        priorOptions["resume"] = true
        try expect(try readOld(priorOptions) == nil, "Reject conflicting startup owners")
        prior.removeValue(forKey: "resumeService")
        priorOptions["keepLocal"] = false
        let passive = try readOld(priorOptions)
        try expect(passive != nil && passive?.additionalPort == nil && passive?.resumeService == nil,
                   "Obsolete state alone must not grant authority to bind or resume")
        priorOptions["parked"] = ["port": 18556, "inode": 123, "device": 1]
        try expect(try readOld(priorOptions) == nil, "Do not act on an unfinished external transfer")
        for invalid in [0, 53, 17897, 65536] {
            library.additionalPort = invalid
            try files.save(library)
            try expect((try? files.load()) == nil, "Reject invalid local port from disk")
            do {
                _ = try profile.render(port: 17897, socket: "/tmp/private.sock", extraPort: invalid)
                throw AppCheckFailure("Unsafe additional listener")
            } catch ProxyFailure.port {}
        }
    }

    private static func settings(_ files: MihomoFiles) async throws {
        let suite = "io.github.idealstarry.concertino.preferences." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AppStore(defaults: defaults, localIndex: LocalIndex())
        let proxy = NetworkProxy(files: files, script: files.root) { _ in }
        var login = SMAppService.Status.notRegistered
        var service = SMAppService.Status.notRegistered
        var writes = 0
        var reject = false
        let items = ProxySettingsDraft.SystemItems(read: { $0 == .login ? login : service }, write: { item, enabled in
            writes += 1
            if reject { throw ProxyFailure.authorization }
            if item == .login { login = enabled ? .enabled : .notRegistered }
            else { service = enabled ? .enabled : .notRegistered }
        }, tunnel: { .absent })
        let draft = ProxySettingsDraft(proxy: proxy, items: items)
        store.libraryVisible = true
        var visits = 0
        store.makeProxySettings = { visits += 1; return draft }
        store.openProductPage(.settings)
        store.openSettings(.appearance)
        try expect(store.productPage == .settings && store.settingsTab == .appearance && visits == 0,
                   "Appearance shares Settings without touching network services")
        store.openSettings(.network)
        try expect(store.productPage == .settings && store.settingsTab == .network && !store.contentVisible && !draft.canResume &&
                   visits == 1 && store.proxySettings === draft, "Use the Network tab inside the standard panel")
        try expect(!draft.edited && writes == 0, "Inspect network settings without writes")
        store.closeProductPage()
        try expect(store.contentVisible && !FileManager.default.fileExists(atPath: files.library.path) && writes == 0,
                   "Opening and closing the panel must have no side effects")
        let home = store.homeRoute
        store.select(home)
        store.openVPS()
        store.openProductPage(.settings)
        store.openSettings(.network)
        try expect(store.settingsTab == .network && visits == 2 && store.proxySettings === draft,
                   "Reopen the last tab once, even when selecting it again")
        draft.login = true
        draft.background = true
        draft.startup = .manual
        for bad in ["", "53", "65536", "-1", " 1234", "12xx", "+1899"] {
            draft.port = bad
            store.setNetworkEnabled(false)
            try expect(store.workspace.networkEnabled && store.proxySettings === draft &&
                       draft.port == bad && draft.error != nil && writes == 0,
                       "An invalid draft must remain visible and editable when switching Network off")
            store.openSettings(.sources)
            store.closeProductPage()
            try expect(store.productPage == .settings && store.settingsTab == .network && draft.port == bad && draft.error != nil && !draft.saving,
                       "An invalid port must keep changes available for correction")
        }
        store.select(home)
        store.openNetwork(.rules)
        let session = Session(agent: .codex, uuid: UUID().uuidString, title: "Reader", roots: [],
                              updated: Date(), archived: false, isChild: false, isSideChat: false,
                              projectID: nil, sourceFile: files.root)
        store.library.sessions = [session]
        store.openInLibrary(session.id)
        store.openSearchResult(session)
        try expect(store.productPage == .settings && store.settingsTab == .network && store.route == .network && store.networkTab == .proxy && store.revealVPS &&
                   store.routeHistory == [home] && store.trail.isEmpty && writes == 0,
                   "Menus, links and searches cannot change the reader or back stack behind an invalid draft")
        draft.port = String(proxy.library.port)
        draft.additional = draft.port
        store.openProductPage(.about)
        try expect(store.productPage == .settings && store.settingsTab == .network && draft.error != nil && writes == 0,
                   "Changing panels cannot silently discard invalid edits")
        draft.additional = ""
        try expect(!FileManager.default.fileExists(atPath: files.library.path), "Toggling only modifies the draft")
        store.back()
        store.closeProductPage()
        let saved = await draft.saveTask?.value
        try expect(saved == true && store.contentVisible && store.proxySettings == nil && login == .enabled &&
                   service == .enabled && writes == 2, "Coalesce close requests and apply each registration once")
        try expect(try !files.load().startOnLaunch && !proxy.running, "Save startup without starting a live core")
        store.openSettings(.network)
        draft.startup = .core
        store.openSettings(.appearance)
        store.openSettings(.sources)
        try expect(draft.saving && store.settingsTab == .network, "Network stays visible while saving")
        _ = await draft.saveTask?.value
        try expect(try files.load().startOnLaunch && store.productPage == .settings && store.settingsTab == .appearance &&
                   store.proxySettings == nil && writes == 2,
                   "Switching to another settings page waits for the draft")
        store.closeProductPage()
        store.openSettings(.network)
        draft.login = false
        reject = true
        store.select(.profile(.codex))
        _ = await draft.saveTask?.value
        try expect(store.productPage == .settings && store.settingsTab == .network && draft.error != nil && !draft.login && writes == 3 &&
                   store.route == .network && store.routeHistory == [home],
                   "Keep a rejected system operation visible and retryable")
        reject = false
        store.openNetwork(.rules)
        try expect(draft.saving && store.networkTab == .proxy && store.revealVPS, "Wait for the settings write before changing tabs")
        _ = await draft.saveTask?.value
        try expect(login == .notRegistered && store.contentVisible && writes == 4 && store.networkTab == .rules && !store.revealVPS &&
                   store.routeHistory == [home], "After retrying only the rejected change, follow the new destination")
        store.openSettings(.network)
        draft.startup = .manual
        guard let concurrent = proxy.configure(port: proxy.library.port, additionalPort: nil,
                                                startOnLaunch: false, resume: false) else {
            throw AppCheckFailure("Concurrent settings")
        }
        await concurrent.value
        store.closeProductPage()
        try expect(draft.error == ProxyFailure.changed.message && store.productPage == .settings && store.settingsTab == .network,
                   "Reject stale settings from an old panel")
        draft.revert()
        store.closeProductPage()
        try expect(store.contentVisible && writes == 4 && !proxy.running && !proxy.ownsSystemProxy, "Cancel failed edits")

        let record = try SystemProxy.capture([:], service: "test", enabled: true, port: proxy.library.port)
        let receipt = try PropertyListEncoder().encode(record)
        try files.write(receipt, to: files.receipt)
        let owned = NetworkProxy(files: files, script: files.root) { _ in }
        var inspections = 0
        store.makeProxySettings = { inspections += 1; return ProxySettingsDraft(proxy: owned, items: items) }
        store.openSettings(.network)
        store.setNetworkEnabled(false)
        try expect(!store.workspace.networkEnabled && store.proxySettings == nil && store.settingsTab == .network &&
                   store.productPage == .settings && !WorkspacePreferences.load(from: defaults).networkEnabled,
                   "Turning Network off collapses details in place and remembers the switch")
        store.closeProductPage()
        store.openSettings(.network)
        try expect(store.productPage == .settings && store.settingsTab == .network && store.proxySettings == nil && inspections == 1 &&
                   !store.workspace.networkEnabled && owned.active && owned.ownsSystemProxy && writes == 4,
                   "Only show the Network switch without inspecting services or relinquishing the existing proxy")
        store.setNetworkEnabled(true)
        store.setNetworkEnabled(true)
        try expect(store.proxySettings?.proxy === owned && store.proxySettings?.editablePorts == false &&
                   inspections == 2 && WorkspacePreferences.load(from: defaults).networkEnabled,
                   "Re-enabling opens one fresh form with the current proxy state")
        store.closeProductPage()
        try expect(try Data(contentsOf: files.receipt) == receipt && files.load() == proxy.library &&
                   owned.ownsSystemProxy && owned.active && writes == 4 && store.contentVisible,
                   "Restoring both entry points preserves proxy ownership, configuration and startup registrations")

        let invalidRoot = files.root.appendingPathComponent("not-a-directory")
        try Data().write(to: invalidRoot)
        let notWritable = NetworkProxy(files: MihomoFiles(root: invalidRoot), script: files.root) { _ in }
        let failed = ProxySettingsDraft(proxy: notWritable, items: items)
        store.makeProxySettings = { failed }
        store.openSettings(.network)
        failed.startup = .manual
        store.closeProductPage()
        _ = await failed.saveTask?.value
        try expect(store.productPage == .settings && store.settingsTab == .network && failed.error != nil && failed.startup == .manual &&
                   notWritable.library.startOnLaunch, "A disk failure must not imply that changes were saved")
        failed.revert()
        store.closeProductPage()
        try expect(store.contentVisible && writes == 4, "Can exit after a failed write")
    }

    private static func latency() async throws {
        for (exit, output, result) in [
            (Int32(0), "{\"delay\":42}\n200", MihomoController.Delay.milliseconds(42)),
            (0, "{}\n504", .timeout), (28, "", .timeout), (0, "{}\n503", .error),
            (7, "", .error), (0, "{\"delay\":0}\n200", .error), (0, "bad json\n200", .error)
        ] {
            let value = await MihomoController.reading {
                try MihomoController.response(status: exit, output: output, writing: false)
            }
            try expect(value == result, "Separate real delays, timeouts and test errors")
        }
    }

    private static func handoff() throws {
        let old = SystemProxy.applying(to: ["ExceptionsList": ["localhost"]], port: 7897)
        var receipt = try SystemProxy.capture(old, service: "example", enabled: true, port: 17897)
        receipt.localPort = 7897
        var current = old
        var breakAt: String?
        var listener = true
        var service = receipt.service
        let local = LocalProxyHandoff(read: { _ in .init(name: "Test service", settings: current) },
            change: { kind, name, from, to in
                guard name == "Test service", current[kind + "Port"] as? Int == from else { throw ProxyFailure.changed }
                if breakAt == kind { throw ProxyFailure.authorization }
                current[kind + "Port"] = to
            }, primary: { service }, listening: { $0 == 7897 || listener })
        func mustFail() throws {
            do { try local.transfer(receipt, restoring: false) }
            catch is ProxyFailure { return }
            throw AppCheckFailure("Handoff didn't stop on failure")
        }
        for name in SystemProxy.protocols {
            breakAt = name
            try mustFail()
            breakAt = nil
            try local.transfer(receipt, restoring: true)
            try expect(NSDictionary(dictionary: current).isEqual(to: old), "Roll back a partial switch at \(name)")
        }
        listener = false
        try mustFail()
        listener = true
        service = "another"
        try mustFail()
        service = receipt.service
        current["ProxyAutoConfigEnable"] = 1
        try mustFail()
        current = old
        try local.transfer(receipt, restoring: false)
        try expect(SystemProxy.matches(current, port: receipt.port), "Local handoff changes all three ports")
        let original = try SystemProxy.capture([:], service: service, enabled: true, port: 7897)
        let relay = current
        try expect(try !local.read(service).references(original.port),
                   "A crashed worker must leave the relay's receipt alone")
        try expect(local.hasMoved(from: original, live: relay) &&
                   !local.hasMoved(from: original, live: old) &&
                   !local.hasMoved(from: receipt, live: relay),
                   "Skip authorization only for a completed transfer away from the old listener")
        listener = false
        try expect(!local.hasMoved(from: original, live: relay), "A dead relay cannot take over")
        listener = true
        service = "another"
        try expect(!local.hasMoved(from: original, live: relay), "Do not retire another network's receipt")
        service = original.service
        for kind in SystemProxy.protocols {
            var partial = relay
            partial[kind + "Port"] = original.port
            current = partial
            try expect(try local.read(service).references(original.port), "A single protocol still needs cleanup")
            try expect(!local.hasMoved(from: original, live: relay), "Stored \(kind) still uses the old listener")
            current = relay
            try expect(!local.hasMoved(from: original, live: partial), "Live \(kind) still uses the old listener")
        }
        current["SOCKSPort"] = 9999
        try local.transfer(receipt, restoring: true)
        try expect(current["SOCKSPort"] as? Int == 9999 && current["HTTPPort"] as? Int == 7897 &&
            current["HTTPSPort"] as? Int == 7897, "Local restore preserves other clients' edits")
    }

    private static func coreUpdateHandoff() async throws {
        let port = 17897, relayPort = 37123
        let initial = SystemProxy.applying(to: ["ExceptionsList": ["localhost"]], port: port)
        let receipt = try SystemProxy.capture([:], service: "example", enabled: true, port: port)
        final class Box: @unchecked Sendable {
            let lock = NSLock()
            var settings: [String: Any]
            var relayListening = true
            var primaryListening = true
            var breakKind: String?
            var verifiedRoute: [Int] = []
            init(_ settings: [String: Any]) { self.settings = settings }
            func withLock<T>(_ body: (Box) throws -> T) rethrows -> T {
                lock.lock(); defer { lock.unlock() }; return try body(self)
            }
        }
        let state = Box(initial)
        let handoff = CoreUpdateHandoff(
            verifyRoute: { target in state.withLock { $0.verifiedRoute.append(target) } },
            handoff: {
                LocalProxyHandoff(
                    read: { _ in state.withLock { .init(name: "Test", settings: $0.settings) } },
                    change: { kind, _, from, to in
                        try state.withLock { box in
                            guard box.settings[kind + "Port"] as? Int == from else { throw ProxyFailure.changed }
                            if box.breakKind == kind { throw ProxyFailure.authorization }
                            box.settings[kind + "Port"] = to
                        }
                    },
                    primary: { receipt.service },
                    listening: { target in
                        state.withLock { target == relayPort ? $0.relayListening : (target == port && $0.primaryListening) }
                    }
                )
            },
            liveProxies: { state.withLock { $0.settings } },
            waitStep: {}
        )

        // 1. Successful swap: system proxy moves to relay during work, then returns to primary port.
        var redirected = false, restored = false, portDuringWork = 0
        try await handoff.withSystemProxyRelay(
            receipt: receipt, port: port, relayPort: relayPort,
            onRedirect: { redirected = true }, onRestore: { restored = true },
            canReturn: { state.withLock { $0.primaryListening } }
        ) {
            portDuringWork = state.withLock { $0.settings["HTTPPort"] as? Int ?? 0 }
        }
        try expect(redirected && restored && portDuringWork == relayPort &&
                   state.withLock { $0.verifiedRoute == [relayPort] && SystemProxy.matches($0.settings, port: port) },
                   "Core update keeps system proxy on verified relay during swap and restores primary port afterward")

        // 2. Active connections (coreInUse): system proxy still returns cleanly and signals redirect for draining.
        redirected = false; restored = false
        do {
            try await handoff.withSystemProxyRelay(
                receipt: receipt, port: port, relayPort: relayPort,
                onRedirect: { redirected = true }, onRestore: { restored = true },
                canReturn: { state.withLock { $0.primaryListening } }
            ) {
                throw ProxyFailure.coreInUse
            }
            throw AppCheckFailure("Expected coreInUse to propagate")
        } catch ProxyFailure.coreInUse {}
        try expect(redirected && restored && state.withLock { SystemProxy.matches($0.settings, port: port) },
                   "Busy primary port returns system proxy cleanly while allowing caller to drain the relay")

        // 3. Partial redirect failure rolls back immediately without marking redirected.
        redirected = false; restored = false
        state.withLock { $0.breakKind = "HTTPS" }
        do {
            try await handoff.withSystemProxyRelay(
                receipt: receipt, port: port, relayPort: relayPort,
                onRedirect: { redirected = true }, onRestore: { restored = true },
                canReturn: { state.withLock { $0.primaryListening } }
            ) {
                throw AppCheckFailure("Work must not run after failed redirect")
            }
            throw AppCheckFailure("Partial redirect must fail")
        } catch ProxyFailure.authorization {}
        state.withLock { $0.breakKind = nil }
        try expect(!redirected && !restored && state.withLock { SystemProxy.matches($0.settings, port: port) },
                   "Partial redirect failure rolls back every protocol to the running primary port")

        // 4. Double failure (primary port not listening on return): keep system proxy on relay, do not strand dead port.
        redirected = false; restored = false
        do {
            try await handoff.withSystemProxyRelay(
                receipt: receipt, port: port, relayPort: relayPort,
                onRedirect: { redirected = true }, onRestore: { restored = true },
                canReturn: { state.withLock { $0.primaryListening } }
            ) {
                state.withLock { $0.primaryListening = false }
                throw ProxyFailure.start
            }
            throw AppCheckFailure("Expected restore failure when primary port died")
        } catch ProxyFailure.restore {}
        try expect(redirected && !restored && state.withLock { SystemProxy.matches($0.settings, port: relayPort) },
                   "Keep system proxy pointing at the live relay if both candidate and rollback failed on the primary port")
    }

    private static func updateTransfer(_ files: MihomoFiles) throws {
        let record = try SystemProxy.capture([:], service: "test", enabled: true, port: 17897)
        let original = SystemProxy.applying(to: [:], port: record.port)
        let bytes = try PropertyListEncoder().encode(record)
        let relay = UpdateRelay(port: 37100, owner: 123, receipt: bytes)
        let active = SystemProxy.applying(to: [:], port: relay.port)
        let backup = files.root.appendingPathComponent("backup")
        try files.write(bytes, to: backup)
        try files.write(bytes, to: files.receipt)
        var writes = 0
        var settings = active
        let local = LocalProxyHandoff(read: { _ in .init(name: "test", settings: settings) },
            change: { _, _, _, _ in writes += 1; throw ProxyFailure.authorization },
            primary: { record.service }, listening: { $0 == relay.port || $0 == record.port })
        func hold(owner: pid_t = 123) throws {
            try relay.holdReceipt(files.receipt, backup: backup, live: active, local: local, listener: { _ in owner })
        }
        let proxy = NetworkProxy(files: files, script: files.root) { _ in }
        try expect(proxy.failure == nil && proxy.ownsSystemProxy, "A launch receipt alone is not a restore failure")
        try expect(proxy.launchIfRequested() == nil && proxy.failure == .restore, "Report a real unclaimed receipt")
        settings = original
        do { try hold(); throw AppCheckFailure("Do not release before the service moves") } catch ProxyFailure.changed {}
        settings = active
        do { try hold(owner: 456); throw AppCheckFailure("Reject another relay owner") } catch ProxyFailure.changed {}
        try expect(try Data(contentsOf: files.receipt) == bytes, "Failed preflight retains recovery data")
        try hold()
        try expect(try SystemProxy.receipt(files) == nil, "The outgoing app has no proxy changes left to make")
        try SystemProxy.restore(files)
        // A cancelled or delayed quit must recover exactly the same receipt.
        try relay.restoreReceipt(files.receipt, backup: backup)
        try relay.restoreReceipt(files.receipt, backup: backup)
        try expect(try Data(contentsOf: files.receipt) == bytes && writes == 0, "Quit recovery uses no network writes")
        let changed = Data("another owner".utf8)
        try files.write(changed, to: files.receipt)
        do {
            try relay.restoreReceipt(files.receipt, backup: backup)
            throw AppCheckFailure("Replaced a newer receipt")
        } catch ProxyFailure.changed {}
        try expect(try Data(contentsOf: files.receipt) == changed, "Concurrent changes must survive")
        var transfer = try SystemProxy.capture(original, service: "test", enabled: true, port: relay.port)
        transfer.localPort = record.port
        let recovery = UpdateRelay.Handback()
        recovery.requestedQuit(of: 41)
        do {
            try recovery.run(owner: 41) { writes += 1 }
            throw AppCheckFailure("An app awaiting termination cannot take back the route")
        } catch ProxyFailure.restore {}
        try expect(!recovery.attempted && writes == 0, "A slow quit leaves the relay and recovery attempt intact")
        for _ in 0..<50 {
            do { try recovery.run(owner: 42) { try local.transfer(transfer, restoring: true) } }
            catch ProxyFailure.authorization {} catch ProxyFailure.restore {}
        }
        try expect(writes == 1 && recovery.attempted && SystemProxy.matches(settings, port: relay.port),
                   "A timed-out return must keep the relay live without queuing more writes")
    }

    private static func updateCrash(_ files: MihomoFiles) async throws {
        try files.prepare()
        var library = ProxyLibrary()
        let source = try profile("Rollback")
        library.update(source)
        library.additionalPort = 17899
        let bytes = try source.render(port: library.port, socket: files.socket, extraPort: library.additionalPort)
        func available(_ busy: Int? = nil) throws -> Bool {
            try RelaunchConcertino.runtimeReleased(in: files, library: library, portFree: { $0 != busy })
        }
        func rejected() throws {
            do {
                _ = try available()
                throw AppCheckFailure("Accepted another runtime's configuration")
            } catch ProxyFailure.changed {}
        }
        try expect(try available(), "No stale file is needed for a normal rollback")
        try files.write(bytes, to: files.config)
        let lock = open(files.root.appendingPathComponent("core.lock").path, O_WRONLY | O_CREAT | O_NOFOLLOW, 0o600)
        guard lock >= 0 else { throw AppCheckFailure("Cannot make a test lock") }
        defer { close(lock) }
        try expect(flock(lock, LOCK_EX | LOCK_NB) == 0, "Own the synthetic core lock")
        try expect(try !available(), "Do not open a second core")
        try expect(flock(lock, LOCK_UN) == 0, "Release the synthetic core lock")
        let worker = try MihomoRuntime.claim(.worker, in: files)
        try expect(try !available(), "A worker can outlive its owner before binding a port")
        close(worker)
        try expect(try available(), "Recovery can proceed only after worker cleanup")
        try expect(try !available(library.port) && !available(library.additionalPort),
                   "Wait for the child to release both listeners")
        var attempts = 0
        try await RelaunchConcertino.waitForHealth(running: { true }) {
            attempts += 1
            if try !available(attempts < 3 ? library.port : nil) { throw ProxyFailure.start }
        }
        try expect(try attempts == 3 && Data(contentsOf: files.config) == bytes,
                   "Recognize a stale private config without deleting or rewriting it")
        try files.write(Data(bytes.reversed()), to: files.config)
        try rejected()
        try files.write(bytes, to: files.config)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: files.config.path)
        try rejected()
        try files.write(bytes, to: files.config)
        let other = files.root.appendingPathComponent("unrelated")
        try FileManager.default.linkItem(at: files.config, to: other)
        try rejected()
        try FileManager.default.removeItem(at: files.config)
        try FileManager.default.createSymbolicLink(at: files.config, withDestinationURL: other)
        try rejected()
        try expect(try Data(contentsOf: other) == bytes, "Leave unrelated files untouched")
        try await delayedQuit()
    }

    private static func delayedQuit() async throws {
        var seconds = 0
        try await RelaunchConcertino.waitForQuit(relayActive: true, elapsed: { .seconds(seconds) },
            pause: { seconds += 1 }, exited: { seconds == 44 })
        try expect(seconds == 44, "A delayed exit can complete while the verified relay is serving")
        for relay in [true, false] {
            seconds = 0
            do {
                try await RelaunchConcertino.waitForQuit(relayActive: relay, elapsed: { .seconds(seconds) },
                    pause: { seconds += 1 }, exited: { false })
                throw AppCheckFailure("A missing exit event cannot authorize replacement")
            } catch ProxyFailure.changed {}
            try expect(seconds == (relay ? 90 : 18), "Only a verified relay extends the shutdown deadline")
        }
        let handback = UpdateRelay.Handback()
        for pid in [pid_t(41), pid_t(42)] {
            var requested = 0, ticks = 0, restored = 0
            let onTime = try await RelaunchConcertino.finishQuit(pid: pid, handback: handback, request: {
                requested += 1
                handback.requestedQuit(of: pid)
                throw ProxyFailure.changed
            }, terminated: { ticks == 3 }, referenced: { true }, restore: {
                try expect(ticks == 3, "Keep the receipt hidden through a delayed shutdown")
                restored += 1
            }, pause: { ticks += 1 })
            try expect(!onTime && requested == 1 && restored == 1 && !handback.attempted,
                       "Only one quit request, no proxy writes and exactly one restore after exit")
        }
        var restores = 0
        do {
            _ = try await RelaunchConcertino.finishQuit(pid: 43, handback: handback, request: {
                handback.requestedQuit(of: 43)
                throw ProxyFailure.changed
            }, terminated: { false }, referenced: { false }, restore: { restores += 1 })
            throw AppCheckFailure("A manual switch while waiting must stop recovery")
        } catch ProxyFailure.changed {}
        try expect(restores == 0, "Never expose the receipt to a late exit after a different service takes over")
        do {
            _ = try await RelaunchConcertino.finishQuit(pid: 44, handback: handback, request: {
                throw ProxyFailure.changed
            }, terminated: { false }, referenced: { true }, restore: { restores += 1 })
            throw AppCheckFailure("Rejected quit must not look like an exit")
        } catch ProxyFailure.changed {}
        try expect(restores == 1, "Put the receipt back when AppKit never accepted the request")
        var reads = 0
        try await RelaunchConcertino.waitForRemoval(of: 42) {
            reads += 1
            return reads == 1 ? [42] : []
        }
        try expect(reads == 2, "Wait through cached information about the exiting instance")
        do {
            try await RelaunchConcertino.waitForRemoval(of: 42) { [100] }
            throw AppCheckFailure("Do not roll back across an intervening launch")
        } catch ProxyFailure.changed {}
    }

    private static func relayExitRecord(_ files: MihomoFiles) throws {
        let service = SystemProxy.Service(id: UUID().uuidString, interface: "test")
        let library = ProxyLibrary()
        let original = try SystemProxy.capture([:], service: service.id, enabled: true, port: library.port)
        let bytes = try PropertyListEncoder().encode(original)
        let saved = files.root.appendingPathComponent("original")
        try files.write(bytes, to: saved)
        let relay = UpdateRelay(port: 37100, owner: 42, receipt: bytes)
        let active = SystemProxy.applying(to: [:], port: library.port)
        let temporary = SystemProxy.applying(to: [:], port: relay.port)
        let transfer = try SystemProxy.capture(active, service: service.id, enabled: true, port: relay.port)
        let route = RelaunchConcertino.Route(service: service, library: library, relay: relay, transfer: transfer,
                                             saved: saved, original: active)
        func store(_ settings: [String: Any], serviceID: String = service.id) throws {
            let record = try SystemProxy.capture(settings, service: serviceID, enabled: true, port: library.port)
            try files.write(PropertyListEncoder().encode(record), to: files.receipt)
        }
        func repair() throws -> Bool {
            try route.protectExitReceipt(in: files, verifyOwner: {})
        }
        try expect(try !repair(), "Never recreate a removed exit record")
        try store(temporary)
        try expect(try repair() && Data(contentsOf: files.receipt) == bytes && !repair(),
                   "A re-enable during transfer must preserve the original inactive exit settings exactly once")
        var partial = temporary
        partial["SOCKSPort"] = 9999
        for settings in [partial, SystemProxy.applying(to: [:], port: 7897), [:]] {
            try store(settings)
            let current = try Data(contentsOf: files.receipt)
            try expect(try !repair() && Data(contentsOf: files.receipt) == current, "Do not touch an unrelated endpoint")
        }
        try store(temporary, serviceID: UUID().uuidString)
        try expect(try !repair(), "Do not touch another service")
        try store(temporary)
        let pending = try Data(contentsOf: files.receipt)
        do {
            _ = try route.protectExitReceipt(in: files) { throw ProxyFailure.changed }
            throw AppCheckFailure("Required a verified listener owner")
        } catch ProxyFailure.changed {}
        try expect(try Data(contentsOf: files.receipt) == pending, "A failed owner check changed the receipt")
        do {
            _ = try route.protectExitReceipt(in: files) { try store(partial) }
            throw AppCheckFailure("Ignored a concurrent edit")
        } catch ProxyFailure.changed {}
        try expect(try !repair() && Data(contentsOf: files.receipt) != pending, "Lost a concurrent edit")
        try store(temporary)
        try files.write(pending, to: saved)
        do {
            _ = try repair()
            throw AppCheckFailure("Accepted a replaced backup")
        } catch ProxyFailure.changed {}
        try expect(try Data(contentsOf: files.receipt) == pending, "A changed backup must never be restored")
    }

    // Both the development launcher and the installed app share these checks.
    private static func updateReadiness() async throws {
        var reads = 0, writes = 0
        let handback = UpdateRelay.Handback()
        try await RelaunchConcertino.waitForHealth(running: { true }) {
            reads += 1
            try expect(!handback.attempted, "Keep the relay until all readiness checks pass")
            if reads <= 2 { throw ProxyFailure.start }
            if reads == 3 { throw ProxyFailure.connectivity }
        }
        try handback.run(owner: 42) { writes += 1 }
        try expect(reads == 4 && writes == 1, "Delayed selectors and a transient probe need one handback")

        for failure in [ProxyFailure.changed, .port, .authorization, .restore, .connectivity] {
            reads = 0
            do {
                try await RelaunchConcertino.waitForHealth(running: { true }) {
                    reads += 1
                    throw failure
                }
                throw AppCheckFailure("Accepted an unverified listener")
            } catch let error as ProxyFailure {
                try expect(error == failure && reads == (failure == .connectivity ? 2 : 1),
                           "Only a transient network failure can repeat a completed health check")
            }
        }
        var running = true
        do {
            try await RelaunchConcertino.waitForHealth(running: { running }) { running = false }
            throw AppCheckFailure("Handed back to a terminated application")
        } catch ProxyFailure.start {}
        do {
            try await RelaunchConcertino.waitForHealth(running: { true }, timeout: .zero) {
                throw AppCheckFailure("Started a probe after the deadline")
            }
            throw AppCheckFailure("Ignored the launch deadline")
        } catch ProxyFailure.start {}
        let waiting = Task { @MainActor in
            try await RelaunchConcertino.waitForHealth(running: { true }) {
                throw AppCheckFailure("Probed after cancellation")
            }
        }
        waiting.cancel()
        do {
            try await waiting.value
            throw AppCheckFailure("Ignored cancellation")
        } catch is CancellationError {}
    }

    private static func tunnel(_ files: MihomoFiles) throws {
        let bridge = TunnelBridge(interface: "en0", device: "utun82", port: 17897,
                                  dnsPort: 17899, lease: files.root.appendingPathComponent("lease"))
        let profile = try profile("Tunnel")
        let config = try profile.render(port: 17897, socket: "/private/tmp/local.sock", bridge: bridge)
        let user = try JSONSerialization.jsonObject(with: config) as? [String: Any]
        let root = try JSONSerialization.jsonObject(with: bridge.configuration()) as? [String: Any]
        let peer = (root?["proxies"] as? [[String: Any]])?.first
        try expect(user?["interface-name"] as? String == "en0" &&
            (user?["dns"] as? [String: Any])?["listen"] as? String == "127.0.0.1:17899" &&
            (user?["tun"] as? [String: Bool])?["enable"] == false &&
            (root?["tun"] as? [String: Any])?["device"] as? String == "utun82" &&
            root?["external-controller-unix"] == nil && root?["mixed-port"] == nil &&
            peer?["server"] as? String == "127.0.0.1" && peer?["port"] as? Int == 17897 &&
            root?["rules"] as? [String] == ["MATCH,Local"], "Keep remote credentials out of the privileged relay")
        let sniffer = root?["sniffer"] as? [String: Any]
        let protocols = sniffer?["sniff"] as? [String: [String: [Int]]]
        let local = sniffer?["skip-dst-address"] as? [String] ?? []
        try expect(sniffer?["enable"] as? Bool == true && sniffer?["parse-pure-ip"] as? Bool == true &&
            sniffer?["override-destination"] as? Bool == true && sniffer?["force-dns-mapping"] as? Bool == false &&
            protocols?["TLS"]?["ports"] == [443, 8443] && protocols?["QUIC"]?["ports"] == [443, 8443] &&
            protocols?.count == 2 && local.contains("192.168.0.0/16") && local.contains("fc00::/7") &&
            user?["sniffer"] == nil, "Recover public TLS hostnames only in the tunnel without altering the main profile")
        try expect(bridge.parameters.index == 82 && bridge.parameters.port == 17897,
                   "Forward only validated interface and port numbers to the TUN service")
    }

    private static func trafficServer(_ fd: Int32, counters: Bool) -> Task<Bool, Never> {
        Task.detached {
            func readable(_ socket: Int32) -> Bool {
                var descriptor = pollfd(fd: socket, events: Int16(POLLIN), revents: 0)
                return poll(&descriptor, 1, 4000) == 1
            }
            guard readable(fd) else { return false }
            let client = accept(fd, nil, nil)
            guard client >= 0 else { return false }
            defer { close(client) }
            var ignorePipe: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &ignorePipe, socklen_t(MemoryLayout<Int32>.size))
            var buffer = [UInt8](repeating: 0, count: 2048)
            guard readable(client), recv(client, &buffer, buffer.count, 0) > 0,
                  buffer.starts(with: "GET /traffic HTTP/".utf8) else { return false }
            let header = "HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n"
            let first = counters ? "{\"up\":13,\"down\":988,\"upTotal\":100,\"downTotal\":2500}\n" :
                "{\"up\":13,\"down\":988}\n{\"up\":0,\"down\":0}\n"
            let response = header + first
            guard send(client, response, response.utf8.count, 0) == response.utf8.count else { return false }
            if counters {
                try? await Task.sleep(for: .milliseconds(900))
                let last = "{\"up\":8,\"down\":123,\"upTotal\":170,\"downTotal\":2788}\n"
                guard send(client, last, last.utf8.count, 0) == last.utf8.count else { return false }
            }
            // Keep the response open. The reader should disconnect without
            // waiting for another sample, the server EOF or the idle timeout.
            return readable(client) && recv(client, &buffer, buffer.count, 0) == 0
        }
    }

    private static func trafficStream(_ fd: Int32, path: String) async throws {
        guard let api = MihomoController.local(configured: path) else { throw AppCheckFailure("Missing test controller") }
        let server = trafficServer(fd, counters: false)
        let (stream, samples) = AsyncStream.makeStream(of: VPSByteRate.self)
        let task = Task {
            await api.observeTraffic { rate in samples.yield(rate) }
            samples.finish()
        }
        var rates: [VPSByteRate] = []
        for await rate in stream {
            rates.append(rate)
            if rates.count == 2 { task.cancel() }
        }
        let disconnected = await server.value
        try expect(rates.count == 2 && rates.first?.download == 988 && rates.first?.upload == 13 &&
                   rates.last == VPSByteRate() && disconnected, "Live menu receives idle readings and cancels the open stream")
    }

    private static func sharedTraffic(_ fd: Int32, files: MihomoFiles) async throws {
        guard let api = MihomoController.local(configured: files.socket) else { throw AppCheckFailure("Missing meter") }
        let monitor = ProxyTrafficMonitor(files: files)
        var workspace = WorkspacePreferences()
        var subscription = try profile("Local")
        subscription.subscription = URL(string: "https://example.org/test-a")
        let scope = subscription.trafficScope
        subscription.name = "Renamed"
        subscription.mode = .global
        try expect(subscription.trafficScope == scope, "Do not split one subscription on a rename or routing change")
        subscription.subscription = URL(string: "https://example.org/test-b")
        try expect(subscription.trafficScope != scope, "Replacing a subscription starts a separate meter")

        let server = trafficServer(fd, counters: true)
        monitor.configure(workspace: workspace, managed: api, profile: scope)
        try expect(monitor.suppliesMenu(for: api), "Opening the menu during startup must not create a second stream")
        for _ in 0..<200 where monitor.history.live == nil { try await Task.sleep(for: .milliseconds(20)) }
        try expect(monitor.controller == api && monitor.history.live?.download == 988,
                   "A background meter needs no visible network page")
        // Changing the open tab or an unrelated preference must not restart the stream.
        monitor.configure(workspace: workspace, managed: api, profile: scope)
        monitor.supplement(.init(upload: 99999, download: 99999, uptime: 0, date: Date()))
        try expect(monitor.history.totals?.upload == 100, "Do not double count a foreground snapshot")
        for _ in 0..<200 where monitor.history.live?.upload != 8 { try await Task.sleep(for: .milliseconds(20)) }
        try expect(monitor.history.samples.count == 2 && monitor.history.days.values.first?.profiles?[scope] == 358,
                   "Use deltas of both counters and keep the same open stream across tabs")
        workspace.networkEnabled = false
        monitor.configure(workspace: workspace, managed: api, profile: scope)
        let stopped = await server.value
        try expect(stopped && !monitor.suppliesMenu(for: api) && monitor.controller == nil && monitor.history.live == nil,
                   "Hiding all network surfaces stops the idle meter")
        monitor.finish()

        let reopened = ProxyTrafficMonitor(files: files)
        reopened.configure(workspace: WorkspacePreferences(), managed: nil)
        try expect(reopened.history.samples.count == 2 && reopened.history.days == monitor.history.days &&
                   reopened.history.live == nil, "A restart restores the trace and daily volumes but no stale live speed")
        workspace.keepTrafficHistory = false
        reopened.configure(workspace: workspace, managed: nil)
        reopened.finish()
        try expect(reopened.history.days.isEmpty && ProxyTrafficFile(files: files).load() == nil,
                   "Disabling storage removes per-profile and global totals")
    }

    private static func socketRecovery(_ files: MihomoFiles) async throws {
        try files.prepare()
        let path = files.socket
        var address = sockaddr_un()
        let length = socklen_t(MemoryLayout<sockaddr_un>.size)
        address.sun_len = UInt8(length)
        address.sun_family = sa_family_t(AF_UNIX)
        try expect(path.utf8.count < MemoryLayout.size(ofValue: address.sun_path), "Private socket path too long")
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw AppCheckFailure("Socket allocation") }
        defer { unlink(path) }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, length) }
        }
        guard result == 0, listen(fd, 1) == 0 else { close(fd); throw AppCheckFailure("Local test socket") }
        do {
            try await trafficStream(fd, path: path)
            try await sharedTraffic(fd, files: files)
        } catch { close(fd); throw error }
        let live: Void? = try? MihomoRuntime.clearStaleSocket(path)
        close(fd)
        try expect(live == nil && FileManager.default.fileExists(atPath: path), "Do not remove a live controller")
        try MihomoRuntime.clearStaleSocket(path)
        try expect(!FileManager.default.fileExists(atPath: path), "A refused stale socket should not block restart")
        try Data("unrelated".utf8).write(to: URL(fileURLWithPath: path))
        try expect((try? MihomoRuntime.clearStaleSocket(path)) == nil && FileManager.default.fileExists(atPath: path),
                   "A regular file is never a stale socket")
    }

    private static func updateGuards(_ files: MihomoFiles) throws {
        let first = try files.reserveUpdate()
        do {
            let second = try files.reserveUpdate()
            close(second)
            throw AppCheckFailure("Two writers acquired the update lock")
        } catch ProxyFailure.changed {}
        close(first)
        let lock = try files.reserveUpdate()
        defer { close(lock) }
        let original = Data("local test file".utf8)
        try files.write(original, to: files.binary, mode: 0o700)
        let test = MihomoFiles(root: files.root.appendingPathComponent("trial"))
        try test.write(Data("unrecognized".utf8), to: test.binary, mode: 0o700)
        try expect(MihomoFiles.digest(Data("abc".utf8)) ==
                   "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad" &&
                   MihomoFiles.fingerprint(files.binary) == nil &&
                   MihomoFiles.allowed.contains(MihomoFiles.official),
                   "Only hashes compiled into this app can authorize a core")
        do {
            try files.beginUpdate(test, replacing: MihomoFiles.digest(original))
            throw AppCheckFailure("An unapproved file must not replace the running core")
        } catch ProxyFailure.binary {}
        try expect(try Data(contentsOf: files.binary) == original && !FileManager.default.fileExists(atPath: files.pending.path),
                   "A rejected trial must leave the original file and recovery state alone")
        try files.write(Data("invalid backup".utf8), to: files.pending, mode: 0o700)
        do {
            try files.recoverPendingUpdate()
            throw AppCheckFailure("Do not restore untrusted executables after an interrupted update")
        } catch ProxyFailure.binary {}
        do {
            try files.finishUpdate()
            throw AppCheckFailure("An invalid core cannot overwrite the known good backup")
        } catch ProxyFailure.save {}
        try expect(try Data(contentsOf: files.binary) == original && !FileManager.default.fileExists(atPath: files.previous.path),
                   "Rejected recovery must preserve on-disk state")
        try FileManager.default.removeItem(at: files.pending)
        try FileManager.default.createSymbolicLink(at: files.pending, withDestinationURL: files.binary)
        do {
            try files.recoverPendingUpdate()
            throw AppCheckFailure("Do not restore a symbolic link")
        } catch ProxyFailure.binary {}
    }

    private static func accessControls() throws {
        typealias Access = MenuProxyAccess
        let states: [(Access.System, Bool, [Access.Control], Access.Action?, Access.Action)] = [
            (.off, false, [.off], nil, .enableSystem),
            (.on, false, [.system], .restoreSystem, .restoreSystem),
            (.off, true, [.tun], .disableTUN, .enableSystem),
            (.on, true, [.system, .tun], .confirmOff, .restoreSystem),
            (.restore, false, [], nil, .restoreSystem),
            (.restore, true, [.tun], nil, .restoreSystem)
        ]
        let reserved = Set(AppAppearance.allCases.map(\.symbol) + ["power"])
        var normalSymbols = Set<String>()
        let plain = ScoreMark.shared.menuBarImage(badge: nil)
        for (system, tun, selection, offAction, systemAction) in states {
            let status = Access(system: system, tun: tun)
            let expectedBadge: ScoreMark.Badge? = tun ? .tun : selection.contains(.system) ? .system : nil
            try expect(status.badge == expectedBadge, "The status mark shows T for both routes and S for system alone")
            let icon = ScoreMark.shared.menuBarImage(badge: status.badge)
            try expect(icon.isTemplate && icon.size == plain.size, "Proxy changes preserve status item size and tint")
            try expect(Access.Control.allCases.filter(status.selected) == selection &&
                       status.action(.off) == offAction && status.action(.system) == systemAction &&
                       status.action(.tun) == (tun ? .disableTUN : .enableTUN),
                       "Off must not take ownership or silently drop both paths")
            let summary = status.summary
            try expect(!reserved.contains(summary.symbol) &&
                       NSImage(systemSymbolName: summary.symbol, accessibilityDescription: nil) != nil,
                       "Use a network symbol distinct from appearance and quit")
            if system != .restore { normalSymbols.insert(summary.symbol) }
            for lang in AppLanguage.allCases {
                var events: [Access.Action] = []
                let menu = status.menu(in: lang) { events.append($0) }
                try expect(menu.items.count == Access.Control.allCases.count && !lang.text(summary.title).isEmpty,
                           "Each state has a readable label and three choices")
                for (i, control) in Access.Control.allCases.enumerated() {
                    let item = menu.items[i]
                    let label = status.item(control)
                    try expect(item.title == lang.text(label.title) && !item.title.isEmpty &&
                               item.image != nil && !reserved.contains(label.symbol) &&
                               (item.state == .on) == selection.contains(control) &&
                               item.isEnabled == !(system == .restore && control == .off),
                               "Pair each icon with its menu title and reflect both active paths")
                    events.removeAll()
                    if item.isEnabled { menu.performActionForItem(at: i) }
                    try expect(events == (status.action(control).map { [$0] } ?? []),
                               "Only the chosen access action should run")
                }
            }
        }
        try expect(normalSymbols.count == 4, "Every combination has its own symbol")
    }

    private static func latencyMenu(_ proxy: NetworkProxy, group: ProxyGroup) throws {
        // Pump just the mode used by a tracking NSMenu, without presenting a
        // window or letting a deferred main-queue task hide a stale badge.
        func track() {
            let timer = Timer(timeInterval: 0.005, repeats: false) { _ in }
            RunLoop.main.add(timer, forMode: .eventTracking)
            _ = RunLoop.main.run(mode: .eventTracking, before: Date(timeIntervalSinceNow: 0.1))
            timer.invalidate()
        }
        let readings = proxy.measurements
        for language in AppLanguage.allCases {
            readings.invalidate()
            readings.begin(["Beta"])
            readings.record(.milliseconds(61), for: "Beta")
            readings.finish()
            readings.begin(["Beta"])
            let menu = MenuNetworkCard(proxy: proxy, lang: language, command: { _ in }).nodeMenu(group)
            guard let row = menu.items.first(where: { $0.title == "Beta" }),
                  let other = menu.items.first(where: { $0.title == "Alpha" }),
                  let command = menu.items.last else { throw AppCheckFailure("Missing measurement entries") }
            try expect(row.badge?.stringValue == "61 ms" && command.badge?.stringValue == "0/1",
                       "Reopening the node picker during a retest keeps the last complete reading")
            readings.record(.milliseconds(1061), for: "Beta")
            readings.finish()
            track()
            try expect(row.badge?.stringValue == "1061 ms" && row.state == .on &&
                       command.title == language.text("Test all") && command.badge == nil,
                       "A result updates the already-open native menu, preserving the selection and units")
            readings.begin(["Alpha", "Beta"])
            track()
            try expect(row.badge?.stringValue == "1061 ms" && other.badge?.stringValue == "…" &&
                       command.title == language.text("Cancel"), "Only a first measurement needs a placeholder")
            readings.record(.timeout, for: "Alpha")
            track()
            try expect(other.badge?.stringValue == language.text("Timeout") && command.badge?.stringValue == "1/2",
                       "Partial batch measurements refresh progress and localized status")
            readings.finish()
            readings.record(.error, for: "Beta")
            track()
            try expect(row.badge?.stringValue == "1061 ms" && !proxy.testing && proxy.pendingTests.isEmpty,
                       "Cancel preserves the previous measurement and ignores a late result")
            readings.begin(["Beta"])
            readings.record(.error, for: "Beta")
            readings.finish()
            track()
            try expect(row.badge?.stringValue == language.text("Error"), "A failed probe replaces an old success")
        }
    }

    private static func menuRefresh(_ menu: UsageMenu, store: AppStore, proxy: NetworkProxy,
                                    profile: ProxyProfile, networkOnly: MenuRefresh) async throws {
        func waitForQuota() async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(2))
            while store.refreshingCodexQuota, ContinuousClock.now < deadline { await Task.yield() }
            try expect(!store.refreshingCodexQuota && store.readings(for: .codex, at: Date()).first?.remainingPercent == 77,
                       "Show the new quota independently of the subscription")
        }
        let popup = menu.makeMenu()
        let panel = try UsageChecks.panel(menu, popup)
        guard let refresh = popup.items.first(where: { $0.keyEquivalent == "r" })?.representedObject as? MenuRefresh else {
            throw AppCheckFailure("Missing refresh command")
        }
        let (responses, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        let pending = refresh.perform(in: store) { _ in
            for await _ in responses { break }
            return nil
        }
        try expect(pending != nil && store.codexRequest == .menu && !refresh.canRefresh(in: store) &&
                   proxy.refreshingUsage == profile.id, "One click starts both visible sections")
        panel.close()
        try await waitForQuota()
        let reopened = menu.makeMenu()
        let retryPanel = try UsageChecks.panel(menu, reopened)
        guard let command = reopened.items.first(where: { $0.keyEquivalent == "r" }),
              let retry = command.representedObject as? MenuRefresh else {
            throw AppCheckFailure("Missing refresh command after reopening")
        }
        try expect(command.isEnabled && retry.canRefresh(in: store) && !retry.isRefreshing(in: store) &&
                   networkOnly.isRefreshing(in: store) && !networkOnly.canRefresh(in: store),
                   "Only a subscription-only menu waits for the balance")
        reopened.performActionForItem(at: reopened.index(of: command))
        try expect(store.codexRequest == .menu && !retry.canRefresh(in: store) && proxy.refreshingUsage == profile.id,
                   "Retry via the shortcut without a duplicate subscription read")
        try await waitForQuota()
        try expect(retry.canRefresh(in: store) && proxy.refreshingUsage == profile.id,
                   "Re-enable the footer while the subscription is stalled")
        retryPanel.close()
        release.finish()
        _ = try await pending?.value
        try expect(networkOnly.canRefresh(in: store), "Re-enable refresh even if no balance was reported")
        let changing = proxy.edit(profile.id, name: profile.name, subscription: profile.subscription,
                                  interval: profile.interval, keepRules: true)
        try expect(proxy.locked && !networkOnly.canRefresh(in: store) && retry.canRefresh(in: store),
                   "Network operations must not lock agent checks")
        let blocked = retry.perform(in: store) { _ in throw AppCheckFailure("Read a locked profile") }
        try expect(blocked == nil && store.codexRequest == .menu, "Start only the quota check when Network is busy")
        await changing?.value
        try await waitForQuota()
    }

    private static func largeNodePicker(_ files: MihomoFiles, store: AppStore) throws {
        let names = (1...80).map { "Paris \($0) | AnyTLS" }
        let nodes = names.map { ["name": $0, "type": "http", "server": "example.org", "port": 8120] as [String: Any] }
        var item = try profile("Travel", changes: [
            "proxies": nodes, "proxy-groups": [["name": "Routes", "type": "select", "proxies": names]],
            "rules": ["MATCH,Routes"]
        ])
        item.selected = ["Routes": names[66]]
        var lib = ProxyLibrary()
        lib.update(item)
        try files.save(lib)
        let proxy = NetworkProxy(files: files, script: files.root) { _ in }
        guard let group = proxy.selector(named: "Routes") else { throw AppCheckFailure("Missing 80-node selector") }
        let list = ProxyNodeList(profile: item, group: group, measured: [])
        try expect(list.searchable && list.matching("") == names && list.matching("  PaRIS 67 ") == [names[66]] &&
                   list.matching("absent").isEmpty && proxy.choice(group) == names[66],
                   "Filter a long subscription without dropping the selection or reordering the nodes")
        for language in AppLanguage.allCases {
            let picker = ProxyNodes(proxy: proxy, profile: item, picked: .constant(""), presented: .constant(true))
                .environmentObject(store).environment(\.appLanguage, language)
            let size = NSHostingView(rootView: picker).fittingSize
            try expect(size.width == 360 && (350...415).contains(size.height),
                       "Keep 80 nodes in a scrollable picker with a fixed header in \(language): \(size)")
        }
    }

    private static func routingModes(_ proxy: NetworkProxy, profile: ProxyProfile) throws {
        let modes = ProxyMode.allCases
        let cardWidth = (DesignTokens.twoColumnBreakpoint - DetailLayout.defaultValue.gap) / 2
        for language in AppLanguage.allCases {
            let headingWidth = ["Selected route", "Routing mode"].map {
                NSHostingView(rootView: Text(language.text($0)).fixedSize()).fittingSize.width
            }.max() ?? 0
            let available = cardWidth - 2 * DesignTokens.cardPadding - headingWidth - 18
            var widths = Set<Int>()
            func render(_ mode: ProxyMode) throws -> [CGFloat] {
                var item = profile
                item.mode = mode
                let control = ProxyModeControl(proxy: proxy, profile: item, lang: language)
                    .controlSize(.small).environment(\.colorScheme, .light).environment(\.displayScale, 2)
                let renderer = ImageRenderer(content: control)
                renderer.scale = 2
                guard let image = renderer.cgImage else { throw AppCheckFailure("Missing routing control") }
                widths.insert(image.width)
                try expect(image.height == 52 && CGFloat(image.width) <= available * 2,
                           "Fit the full routing control in the narrowest two-column card in \(language)")
                // At 2x, three points of clear space separate the ink of adjacent icons and titles.
                // Compare their relative emphasis rather than hard-coding system foreground colors.
                let pixels = NSBitmapImageRep(cgImage: image)
                var peaks: [CGFloat] = []
                var last = -10
                for x in 0..<image.width {
                    var alpha: CGFloat = 0
                    for y in 0..<image.height {
                        alpha = max(alpha, pixels.colorAt(x: x, y: y)?.alphaComponent ?? 0)
                    }
                    guard alpha > 0.03 else { continue }
                    if x - last > 6 { peaks.append(0) }
                    peaks[peaks.count - 1] = max(peaks[peaks.count - 1], alpha)
                    last = x
                }
                try expect(peaks.count == modes.count * 2, "Each routing mode needs an icon and title in \(language)")
                return peaks
            }
            for (index, mode) in modes.enumerated() {
                let active = try render(mode)
                let selected = (2 * index)..<(2 * index + 2)
                let others = active.indices.filter { !selected.contains($0) }.map { active[$0] }
                try expect((active[selected].min() ?? 0) > (others.max() ?? 0),
                           "Emphasize only the selected routing icon and title for \(mode) in \(language)")
                // Exercise the actual lock while stopped, without launching a test or changing any routes.
                proxy.measurements.begin(["Alpha"])
                defer { proxy.measurements.finish() }
                let disabled = try render(mode)
                try expect(zip(disabled, active).allSatisfy { $0 < $1 },
                           "Dim every routing option while locked in \(language)")
            }
            try expect(widths.count == 1, "Selection and lock changes must not shift routing labels in \(language)")
        }
    }

    private static func menu(_ files: MihomoFiles) async throws {
        let sample = MihomoController.trafficRate(#"{"up":1220,"down":3524000,"upTotal":8100,"downTotal":9402000}"#)
        try expect(sample?.download == 3_524_000 && sample?.upload == 1_220 &&
                   MihomoController.trafficRate(#"{"up":0,"down":0}"#) == VPSByteRate() &&
                   MihomoController.trafficRate(#"{"up":0}"#) == nil &&
                   MihomoController.trafficRate(#"{"up":-1,"down":2}"#) == nil,
                   "Use per-second counts, distinguish idle from missing readings and ignore totals")
        let suite = "io.github.idealstarry.concertino.network." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AppStore(defaults: defaults, localIndex: LocalIndex(), fetchCodexQuota: {
            CodexQuotaReport(reply: ["rateLimits": ["primary": ["windowDurationMins": 300, "usedPercent": 23]]],
                             observed: Date())
        })
        func makeProxy() -> NetworkProxy {
            NetworkProxy(files: files, script: files.root, changed: { _ in })
        }
        let empty = makeProxy()
        try expect(empty.library.startOnLaunch && empty.launchIfRequested() == nil && !empty.active && empty.current == nil &&
            MenuNetworkCard(proxy: empty, lang: .english, command: { _ in }).height == 71, "Compact first-run menu")
        var first = try profile("One")
        first.quota = ProxyQuota(header: "upload=2; download=4; total=100")
        first.quotaUpdated = first.updated
        var lib = ProxyLibrary()
        lib.update(first)
        lib.update(try profile("Two", imported: false))
        try files.save(lib)
        let proxy = makeProxy()
        try expect(proxy.shouldLaunch && !proxy.active && !proxy.tunEnabled && !proxy.ownsSystemProxy,
                   "A valid profile starts a local listener at app launch only")
        try routingModes(proxy, profile: first)
        lib.startOnLaunch = false
        try files.save(lib)
        try expect(makeProxy().launchIfRequested() == nil, "Respect an explicit auto-start opt-out")
        lib.startOnLaunch = true
        try files.save(lib)
        try files.write(Data(), to: files.receipt)
        try expect(makeProxy().launchIfRequested() == nil, "Never launch over a pending restoration")
        try FileManager.default.removeItem(at: files.receipt)
        let attributes = try FileManager.default.attributesOfItem(atPath: files.library.path)
        try expect(attributes[.posixPermissions] as? Int == 0o600 && proxy.library == lib, "Private profile round-trip")
        guard let group = proxy.selector(named: "") else { throw AppCheckFailure("Missing primary selector") }
        try expect(group.name == "Routes" && proxy.choice(group) == "Beta" && proxy.selector(named: "Linked") != nil,
                   "Skip a fixed forwarding group until the user chooses it")
        try expect(proxy.measuredNode(for: "Linked") == "Beta" && proxy.measuredNode(for: "DIRECT") == nil,
                   "Report latency only for an actual node, following the selected group")
        var stale = first
        let hosts = ["Alpha", "Beta"].map {
            ["name": $0, "server": "previous.example.org", "port": 8080, "type": "http"] as [String: Any]
        }
        try stale.refresh(from: profile("Old feed", changes: ["proxies": hosts]))
        try expect(stale.id == first.id && stale.nodes == first.nodes && stale.subscription == first.subscription &&
                   stale.manual == first.manual && stale.selected == first.selected && !stale.sameNodes(as: first),
                   "A refreshed feed can keep the same identity, node names and policy groups")
        try expect(proxy.choose("Alpha", in: group, from: stale) == nil &&
                   proxy.change(mode: .global, in: stale) == nil && proxy.testNodes(only: "Alpha", from: stale) == nil &&
                   proxy.use(lib.profiles[1], from: stale) == nil && proxy.use(first, from: first) == nil &&
                   proxy.use(try profile("Deleted"), from: first) == nil &&
                   !proxy.testing && !proxy.busy && proxy.failure == nil && proxy.library == lib,
                   "Stale or redundant actions must not start a write, a measurement or a warning")
        var staleTarget = lib.profiles[1]
        staleTarget.subscription = try ProxyProfile.subscriptionURL("https://example.org/replaced")
        try expect(proxy.use(staleTarget, from: first) == nil && !proxy.busy && proxy.failure == nil,
                   "A stale destination may still have the same ID")
        var oldUsage = first
        oldUsage.usageRefreshedAt = first.updated.addingTimeInterval(-10)
        await proxy.choose("Alpha", in: group, from: oldUsage)?.value
        try expect(try files.load().current?.selected["Routes"] == "Alpha" && !proxy.active,
                   "A menu selection while stopped is a local edit")
        guard let selected = proxy.current else { throw AppCheckFailure("Lost manual selection") }
        try expect(proxy.choose("Gone", in: group, from: selected) == nil &&
                   proxy.choose("Beta", in: group, from: first) == nil &&
                   proxy.failure == nil && !proxy.busy && proxy.choice(group) == "Alpha",
                   "A stale menu must not change selection or generate a warning")

        try expect(!proxy.active && proxy.measuredNode(for: proxy.choice(group)) == "Alpha",
                   "A manual choice preserves the selected node without starting the stopped core")
        try accessControls()
        try expect(proxy.disableBoth() == nil && !proxy.busy, "A stale request to turn off both paths must do nothing")
        var destinations: [NetworkTab] = []
        let menu = UsageMenu(store: store, network: proxy) { destinations.append(store.networkTab) }
        let networkOnly = menu.makeMenu()
        let networkKey = networkOnly.items.first { $0.keyEquivalent == "r" }
        guard let networkRefresh = networkKey?.representedObject as? MenuRefresh else {
            throw AppCheckFailure("Missing menu refresh action")
        }
        try expect(networkKey?.isEnabled == true && networkRefresh.agents.isEmpty &&
                   networkRefresh.subscriptionID(in: store) == first.id && networkRefresh.canRefresh(in: store) &&
                   proxy.refreshingUsage == nil, "A subscription alone allows manual refresh without fetching on open")
        var codex = Profile()
        codex.sessions = 1
        store.library.profiles[.codex] = codex
        let popup = menu.makeMenu()
        let visible = popup.items.filter { !$0.isHidden }
        guard visible.count == 5, visible[1].isSeparatorItem, visible[3].isSeparatorItem,
              let card = visible[2].view as? NSHostingView<MenuNetworkCard>,
              let footer = (visible[4].view as? NSHostingView<MenuFooter>)?.rootView else {
            throw AppCheckFailure("Missing in-menu controls")
        }
        try expect(footer.refresh.agents == [.codex] && footer.refresh.subscriptionID(in: store) == first.id &&
                   footer.refresh.canRefresh(in: store), "One footer refresh covers both visible sections")
        try expect(card.frame.width == 284 && card.frame.height == 161 && card.frame.height == card.rootView.height &&
                   card.rootView.presentation?.isOpen == false && visible[2].submenu == nil,
                   "Reserve a usage row for a subscription without observing traffic in a closed menu")
        let raw = ["日本 | AnyTLS", "Tokyo 01｜VLESS", "A | B", "Tokyo | 01 | VLESS", "🇭🇰 Hong Kong · 02", "日本 |"]
        let labels = MihomoFiles(root: files.root.appendingPathComponent("menu-labels"))
        var named = ProxyLibrary()
        named.update(try profile("Names", imported: false, changes: [
            "proxies": raw.map { ["name": $0, "server": "example.org", "port": 8080, "type": "http"] as [String: Any] },
            "proxy-groups": [["name": "Routes", "type": "select", "proxies": raw]]
        ]))
        try labels.save(named)
        let labelProxy = NetworkProxy(files: labels, script: labels.root, changed: { _ in })
        guard let names = labelProxy.selector(named: "Routes") else { throw AppCheckFailure("Missing label fixture") }
        try expect(card.rootView.nodeMenu(names).items.isEmpty, "Do not offer a selector from a different source")
        let options = MenuNetworkCard(proxy: labelProxy, lang: .english, command: { _ in }).nodeMenu(names)
        try expect(options.items.filter { $0.representedObject is String }.map(\.title) == raw,
                   "Preserve user names and punctuation in every dropdown option")
        let panel = try UsageChecks.panel(menu, popup)
        try expect(card.rootView.presentation?.isOpen == true, "Subscribe the open menu to live traffic")
        guard let content = panel.contentView as? UsageMenuContent else { throw AppCheckFailure("Missing menu rows") }
        let rows = content.rows.map(\.frame)
        let separated = zip(rows, rows.dropFirst()).allSatisfy { $0.maxY <= $1.minY }
        try expect(rows.count == 5 && separated && rows[2].height == card.frame.height &&
                   rows.last!.maxY <= content.bounds.height && card.superview?.frame == rows[2],
                   "A separate menu row keeps the footer from intercepting profile and node clicks")
        store.networkTab = .ip
        panel.selecting = true
        let resign = Notification(name: NSWindow.didResignKeyNotification, object: panel)
        menu.windowDidResignKey(resign)
        try expect(menu.panel === panel, "Keep the panel open for a native selector")
        panel.selecting = false
        card.rootView.command(.open(.proxy))
        try expect(card.rootView.presentation?.isOpen == false, "Stop live readings even when the panel is retained")
        try expect(menu.panel == nil && destinations == [.proxy] && store.route == .network && !proxy.active,
                   "Dismiss before navigation without starting a core")
        try await menuRefresh(menu, store: store, proxy: proxy, profile: first, networkOnly: networkRefresh)
        let direct: [AppLanguage: String] = [.english: "Direct", .simplifiedChinese: "直连",
            .traditionalChinese: "直連", .japanese: "直接"]
        let latency: [AppLanguage: String] = [.english: "Test all nodes", .simplifiedChinese: "批量测延迟",
            .traditionalChinese: "批次測延遲", .japanese: "遅延を一括測定"]
        try largeNodePicker(MihomoFiles(root: files.root.appendingPathComponent("long-list")), store: store)
        for language in AppLanguage.allCases {
            try expect(language.text("Test all nodes") == latency[language] &&
                       language.proxyLabel("DIRECT") == direct[language] && language.proxyLabel("Direct 01") == "Direct 01",
                       "Translate controls with the app language while preserving provider names")
            for width: CGFloat in [510, DesignTokens.twoColumnBreakpoint, 812] {
                let dashboard = ProxyDashboard(proxy: proxy, status: nil, availableWidth: width)
                    .environmentObject(store).environment(\.appLanguage, language).frame(width: width)
                let size = NSHostingView(rootView: dashboard).fittingSize
                let height: ClosedRange<CGFloat> = width >= DesignTokens.twoColumnBreakpoint ? 138...174 : 278...352
                try expect(size.width == width && height.contains(size.height),
                           "Fit both proxy cards at width \(width) in \(language): \(size)")
            }
            let picker = ProxyNodes(proxy: proxy, profile: first, picked: .constant("Routes"), presented: .constant(true))
                .environmentObject(store).environment(\.appLanguage, language)
            let pickerSize = NSHostingView(rootView: picker).fittingSize
            try expect(pickerSize.width == 360 && (120...166).contains(pickerSize.height),
                       "Keep two nodes compact without a search row in \(language): \(pickerSize)")
            let screens: [MenuNetworkCard.Screen] = [.controls, .confirm(.system), .confirm(.tun), .confirm(.off)]
            for screen in screens {
                let body = MenuNetworkCard(proxy: proxy, lang: language, command: { _ in }, screen: screen)
                let size = NSHostingView(rootView: body.frame(width: MenuQuotaGroup.width)).fittingSize
                try expect(size.width == MenuQuotaGroup.width && size.height == body.height && size.height == card.frame.height,
                           "Use a single switch row and leave room for the full confirmation in \(language)")
                if screen == .controls {
                    let naturalWidth = NSHostingView(rootView: body).fittingSize.width
                    try expect(naturalWidth <= MenuQuotaGroup.width,
                               "Keep routing icons and complete labels in one menu row in \(language): \(naturalWidth)")
                    let nodes = body.nodeMenu(group)
                    let profiles = body.profileMenu(first)
                    try expect(nodes.title == language.text("Node") && nodes.items.last?.title == language.text("Test all") &&
                        nodes.items.first?.submenu?.items.map(\.title) == proxy.selectors.map(\.name) &&
                        nodes.items.filter { $0.state == .on }.map(\.title) == ["Alpha"] &&
                        profiles.items.map(\.title) == ["One", "Two"] && profiles.items.first?.state == .on,
                        "Use native popups with checkmarks, grouping and a localized latency action")
                }
            }
        }
        let choices = card.rootView.nodeMenu(group)
        guard let index = choices.items.firstIndex(where: { $0.title == "Beta" }) else {
            throw AppCheckFailure("Missing node action")
        }
        try expect(choices.items[index].badge?.stringValue == "—", "An untested node does not imply a test failure")
        choices.performActionForItem(at: index)
        for _ in 0..<100 where proxy.busy { try await Task.sleep(for: .milliseconds(10)) }
        try expect(try files.load().current?.selected[group.name] == "Beta" && !proxy.active &&
                   card.rootView.nodeMenu(group).items.first(where: { $0.state == .on })?.title == "Beta",
                   "The pull-down commits the original node and moves the checkmark without changing system settings")
        try latencyMenu(proxy, group: group)
        await proxy.edit(first.id, name: "Renamed", subscription: first.subscription, interval: 360, keepRules: true)?.value
        try expect(!proxy.delays.isEmpty, "Renaming a profile preserves its measurements")
        try expect(proxy.current?.quota == first.quota && proxy.current?.quotaUpdated == first.updated,
                   "Renaming a profile preserves its balance")
        guard let before = proxy.current else { throw AppCheckFailure("Missing renamed profile") }
        let oldProfiles = card.rootView.profileMenu(before)
        let oldRoutes = card.rootView.nodeMenu(group)
        let newURL = try ProxyProfile.subscriptionURL("https://example.org/another")
        await proxy.edit(first.id, name: "Renamed", subscription: newURL, interval: nil, keepRules: true)?.value
        try expect(proxy.delays.isEmpty, "Same-named nodes from a new source cannot inherit old measurements")
        try expect(proxy.current?.subscription == newURL && proxy.current?.quota == nil && proxy.current?.quotaUpdated == nil,
                   "A new subscription address cannot inherit another account's balance")
        let saved = try Data(contentsOf: files.library)
        guard let previous = oldRoutes.items.firstIndex(where: { $0.title == "Alpha" }) else {
            throw AppCheckFailure("Missing route before the feed changed")
        }
        oldRoutes.performActionForItem(at: previous)
        oldRoutes.performActionForItem(at: oldRoutes.items.count - 1)
        oldProfiles.performActionForItem(at: 1)
        try expect(!proxy.busy && !proxy.testing && proxy.failure == nil && proxy.choice(group) == "Beta" &&
                   proxy.current?.id == first.id && (try Data(contentsOf: files.library)) == saved,
                   "Open native menus must ignore a replaced feed without starting work or changing the selection")
        let visibleTab = store.networkTab
        let staleMenu = card.rootView.nodeMenu(group)
        let oldNode = proxy.choice(group)
        guard let staleIndex = staleMenu.items.firstIndex(where: { $0.representedObject is String && $0.state == .off }) else {
            throw AppCheckFailure("Missing alternate route in open menu")
        }
        store.makeProxySettings = { ProxySettingsDraft(proxy: proxy, items: .init(read: { _ in .notRegistered }, tunnel: { .absent })) }
        store.openSettings(.network)
        let openPanel = try UsageChecks.panel(menu, menu.makeMenu())
        store.setNetworkEnabled(false)
        staleMenu.performActionForItem(at: staleIndex)
        try expect(menu.panel == nil && !openPanel.isVisible && !proxy.busy && proxy.choice(group) == oldNode &&
                   store.proxySettings == nil, "Disabling Network must close the old panel and reject a late node selection")
        try expect(store.route == store.homeRoute && store.route == .profile(.codex) &&
                   !store.routeHistory.contains(.network) && !store.layout(hasServers: true).hasEntry(for: .network),
                   "Hiding Network leaves the active tool for the first available client")
        card.rootView.command(.open(.ip))
        try expect(destinations == [.proxy] && store.route == store.homeRoute && store.networkTab == visibleTab,
                   "A stale menu destination cannot reopen a hidden tool or change its tab")
        let quotas = menu.makeMenu()
        let remaining = quotas.items.filter { !$0.isHidden }
        let quotaRefresh = quotas.items.first { $0.keyEquivalent == "r" }?.representedObject as? MenuRefresh
        try expect(quotaRefresh?.network == nil && quotaRefresh?.agents == [.codex] &&
                   !networkRefresh.canRefresh(in: store) && footer.refresh.subscriptionID(in: store) == nil,
                   "Hidden network usage must not be queried by either a new or an open menu")
        let compact = try UsageChecks.panel(menu, quotas)
        menu.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: compact))
        try expect(menu.panel == nil && remaining.count == 3 && remaining[2].view is NSHostingView<MenuFooter> &&
                   !WorkspacePreferences.load(from: defaults).networkEnabled,
                   "Hide Network, keep quota controls and dismiss the panel on focus loss")
        store.setNetworkEnabled(true)
        let restored = menu.makeMenu()
        try expect(WorkspacePreferences.load(from: defaults).networkEnabled &&
                   store.layout(hasServers: false).hasEntry(for: .network) && store.route == store.homeRoute &&
                   restored.items.contains { !$0.isHidden && $0.view is NSHostingView<MenuNetworkCard> },
                   "Re-enabling Network restores both entry points without forcing a page change")
        try expect(try Data(contentsOf: files.library) == saved && proxy.current?.subscription == newURL && !proxy.active,
                   "Changing Network visibility cannot rewrite the configuration or start a stopped proxy")
        try expect(chmod(files.library.path, 0o644) == 0 && (try? files.load()) == nil,
                   "Do not silently use group-readable credentials")
        try files.write(Data("damaged".utf8), to: files.library)
        let damaged = makeProxy()
        try expect(damaged.damaged && !damaged.active && damaged.failure == .damaged, "Preserve an unreadable library")
    }
}
