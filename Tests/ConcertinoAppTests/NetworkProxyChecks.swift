import SwiftUI
import AppKit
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
        try usage()
        try hiddenGroups(files)
        try system()
        try tunnel(files)
        try socketRecovery(files)
        try await menu(files)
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

    private static func profiles() throws {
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
        let client = NetworkProxy(files: files, script: files.root, advisor: RouteAdvisor()) { _ in }
        try expect(client.library == library && client.selector(named: "Routes")?.name == "Visible" &&
                   client.selectors.count == 1 && !client.active, "Recover hidden groups from older profiles on load")
        try expect(try Data(contentsOf: files.library) == bytes, "Recovery must not rewrite a user's profile")
        profile.mode = .global
        library.update(profile)
        try files.save(library)
        let global = NetworkProxy(files: files, script: files.root, advisor: RouteAdvisor()) { _ in }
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
        let script = try bridge.command(binary: files.binary, enginePID: 1234)
        try expect(MihomoFiles.allowed.allSatisfy { script.contains($0) } && !script.contains("example.org"),
                   "Verify the private copy of the executable before any privileged use")
    }

    private static func socketRecovery(_ files: MihomoFiles) throws {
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
        let live: Void? = try? MihomoRuntime.clearStaleSocket(path)
        close(fd)
        try expect(live == nil && FileManager.default.fileExists(atPath: path), "Do not remove a live controller")
        try MihomoRuntime.clearStaleSocket(path)
        try expect(!FileManager.default.fileExists(atPath: path), "A refused stale socket should not block restart")
        try Data("unrelated".utf8).write(to: URL(fileURLWithPath: path))
        try expect((try? MihomoRuntime.clearStaleSocket(path)) == nil && FileManager.default.fileExists(atPath: path),
                   "A regular file is never a stale socket")
    }

    private static func menu(_ files: MihomoFiles) async throws {
        let suite = "io.github.idealstarry.concertino.network." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AppStore(defaults: defaults, localIndex: LocalIndex())
        let advisor = RouteAdvisor(journal: store.networkJournal)
        func makeProxy() -> NetworkProxy {
            NetworkProxy(files: files, script: files.root, advisor: advisor, changed: { _ in })
        }
        let empty = makeProxy()
        try expect(!empty.active && empty.current == nil &&
            MenuNetworkCard(proxy: empty, lang: .english, command: { _ in }).height == 65, "Compact first-run menu")
        var first = try profile("One")
        first.quota = ProxyQuota(header: "upload=2; download=4; total=100")
        first.quotaUpdated = first.updated
        var lib = ProxyLibrary()
        lib.update(first)
        lib.update(try profile("Two", imported: false))
        try files.save(lib)
        let proxy = makeProxy()
        proxy.launchIfRequested()
        try expect(!proxy.active && !proxy.tunEnabled && !proxy.ownsSystemProxy && !proxy.library.startOnLaunch,
                   "Migration must not acquire system settings or start a core")
        let attributes = try FileManager.default.attributesOfItem(atPath: files.library.path)
        try expect(attributes[.posixPermissions] as? Int == 0o600 && proxy.library == lib, "Private profile round-trip")
        guard let group = proxy.selector(named: "") else { throw AppCheckFailure("Missing primary selector") }
        try expect(group.name == "Routes" && proxy.choice(group) == "Beta" && proxy.selector(named: "Linked") != nil,
                   "Skip a fixed forwarding group until the user chooses it")
        await proxy.choose("Alpha", in: group)?.value
        try expect(try files.load().current?.selected["Routes"] == "Alpha" && !proxy.active,
                   "A menu selection while stopped is a local edit")
        await proxy.choose("Gone", in: group)?.value
        try expect(proxy.failure == .changed && proxy.choice(group) == "Alpha", "A stale menu must not change selection")
        proxy.clearFailure()

        var destinations: [NetworkTab] = []
        let menu = UsageMenu(store: store, network: proxy) { destinations.append(store.networkTab) }
        var codex = Profile()
        codex.sessions = 1
        store.library.profiles[.codex] = codex
        let popup = menu.makeMenu()
        let visible = popup.items.filter { !$0.isHidden }
        guard visible.count == 5, visible[1].isSeparatorItem, visible[3].isSeparatorItem,
              let card = visible[2].view as? NSHostingView<MenuNetworkCard>,
              visible[4].view is NSHostingView<MenuFooter> else { throw AppCheckFailure("Missing in-menu controls") }
        try expect(card.frame.width == MenuQuotaGroup.width && card.frame.height == card.rootView.height &&
                   visible[2].submenu == nil, "Network is an in-place panel between quotas and the footer")
        store.networkTab = .vps
        menu.track(popup) {
            card.rootView.command(.open(.proxy))
            if store.networkTab != .vps { destinations.append(.vps) }
        }
        try expect(destinations == [.proxy] && store.route == .network && !proxy.active,
                   "Defer navigation until after tracking without starting a core")
        let direct: [AppLanguage: String] = [.english: "Direct", .simplifiedChinese: "直连",
            .traditionalChinese: "直連", .japanese: "直接"]
        let latency: [AppLanguage: String] = [.english: "Test all nodes", .simplifiedChinese: "批量测延迟",
            .traditionalChinese: "批次測延遲", .japanese: "遅延を一括測定"]
        for language in AppLanguage.allCases {
            try expect(language.text("Test all nodes") == latency[language] &&
                       language.proxyLabel("DIRECT") == direct[language] && language.proxyLabel("Direct 01") == "Direct 01",
                       "Translate controls with the app language while preserving provider names")
            for width: CGFloat in [510, DesignTokens.twoColumnBreakpoint, 812] {
                let dashboard = ProxyDashboard(proxy: proxy, status: nil, availableWidth: width)
                    .environmentObject(store).environment(\.appLanguage, language).frame(width: width)
                let size = NSHostingView(rootView: dashboard).fittingSize
                try expect(size.width == width && size.height > 180 && size.height < 500,
                           "Keep the proxy controls and two nodes compact at width \(width) in \(language)")
            }
            let screens: [MenuNetworkCard.Screen] = [.controls, .profiles, .groups, .nodes,
                                                     .confirm(.system), .confirm(.tun), .confirm(.stop)]
            for screen in screens {
                let body = MenuNetworkCard(proxy: proxy, lang: language, command: { _ in }, screen: screen)
                let size = NSHostingView(rootView: body.frame(width: MenuQuotaGroup.width)).fittingSize
                try expect(size.width == MenuQuotaGroup.width && size.height == card.frame.height,
                           "Menu and footer must stay put for all inline screens in \(language)")
            }
        }
        await proxy.edit(first.id, name: "Renamed", subscription: first.subscription, interval: 360, keepRules: true)?.value
        try expect(proxy.current?.quota == first.quota && proxy.current?.quotaUpdated == first.updated,
                   "Renaming a profile preserves its balance")
        let newURL = try ProxyProfile.subscriptionURL("https://example.org/another")
        await proxy.edit(first.id, name: "Renamed", subscription: newURL, interval: nil, keepRules: true)?.value
        try expect(proxy.current?.subscription == newURL && proxy.current?.quota == nil && proxy.current?.quotaUpdated == nil,
                   "A new subscription address cannot inherit another account's balance")
        store.workspace.showNetworkMenu = false
        let remaining = menu.makeMenu().items.filter { !$0.isHidden }
        try expect(remaining.count == 3 && remaining[2].view is NSHostingView<MenuFooter> &&
                   !WorkspacePreferences.load(from: defaults).showNetworkMenu && store.route == .network,
                   "Hide just the menu panel, retain quota actions, sidebar and preferences")
        try expect(chmod(files.library.path, 0o644) == 0 && (try? files.load()) == nil,
                   "Do not silently use group-readable credentials")
        try files.write(Data("damaged".utf8), to: files.library)
        let damaged = makeProxy()
        try expect(damaged.damaged && !damaged.active && damaged.failure == .damaged, "Preserve an unreadable library")
    }
}
