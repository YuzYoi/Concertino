import AppKit
import Combine
import ConcertinoCore

struct VPSRouteSource: Equatable {
    let host: String
    let revision: VPSRouteProfileRevision
}

@MainActor final class VPSLiveTraffic: ObservableObject {
    enum Status { case live, idle, unavailable }

    @Published fileprivate(set) var applications: [String: [String: VPSByteRate]]?
    @Published private(set) var profileRevision: VPSRouteProfileRevision?
    @Published private(set) var effectiveHosts: [String: String] = [:]
    @Published fileprivate(set) var connections: [String: [UInt16: VPSActivity]] = [:]
    private var lastApps: VPSApplicationSnapshot?
    private var lastSockets: VPSSocketSnapshot?
    private var expiry: Task<Void, Never>?

    // The diagram keeps branch names for one missed poll. Do not interpret
    // those placeholders as a fresh reading of zero traffic.
    @Published private var hasAppSample = false
    @Published private var hasSocketSample = false

    func status(for serverID: String, ports: [UInt16], apps: [VPSApplicationRate]?) -> Status {
        let currentApps = hasAppSample ? apps : nil
        if currentApps?.contains(where: { !$0.rate.activity.isEmpty }) == true { return .live }
        let sockets = hasSocketSample ? connections[serverID] : nil
        let unique = Dictionary(grouping: ports, by: { $0 }).filter { $0.value.count == 1 }.keys
        if let sockets, !unique.isEmpty {
            return unique.contains { sockets[$0]?.isEmpty == false } ? .live : .idle
        }
        return currentApps == nil ? .unavailable : .idle
    }

    func source(for server: VPSEndpoint) -> VPSRouteSource? {
        guard let host = effectiveHosts[server.id], let profileRevision else { return nil }
        return VPSRouteSource(host: host, revision: profileRevision)
    }

    func updateHosts(_ hosts: [String: String]) {
        guard hosts != effectiveHosts else { return }
        resetConnections()
        resetApplications()
        effectiveHosts = hosts
    }

    func updateProfile(_ revision: VPSRouteProfileRevision) {
        guard revision != profileRevision else { return }
        resetApplications()
        resetConnections()
        profileRevision = revision
    }

    func expireAfterMissedPolls(after delay: Duration = .seconds(6)) {
        expiry?.cancel()
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard !Task.isCancelled else { return }
            // A slow DNS lookup or controller must not animate the last byte delta indefinitely.
            self?.observeApplications(nil)
            self?.observeSockets(nil, addresses: [:])
        }
    }

    func resetApplications() {
        expiry?.cancel()
        expiry = nil
        lastApps = nil
        if hasAppSample { hasAppSample = false }
        if applications != nil { applications = nil }
    }

    func resetConnections() {
        lastSockets = nil
        if hasSocketSample { hasSocketSample = false }
        if !connections.isEmpty { connections = [:] }
    }

    func observeApplications(_ snapshot: VPSApplicationSnapshot?) {
        let rates: [String: [String: VPSByteRate]]?
        if let snapshot {
            rates = snapshot.rates(since: lastApps)
        } else if lastApps != nil {
            // Keep the branch names for one missed poll. Movement requires fresh evidence.
            rates = applications?.mapValues { $0.mapValues { _ in VPSByteRate() } }
        } else {
            rates = nil
        }
        lastApps = snapshot
        if hasAppSample != (snapshot != nil) { hasAppSample = snapshot != nil }
        if applications != rates { applications = rates }
    }

    func observeSockets(_ snapshot: VPSSocketSnapshot?, addresses: [String: Set<String>]) {
        var next: [String: [UInt16: VPSActivity]] = [:]
        if let snapshot {
            let activity = snapshot.activity(since: lastSockets)
            for (id, hosts) in addresses where !hosts.isEmpty {
                var ports: [UInt16: VPSActivity] = [:]
                for (peer, direction) in activity where hosts.contains(peer.address) {
                    ports[peer.port, default: .connected].formUnion(direction)
                }
                next[id] = ports
            }
        } else if lastSockets != nil {
            next = connections.mapValues { $0.mapValues { _ in .connected } }
        }
        lastSockets = snapshot
        if hasSocketSample != (snapshot != nil) { hasSocketSample = snapshot != nil }
        if connections != next { connections = next }
    }
}

