import Foundation
import Observation
import SystemConfiguration
import ConcertinoCore

@MainActor @Observable final class NetworkProxy {
    private(set) var library = ProxyLibrary()
    private(set) var running = false
    private(set) var ownsSystemProxy = false
    private(set) var systemMatches = false
    private(set) var bridge: TunnelBridge?
    private(set) var api: MihomoController?
    private(set) var liveGroups: [MihomoController.Group] = []
    private(set) var delays: [String: MihomoController.Delay] = [:]
    private(set) var testing = false
    private(set) var failure: ProxyFailure?
    private(set) var damaged = false
    private(set) var busy = false
    private(set) var preparingUpdate = false
    private(set) var revision = 0
    var current: ProxyProfile? { library.current }
    var locked: Bool { busy || damaged || quitting || advisor.committing || (testing && !running) }
    var active: Bool { running || busy || testing || bridge != nil || ownsSystemProxy }
    var tunEnabled: Bool { bridge != nil }

    let files: MihomoFiles
    private let script: URL
    private let engine: MihomoRuntime
    private let advisor: RouteAdvisor
    private let access: Access

    struct Access: Sendable {
        var enable: @Sendable (MihomoFiles, Int) throws -> Void = { try SystemProxy.enable($0, port: $1) }
        var resume: @Sendable (MihomoFiles, Int, String) throws -> Bool = {
            try SystemProxy.enableInBackground($0, port: $1, resuming: $2)
        }
        var restore: @Sendable (MihomoFiles) throws -> Void = { try SystemProxy.restore($0) }
        var startTunnel: @Sendable (TunnelBridge, MihomoFiles, Int32) async throws -> Void = {
            try await $0.start(files: $1, enginePID: $2)
        }
    }
    @ObservationIgnored private let changed: (Bool) -> Void
    @ObservationIgnored private var operation: Task<Void, Never>?
    @ObservationIgnored private var monitor: Task<Void, Never>?
    @ObservationIgnored private var agentCheck: Task<Void, Never>?
    @ObservationIgnored private var resumeDeadline: ContinuousClock.Instant?
    @ObservationIgnored private var lastRecovery: ContinuousClock.Instant?
    @ObservationIgnored private var latency: Task<Void, Never>?
    @ObservationIgnored private var testID = UUID()
    @ObservationIgnored private var retry: [UUID: Date] = [:]
    private var quitting = false
    private var managedPort: Int?
    var listeningCompatibilityPort: Int? { running ? managedPort : nil }

    init(files: MihomoFiles = .shared, script: URL, advisor: RouteAdvisor,
         access: Access = Access(), changed: @escaping (Bool) -> Void) {
        self.access = access
        self.files = files
        engine = MihomoRuntime(files: files)
        self.script = script
        self.advisor = advisor
        self.changed = changed
        advisor.canMeasure = { [weak self] in
            guard let self else { return false }
            return !self.busy && !self.testing && !self.quitting
        }
        do {
            ownsSystemProxy = FileManager.default.fileExists(atPath: files.receipt.path)
            library = try files.load()
            if ownsSystemProxy { failure = .restore }
        } catch { damaged = true; failure = .damaged }
    }

    var quickSystemSwitch: Bool {
        guard files.root.standardizedFileURL == MihomoFiles.shared.root.standardizedFileURL,
              ProxyBackground.Item.proxy.status == .enabled, let service = SystemProxy.primary(),
              let current = try? LocalProxyHandoff().read(service.id) else { return false }
        return BackgroundProxyChange.inactive(current.settings, port: library.port)
    }

    var shouldLaunch: Bool {
        library.startOnLaunch && current != nil && !ownsSystemProxy && !damaged
    }

