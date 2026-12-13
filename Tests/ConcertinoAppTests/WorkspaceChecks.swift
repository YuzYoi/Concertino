import Foundation
import SystemConfiguration
@testable import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

@MainActor enum WorkspaceChecks {
    static func run() async throws {
        let suite = "io.github.idealstarry.concertino.check." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: home)
        }
        try layout(defaults)
        try navigation(defaults)
        try await agentSelection(home, defaults)
        try foreground(defaults)
        try await vpn(home)
    }

    private static func layout(_ defaults: UserDefaults) throws {
        var prefs = WorkspacePreferences.load(from: defaults)
        func presentation(_ agents: [Agent], servers: Bool = false) -> WorkspaceLayout {
            WorkspaceLayout(preferences: prefs, agents: agents, hasProjects: !agents.isEmpty, hasServers: servers)
        }
        let empty = presentation([])
        try expect(empty.agents(on: .sidebar).isEmpty && empty.networks(on: .sidebar) == [.ip, .vpn] &&
                   !empty.shows(.activity, on: .overview) && !empty.shows(.chats, on: .sidebar),
                   "A new Mac should show network tools without dummy agents or a server")
        for agent in Agent.allCases {
            let one = presentation([agent])
            try expect(one.agents(on: .sidebar) == [agent] && one.shows(.activity, on: .overview) &&
                       !one.shows(.handoffs, on: .overview) && !one.shows(.linked, on: .overview),
                       "A single-agent library should not offer handoffs")
        }
        let owner = presentation(Agent.allCases, servers: true)
        try expect(owner.shows(.network(.vps), on: .sidebar) && owner.shows(.handoffs, on: .overview),
                   "Existing servers and handoffs disappeared")
        prefs.set(.network(.vps), on: .sidebar, visible: false)
        prefs.set(.network(.vpn), on: .overview, visible: true)
        prefs.set(.agent(.codex), on: .overview, visible: false)
        let edited = presentation(Agent.allCases, servers: true)
        try expect(!edited.networks(on: .sidebar).contains(.vps) && edited.networks(on: .overview).contains(.vps) &&
                   edited.agents(on: .overview) == [.antigravity] && edited.agents(on: .sidebar) == Agent.allCases &&
                   edited.hasEntry(for: .vps), "Editing one surface changed another")
        for item in edited.items {
            for surface in [WorkspaceSurface.sidebar, .overview] {
                prefs.set(item, on: surface, visible: item == .network(.vpn))
            }
        }
        prefs.disabledAgents.insert(.antigravity)
        prefs.vpn = VPNPreferences(source: .mihomo, socket: "/tmp/example.sock")
        prefs.save(in: defaults)
        let vpnOnly = presentation([.codex], servers: true)
        try expect(WorkspacePreferences.load(from: defaults) == prefs && vpnOnly.networks(on: .sidebar) == [.vpn] &&
                   vpnOnly.networks(on: .overview) == [.vpn] && !vpnOnly.hasEntry(for: .vps) && vpnOnly.hasEntry(for: .overview),
                   "VPN-only layout or its recovery route did not survive relaunch")
        prefs.resetLayout()
        try expect(prefs.enabledAgents == [.codex] && prefs.vpn.customPath == "/tmp/example.sock" &&
                   prefs.recordedApps.isEmpty && prefs.isAutomaticLayout, "Reset layout changed source permissions")
        prefs.vpn.socket = "https://local.example/?token=fake"
        prefs.save(in: defaults)
        try expect(WorkspacePreferences.load(from: defaults).vpn.socket.isEmpty, "An invalid controller URL was persisted")
        WorkspacePreferences().save(in: defaults)
    }

    private static func navigation(_ defaults: UserDefaults) throws {
        let store = AppStore(defaults: defaults)
        var prefs = WorkspacePreferences()
        for surface in [WorkspaceSurface.sidebar, .overview] {
            prefs.set(.network(.ip), on: surface, visible: false)
            prefs.set(.agent(.codex), on: surface, visible: false)
        }
        let layout = WorkspaceLayout(preferences: prefs, agents: [.codex], hasProjects: true, hasServers: true)
        store.select(.ip, recordHistory: true)
        store.select(.vps, recordHistory: true)
        store.applyLayout(layout)
        try expect(store.route == .vps && store.routeHistory == [.overview], "Hidden IP remained in navigation history")
        store.back()
        try expect(store.route == .overview, "Back reopened a hidden page")

        let session = Session(agent: .codex, uuid: UUID().uuidString.lowercased(), title: "Review", roots: [],
                              updated: Date(), archived: false, isChild: false, isSideChat: false, projectID: nil,
                              sourceFile: URL(fileURLWithPath: "/dev/null"))
        var snapshot = Library()
        snapshot.sessions = [session]
        store.library = snapshot
        for removed in [false, true] {
            store.select(.profile(.codex))
            store.show(session, fromProfile: true)
            store.applyLayout(layout)
            try expect(store.trail == [session.id], "Hiding the profile interrupted an open conversation")
            if removed { store.applyScannedLibrary(Library()) } else { store.back() }
            try expect(store.route == .overview && store.trail.isEmpty, "Leaving a conversation reopened a hidden profile")
        }
        store.select(.ip)
        store.applyLayout(layout)
        try expect(store.route == .overview, "The hidden current route stayed visible")
    }

    private static func agentSelection(_ home: URL, _ defaults: UserDefaults) async throws {
        let index = LocalIndex(home: home)
        let store = AppStore(defaults: defaults, localIndex: index)
        try expect(!store.appActivity.observing && store.workspace.recordedApps.isEmpty, "Recording must be opt-in")
        store.applyScannedLibrary(await index.scan())
        try expect(store.detectedAgents.isEmpty, "Missing data was treated as an installed agent")
        var library = Library()
        var codex = Profile()
        codex.available = true
        codex.events = [UsageEvent(date: library.refreshed, tokens: 17, requestID: nil)]
        library.profiles = [.codex: codex, .antigravity: Profile()]
        store.applyScannedLibrary(library)
        try expect(store.detectedAgents == [.codex] && !store.canCollaborate && store.combinedUsage.week.count == 17 &&
                   !store.combinedUsage.partial, "An absent provider made complete single-agent usage look partial")
        let cache = home.appendingPathComponent("overview.plist")
        store.combinedUsage.save(at: cache)
        try expect(CombinedUsage.saved(at: cache, allowed: [.codex])?.week.count == 17 &&
                   CombinedUsage.saved(at: cache, allowed: [.antigravity]) == nil,
                   "A cached preview leaked a disabled source")
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".codex/sessions"), withIntermediateDirectories: true)
        store.select(.profile(.codex))
        store.workspace.disabledAgents.insert(.codex)
        store.workspace.disabledAgents.remove(.codex)
        store.workspace.disabledAgents = Set(Agent.allCases)
        try await settle(store)
        try expect(store.route == .overview && store.library.profiles.isEmpty && store.detectedAgents.isEmpty &&
                   store.combinedUsage.entries.isEmpty, "An obsolete scan returned after the source was disabled")
        let reopened = AppStore(defaults: defaults, localIndex: index)
        try expect(reopened.workspace.enabledAgents.isEmpty && !reopened.appActivity.observing,
                   "Disabled sources were enabled on relaunch")
        store.workspace.disabledAgents.remove(.codex)
        try await settle(store)
        try expect(store.detectedAgents == [.codex] && store.library.profiles[.antigravity] == nil,
                   "A source could not be re-enabled independently")
    }

    private static func settle(_ store: AppStore) async throws {
        for _ in 0..<300 {
            if store.ready && !store.loading { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw AppCheckFailure("Source selection never finished")
    }

    private static func foreground(_ defaults: UserDefaults) throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let midnight = calendar.date(from: DateComponents(year: 2026, month: 12, day: 13))!
        var counter = ForegroundCounter()
        func move(_ app: PersonalApp?, _ seconds: Double, _ event: Bool) {
            counter.move(to: app, at: midnight.addingTimeInterval(seconds), activation: event, calendar: calendar)
        }
        move(.muse, -15, true)
        move(.muse, -10, true)
        move(.gemini, 12, true)
        move(nil, 22, false)             // Display sleeps.
        move(.gemini, 3600, false)       // Wake with the same app in front.
        move(nil, 3605, true)
        try expect(counter.history[.muse]?[20261212] == AppActivityDay(seconds: 15, switches: 1) &&
                   counter.history[.muse]?[20261213] == AppActivityDay(seconds: 12, switches: 0) &&
                   counter.history[.gemini]?[20261213] == AppActivityDay(seconds: 15, switches: 1),
                   "Daily totals counted a duplicate activation, midnight, a wake, or sleeping time")
        move(.muse, 3610, false)
        move(nil, 7210, false)
        try expect(counter.history[.muse]?[20261213]?.seconds == 12, "A clock jump was billed as foreground time")
        counter.trim(at: midnight.addingTimeInterval(6 * 86400), calendar: calendar)
        try expect(counter.history[.muse]?[20261212] == nil && counter.history[.muse]?[20261213] != nil,
                   "Retention must use seven calendar days")
        let now = AppActivityDay.key(Date(), calendar: .current)
        let saved: ForegroundCounter.History = [.gemini: [now: AppActivityDay(seconds: 15, switches: 1)]]
        defaults.set(try JSONEncoder().encode(saved), forKey: "personalAppActivity.v1")
        let monitor = AppActivityMonitor(defaults: defaults)
        try expect(monitor.history == saved && !monitor.observing, "Loading daily totals must not start observation")
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: monitor.today)!
        monitor.checkpoint(at: tomorrow)
        try expect(monitor.today == tomorrow && monitor.history == saved && !monitor.observing,
                   "An idle midnight left yesterday's counters under Today")
        monitor.clear()
        try expect(AppActivityMonitor(defaults: defaults).history.isEmpty, "Cleared app totals survived relaunch")
    }

    private static func vpn(_ home: URL) async throws {
        let types = VPNStatus.proxyTypes([kSCPropNetProxiesHTTPEnable as String: 1,
                                          kSCPropNetProxiesSOCKSEnable as String: true,
                                          kSCPropNetProxiesHTTPSEnable as String: 0])
        let system = VPNStatus(connected: [], proxies: types)
        try expect(types == ["HTTP", "SOCKS"] && system.vpnLabel(in: .english) == "None reported",
                   "A system proxy was mislabeled as an active VPN")
        let systemOnly = VPNPreferences(source: .system)
        let result = await systemOnly.applications(sockets: nil, controller: nil)
        try expect(result == nil, "System mode accessed a traffic controller")
        for invalid in ["", "relative.sock", "http://localhost:9090", "//host/controller", "/tmp/first\n/second", "/tmp/\0"] {
            try expect(VPNPreferences(source: .mihomo, socket: invalid).customPath == nil, "Invalid local socket accepted")
        }
        let unavailable = VPNPreferences(source: .mihomo, socket: home.appendingPathComponent("absent.sock").path)
        let routes = await unavailable.applications(sockets: nil, controller: nil)
        try expect(routes == nil, "Custom mode silently queried Clash Verge instead")
    }
}
