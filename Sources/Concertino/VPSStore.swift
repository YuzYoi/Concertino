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
        } catch CocoaError.fileReadNoSuchFile { return [:] }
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

    private func restartMonitor() {
        monitor?.cancel()
        if traffic.applications != nil { traffic.applications = nil }
        if !traffic.connections.isEmpty { traffic.connections = [:] }
        guard pageVisible, testing == nil, !servers.isEmpty else { monitor = nil; return }
        monitor = Task { await sampleTraffic(servers) }
    }

    private func sampleTraffic(_ servers: [VPSEndpoint]) async {
        var previousApps: VPSApplicationSnapshot?
        let probe = probe
        var previous: VPSSocketSnapshot?
        var addresses: [String: Set<String>] = [:]
        var resolveAfter = Date.distantPast
        while !Task.isCancelled {
            if Date() >= resolveAfter {
                let lastAddresses = addresses
                for server in servers {
                    let hosts = await VPSDiagnostics.peerAddresses(for: server)
                    guard !Task.isCancelled else { return }
                    addresses[server.id] = hosts
                }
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
            }
            let snapshot = await VPSDiagnostics.connections(to: peers)
            guard !Task.isCancelled else { return }
            let apps = await VPSDiagnostics.applicationConnections(sockets: snapshot)
            guard !Task.isCancelled else { return }
            let rates = apps?.rates(since: previousApps)
            if traffic.applications != rates { traffic.applications = rates }
            previousApps = apps
            guard !Task.isCancelled else { return }
            var connections: [String: [UInt16: VPSActivity]] = [:]
            if let activity = snapshot?.activity(since: previous) {
                for (id, hosts) in addresses where !hosts.isEmpty {
                    var ports: [UInt16: VPSActivity] = [:]
                    for (peer, direction) in activity where hosts.contains(peer.address) {
                        ports[peer.port, default: .connected].formUnion(direction)
                    }
                    connections[id] = ports
                }
            }
            if traffic.connections != connections { traffic.connections = connections }
            previous = snapshot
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

    private var probe: VPSRouteProbe {
        let resources = Bundle.main.bundleURL.pathExtension == "app" ? Bundle.main : Bundle.module
        let script = (resources.resourceURL ?? resources.bundleURL).appendingPathComponent("Probe/vps_routes.rb")
        let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "io.github.clash-verge-rev.clash-verge-rev")
            ?? URL(fileURLWithPath: "/Applications/Clash Verge.app")
        let profile = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/io.github.clash-verge-rev.clash-verge-rev/clash-verge.yaml")
        return VPSRouteProbe(script: script, engine: app.appendingPathComponent("Contents/MacOS/verge-mihomo"), profile: profile)
    }

    func configuredRoutes(_ server: VPSEndpoint) async -> VPSRoutePlan {
        await VPSDiagnostics.routes(server, probe: probe)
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