    @discardableResult
    func launchIfRequested(agentCheck: Task<Void, Never>? = nil, relay: UpdateRelay? = nil) -> Task<Void, Never>? {
        guard !running else { return nil }
        self.agentCheck = agentCheck
        // Relaunch after an interruption can reclaim an already configured
        // listener, but must never rewrite another app's settings.
        if ownsSystemProxy, !damaged, let record = try? SystemProxy.receipt(files),
           let live = SCDynamicStoreCopyProxies(nil) as? [String: Any],
           library.canReclaim(record, settings: live, service: SystemProxy.primary()?.id, relay: relay),
           MihomoRuntime.portFree(library.port) { return start() }
        // The previous client may no longer be installed after migration. If a
        // crash left our endpoint unserved, reclaim only that recorded port.
        if ownsSystemProxy, library.startOnLaunch, current != nil, !damaged,
           let existing = library.existingProxy, existing.resume, existing.matches,
           let record = try? SystemProxy.receipt(files), record.standby != nil,
           record.port == existing.port, record.service == existing.service, MihomoRuntime.portFree(existing.port) {
            return start()
        }
        guard shouldLaunch else { return nil }
        if let service = library.resumeService, FileManager.default.fileExists(atPath: files.resume.path) {
            return perform {
                try await self.startIfNeeded()
                if SystemProxy.primary() == nil {
                    self.resumeDeadline = .now.advanced(by: .seconds(60))
                } else {
                    try await self.resumeOnLogin(service)
                }
            }
        }
        if let existing = library.existingProxy, existing.resume, existing.matches || existing.suspended {
            return system(true, automatic: existing)
        }
        return start()
    }

    private func resumeOnLogin(_ service: String) async throws {
        // The local core starts immediately. Only restoring an inactive
        // endpoint needs the updated agent. Recheck ownership after waiting.
        await agentCheck?.value
        let files = files, port = library.port, access = access
        guard !quitting, !ownsSystemProxy, bridge == nil, api?.isCurrent == true, await engine.running,
              library.startOnLaunch, library.resumeService == service else { return }
        // No interactive fallback, including after a revocation between logins.
        _ = try await Task.detached(priority: .userInitiated) {
            try access.resume(files, port, service)
        }.value
    }

    func clearFailure() { if !damaged { failure = nil } }

    @discardableResult
    private func perform(_ task: @escaping @MainActor () async throws -> Void) -> Task<Void, Never>? {
        guard !busy, !quitting, !advisor.committing, running || !testing else { return nil }
        busy = true
        failure = nil
        operation = Task {
            defer { self.busy = false; self.operation = nil }
            let hadCore = self.running
            do { try await task() }
            catch let error as ProxyFailure { self.failure = error }
            catch { self.failure = .save }
            if hadCore, self.failure != nil, self.failure != .restore, !self.running,
               self.ownsSystemProxy || self.bridge != nil {
                do { try await self.disconnect() }
                catch { self.failure = .restore }
            }
            self.ownsSystemProxy = FileManager.default.fileExists(atPath: self.files.receipt.path)
            self.updateSystemStatus()
        }
        return operation
    }

    private func updateSystemStatus() {
        let current = SCDynamicStoreCopyProxies(nil) as? [String: Any] ?? [:]
        let record = try? SystemProxy.receipt(files)
        if ownsSystemProxy, record == nil, !FileManager.default.fileExists(atPath: files.receipt.path) {
            ownsSystemProxy = false
        }
        let port = record?.standby == nil ? library.port : managedPort
        guard port == record?.port, api?.isCurrent == true else { systemMatches = false; return }
        systemMatches = ownsSystemProxy && running && record?.service == SystemProxy.primary()?.id &&
            port.map { SystemProxy.matches(current, port: $0) } == true
    }

    private func interruptDiagnostics() {
        advisor.stopAutomatic()
        advisor.cancelRead()
        testID = UUID()
        latency?.cancel()
        latency = nil
        pendingTests.removeAll()
        testing = false
    }

    private func publish() async {
        api = await engine.controller
        managedPort = await engine.managedPort
        running = api != nil
        liveGroups = (try? await api?.groups()) ?? []
        revision += 1
        changed(running)
        if running { watch() }
        else {
            monitor?.cancel()
            monitor = nil
            await engine.stop()
        }
    }

    private func validate(_ profile: ProxyProfile, port: Int) async throws {
        try await files.install()
        _ = try await engine.check(profile, port: port)
    }

