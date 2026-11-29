import AppKit
import Combine
import ConcertinoCore

@MainActor final class VPSLiveTraffic: ObservableObject {
    @Published fileprivate(set) var connections: [String: [UInt16: VPSActivity]] = [:]
    @Published fileprivate(set) var speed: VPSRouteSpeed?
}

@MainActor final class VPSStore: ObservableObject {
    enum Observer { case menu, page }
    let traffic = VPSLiveTraffic()
    private var observers: Set<Observer> = []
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
        guard FileManager.default.fileExists(atPath: logURL.path) else { return [:] }
        return try JSONDecoder().decode([String: [VPSSample]].self, from: Data(contentsOf: logURL))
    }

    private func latest(for server: VPSEndpoint, in log: [String: [VPSSample]]) -> VPSSample? {
        let runs = (log[server.id] ?? []) + (saved.history[server.id] ?? [])
        return runs.filter { ($0.testTarget ?? VPSTestTarget.standard.address) == server.testTarget.address }
            .max { $0.id < $1.id }
    }

    private func persist() { defaults.set(try? JSONEncoder().encode(saved), forKey: key) }

    func watch(_ observer: Observer, visible: Bool) {
        let wasEmpty = observers.isEmpty
        if visible { observers.insert(observer) } else { observers.remove(observer) }
        if wasEmpty != observers.isEmpty { restartMonitor() }
    }

    private func restartMonitor() {
        monitor?.cancel()
        if !traffic.connections.isEmpty { traffic.connections = [:] }
        if traffic.speed != nil { traffic.speed = nil }
        guard !observers.isEmpty, !servers.isEmpty else { monitor = nil; return }
        monitor = Task { await sampleTraffic(servers) }
    }

    private func sampleTraffic(_ servers: [VPSEndpoint]) async {
        var previous: VPSSocketSnapshot?
        var addresses: [String: Set<String>] = [:]
        var routes: [VPSPeer: Set<VPSRoutePort>] = [:]
        var resolveAfter = Date.distantPast
        while !Task.isCancelled {
            if Date() >= resolveAfter {
                let lastAddresses = addresses
                routes.removeAll()
                for server in servers {
                    let hosts = await VPSDiagnostics.peerAddresses(for: server)
                    guard !Task.isCancelled else { return }
                    addresses[server.id] = hosts
                    var ports = importedRoutes(server).map { VPSRoutePort(serverID: server.id, kind: $0.kind.title, port: $0.port) }
                    if case .proxy(let paths) = await configuredRoutes(server) {
                        ports += paths.map { VPSRoutePort(serverID: server.id, kind: $0.kind, port: $0.port) }
                    }
                    for host in hosts {
                        for port in ports { routes[VPSPeer(address: host, port: port.port), default: []].insert(port) }
                    }
                }
                if addresses != lastAddresses { previous = nil }
                resolveAfter = Date().addingTimeInterval(60)
            }
            let peers = Set(addresses.values.joined())
            let snapshot = peers.isEmpty ? nil : await VPSDiagnostics.connections(to: peers)
            guard !Task.isCancelled else { return }
            let rates = snapshot?.rates(since: previous)
            var connections: [String: [UInt16: VPSActivity]] = [:]
            if let rates {
                for (id, hosts) in addresses where !hosts.isEmpty {
                    var ports: [UInt16: VPSActivity] = [:]
                    for (peer, rate) in rates where hosts.contains(peer.address) {
                        ports[peer.port, default: .connected].formUnion(rate.activity)
                    }
                    connections[id] = ports
                }
            }
            let speed = previous != nil && testing == nil ? rates.flatMap { VPSRouteSpeed.current(rates: $0, routes: routes) } : nil
            if traffic.connections != connections { traffic.connections = connections }
            if traffic.speed != speed { traffic.speed = speed }
            previous = snapshot
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
        }
    }

    @discardableResult private func updateLog(_ edit: (inout [String: [VPSSample]]) -> Void) -> Bool {
        do {
            let fm = FileManager.default
            var log = try readLog()
            edit(&log)
            try fm.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(log).write(to: logURL, options: .atomic)
            return true
        } catch { return false }
    }

    func save(_ server: VPSEndpoint, replacing old: VPSEndpoint? = nil) -> Bool {
        guard !saved.servers.contains(where: { $0.id == server.id && $0.id != old?.id }) else { return false }
        if let old {
            guard testing != old.id, let index = saved.servers.firstIndex(of: old) else { return false }
            saved.servers[index] = server
            if old.id != server.id { saved.serverRoutes?[old.id] = nil }
            if old.id != server.id || old.testTarget != server.testTarget {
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

    func remove(_ server: VPSEndpoint) {
        guard testing != server.id else { return }
        saved.servers.removeAll { $0.id == server.id }
        samples[server.id] = nil
        saved.serverRoutes?[server.id] = nil
        saved.history[server.id] = nil
        updateLog { $0[server.id] = nil }
        persist()
        restartMonitor()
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

    func importedRoutes(_ server: VPSEndpoint) -> [VPSServerRoute] { saved.serverRoutes?[server.id] ?? [] }

    func readServerRoutes(_ server: VPSEndpoint) async -> String? {
        let script = probe.script.deletingLastPathComponent().appendingPathComponent("vps_inbounds.py")
        let rows: [VPSServerRoute]
        do {
            rows = try await VPSDiagnostics.serverRoutes(for: server, script: script)
        } catch VPSServerReadError.hostKey {
            return "Verify this server’s SSH host key in Terminal, then try again."
        } catch VPSServerReadError.ssh {
            return "SSH unavailable. Verify this server is trusted and your SSH key can sign in."
        } catch VPSServerReadError.python {
            return "Reading server routes requires Python 3 on the VPS."
        } catch {
            return "Could not read a supported proxy configuration on the VPS."
        }
        guard !Task.isCancelled, servers.contains(server) else { return nil }
        var routes = saved.serverRoutes ?? [:]
        routes[server.id] = rows
        saved.serverRoutes = routes
        persist()
        restartMonitor()
        return rows.isEmpty ? "No AnyTLS or VLESS routes found in the supported server configurations." : "Server routes updated."
    }

    func refresh() {
        guard testing == nil, let first = servers.first else { return }
        let queue = servers
        let probe = probe
        currentPing = nil
        testing = first.id
        Task {
            defer { flow = nil; currentPing = nil; currentRoutes = nil; testing = nil }
            for server in queue where servers.contains(server) {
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
