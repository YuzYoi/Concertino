import AppKit
import Combine
import ConcertinoCore

@MainActor final class VPSLiveTraffic: ObservableObject {
    @Published fileprivate(set) var applications: [String: [String: VPSByteRate]]?
    @Published fileprivate(set) var profileRevision: VPSRouteProfileRevision?
    @Published fileprivate(set) var connections: [String: [UInt16: VPSActivity]] = [:]
}

@MainActor final class VPSStore: ObservableObject {
    let traffic = VPSLiveTraffic()
    private var pageVisible = false
    private var monitor: Task<Void, Never>?
    private struct Saved: Codable {
        var servers: [VPSEndpoint] = []
        // Kept until existing diagnostic records have been migrated successfully.
        var history: [String: [VPSSample]] = [:]
        var serverRoutes: [String: [VPSServerRoute]]?
    }

    @Published private var saved: Saved
    @Published private(set) var testing: String? {
        didSet { if (oldValue == nil) != (testing == nil) { restartMonitor() } }
    }
    @Published private(set) var samples: [String: VPSSample] = [:]
    @Published private(set) var currentPing: VPSPing?
    @Published private(set) var currentRoutes: VPSRoutePlan?
    @Published private(set) var flow: VPSTransferFlow?
    private let defaults: UserDefaults
    private let logURL: URL
    private let key = "network.vps.v1"
    var servers: [VPSEndpoint] { saved.servers }

    init(defaults: UserDefaults = .standard, logURL: URL? = nil) {
        self.defaults = defaults
        self.logURL = logURL ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/Concertino/VPS-tests.json")
        saved = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
        if !saved.history.isEmpty {
            let legacy = saved.history
            if updateLog({ log in
                for (id, runs) in legacy {
                    let current = log[id] ?? []
                    let ids = Set(current.map(\.id))
                    log[id] = Array((current + runs.filter { !ids.contains($0.id) }).sorted { $0.id > $1.id }.prefix(5))
                }
            }) {
                saved.history = [:]
                persist()
            }
        }
        let log = (try? readLog()) ?? [:]
        for server in saved.servers { samples[server.id] = latest(for: server, in: log) }
    }

    private func readLog() throws -> [String: [VPSSample]] {
        do {
            return try JSONDecoder().decode([String: [VPSSample]].self, from: Data(contentsOf: logURL))
        } catch CocoaError.fileReadNoSuchFile {
            return [:]
        } catch is DecodingError {
            return [:]
        }
    }

    private func latest(for server: VPSEndpoint, in log: [String: [VPSSample]]) -> VPSSample? {
        let runs = (log[server.id] ?? []) + (saved.history[server.id] ?? [])
        return runs.filter { $0.testTarget == nil || $0.testTarget == VPSTestTarget.host }
            .max { $0.id < $1.id }
    }

    private func persist() { defaults.set(try? JSONEncoder().encode(saved), forKey: key) }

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