    private func commit(_ value: ProxyLibrary, validate profile: ProxyProfile? = nil) async throws {
        guard !damaged else { throw ProxyFailure.damaged }
        let sameRouting = current.flatMap { original in value.current?.sameRouting(as: original) } == true
        let changedNodes = current.flatMap { original in value.current?.sameNodes(as: original) } != true
        if running && (!sameRouting || value.port != library.port || value.compatibilityPort != library.compatibilityPort) {
            interruptDiagnostics()
            do { try await engine.apply(value, previous: library, bridge: bridge) }
            catch {
                // Reload may recreate the Unix socket, including on rollback.
                await publish()
                throw error
            }
            library = value
            await publish()
        } else {
            if let profile { try await validate(profile, port: value.port) }
            try files.save(value)
            if changedNodes { interruptDiagnostics() }
            library = value
        }
        // Keep measured delays when merely starting, stopping or selecting
        // a route. Never attach a previous subscription's delays to new nodes.
        if changedNodes { delays.removeAll() }
    }

    private func startIfNeeded() async throws {
        guard !damaged, current != nil else { throw ProxyFailure.missingProfile }
        guard !running else { return }
        interruptDiagnostics()
        try await files.install()
        try await engine.apply(library, previous: library, persist: false)
        await publish()
    }

    /// A relay owns the lifetime of this worker. Restart only with TUN off.
    @discardableResult
    func restart(update: Bool = false) -> Task<Void, Never>? {
        perform {
            guard self.bridge == nil else { throw ProxyFailure.tunnel }
            self.updateSystemStatus()
            guard !self.ownsSystemProxy || self.systemMatches else { throw ProxyFailure.restore }
            guard self.running, let profile = self.current else {
                if update { throw ProxyFailure.start }
                return try await self.startIfNeeded()
            }
            let files = self.files
            let reservation = try files.reserveUpdate()
            defer { close(reservation) }
            let receipt = try SystemProxy.receipt(files)
            let library = self.library
            guard let hash = await Task.detached(operation: { MihomoFiles.fingerprint(files.binary) }).value else {
                throw ProxyFailure.binary
            }
            let candidate = update ? MihomoFiles(root: files.root.appendingPathComponent(UUID().uuidString, isDirectory: true)) : nil
            defer {
                self.preparingUpdate = false
                if let candidate { try? FileManager.default.removeItem(at: candidate.root) }
            }
            if let candidate {
                self.preparingUpdate = true
                try await candidate.downloadOfficial()
                try await Task.detached(priority: .utility) { try candidate.seedGeoData(from: files.root) }.value
                try await candidate.preflight(library, extraPort: self.managedPort)
                self.preparingUpdate = false
            } else {
                _ = try await self.engine.check(profile, port: library.port, extraPort: self.managedPort)
            }
            self.updateSystemStatus()
            guard !self.quitting, !Task.isCancelled, self.api?.isCurrent == true, await self.engine.running,
                  self.library == library, try files.load() == library, try SystemProxy.receipt(files) == receipt,
                  receipt == nil || self.systemMatches else { throw ProxyFailure.changed }
            self.interruptDiagnostics()
            do {
                try await self.engine.restart(library, update: candidate, expected: hash) {
                    await MihomoFiles.reachable(port: $0)
                }
            } catch { await self.publish(); throw error }
            await self.publish()
        }
    }

    @discardableResult
    func start() -> Task<Void, Never>? {
        perform { try await self.startIfNeeded() }
    }

    private func retainPort(_ preference: ExistingProxy) async throws {
        let files = files, port = library.port
        guard let profile = current, !testing else { throw ProxyFailure.changed }
        _ = try await engine.check(profile, port: port, bridge: bridge, extraPort: preference.port)
        do {
            let suspended = try await Task.detached(priority: .userInitiated) {
                try ProxyStandby.prepare(preference, files: files, main: port)
            }.value
            try await engine.apply(library, previous: library, bridge: bridge, persist: false)
            await publish()
            if suspended {
                guard !quitting, running, managedPort == preference.port else { throw ProxyFailure.changed }
                try await Task.detached(priority: .userInitiated) {
                    try SystemProxy.resumeStandalone(files, preference: preference)
                }.value
            }
            guard preference.matches, running else { throw ProxyFailure.changed }
        } catch {
            if let record = try? SystemProxy.receipt(files), record.standby != nil {
                try await releaseSystemProxy()
            }
            throw error
        }
    }

