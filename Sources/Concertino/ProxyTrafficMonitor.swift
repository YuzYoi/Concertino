import ConcertinoCore
import Foundation
import Observation

/// Keep disk I/O ordered, including an opt-out that races a pending checkpoint.
/// The archive has no fields for connections, application names or socket paths.
final class ProxyTrafficFile: Sendable {
    private let files: MihomoFiles
    private let queue = DispatchQueue(label: "Concertino.Traffic", qos: .utility)
    var url: URL { files.root.appendingPathComponent("traffic-v1.plist") }

    init(files: MihomoFiles) { self.files = files }

    func load() -> ProxyTrafficHistory.Archive? {
        queue.sync {
            var info = stat()
            guard lstat(url.path, &info) == 0, (try? files.prepare()) != nil, info.st_mode & S_IFMT == S_IFREG,
                  info.st_uid == getuid(), info.st_size <= 128 * 1024,
                  let data = try? Data(contentsOf: url) else { return nil }
            return try? PropertyListDecoder().decode(ProxyTrafficHistory.Archive.self, from: data)
        }
    }

    func save(_ archive: ProxyTrafficHistory.Archive) {
        queue.async { [self] in
            if archive.isEmpty {
                guard FileManager.default.fileExists(atPath: url.path), (try? files.prepare()) != nil else { return }
                unlink(url.path)
            } else if let data = try? PropertyListEncoder().encode(archive) {
                try? files.write(data, to: url)
            }
        }
    }

    func flush() { queue.sync {} }
}

/// Owned by the controller, independent of the sidebar, selected tab and menu.
/// Only the traffic displays observe the per-second changes.
@MainActor @Observable final class ProxyTrafficMonitor {
    private enum Source: Equatable, Sendable {
        case managed(MihomoController, profile: String?, nodes: [String]?)
        case custom(String)

        var key: String {
            switch self {
            case .managed: "managed"
            case .custom(let path): MihomoFiles.digest(Data(path.utf8))
            }
        }
    }

    private let file: ProxyTrafficFile
    private(set) var history = ProxyTrafficHistory()
    private(set) var saving = false
    var weekly = false
    var route = ProxyTrafficHistory.Route.all
    @ObservationIgnored private var lastScope: String?
    @ObservationIgnored private var scopeStart: Date?
    private(set) var controller: MihomoController?
    @ObservationIgnored private(set) var outbounds: MihomoController.Outbounds?
    private var source: Source?
    @ObservationIgnored private var reader: Task<Void, Never>?
    @ObservationIgnored private var preferences: VPNPreferences?
    @ObservationIgnored private var lastSave = Date.distantPast
    @ObservationIgnored private var initialized = false
    @ObservationIgnored private var streaming = false
    @ObservationIgnored private var streamHasTotals = false

    init(files: MihomoFiles) { file = ProxyTrafficFile(files: files) }
    deinit { reader?.cancel() }

    /// The menu must also use the shared sample while the stream is starting,
    /// reconnecting or falling back to controller-wide counter differences.
    func suppliesMenu(for api: MihomoController) -> Bool {
        if case .managed(let managed, _, _) = source { return managed == api }
        return controller == api
    }

    func configure(workspace: WorkspacePreferences, managed: MihomoController?, profile: String? = nil, nodes: [String]? = nil) {
        let visible = workspace.networkEnabled
        preferences = visible ? workspace.vpn : nil
        if !initialized || saving != workspace.keepTrafficHistory {
            saving = workspace.keepTrafficHistory
            if !saving {
                weekly = false
                file.save(.init())
            } else if !initialized, let saved = file.load() {
                history = ProxyTrafficHistory(restoring: saved, now: Date())
                if saved.samples.count != history.samples.count || saved.days.count != history.days.count {
                    file.save(history.archive)
                }
            }
            history.setHistorySaving(saving)
            lastSave = .distantPast
            initialized = true
        }
        updateController(managed, profile: profile, nodes: nodes)
    }