@MainActor final class VPSStore: ObservableObject {
    let traffic = VPSLiveTraffic()
    var vpn = VPNPreferences() {
        didSet { if pageVisible && vpn != oldValue { restartMonitor() } }
    }
    private var pageVisible = false
    private var monitor: Task<Void, Never>?
    private struct Saved: Codable {
        var servers: [VPSEndpoint] = []
        // Kept until existing diagnostic records have been migrated successfully.
        var history: [String: [VPSSample]] = [:]
        var serverRoutes: [String: [VPSServerRoute]]?

        static func recover(_ original: Any) -> Self {
            let object: Any?
            if let bytes = original as? Data { object = try? JSONSerialization.jsonObject(with: bytes) }
            else { object = original }
            guard let fields = object as? [String: Any] else { return Self() }
            let decoder = JSONDecoder()
            func entries<T: Decodable>(_ field: Any?, as type: T.Type) -> [T] {
                guard let items = field as? [Any] else { return [] }
                return items.compactMap { item in
                    guard let record = item as? [String: Any], JSONSerialization.isValidJSONObject(record),
                          let data = try? JSONSerialization.data(withJSONObject: record) else { return nil }
                    return try? decoder.decode(type, from: data)
                }
            }
            return Self(servers: entries(fields["servers"], as: VPSEndpoint.self),
                        history: (fields["history"] as? [String: Any])?.mapValues {
                            ($0 as? [Any] ?? []).compactMap(VPSHistoryFile.recoverSample)
                        } ?? [:],
                        serverRoutes: (fields["serverRoutes"] as? [String: Any])?.mapValues { entries($0, as: VPSServerRoute.self) })
        }
    }

    @Published private var saved: Saved
    @Published private(set) var testing: String? {
        didSet { if (oldValue == nil) != (testing == nil) { restartMonitor() } }
    }
    @Published private(set) var history: VPSHistoryFile.History = [:]
    @Published private(set) var currentPing: VPSPing?
    @Published private(set) var currentRoutes: VPSRoutePlan?
    @Published private(set) var flow: VPSTransferFlow?
    private let defaults: UserDefaults
    private let logURL: URL
    private let key = "network.vps.v1"
    private var damagedPreferences: Any?
    var servers: [VPSEndpoint] { saved.servers }

    var overviewServer: VPSEndpoint? {
        if let testing { return servers.first { $0.id == testing } }
        return servers.max { (history[$0.id]?.first?.id ?? .distantPast) < (history[$1.id]?.first?.id ?? .distantPast) }
    }

    init(defaults: UserDefaults = .standard, logURL: URL? = nil) {
        self.defaults = defaults
        self.logURL = logURL ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/Concertino/VPS-tests.json")
        if let original = defaults.object(forKey: key) {
            if let data = original as? Data, let decoded = try? JSONDecoder().decode(Saved.self, from: data) {
                saved = decoded
            } else {
                saved = Saved.recover(original)
                damagedPreferences = original
            }
            var seen = Set<String>()
            let unique = saved.servers.filter { seen.insert($0.id).inserted }
            if unique.count != saved.servers.count {
                saved.servers = unique
                damagedPreferences = original
            }
        } else { saved = Saved() }
        if !saved.history.isEmpty {
            let legacy = saved.history
            if updateLog({ log in
                for (id, runs) in legacy {
                    log[id] = Self.recent((log[id] ?? []) + runs)
                }
            }) {
                saved.history = [:]
                persist()
            }
        }
        let log = (try? readLog()) ?? [:]
        for server in saved.servers { history[server.id] = recentTests(for: server, in: log) }
    }

    private func readLog() throws -> [String: [VPSSample]] {
        try VPSHistoryFile.read(at: logURL)
    }