    private func releaseSystemProxy() async throws {
        let files = files, access = access
        let record = try SystemProxy.receipt(files)
        var released = false
        var standalone = false
        if let record, let standby = record.standby, await engine.managedPort == record.port, await engine.running {
            standalone = await Task.detached(priority: .userInitiated) { !standby.available }.value
            if standalone {
                let owned = library.existingProxy?.matches == true
                try await Task.detached(priority: .userInitiated) {
                    try SystemProxy.releaseStandalone(files, record: record)
                }.value
                if owned {
                    var next = library
                    next.existingProxy?.released = true
                    if !quitting { next.existingProxy?.resume = false }
                    try files.save(next)
                    library = next
                }
            }
            try await engine.apply(library, previous: library, bridge: bridge, persist: false, releasePort: true)
            released = true
            await publish()
        }
        do {
            if !standalone {
                try await Task.detached(priority: .userInitiated) { try access.restore(files) }.value
            }
        } catch {
            if released, await engine.running {
                try? await engine.apply(library, previous: library, bridge: bridge, persist: false)
                await publish()
            }
            throw ProxyFailure.restore
        }
        ownsSystemProxy = false
        systemMatches = false
    }

    private func disconnect() async throws {
        resumeDeadline = nil
        monitor?.cancel()
        monitor = nil
        interruptDiagnostics()
        var pendingRestore = false
        if ownsSystemProxy {
            updateSystemStatus()
            let prior = quitting && systemMatches ? try? SystemProxy.receipt(files) : nil
            do { try await releaseSystemProxy() }
            catch { pendingRestore = true }
            if !pendingRestore, let prior, prior.service == library.resumeService, prior.port == library.port,
               library.startOnLaunch { SystemProxy.rememberRelease(files, record: prior) }
        }
        // Never stop a working listener while macOS may still point to it.
        // If it already died, finish cleanup and stop polling before reporting
        // the error. Only a user retry should request authorization again.
        if pendingRestore, await engine.running {
            updateSystemStatus()
            watch()
            throw ProxyFailure.restore
        }
        if let bridge {
            do { try await bridge.stop(); self.bridge = nil }
            catch { pendingRestore = true }
        }
        let alive = await engine.running
        if !pendingRestore || bridge == nil || !alive { await engine.stop() }
        await publish()
        if pendingRestore { throw ProxyFailure.restore }
    }

    @discardableResult
    func stop() -> Task<Void, Never>? { perform { try await self.disconnect() } }

    func shutdown() async -> Bool {
        quitting = true
        agentCheck?.cancel()
        if preparingUpdate { operation?.cancel() }
        latency?.cancel()
        await latency?.value
        await operation?.value
        do { try await disconnect(); return true }
        catch {
            failure = .restore
            quitting = false
            return false
        }
    }

    private func withCore(_ request: () async throws -> Void) async throws {
        let wasRunning = running
        do {
            try await startIfNeeded()
            guard !quitting else { throw ProxyFailure.changed }
            try await request()
        } catch {
            ownsSystemProxy = FileManager.default.fileExists(atPath: files.receipt.path)
            if !wasRunning && !ownsSystemProxy && bridge == nil {
                monitor?.cancel()
                monitor = nil
                await engine.stop()
            }
            await publish()
            throw error
        }
    }

    private func disableSystemProxy() async throws {
        try await releaseSystemProxy()
        try? FileManager.default.removeItem(at: files.resume)
        if library.existingProxy?.resume == true || library.resumeService != nil {
            var next = library
            next.existingProxy?.resume = false
            next.resumeService = nil
            try await commit(next)
        }
    }

    /// Only a confirmed, still-current dual selection can take this path.
    /// Keep the system listener intact if the tunnel cannot be stopped.
    @discardableResult
    func disableBoth() -> Task<Void, Never>? {
        guard !locked, systemMatches, tunEnabled else { return nil }
        resumeDeadline = nil
        return perform {
            try await self.stopTunnel()
            try await self.disableSystemProxy()
        }
    }

