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
    lazy var network = NetworkProxy(
        script: Self.routeScript.deletingLastPathComponent().appendingPathComponent("mihomo_profile.rb")
    ) { [weak self] running in
        guard let self else { return }
        self.managed = running
        self.routePlanCache.removeAll()
        if self.pageVisible { self.restartMonitor() }
    }
    @Published private(set) var managed = false
    var vpn = VPNPreferences() {
        didSet {
            if pageVisible && vpn != oldValue { restartMonitor() }
        }
    }
    typealias PeerLookup = @Sendable (VPSEndpoint) async -> (host: String, addresses: Set<String>)
    private let peerLookup: PeerLookup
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

    init(defaults: UserDefaults = .standard, logURL: URL? = nil,
         peerLookup: @escaping PeerLookup = { await VPSDiagnostics.livePeer(for: $0) }) {
        self.peerLookup = peerLookup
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

    struct RouteLookup: Equatable, Sendable {
        let server: VPSEndpoint
        let source: VPSRouteSource
    }

    var routeLookups: [RouteLookup] {
        servers.compactMap { server in
            traffic.source(for: server).map { RouteLookup(server: server, source: $0) }
        }
    }

    // Bound concurrent route lookups independently of connection sampling.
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

    // DNS changes independently of the proxy's connection samples. A new set
    // invalidates any in-flight read, even when an edited host resolves to the same IP.
    struct LiveTargets {
        let id = UUID()
        let addresses: [String: Set<String>]
        let peers: Set<String>

        init(addresses: [String: Set<String>]) {
            self.addresses = addresses
            peers = Set(addresses.values.joined())
        }
    }

    @Published private(set) var liveTargets: LiveTargets?

    private func restartMonitor() {
        monitor?.cancel()
        if liveTargets != nil { liveTargets = nil }
        traffic.resetApplications()
        traffic.resetConnections()
        if testing == nil || !pageVisible { traffic.updateHosts([:]) }
        guard pageVisible, !servers.isEmpty, testing == nil else { monitor = nil; return }
        monitor = Task { await resolvePeers(servers) }
    }

    private func resolvePeers(_ servers: [VPSEndpoint]) async {
        let lookup = peerLookup
        while !Task.isCancelled {
            let (hosts, addresses) = await withTaskGroup(of: (String, String, Set<String>).self) { group in
                for server in servers {
                    group.addTask {
                        let peer = await lookup(server)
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
            if hosts != traffic.effectiveHosts || addresses != liveTargets?.addresses {
                traffic.updateHosts(hosts)
                traffic.resetConnections()
                liveTargets = LiveTargets(addresses: addresses)
            }
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
        }
    }

    func observe(_ targets: LiveTargets, profile: VPSRouteProfileRevision,
                 sockets: VPSSocketSnapshot?, applications: VPSApplicationSnapshot?) {
        guard targets.id == liveTargets?.id else { return }
        traffic.updateProfile(profile)
        traffic.observeSockets(targets.peers.isEmpty ? nil : sockets, addresses: targets.addresses)
        // A custom controller may reuse a route name. The Connections sheet's
        // destination details must not become the next traffic baseline either.
        let ownProfile = vpn.source == .automatic && managed && applications?.details == nil
        traffic.observeApplications(ownProfile ? applications : nil)
        traffic.expireAfterMissedPolls()
    }

    @discardableResult private func updateLog(_ edit: (inout [String: [VPSSample]]) -> Void) -> Bool {
        do {
            try VPSHistoryFile.update(at: logURL) { log in edit(&log); return true }
            return true
        } catch { return false }
    }

    func canModify(_ server: VPSEndpoint) -> Bool {
        testing != server.id && servers.contains(server)
    }

    func canSave(_ server: VPSEndpoint, replacing old: VPSEndpoint?) -> Bool {
        if let old, !canModify(old) { return false }
        return !servers.contains { $0.id == server.id && $0.id != old?.id }
    }

    func save(_ server: VPSEndpoint, replacing old: VPSEndpoint? = nil) -> Bool {
        guard canSave(server, replacing: old) else { return false }
        if let old {
            guard let index = saved.servers.firstIndex(of: old) else { return false }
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
        guard canModify(server) else { return false }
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

    @Published private var routePlanCache: [String: (source: VPSRouteSource, plan: VPSRoutePlan)] = [:]

    private static var routeScript: URL {
        let resources = AppResources.bundle
        return (resources.resourceURL ?? resources.bundleURL).appendingPathComponent("Probe/vps_routes.rb")
    }

    var probe: VPSRouteProbe {
        VPSRouteProbe(script: Self.routeScript, engine: MihomoFiles.shared.binary, profile: MihomoFiles.shared.config)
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

    @discardableResult
    func refresh(_ server: VPSEndpoint, using measure: (@MainActor (VPSEndpoint) async -> VPSSample)? = nil) -> Task<Void, Never>? {
        guard testing == nil, servers.contains(server) else { return nil }
        testing = server.id
        return Task {
            defer { flow = nil; currentPing = nil; currentRoutes = nil; testing = nil }
            guard !Task.isCancelled else { return }
            let sample = await (measure ?? runProbe)(server)
            if !Task.isCancelled { record(sample, for: server) }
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