    private static func comparable(_ run: VPSSample) -> Bool {
        run.testTarget == nil || run.testTarget == VPSTestTarget.host
    }

    private static func recent(_ runs: [VPSSample]) -> [VPSSample] {
        var seen = Set<Date>()
        // Don't let an obsolete target evict a comparable test when merging
        // the log with preferences. Retain older targets in any spare slots.
        let ranked = runs.sorted { lhs, rhs in
            if comparable(lhs) != comparable(rhs) { return comparable(lhs) }
            return lhs.id > rhs.id
        }
        return Array(ranked.filter { seen.insert($0.id).inserted }.prefix(5))
    }

    private func recentTests(for server: VPSEndpoint, in log: VPSHistoryFile.History) -> [VPSSample] {
        let runs = (log[server.id] ?? []) + (saved.history[server.id] ?? [])
        return Self.recent(runs).filter(Self.comparable)
    }

    private func record(_ sample: VPSSample, for server: VPSEndpoint) {
        let id = server.id
        // A prior run may have fallen back to preferences while the log was locked.
        let pending = [sample] + (saved.history[id] ?? [])
        var combined: [VPSSample] = []
        if updateLog({ log in
            combined = Self.recent(pending + (log[id] ?? []))
            log[id] = combined
        }) {
            if saved.history.removeValue(forKey: id) != nil { persist() }
            history[id] = recentTests(for: server, in: [id: combined])
        } else {
            saved.history[id] = Self.recent(pending)
            history[id] = recentTests(for: server, in: history)
            persist()
        }
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(saved) else { return }
        if let damagedPreferences {
            // Preserve the original in the same preferences domain, including when the log directory is offline.
            defaults.set(damagedPreferences, forKey: key + ".damaged-" + UUID().uuidString)
            self.damagedPreferences = nil
        }
        defaults.set(data, forKey: key)
    }

    func setPageVisible(_ visible: Bool) {
        guard pageVisible != visible else { return }
        pageVisible = visible
        restartMonitor()
    }

    struct ActiveVPNNode: Identifiable {
        let name: String
        let apps: [VPSApplicationRate]
        var download: Double { apps.reduce(0) { $0 + $1.rate.download } }
        var upload: Double { apps.reduce(0) { $0 + $1.rate.upload } }
        var id: String { name }
    }

    struct RouteLookup: Equatable, Sendable {
        let server: VPSEndpoint
        let source: VPSRouteSource
    }

    var routeLookups: [RouteLookup] {
        servers.compactMap { server in
            traffic.source(for: server).map { RouteLookup(server: server, source: $0) }
        }
    }