    @discardableResult
    func system(_ enabled: Bool, automatic: ExistingProxy? = nil) -> Task<Void, Never>? {
        resumeDeadline = nil
        return perform {
            if !enabled { return try await self.disableSystemProxy() }
            guard !self.ownsSystemProxy else { throw ProxyFailure.restore }
            try await self.withCore {
                let files = self.files, port = self.library.port, access = self.access
                guard self.api?.isCurrent == true, await self.engine.running else { throw ProxyFailure.start }
                if let existing = self.library.existingProxy, existing.matches || existing.suspended {
                    guard automatic == nil || automatic == existing else { throw ProxyFailure.changed }
                    try await self.retainPort(existing)
                    if !existing.resume || existing.parked != nil || existing.released != nil {
                        var next = self.library
                        next.existingProxy?.resume = true
                        next.resumeService = nil
                        next.existingProxy?.parked = nil
                        next.existingProxy?.released = nil
                        try self.files.save(next)
                        self.library = next
                    }
                } else {
                    // A service change while the core started must not turn
                    // automatic resumption into a fresh system takeover.
                    guard automatic == nil else { throw ProxyFailure.changed }
                    try await Task.detached(priority: .userInitiated) { try access.enable(files, port) }.value
                }
            }
        }
    }

    @discardableResult
    func tunnel(_ enabled: Bool) -> Task<Void, Never>? {
        resumeDeadline = nil
        return perform {
            if !enabled { return try await self.stopTunnel() }
            guard self.bridge == nil else { return }
            let bridge = try await TunnelBridge.prepare(files: self.files, port: self.library.port)
            try await self.withCore {
                self.interruptDiagnostics()
                try await self.engine.apply(self.library, previous: self.library, bridge: bridge)
                do {
                    guard !self.quitting, let pid = await self.engine.pid else { throw ProxyFailure.start }
                    try await self.access.startTunnel(bridge, self.files, pid)
                    self.bridge = bridge
                } catch {
                    try await self.engine.apply(self.library, previous: self.library)
                    throw error
                }
                await self.publish()
            }
        }
    }

    private func stopTunnel() async throws {
        guard let bridge else { return }
        try await bridge.stop()
        self.bridge = nil
        if running {
            interruptDiagnostics()
            do { try await engine.apply(library, previous: library) }
            catch { await publish(); throw error }
            await publish()
        }
    }

    var resumesProxy: Bool { library.resumeService != nil || library.existingProxy?.resume == true }
    var legacyHandoff: Bool {
        library.existingProxy?.resume == true || (try? SystemProxy.receipt(files))?.standby != nil
    }

    func configure(port: Int, startOnLaunch: Bool, resume: Bool, keepLocal: Bool) {
        perform {
            var next = self.library
            if port != next.port {
                guard !self.running, !self.ownsSystemProxy, port != next.existingProxy?.port, MihomoRuntime.portFree(port) else { throw ProxyFailure.port }
                next.port = port
            }
            next.startOnLaunch = startOnLaunch
            if self.legacyHandoff {
                next.existingProxy?.resume = resume && startOnLaunch
            } else {
                if resume && startOnLaunch {
                    if next.resumeService == nil {
                        self.updateSystemStatus()
                        guard self.systemMatches, let record = try SystemProxy.receipt(self.files),
                              BackgroundProxyChange.eligible(record), ProxyBackground.Item.proxy.status == .enabled
                        else { throw ProxyFailure.authorization }
                        next.resumeService = record.service
                    }
                } else { next.resumeService = nil }
                next.existingProxy?.keepLocal = keepLocal ? true : nil
            }
            try await self.commit(next)
            if next.resumeService == nil { try? FileManager.default.removeItem(at: self.files.resume) }
        }
    }

    enum Import {
        case verge, file(URL, String), remote(URL, String)
    }