    func activeVPNNodes(in applications: [String: [String: VPSByteRate]]?, revision: VPSRouteProfileRevision?) -> [ActiveVPNNode] {
        guard let applications, !applications.isEmpty else { return [] }
        var vpsRouteNames: Set<String> = []
        for server in servers {
            if case .proxy(let routes) = cachedRoutes(for: server, revision: revision) {
                for route in routes { vpsRouteNames.insert(route.name) }
            }
            for route in importedRoutes(server, supplementing: nil) {
                vpsRouteNames.insert(route.name)
            }
        }
        return applications.compactMap { name, appMap -> ActiveVPNNode? in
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
        if traffic.applications != nil { traffic.applications = nil }
        if !traffic.connections.isEmpty { traffic.connections = [:] }
        guard pageVisible, testing == nil else { monitor = nil; return }
        monitor = Task { await sampleTraffic(servers) }
    }

    private func sampleTraffic(_ servers: [VPSEndpoint]) async {
        var previousApps: VPSApplicationSnapshot?
        var missedAppPolls = 0
        let probe = probe
        var previous: VPSSocketSnapshot?
        var missedSocketPolls = 0
        var addresses: [String: Set<String>] = [:]
        var resolveAfter = Date.distantPast
        while !Task.isCancelled {
            if Date() >= resolveAfter {
                let lastAddresses = addresses
                let resolved = await withTaskGroup(of: (String, Set<String>).self) { group in
                    for server in servers {
                        group.addTask { (server.id, await VPSDiagnostics.peerAddresses(for: server)) }
                    }
                    var next: [String: Set<String>] = [:]
                    for await (id, hosts) in group { next[id] = hosts }
                    return next
                }
                guard !Task.isCancelled else { return }
                addresses = resolved
                if addresses != lastAddresses { previous = nil }
                resolveAfter = Date().addingTimeInterval(60)
            }
            let peers = Set(addresses.values.joined())
            let revision = await VPSDiagnostics.routeProfileRevision(probe, after: traffic.profileRevision)
            guard !Task.isCancelled else { return }
            if traffic.profileRevision != revision {
                traffic.applications = nil
                traffic.profileRevision = revision
                previousApps = nil
                missedAppPolls = 0
            }
            let snapshot: VPSSocketSnapshot? = peers.isEmpty ? nil : await VPSDiagnostics.connections(to: peers)
            guard !Task.isCancelled else { return }
            let apps = await VPSDiagnostics.applicationConnections(sockets: snapshot)
            guard !Task.isCancelled else { return }
            if let apps {
                missedAppPolls = 0
                let rates = apps.rates(since: previousApps)
                if traffic.applications != rates { traffic.applications = rates }
                previousApps = apps
            } else {
                missedAppPolls += 1
                if missedAppPolls >= 2 {
                    if traffic.applications != nil { traffic.applications = nil }
                    previousApps = nil
                }
            }
            guard !Task.isCancelled else { return }
            if let snapshot {
                missedSocketPolls = 0
                var connections: [String: [UInt16: VPSActivity]] = [:]
                let activity = snapshot.activity(since: previous)
                for (id, hosts) in addresses where !hosts.isEmpty {
                    var ports: [UInt16: VPSActivity] = [:]
                    for (peer, direction) in activity where hosts.contains(peer.address) {
                        ports[peer.port, default: .connected].formUnion(direction)
                    }
                    connections[id] = ports
                }
                if traffic.connections != connections { traffic.connections = connections }
                previous = snapshot
            } else {
                missedSocketPolls += 1
                if missedSocketPolls >= 2 {
                    if !traffic.connections.isEmpty { traffic.connections = [:] }
                    previous = nil
                }
            }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
        }
    }

    private func writeLog(_ log: [String: [VPSSample]]) throws {
        try FileManager.default.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(log).write(to: logURL, options: .atomic)
    }

    @discardableResult private func updateLog(_ edit: (inout [String: [VPSSample]]) -> Void) -> Bool {
        do {
            var log = try readLog()
            edit(&log)
            try writeLog(log)
            return true
        } catch { return false }
    }

    func save(_ server: VPSEndpoint, replacing old: VPSEndpoint? = nil) -> Bool {
        guard !saved.servers.contains(where: { $0.id == server.id && $0.id != old?.id }) else { return false }
        if let old {
            guard testing != old.id, let index = saved.servers.firstIndex(of: old) else { return false }
            saved.servers[index] = server
            if old.id != server.id {
                saved.serverRoutes?[old.id] = nil
                samples[old.id] = nil
                samples[server.id] = latest(for: server, in: (try? readLog()) ?? [:])
            }
        } else {
            saved.servers.append(server)
            samples[server.id] = latest(for: server, in: (try? readLog()) ?? [:])
        }
        persist()
        restartMonitor()
        return true
    }

    @discardableResult func remove(_ server: VPSEndpoint, includingHistory: Bool = true) -> Bool {
        guard testing != server.id else { return false }
        if includingHistory {
            do {
                var log = try readLog()
                if log.removeValue(forKey: server.id) != nil { try writeLog(log) }
            } catch { return false }
            saved.history[server.id] = nil
        }
        saved.servers.removeAll { $0.id == server.id }
        samples[server.id] = nil
        saved.serverRoutes?[server.id] = nil
        persist()
        restartMonitor()
        return true
    }

    private static let clashVergeApp: URL = {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: "io.github.clash-verge-rev.clash-verge-rev")
            ?? URL(fileURLWithPath: "/Applications/Clash Verge.app")
    }()
    private var routePlanCache: [String: (revision: VPSRouteProfileRevision?, plan: VPSRoutePlan)] = [:]

    private var probe: VPSRouteProbe {
        let resources = AppResources.bundle
        let script = (resources.resourceURL ?? resources.bundleURL).appendingPathComponent("Probe/vps_routes.rb")
        let profile = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/io.github.clash-verge-rev.clash-verge-rev/clash-verge.yaml")
        return VPSRouteProbe(script: script, engine: Self.clashVergeApp.appendingPathComponent("Contents/MacOS/verge-mihomo"), profile: profile)
    }

    func cachedRoutes(for server: VPSEndpoint, revision: VPSRouteProfileRevision?) -> VPSRoutePlan? {
        guard let cached = routePlanCache[server.id] else { return nil }
        if revision == nil || cached.revision == revision { return cached.plan }
        return nil
    }

    func configuredRoutes(_ server: VPSEndpoint, revision: VPSRouteProfileRevision? = nil) async -> VPSRoutePlan {
        if let cached = routePlanCache[server.id], cached.revision == revision, revision != nil {
            return cached.plan
        }
        let plan = await VPSDiagnostics.routes(server, probe: probe)
        if !Task.isCancelled {
            routePlanCache[server.id] = (revision, plan)
        }
        return plan
    }

    func importedRoutes(_ server: VPSEndpoint, supplementing plan: VPSRoutePlan?) -> [VPSServerRoute] {
        let imported = saved.serverRoutes?[server.id] ?? []
        guard case .proxy(let routes) = plan else { return imported }
        let configuredPorts = Set(routes.map(\.port))
        return imported.filter { !configuredPorts.contains($0.port) }
    }

    func refresh() {
        guard testing == nil, let first = servers.first else { return }
        let queue = servers.map(\.id)
        let probe = probe
        currentPing = nil
        testing = first.id
        Task {
            defer { flow = nil; currentPing = nil; currentRoutes = nil; testing = nil }
            for id in queue {
                guard let server = servers.first(where: { $0.id == id }) else { continue }
                currentPing = nil
                currentRoutes = nil
                testing = server.id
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
                samples[server.id] = sample
                if !updateLog({ log in log[server.id] = Array(([sample] + (log[server.id] ?? [])).prefix(5)) }) {
                    saved.history[server.id] = Array(([sample] + (saved.history[server.id] ?? [])).prefix(5))
                    persist()
                }
            }
        }
    }
}