    func updateController(_ managed: MihomoController?, profile: String?, nodes: [String]? = nil) {
        let next: Source?
        switch preferences?.source {
        case .automatic: next = managed.map { .managed($0, profile: profile, nodes: nodes) }
        case .mihomo: next = preferences?.customPath.map(Source.custom)
        case .system, nil: next = nil
        }
        if next == nil, preferences?.source == .automatic, history.archive.source != "managed" {
            history.select("managed")
        }
        guard source != next else { return }
        reader?.cancel()
        reader = nil
        disconnect()
        source = next
        guard let next else { return }
        // A profile switch can reuse the same Unix socket. Restart just the
        // meter's baseline. An external controller never bills a local profile.
        if case .managed(_, let scope, _) = next { history.select(next.key, profile: scope) }
        else { history.select(next.key) }
        if case .managed(_, let scope?, _) = next {
            if let lastScope, lastScope != scope { scopeStart = Date() }
            lastScope = scope
        }
        let cutoff = scopeStart
        reader = Task.detached(priority: .utility) { [weak self] in
            if case .custom = next {
                // Do not connect while a custom socket path is being typed.
                do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
            }
            while !Task.isCancelled {
                let api: MihomoController?
                switch next {
                case .managed(let controller, _, _):
                    guard controller.isCurrent else { return }
                    api = controller
                case .custom(let path): api = MihomoController.local(configured: path)
                }
                if let api {
                    await self?.connected(api)
                    let receive: @Sendable (MihomoController.TrafficReading) async -> Void = { [weak self] reading in
                        await self?.receive(reading)
                    }
                    let classify: @Sendable (MihomoController.Outbounds) async -> Void = { @MainActor [weak self] catalog in
                        guard !Task.isCancelled, self?.controller == api else { return }
                        self?.outbounds = catalog
                    }
                    let streamed: Bool
                    switch next {
                    case .managed(_, _, let nodes?):
                        streamed = await api.observeRoutes(nodes: Set(nodes), since: cutoff, onCatalog: classify, receive)
                    case .custom:
                        streamed = await api.observeRoutes(nodes: nil, onCatalog: classify, receive)
                    default: streamed = false
                    }
                    // Compatible controllers may only expose global counters.
                    // They remain useful in All, never in a subscription total.
                    if !streamed && !Task.isCancelled {
                        if case .managed(_, _, .some) = next {
                            // A managed core can accept /traffic before its catalog is ready.
                            // Retry route discovery without running two readers at once.
                            await withTaskGroup(of: Void.self) { group in
                                group.addTask { await api.observeTrafficReadings(receive) }
                                group.addTask { try? await Task.sleep(for: .seconds(30)) }
                                _ = await group.next()
                                group.cancelAll()
                            }
                        } else { await api.observeTrafficReadings(receive) }
                    }
                    await self?.disconnected()
                }
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
            }
        }
    }

    private func connected(_ api: MihomoController) {
        guard !Task.isCancelled else { return }
        controller = api
    }

    private func receive(_ reading: MihomoController.TrafficReading) {
        guard !Task.isCancelled else { return }
        streaming = true
        streamHasTotals = reading.totals != nil
        history.record(reading)
        checkpoint()
    }

    func supplement(_ totals: VPSApplicationSnapshot.Totals?) {
        guard source != nil, !streamHasTotals else { return }
        guard let totals else {
            if !streaming { history.disconnect() }
            return
        }
        history.recordSnapshot(totals, ratesOnlyStream: streaming)
        checkpoint()
    }

    private func disconnected() {
        guard !Task.isCancelled else { return }
        if streaming { disconnect(); return }
        controller = nil
        outbounds = nil
    }

    private func disconnect() {
        controller = nil
        outbounds = nil
        streaming = false
        streamHasTotals = false
        history.disconnect()
        checkpoint(force: true)
    }

    func prune(now: Date = Date()) {
        guard !history.archive.isEmpty else { return }
        let count = history.samples.count + history.days.count
        history.prune(at: now)
        if count != history.samples.count + history.days.count { checkpoint(force: true) }
    }

    private func checkpoint(force: Bool = false) {
        guard saving else { return }
        let now = Date()
        guard force || now.timeIntervalSince(lastSave) >= 30 || lastSave > now else { return }
        file.save(history.archive)
        lastSave = history.archive.isEmpty ? .distantPast : now
    }

    func finish() {
        reader?.cancel()
        disconnect()
        file.flush()
    }
}