    @discardableResult
    func add(_ source: Import) -> Task<Void, Never>? {
        perform {
            let profile: ProxyProfile
            switch source {
            case .verge:
                profile = try await MihomoFiles.parse(MihomoFiles.verge, script: self.script, fromVerge: true)
                try self.files.seedGeoData()
            case .file(let file, let name):
                profile = try await MihomoFiles.parse(file, script: self.script, name: name)
            case .remote(let url, let name):
                profile = try await self.files.fetch(url, name: name, script: self.script)
            }
            var next = self.library
            guard !next.profiles.contains(where: { $0.name == profile.name ||
                ($0.subscription != nil && $0.subscription == profile.subscription) }) else { throw ProxyFailure.duplicate }
            let first = next.profiles.isEmpty
            next.update(profile)
            try await self.commit(next, validate: profile)
            if first, self.shouldLaunch { try await self.startIfNeeded() }
        }
    }

    @discardableResult
    func use(_ id: UUID) -> Task<Void, Never>? {
        perform {
            guard let profile = self.library.profiles.first(where: { $0.id == id }) else { throw ProxyFailure.missingProfile }
            var next = self.library
            next.currentID = id
            try await self.commit(next, validate: profile)
        }
    }

    @discardableResult
    func edit(_ id: UUID, name: String, subscription: URL?, interval: Int?, keepRules: Bool) -> Task<Void, Never>? {
        perform {
            var next = self.library
            guard var profile = next.profiles.first(where: { $0.id == id }),
                  !name.isEmpty, name.count <= 100, !name.contains("://"),
                  !next.profiles.contains(where: { $0.id != id && ($0.name == name ||
                     (subscription != nil && subscription == $0.subscription)) }) else { throw ProxyFailure.duplicate }
            profile.name = name
            if profile.subscription != subscription {
                profile.quota = nil
                profile.quotaUpdated = nil
            }
            profile.subscription = subscription
            profile.interval = subscription != nil ? interval : nil
            profile.keepRules = keepRules
            next.update(profile)
            try await self.commit(next)
        }
    }

    func remove(_ id: UUID) {
        perform {
            var next = self.library
            guard !self.running || next.currentID != id else { throw ProxyFailure.changed }
            next.profiles.removeAll { $0.id == id }
            if id == next.currentID { next.currentID = next.profiles.first?.id }
            if next.profiles.isEmpty { next.existingProxy = nil; next.resumeService = nil }
            try await self.commit(next)
        }
    }

    @discardableResult
    func refresh(_ id: UUID) -> Task<Void, Never>? {
        perform {
            var next = self.library
            guard var profile = next.profiles.first(where: { $0.id == id }),
                  let url = profile.subscription else { throw ProxyFailure.source }
            self.retry[id] = Date().addingTimeInterval(900)
            let incoming = try await self.files.fetch(url, name: profile.name, script: self.script)
            try profile.refresh(from: incoming)
            let first = next.profiles.isEmpty
            next.update(profile)
            try await self.commit(next, validate: profile)
            if first, self.shouldLaunch { try await self.startIfNeeded() }
            self.retry[id] = nil
        }
    }

    @discardableResult
    func change(mode: ProxyMode? = nil, overrides: [String]? = nil, profileID: UUID) -> Task<Void, Never>? {
        perform {
            var next = self.library
            guard var current = next.current, current.id == profileID else { throw ProxyFailure.changed }
            if let mode { current.mode = mode }
            if let overrides { current.overrides = overrides }
            next.update(current)
            try await self.commit(next, validate: current)
        }
    }

    @discardableResult
    func choose(_ name: String, in group: ProxyGroup) -> Task<Void, Never>? {
        perform {
            var next = self.library
            guard var profile = next.current, group.proxies.contains(name),
                  self.selectors.contains(group) else { throw ProxyFailure.changed }
            profile.selected[group.name] = name
            next.update(profile)
            if self.running {
                self.advisor.stopAutomatic()
                self.advisor.cancelRead()
                try await self.engine.choose(name, group: group.name, library: next)
                self.library = next
                self.liveGroups = (try? await self.api?.groups()) ?? []
                self.revision += 1
            } else { try await self.commit(next) }
        }
    }

