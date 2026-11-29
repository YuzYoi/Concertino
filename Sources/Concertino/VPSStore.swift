import AppKit
import Combine
import ConcertinoCore

@MainActor final class VPSStore: ObservableObject {
    private struct Saved: Codable {
        var servers: [VPSEndpoint] = []
        // Kept until existing diagnostic records have been migrated successfully.
        var history: [String: [VPSSample]] = [:]
    }

    @Published private var saved: Saved
    @Published private(set) var testing: String?
    @Published private(set) var samples: [String: VPSSample] = [:]
    @Published private(set) var losses: [String: Double] = [:]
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
    }

    private func persist() { defaults.set(try? JSONEncoder().encode(saved), forKey: key) }

    @discardableResult private func updateLog(_ edit: (inout [String: [VPSSample]]) -> Void) -> Bool {
        do {
            let fm = FileManager.default
            var log = fm.fileExists(atPath: logURL.path)
                ? try JSONDecoder().decode([String: [VPSSample]].self, from: Data(contentsOf: logURL)) : [:]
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
            if old.id != server.id {
                samples[old.id] = nil
                losses[old.id] = nil
            }
        } else {
            saved.servers.append(server)
        }
        persist()
        return true
    }

    func remove(_ server: VPSEndpoint) {
        guard testing != server.id else { return }
        saved.servers.removeAll { $0.id == server.id }
        samples[server.id] = nil
        losses[server.id] = nil
        saved.history[server.id] = nil
        updateLog { $0[server.id] = nil }
        persist()
    }

    private var probe: VPSRouteProbe? {
        let script = Bundle.main.url(forResource: "vps_routes", withExtension: "rb", subdirectory: "Probe")
            ?? Bundle.module.url(forResource: "vps_routes", withExtension: "rb", subdirectory: "Probe")
        guard let script else { return nil }
        let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "io.github.clash-verge-rev.clash-verge-rev")
            ?? URL(fileURLWithPath: "/Applications/Clash Verge.app")
        let profile = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/io.github.clash-verge-rev.clash-verge-rev/clash-verge.yaml")
        return VPSRouteProbe(script: script, engine: app.appendingPathComponent("Contents/MacOS/verge-mihomo"), profile: profile)
    }

    func configuredRoutes(_ server: VPSEndpoint) async -> [VPSRouteReading] {
        await VPSDiagnostics.routes(server, probe: probe)
    }

    func beginVisit() {
        guard testing == nil else { return }
        samples = [:]
        losses = [:]
    }

    func refresh() {
        guard testing == nil, let first = servers.first else { return }
        let queue = servers
        let probe = probe
        beginVisit()
        testing = first.id
        Task {
            defer { testing = nil }
            for server in queue where servers.contains(server) {
                testing = server.id
                let sample = await VPSDiagnostics.test(server, probe: probe) { loss in
                    await MainActor.run { self.losses[server.id] = loss }
                }
                samples[server.id] = sample
                if !updateLog({ log in log[server.id] = Array(([sample] + (log[server.id] ?? [])).prefix(5)) }) {
                    saved.history[server.id] = Array(([sample] + (saved.history[server.id] ?? [])).prefix(5))
                    persist()
                }
            }
        }
    }
}