    // A lazy grid may never instantiate offscreen panels. Resolve their routes
    // too, without blocking traffic sampling or starting a process per server at once.
    func resolveRoutes(_ lookups: [RouteLookup], using routeProbe: VPSRouteProbe? = nil) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            var retry = false
            for (index, lookup) in lookups.enumerated() {
                if index >= 3, await group.next() == true { retry = true }
                guard !Task.isCancelled else { break }
                group.addTask {
                    await self.configuredRoutes(lookup.server, source: lookup.source, using: routeProbe).needsRetry
                }
            }
            for await needsRetry in group where needsRetry { retry = true }
            return retry
        }
    }

    func activeVPNNodes(in applications: [String: [String: VPSByteRate]]?) -> [ActiveVPNNode] {
        guard let applications, !applications.isEmpty else { return [] }
        var vpsRouteNames: Set<String> = []
        for server in servers {
            guard let plan = cachedRoutes(for: server, source: traffic.source(for: server)) else { return [] }
            if case .proxy(let routes, _) = plan {
                for route in routes { vpsRouteNames.insert(route.name) }
            }
        }
        return Self.proxyNodes(in: applications, excluding: vpsRouteNames)
    }

    static func proxyNodes(in applications: [String: [String: VPSByteRate]],
                           excluding vpsRouteNames: Set<String> = []) -> [ActiveVPNNode] {
        applications.compactMap { name, appMap -> ActiveVPNNode? in
            guard !vpsRouteNames.contains(name), !appMap.isEmpty else { return nil }
            let apps = appMap.map { VPSApplicationRate(bundlePath: $0.key, rate: $0.value) }
                .sorted { lhs, rhs in
                    let l = lhs.rate.download + lhs.rate.upload
                    let r = rhs.rate.download + rhs.rate.upload
                    return l == r ? lhs.bundlePath < rhs.bundlePath : l > r
                }
            return ActiveVPNNode(name: name, apps: apps)
        }
        .sorted { lhs, rhs in
            let l = lhs.download + lhs.upload
            let r = rhs.download + rhs.upload
            return l == r ? lhs.name < rhs.name : l > r
        }
    }

    private func restartMonitor() {
        monitor?.cancel()
        traffic.resetApplications()
        traffic.resetConnections()
        if testing == nil || !pageVisible { traffic.updateHosts([:]) }
        guard pageVisible, testing == nil else { monitor = nil; return }
        monitor = Task { await sampleTraffic(servers) }
    }

    private func sampleTraffic(_ servers: [VPSEndpoint]) async {
        let probe = probe
        var addresses: [String: Set<String>] = [:]
        var resolveAfter = Date.distantPast
        while !Task.isCancelled {
            if Date() >= resolveAfter {
                let lastAddresses = addresses
                let resolved = await withTaskGroup(of: (String, String, Set<String>).self) { group in
                    for server in servers {
                        group.addTask {
                            let peer = await VPSDiagnostics.livePeer(for: server)
                            return (server.id, peer.host, peer.addresses)
                        }
                    }
                    var hosts: [String: String] = [:], peers: [String: Set<String>] = [:]
                    for await (id, host, ips) in group {
                        hosts[id] = host
                        peers[id] = ips
                    }
                    return (hosts, peers)
                }
                guard !Task.isCancelled else { return }
                traffic.updateHosts(resolved.0)
                addresses = resolved.1
                if addresses != lastAddresses { traffic.resetConnections() }
                resolveAfter = Date().addingTimeInterval(60)
            }
            let peers = Set(addresses.values.joined())
            let revision = await VPSDiagnostics.routeProfileRevision(probe, after: traffic.profileRevision)
            guard !Task.isCancelled else { return }
            traffic.updateProfile(revision)
            let snapshot: VPSSocketSnapshot? = peers.isEmpty ? nil : await VPSDiagnostics.connections(to: peers)
            guard !Task.isCancelled else { return }
            // A custom controller can reuse a Verge route name for a different server.
            // Only attribute app traffic to VPS routes from their own profile.
            let apps = vpn.source == .automatic
                ? await vpn.applications(sockets: snapshot, controller: revision.controllerSocket) : nil
            guard !Task.isCancelled else { return }
            traffic.observeSockets(snapshot, addresses: addresses)
            traffic.observeApplications(apps)
            traffic.expireAfterMissedPolls()
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
        }
    }

    @discardableResult private func updateLog(_ edit: (inout [String: [VPSSample]]) -> Void) -> Bool {
        do {
            try VPSHistoryFile.update(at: logURL) { log in edit(&log); return true }
            return true
        } catch { return false }
    }

    func save(_ server: VPSEndpoint, replacing old: VPSEndpoint? = nil) -> Bool {
        guard !saved.servers.contains(where: { $0.id == server.id && $0.id != old?.id }) else { return false }
        if let old {
            guard testing != old.id, let index = saved.servers.firstIndex(of: old) else { return false }
            saved.servers[index] = server
            if old.id != server.id {
                routePlanCache[old.id] = nil
                saved.serverRoutes?[old.id] = nil
                history[old.id] = nil
                history[server.id] = recentTests(for: server, in: (try? readLog()) ?? [:])
            }
        } else {
            saved.servers.append(server)
            history[server.id] = recentTests(for: server, in: (try? readLog()) ?? [:])
        }
        persist()
        restartMonitor()
        return true
    }

    @discardableResult func remove(_ server: VPSEndpoint, includingHistory: Bool = true) -> Bool {
        guard testing != server.id else { return false }
        if includingHistory {
            do {
                try VPSHistoryFile.update(at: logURL) { $0.removeValue(forKey: server.id) != nil }
            } catch { return false }
            saved.history[server.id] = nil
        }
        saved.servers.removeAll { $0.id == server.id }
        routePlanCache[server.id] = nil
        history[server.id] = nil
        saved.serverRoutes?[server.id] = nil
        persist()
        restartMonitor()
        return true
    }

    private static let clashVergeApp: URL = {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: "io.github.clash-verge-rev.clash-verge-rev")
            ?? URL(fileURLWithPath: "/Applications/Clash Verge.app")
    }()
    @Published private var routePlanCache: [String: (source: VPSRouteSource, plan: VPSRoutePlan)] = [:]

    private var probe: VPSRouteProbe { Self.vergeProbe }

    static var vergeProbe: VPSRouteProbe {
        let resources = AppResources.bundle
        let script = (resources.resourceURL ?? resources.bundleURL).appendingPathComponent("Probe/vps_routes.rb")
        let profile = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/io.github.clash-verge-rev.clash-verge-rev/clash-verge.yaml")
        return VPSRouteProbe(script: script, engine: Self.clashVergeApp.appendingPathComponent("Contents/MacOS/verge-mihomo"), profile: profile)
    }

    func cachedRoutes(for server: VPSEndpoint, source: VPSRouteSource?) -> VPSRoutePlan? {
        guard let cached = routePlanCache[server.id], cached.source == source else { return nil }
        return cached.plan
    }

    func configuredRoutes(_ server: VPSEndpoint, source: VPSRouteSource, using routeProbe: VPSRouteProbe? = nil) async -> VPSRoutePlan {
        if let cached = cachedRoutes(for: server, source: source), !cached.needsRetry { return cached }
        let plan = await VPSDiagnostics.routePlan(host: source.host, probe: routeProbe ?? probe)
        guard !Task.isCancelled, traffic.source(for: server) == source else { return plan }
        routePlanCache[server.id] = (source, plan)
        return plan
    }

    func importedRoutes(_ server: VPSEndpoint, supplementing plan: VPSRoutePlan?) -> [VPSServerRoute] {
        let imported = saved.serverRoutes?[server.id] ?? []
        guard case .proxy(let routes, _) = plan else { return imported }
        let configuredPorts = Set(routes.map(\.port))
        return imported.filter { !configuredPorts.contains($0.port) }
    }

    enum TestScope { case all, server(VPSEndpoint) }

    @discardableResult
    func refresh(_ scope: TestScope, using measure: (@MainActor (VPSEndpoint) async -> VPSSample)? = nil) -> Task<Void, Never>? {
        guard testing == nil else { return nil }
        let queue: [VPSEndpoint]
        switch scope {
        case .all: queue = servers
        case .server(let selected): queue = servers.filter { $0.id == selected.id }
        }
        guard let first = queue.first else { return nil }
        testing = first.id
        return Task {
            defer { flow = nil; currentPing = nil; currentRoutes = nil; testing = nil }
            for target in queue {
                guard !Task.isCancelled else { break }
                guard let server = servers.first(where: { $0.id == target.id }) else { continue }
                currentPing = nil
                currentRoutes = nil
                testing = server.id
                let sample = await (measure ?? runProbe)(server)
                if !Task.isCancelled { record(sample, for: server) }
            }
        }
    }

    private func runProbe(_ server: VPSEndpoint) async -> VPSSample {
        let (events, updates) = AsyncStream<VPSTransferFlow?>.makeStream()
        let activity = Task {
            for await event in events { flow = event }
        }
        let sample = await VPSDiagnostics.test(server, probe: probe, onRoutes: { plan in
            await MainActor.run { self.currentRoutes = plan }
        }, onFlow: { updates.yield($0) }) { ping in
            await MainActor.run { self.currentPing = ping }
        }
        updates.finish()
        await activity.value
        flow = nil
        return sample
    }
}