    var selectors: [ProxyGroup] {
        guard let current else { return [] }
        if current.mode == .direct { return [] }
        if current.mode == .rule { return current.manual }
        let options = liveGroups.first { $0.name == "GLOBAL" }?.options ??
            current.groups.map(\.name) + current.nodes + ["DIRECT", "REJECT"]
        let hidden = Set(current.groups.filter { $0.hidden == true }.map(\.name))
        return [ProxyGroup(name: "GLOBAL", type: "select", proxies: options.filter { !hidden.contains($0) })]
    }

    /// A merged profile can put a one-option forwarding group first. Open
    /// the first adjustable group without changing any routing decisions.
    func selector(named preferred: String) -> ProxyGroup? {
        let choices = selectors
        return choices.first { $0.name == preferred } ?? choices.first { $0.proxies.count > 1 } ?? choices.first
    }

    func choice(_ group: ProxyGroup) -> String {
        liveGroups.first { $0.name == group.name }?.selected ?? current?.selected[group.name]
            ?? group.proxies.first ?? ""
    }

    // Policy names aren't necessarily nodes. Only show a result for a
    // concrete route that can be resolved without guessing an automatic group.
    func measuredNode(for route: String) -> String? {
        guard let current else { return nil }
        var name = route
        var seen = Set<String>()
        while let group = current.groups.first(where: { $0.name == name }) {
            guard group.type == "select", seen.insert(name).inserted else { return nil }
            name = choice(group)
        }
        return current.nodes.contains(name) ? name : nil
    }

    var automaticGroup: String? { advisor.monitors(api) ? advisor.groupName : nil }
    var acceptsAutomatic: Bool { advisor.acceptsManagedSource }

    func automaticSelector(_ group: ProxyGroup?) -> ProxyGroup? {
        guard let current, let group, selectors.contains(group), current.mode != .direct else { return nil }
        // A global leaf, a policy and a service-managed automatic group
        // must never be treated as a list of interchangeable manual nodes.
        let selected = choice(group)
        let manual = group.name == "GLOBAL" ? current.manual.first { $0.name == selected } : group
        guard let manual, current.nodes.contains(choice(manual)),
              Set(manual.proxies).intersection(current.nodes).count >= 2 else { return nil }
        return manual
    }

    func canStartAutomatic(_ group: ProxyGroup?) -> Bool {
        running && !locked && !testing && !advisor.busy && !advisor.automatic &&
            acceptsAutomatic && automaticSelector(group) != nil && api?.isCurrent == true
    }

    @discardableResult
    func setAutomatic(_ enabled: Bool, in group: ProxyGroup?) -> Task<Void, Never>? {
        if !enabled {
            if advisor.monitors(api) { advisor.stopAutomatic() }
            return nil
        }
        guard canStartAutomatic(group), let api, let target = automaticSelector(group) else { return nil }
        return advisor.startManaged(api, group: target.name, selected: choice(target))
    }

    var canTestNodes: Bool {
        !locked && !testing && !advisor.busy && current?.nodes.isEmpty == false &&
            (running || (!ownsSystemProxy && bridge == nil))
    }

    func measureIfNeeded(_ route: String) {
        guard running, !testing, let node = measuredNode(for: route), delays[node] == nil else { return }
        testNodes(only: node)
    }

    private(set) var testCount = 0
    private(set) var pendingTests = Set<String>()

    func cancelTests() { latency?.cancel() }

    /// The full profile is measured once, independent of the currently visible
    /// group. Automatic groups, DIRECT and REJECT are policies, not extra nodes.
    @discardableResult
    func testNodes(only node: String? = nil) -> Task<Void, Never>? {
        guard canTestNodes, let current else { return nil }
        let names: [String]
        if let node {
            guard current.nodes.contains(node) else { return nil }
            names = [node]
            delays[node] = nil
        } else {
            names = current.nodes
            delays.removeAll()
        }
        let temporary = !running
        let token = UUID()
        testID = token
        failure = nil
        testing = true
        pendingTests = Set(names)
        testCount = names.count
        latency = Task {
            do {
                // The temporary listener is never published as the active core.
                // No profile is saved and no system or tunnel access is requested.
                if temporary {
                    try await files.install()
                    try Task.checkCancellation()
                    try await engine.apply(library, previous: library, persist: false)
                }
                guard let controller = await engine.controller else { throw ProxyFailure.start }
                await measure(names, via: controller)
            } catch {
                if !Task.isCancelled { failure = error as? ProxyFailure ?? .start }
            }
            if temporary { await engine.stop() }
            guard token == testID else { return }
            pendingTests.removeAll()
            testing = false
            latency = nil
        }
        return latency
    }

    private func measure(_ names: [String], via controller: MihomoController) async {
        await withTaskGroup(of: (String, MihomoController.Delay).self) { tests in
            var iterator = names.makeIterator()
            for _ in 0..<4 {
                guard let name = iterator.next(), !Task.isCancelled else { break }
                tests.addTask { (name, await controller.measure(route: name, target: .cloudflare)) }
            }
            for await (key, delay) in tests {
                guard !Task.isCancelled else { tests.cancelAll(); return }
                delays[key] = delay
                pendingTests.remove(key)
                if let name = iterator.next() {
                    tests.addTask { (name, await controller.measure(route: name, target: .cloudflare)) }
                }
            }
        }
    }

    // Persist selections made by the existing verified route advisor. Only
    // sample an owned controller, and never overwrite a newer foreground edit.
    func syncChoices() async {
        guard let api, !busy, !advisor.committing, let profile = current else { return }
        let token = revision
        guard let groups = try? await api.groups(), !busy, !advisor.committing,
              token == revision, profile == current, api == self.api else { return }
        if liveGroups != groups { liveGroups = groups }
        var next = profile
        for group in groups where group.name != "GLOBAL" || profile.mode == .global {
            next.selected[group.name] = group.selected
        }
        if next != profile {
            var value = library
            value.update(next)
            do { try files.save(value); library = value } catch { failure = .save }
        }
    }

    // One attempt per minute, only for a previously running child. Never
    // start a relay, change macOS preferences or fetch a binary on this path.
    private func recoverChild() async -> Bool {
        guard !quitting, running, bridge == nil, current != nil,
              lastRecovery.map({ $0.duration(to: .now) >= .seconds(60) }) ?? true else { return false }
        do {
            let record = try SystemProxy.receipt(files)
            guard ownsSystemProxy == (record != nil) else { return false }
            if let record {
                guard record.service == SystemProxy.primary()?.id,
                      let current = SCDynamicStoreCopyProxies(nil) as? [String: Any],
                      record.port == (record.standby == nil ? library.port : managedPort),
                      SystemProxy.matches(current, port: record.port)
                else { return false }
            }
            lastRecovery = .now
            interruptDiagnostics()
            try await engine.recover(library, receipt: record)
            await publish()
            return running
        } catch { return false }
    }

    private func watch() {
        guard monitor == nil else { return }
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                guard let self, !self.quitting, !self.busy, !self.advisor.committing else { continue }
                self.updateSystemStatus()
                if await !self.engine.running {
                    self.perform {
                        if await self.recoverChild() { return }
                        try await self.disconnect()
                        throw ProxyFailure.start
                    }
                } else if let deadline = self.resumeDeadline {
                    // At login the interface may appear after the menu item.
                    guard deadline > .now else { self.resumeDeadline = nil; continue }
                    guard let id = SystemProxy.primary()?.id else { continue }
                    self.resumeDeadline = nil
                    if self.library.resumeService == id { self.perform { try await self.resumeOnLogin(id) } }
                } else if let bridge = self.bridge,
                          if_nametoindex(bridge.device) == 0 || SystemProxy.primary()?.interface != bridge.interface {
                    self.perform {
                        try await self.stopTunnel()
                        throw ProxyFailure.tunnel
                    }
                } else if !self.advisor.busy && !self.advisor.awaitingConfirmation && !self.testing,
                          let stale = self.library.profiles.first(where: {
                              guard let minutes = $0.interval, minutes >= 15, $0.subscription != nil else { return false }
                              return $0.updated.timeIntervalSinceNow <= -Double(minutes) * 60 &&
                                  (self.retry[$0.id] ?? .distantPast) < Date()
                          }) {
                    self.refresh(stale.id)
                }
            }
        }
    }
}
