import Foundation
import Observation
import SystemConfiguration
import ConcertinoCore

/// An in-flight probe does not invalidate a completed reading. Only a new
/// result or a different set of profile credentials can replace it.
@MainActor @Observable final class NodeMeasurements {
    private(set) var results: [String: MihomoController.Delay] = [:]
    private(set) var pending = Set<String>()
    private(set) var count = 0

    func begin(_ nodes: [String]) {
        pending = Set(nodes)
        count = pending.count
    }

    func record(_ result: MihomoController.Delay, for node: String) {
        guard pending.remove(node) != nil else { return }
        results[node] = result
    }

    func finish() {
        pending.removeAll()
        count = 0
    }

    func invalidate() {
        finish()
        results.removeAll()
    }
}

@MainActor @Observable final class NetworkProxy {
    private(set) var library = ProxyLibrary()
    private(set) var running = false
    private(set) var ownsSystemProxy = false
    private(set) var systemMatches = false
    private(set) var bridge: TunnelBridge?
    private(set) var api: MihomoController?
    private(set) var liveGroups: [MihomoController.Group] = []
    let measurements = NodeMeasurements()
    let trafficMonitor: ProxyTrafficMonitor
    var delays: [String: MihomoController.Delay] { measurements.results }
    var pendingTests: Set<String> { measurements.pending }
    var testCount: Int { measurements.count }
    var testing: Bool { testCount > 0 }
    private(set) var failure: ProxyFailure?
    private(set) var damaged = false
    private(set) var busy = false
    private(set) var preparingUpdate = false
    private(set) var pendingCoreUpdate: MihomoRelease?
    enum CorePhase: String { case downloading = "Downloading Mihomo…", verifying = "Verifying Mihomo…" }
    private(set) var corePhase: CorePhase?
    // The proxy operation inherits the launching task's policy. A control
    // request must never escalate into a separate software installation.
    @TaskLocal static var offerCoreDownload = true
    @ObservationIgnored var confirmCoreDownload: (@MainActor () -> Bool)?
    enum UsagePhase { case idle, loading, updated, unavailable, failed }
    private(set) var refreshingUsage: UUID?
    @ObservationIgnored private var usageRequest: Task<Bool, Error>?
    @ObservationIgnored private var noticeReset: Task<Void, Never>?
    private var usageNotice: (id: UUID, phase: UsagePhase)?
    private(set) var revision = 0
    var current: ProxyProfile? { library.current }
    var locked: Bool { busy || damaged || quitting || advisor.committing || (testing && !running) }
    var active: Bool { running || busy || testing || bridge != nil || ownsSystemProxy }
    var needsShutdown: Bool { active || refreshingUsage != nil || !drainingRelays.isEmpty }
    var tunEnabled: Bool { bridge != nil }
    var comparisonSite: RouteTarget { advisor.target }
    var canSelectComparisonSite: Bool { !locked && !advisor.busy && !advisor.automaticRequested }

    func selectComparisonSite(_ site: RouteTarget) {
        guard canSelectComparisonSite else { return }
        advisor.selectTarget(site)
    }

    let files: MihomoFiles
    private let script: URL
    private let engine: MihomoRuntime
    private let advisor: RouteAdvisor
    private let access: Access
    private let coreUpdate: CoreUpdateHandoff

    struct Access: Sendable {
        var enable: @Sendable (MihomoFiles, Int) throws -> Void = { try SystemProxy.enable($0, port: $1) }
        var resume: @Sendable (MihomoFiles, Int, String) throws -> Bool = {
            try SystemProxy.enableInBackground($0, port: $1, resuming: $2)
        }
        var restore: @Sendable (MihomoFiles) throws -> Void = { try SystemProxy.restore($0) }
        var checkTunnel: @Sendable () async throws -> Void = { try await TunnelService.requireConnection() }
        var installTunnel: @Sendable () async throws -> Void = { try await TunnelService.set(true) }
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
    @ObservationIgnored private var drainingRelays: [UUID: (runtime: MihomoRuntime, root: URL, task: Task<Void, Never>)] = [:]
    private var quitting = false
    private var managedPort: Int?
    var listeningCompatibilityPort: Int? { running ? managedPort : nil }

    init(files: MihomoFiles = .shared, script: URL, advisor: RouteAdvisor,
         access: Access = Access(), coreUpdate: CoreUpdateHandoff = CoreUpdateHandoff(),
         changed: @escaping (Bool) -> Void) {
        self.access = access
        self.coreUpdate = coreUpdate
        self.files = files
        trafficMonitor = ProxyTrafficMonitor(files: files)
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
           MihomoRuntime.portFree(library.port) {
            return perform { try await self.startIfNeeded(interactive: false) }
        }
        guard shouldLaunch else {
            // An existing receipt is expected on a relay launch. Report a
            // problem only after attempting to reclaim the saved listener.
            if ownsSystemProxy && !damaged { failure = .restore }
            return nil
        }
        if let service = library.resumeService, FileManager.default.fileExists(atPath: files.resume.path) {
            return perform {
                try await self.startIfNeeded(interactive: false)
                if SystemProxy.primary() == nil {
                    self.resumeDeadline = .now.advanced(by: .seconds(60))
                } else {
                    try await self.resumeOnLogin(service)
                }
            }
        }
        return perform { try await self.startIfNeeded(interactive: false) }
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

    func clearFailure() {
        if !damaged {
            failure = nil
            pendingCoreUpdate = nil
        }
    }

    func clearTunnelServiceFailure() {
        if failure == .tunnelService || failure == .tunnelSetup || failure == .tunnelApproval { clearFailure() }
    }

    @discardableResult
    private func perform(_ task: @escaping @MainActor () async throws -> Void) -> Task<Void, Never>? {
        guard !busy, !quitting, !advisor.committing, running || !testing else { return nil }
        busy = true
        failure = nil
        operation = Task {
            defer { self.busy = false; self.operation = nil }
            let hadCore = self.running
            do { try await task() }
            catch is CancellationError { /* Declining a download leaves the current configuration intact. */ }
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
        let port = library.port
        guard record?.standby == nil, port == record?.port, api?.isCurrent == true else { systemMatches = false; return }
        let matches = ownsSystemProxy && running && record?.service == SystemProxy.primary()?.id &&
            SystemProxy.matches(current, port: port)
        // A failed attempt to switch *off* can still have a working proxy.
        // Only clear a stale warning on an actual return to our live route.
        if matches && !systemMatches && failure == .restore && bridge == nil { failure = nil }
        systemMatches = matches
    }

    private func interruptDiagnostics() {
        advisor.suspendAutomatic()
        advisor.cancelRead()
        testID = UUID()
        latency?.cancel()
        latency = nil
        measurements.finish()
    }

    private func publish() async {
        api = await engine.controller
        trafficMonitor.updateController(api, profile: current?.trafficScope, nodes: current?.nodes)
        managedPort = await engine.managedPort
        running = api != nil
        liveGroups = (try? await api?.groups()) ?? []
        advisor.setManagedSocket(running ? files.socket : nil, api: api, profile: running ? current?.automaticScope : nil,
                                 groupNames: liveGroups.map(\.name))
        revision += 1
        changed(running)
        if running { watch() }
        else {
            monitor?.cancel()
            monitor = nil
            await engine.stop()
        }
    }

    /// Local verification runs off the main actor. No login task, background
    /// refresh or recovery attempt may present a dialog or fetch an executable.
    private func prepareCore(interactive: Bool) async throws {
        guard interactive, Self.offerCoreDownload else { return try await files.install() }
        defer { corePhase = nil }
        try await files.install {
            guard !self.quitting, !Task.isCancelled else { throw CancellationError() }
            guard let confirm = self.confirmCoreDownload else { throw ProxyFailure.coreRequired }
            guard confirm(), !self.quitting else { throw CancellationError() }
            self.corePhase = .downloading
        } verifying: {
            self.corePhase = .verifying
        }
        try Task.checkCancellation()
    }

    /// Optional stand-alone install from Settings. Never start a listener,
    /// register a service, or change the user's routing as a side effect.
    @discardableResult
    func installCore() -> Task<Void, Never>? {
        guard !locked, !running else { return nil }
        return perform {
            try await self.prepareCore(interactive: true)
            self.revision += 1
        }
    }

    func cancelCoreDownload() {
        guard corePhase == .downloading else { return }
        // An offline latency test owns its own task and temporary listener.
        if testing && !running { latency?.cancel() }
        else { operation?.cancel() }
    }

    private func commit(_ value: ProxyLibrary, validate profile: ProxyProfile? = nil, interactive: Bool = false) async throws {
        guard !damaged else { throw ProxyFailure.damaged }
        let sameRouting = current.flatMap { original in value.current?.sameRouting(as: original) } == true
        let changedNodes = current.flatMap { original in value.current?.sameNodes(as: original) } != true
        let changedFeed = current?.id != value.currentID || current?.subscription != value.current?.subscription ||
            current?.updated != value.current?.updated
        if running && (!sameRouting || value.port != library.port || value.additionalPort != library.additionalPort) {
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
            if let profile {
                try await prepareCore(interactive: interactive)
                _ = try await engine.check(profile, port: value.port)
            }
            try files.save(value)
            if changedNodes { interruptDiagnostics() }
            library = value
            if changedFeed { trafficMonitor.updateController(api, profile: current?.trafficScope, nodes: current?.nodes) }
        }
        // Keep measured delays when merely starting, stopping or selecting
        // a route. Never attach a previous subscription's delays to new nodes.
        if changedNodes { measurements.invalidate() }
        if changedFeed {
            usageRequest?.cancel()
            noticeReset?.cancel()
            usageNotice = nil
        }
    }

    private func startIfNeeded(interactive: Bool) async throws {
        guard !damaged, current != nil else { throw ProxyFailure.missingProfile }
        guard !running else { return }
        try await prepareCore(interactive: interactive)
        interruptDiagnostics()
        try await engine.apply(library, previous: library, persist: false)
        await publish()
    }

    /// A relay owns the lifetime of this worker. Restart only with TUN off.
    @discardableResult
    func restart(update: MihomoRelease? = nil, allowReconnect: Bool = false) -> Task<Void, Never>? {
        perform {
            guard self.bridge == nil else { throw ProxyFailure.tunnel }
            self.updateSystemStatus()
            guard !self.ownsSystemProxy || self.systemMatches else { throw ProxyFailure.restore }
            guard self.running, let profile = self.current else {
                if update != nil { throw ProxyFailure.start }
                return try await self.startIfNeeded(interactive: true)
            }
            let files = self.files
            let reservation = try files.reserveUpdate()
            defer { close(reservation) }
            let receipt = try SystemProxy.receipt(files)
            let library = self.library
            guard let current = await Task.detached(operation: { MihomoFiles.installed(files.binary) }).value else {
                throw ProxyFailure.binary
            }
            // A stale confirmation must never download or restart a same-version build.
            if let update, !update.newer(than: current.version) {
                self.pendingCoreUpdate = nil
                throw ProxyFailure.changed
            }
            let candidate = update.map { _ in
                MihomoFiles(root: files.root.appendingPathComponent(UUID().uuidString, isDirectory: true))
            }
            var relayHandedToDrain = false
            defer {
                self.preparingUpdate = false
                if !relayHandedToDrain, let candidate {
                    try? FileManager.default.removeItem(at: candidate.root)
                }
            }
            let handoff = self.coreUpdate
            if let candidate, let update {
                self.preparingUpdate = true
                let ports = [library.port, self.managedPort].compactMap { $0 }
                try await candidate.downloadOfficial(update)
                try await Task.detached(priority: .utility) { try candidate.seedGeoData(from: files.root) }.value
                let (relayRuntime, relayPort) = try await candidate.startVerifiedRelay(
                    library, extraPort: self.managedPort, target: update, probe: handoff.probe
                )
                let useRelay = receipt != nil && self.systemMatches
                var redirected = false
                var restored = false
                var swapped = false
                @MainActor func performSwap() async throws {
                    do { try await handoff.checkIdle(ports, allowReconnect) }
                    catch is CancellationError { throw CancellationError() }
                    catch {
                        self.pendingCoreUpdate = update
                        throw ProxyFailure.coreInUse
                    }
                    self.preparingUpdate = false
                    if !useRelay { self.updateSystemStatus() }
                    guard !self.quitting, !Task.isCancelled, self.api?.isCurrent == true, await self.engine.running,
                          self.library == library, try files.load() == library, try SystemProxy.receipt(files) == receipt,
                          useRelay ? SystemProxy.matches(handoff.liveProxies(), port: relayPort)
                                   : (receipt == nil || self.systemMatches) else {
                        throw ProxyFailure.changed
                    }
                    self.interruptDiagnostics()
                    swapped = true
                    try await self.engine.restart(library, update: candidate, expected: current.fingerprint,
                                                  target: update, probe: handoff.probe)
                }
                do {
                    if useRelay, let receipt {
                        try await handoff.withSystemProxyRelay(
                            receipt: receipt,
                            port: library.port,
                            relayPort: relayPort,
                            onRedirect: { redirected = true },
                            onRestore: { restored = true },
                            canReturn: { await self.engine.running && handoff.handoff().listening(library.port) },
                            work: performSwap
                        )
                    } else {
                        await relayRuntime.stop()
                        try await performSwap()
                    }
                    self.pendingCoreUpdate = nil
                } catch {
                    if redirected {
                        relayHandedToDrain = true
                        self.drainRelay(relayRuntime, port: relayPort, root: candidate.root,
                                        keepWhileReferenced: restored ? nil : receipt?.service)
                    } else {
                        await relayRuntime.stop()
                    }
                    if swapped { await self.publish() }
                    throw error
                }
                if redirected {
                    relayHandedToDrain = true
                    self.drainRelay(relayRuntime, port: relayPort, root: candidate.root, keepWhileReferenced: nil)
                } else {
                    await relayRuntime.stop()
                }
                await self.publish()
                return
            } else {
                _ = try await self.engine.check(profile, port: library.port, extraPort: self.managedPort)
            }
            self.updateSystemStatus()
            guard !self.quitting, !Task.isCancelled, self.api?.isCurrent == true, await self.engine.running,
                  self.library == library, try files.load() == library, try SystemProxy.receipt(files) == receipt,
                  receipt == nil || self.systemMatches else { throw ProxyFailure.changed }
            self.interruptDiagnostics()
            do {
                try await self.engine.restart(library, update: nil, expected: current.fingerprint,
                                              target: .bundled, probe: handoff.probe)
            } catch { await self.publish(); throw error }
            self.pendingCoreUpdate = nil
            await self.publish()
        }
    }

    private func drainRelay(_ runtime: MihomoRuntime, port: Int, root: URL, keepWhileReferenced serviceID: String?) {
        let id = UUID()
        let handoff = coreUpdate
        let task = Task { [weak self] in
            if let serviceID {
                while !Task.isCancelled {
                    let local = handoff.handoff()
                    let saved = (try? local.read(serviceID).references(port)) ?? true
                    let live = LocalProxyHandoff.Snapshot(name: "", settings: handoff.liveProxies()).references(port)
                    if !saved && !live { break }
                    try? await Task.sleep(for: .seconds(3))
                }
            }
            await handoff.drain(port) {
                guard !Task.isCancelled else { return false }
                return await runtime.running
            }
            await runtime.stop()
            try? FileManager.default.removeItem(at: root)
            await MainActor.run { _ = self?.drainingRelays.removeValue(forKey: id) }
        }
        drainingRelays[id] = (runtime, root, task)
    }

    private func stopDrainingRelays() async {
        let relays = Array(drainingRelays.values)
        drainingRelays.removeAll()
        for relay in relays {
            relay.task.cancel()
            await relay.task.value
        }
    }

    @discardableResult
    func start() -> Task<Void, Never>? {
        perform { try await self.startIfNeeded(interactive: true) }
    }

    private func releaseSystemProxy() async throws {
        let files = files, access = access
        do { try await Task.detached(priority: .userInitiated) { try access.restore(files) }.value }
        catch { throw ProxyFailure.restore }
        ownsSystemProxy = false
        systemMatches = false
    }

    private func disconnect() async throws {
        pendingCoreUpdate = nil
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
        let usage = usageRequest
        let usageOnly = usage != nil && !active
        usage?.cancel()
        noticeReset?.cancel()
        usageNotice = nil
        if preparingUpdate || corePhase != nil { operation?.cancel() }
        latency?.cancel()
        // A profile-only refresh can still hold a private staging file. Let
        // its cancellation unwind before AppKit completes termination.
        _ = await usage?.result
        await latency?.value
        await operation?.value
        await stopDrainingRelays()
        if usageOnly && !active { return true }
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
            try await startIfNeeded(interactive: true)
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
        if library.resumeService != nil {
            var next = library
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
    func system(_ enabled: Bool) -> Task<Void, Never>? {
        resumeDeadline = nil
        return perform {
            if !enabled { return try await self.disableSystemProxy() }
            guard !self.ownsSystemProxy else { throw ProxyFailure.restore }
            try await self.withCore {
                let files = self.files, port = self.library.port, access = self.access
                guard self.api?.isCurrent == true, await self.engine.running else { throw ProxyFailure.start }
                try await Task.detached(priority: .userInitiated) { try access.enable(files, port) }.value
            }
        }
    }

    /// Only a user action may install or repair the service. Leave both
    /// routing switches alone, even if the original request was to enable TUN.
    @discardableResult
    func repairTunnelService() -> Task<Void, Never>? {
        guard !locked, !tunEnabled, failure == .tunnelService || failure == .tunnelSetup else { return nil }
        return perform { try await self.access.installTunnel() }
    }

    @discardableResult
    func tunnel(_ enabled: Bool, setup: Bool = false) -> Task<Void, Never>? {
        resumeDeadline = nil
        return perform {
            if !enabled { return try await self.stopTunnel() }
            guard self.bridge == nil else { return }
            // Authenticate before changing the live core. No setup on launch,
            // restore, profile refresh or a failed request to a registered job.
            if setup {
                guard self.current != nil else { throw ProxyFailure.missingProfile }
                if !self.running { try await self.prepareCore(interactive: true) }
                guard !self.quitting else { return }
                try await self.access.installTunnel()
            }
            try await self.access.checkTunnel()
            guard !self.quitting else { return }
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

    var resumesProxy: Bool { library.resumeService != nil }

    @discardableResult
    func configure(port: Int, additionalPort: Int?, startOnLaunch: Bool, resume: Bool) -> Task<Void, Never>? {
        guard !locked else { return nil }
        return perform {
            var next = self.library
            guard (1024...65535).contains(port), port != additionalPort,
                  additionalPort.map({ (1024...65535).contains($0) }) ?? true else { throw ProxyFailure.port }
            if port != next.port || additionalPort != next.additionalPort {
                guard !self.running, !self.ownsSystemProxy,
                      port == next.port || MihomoRuntime.portFree(port),
                      additionalPort == next.additionalPort || additionalPort.map(MihomoRuntime.portFree) ?? true
                else { throw ProxyFailure.port }
                next.port = port
                next.additionalPort = additionalPort
            }
            next.startOnLaunch = startOnLaunch
            if resume && startOnLaunch {
                if next.resumeService == nil {
                    self.updateSystemStatus()
                    guard self.systemMatches, let record = try SystemProxy.receipt(self.files),
                          BackgroundProxyChange.eligible(record), ProxyBackground.Item.proxy.status == .enabled
                    else { throw ProxyFailure.authorization }
                    next.resumeService = record.service
                }
            } else { next.resumeService = nil }
            let invalidate = next.resumeService == nil || port != self.library.port
            if next != self.library { try await self.commit(next) }
            if invalidate {
                try? FileManager.default.removeItem(at: self.files.resume)
            }
        }
    }

    enum Import {
        case file(URL, String), remote(URL, String)
    }

    @discardableResult
    func add(_ source: Import) -> Task<Void, Never>? {
        perform {
            let profile: ProxyProfile
            switch source {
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
            try await self.commit(next, validate: profile, interactive: true)
            if first, self.shouldLaunch { try await self.startIfNeeded(interactive: false) }
        }
    }

    @discardableResult
    func use(_ id: UUID) -> Task<Void, Never>? {
        perform {
            guard let profile = self.library.profiles.first(where: { $0.id == id }) else { throw ProxyFailure.missingProfile }
            var next = self.library
            next.currentID = id
            try await self.commit(next, validate: profile, interactive: true)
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
                profile.usageRefreshedAt = nil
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
            if next.profiles.isEmpty { next.additionalPort = nil; next.resumeService = nil }
            try await self.commit(next)
        }
    }

    func usagePhase(for id: UUID) -> UsagePhase {
        if refreshingUsage == id { return .loading }
        if let notice = usageNotice, notice.id == id { return notice.phase }
        return .idle
    }

    private func showUsageNotice(_ phase: UsagePhase, for id: UUID) {
        usageNotice = (id, phase)
        noticeReset = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            self?.usageNotice = nil
        }
    }

    // A timed-out transport may still deliver headers. Only the caller can
    // save a report, and it stops listening as soon as this deadline expires.
    private static func usageReport(until deadline: ContinuousClock.Instant?,
                                    read: @escaping @MainActor () async throws -> ProxyQuota?) async throws -> ProxyQuota? {
        guard let deadline else { return try await read() }
        let (results, reply) = AsyncThrowingStream<ProxyQuota?, Error>.makeStream()
        let transfer = Task {
            do {
                try Task.checkCancellation()
                let report = try await read()
                try Task.checkCancellation()
                reply.yield(report)
                reply.finish()
            } catch { reply.finish(throwing: error) }
        }
        let timer = Task {
            try await Task.sleep(until: deadline, clock: .continuous)
            reply.finish(throwing: ProxyFailure.download)
        }
        defer {
            transfer.cancel()
            timer.cancel()
        }
        for try await report in results {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw ProxyFailure.download }
            return report
        }
        throw CancellationError()
    }

    // The request belongs to the profile, so navigating to Profiles must not
    // cancel it. The server reports usage independently from the node list.
    @discardableResult
    func refreshUsage(_ id: UUID, timeout: Duration? = nil,
                      using read: @escaping (URL) async throws -> ProxyQuota? = MihomoFiles.fetchUsage)
        -> Task<Bool, Error>? {
        guard !locked, refreshingUsage == nil, let source = current, source.id == id,
              let url = source.subscription else { return nil }
        noticeReset?.cancel()
        usageNotice = nil
        refreshingUsage = id
        let updated = source.updated
        let deadline = timeout.map { ContinuousClock.now.advanced(by: $0) }
        let request = Task {
            var phase = UsagePhase.failed
            defer {
                self.refreshingUsage = nil
                self.usageRequest = nil
                if phase != .idle, !Task.isCancelled, !self.quitting, self.current?.id == id,
                   self.current?.subscription == url, self.current?.updated == updated {
                    self.showUsageNotice(phase, for: id)
                }
            }
            try Task.checkCancellation()
            let report = try await Self.usageReport(until: deadline) { [weak proxy = self] in
                let value = try await read(url)
                // Wait within the same budget without cancelling a route switch.
                await proxy?.operation?.value
                await proxy?.advisor.pendingCommit?.value
                return value
            }
            // A superseded response is not a failed network request.
            phase = .idle
            guard !locked, var profile = current, profile.id == id, profile.subscription == url,
                  profile.updated == updated else { throw ProxyFailure.changed }
            try Task.checkCancellation()
            guard let report, report.usedBytes != nil, report.canReplace(profile.quota) else {
                phase = .unavailable
                return false
            }
            let original = library
            profile.quota = report
            profile.quotaUpdated = nil
            profile.usageRefreshedAt = Date()
            var next = original
            next.update(profile)
            phase = .failed
            let save = try await files.prepareUsageSave(next, replacing: original)
            guard !locked, library == original else {
                phase = .idle
                throw ProxyFailure.changed
            }
            if let deadline, ContinuousClock.now >= deadline { throw ProxyFailure.download }
            try save()
            library = next
            phase = .updated
            return true
        }
        usageRequest = request
        return request
    }

    @discardableResult
    func refresh(_ id: UUID, automatic: Bool = false) -> Task<Void, Never>? {
        guard refreshingUsage == nil else { return nil }
        return perform {
            var next = self.library
            guard var profile = next.profiles.first(where: { $0.id == id }),
                  let url = profile.subscription else { throw ProxyFailure.source }
            self.retry[id] = Date().addingTimeInterval(900)
            let incoming = try await self.files.fetch(url, name: profile.name, script: self.script)
            try profile.refresh(from: incoming)
            next.update(profile)
            try await self.commit(next, validate: profile, interactive: !automatic)
            self.retry[id] = nil
        }
    }

    @discardableResult
    func change(mode: ProxyMode, profileID: UUID) -> Task<Void, Never>? {
        perform {
            var next = self.library
            guard var current = next.current, current.id == profileID else { throw ProxyFailure.changed }
            current.mode = mode
            next.update(current)
            try await self.commit(next, validate: current, interactive: true)
        }
    }

    /// Reject stale selections when the subscription has refreshed under an open sheet.
    @discardableResult
    func editRules(_ edit: ProxyProfile.RuleEdit, in snapshot: ProxyProfile) -> Task<Void, Never>? {
        perform {
            var next = self.library
            guard var profile = next.current, profile.id == snapshot.id,
                  profile.ruleList == snapshot.ruleList, profile.removedRules == snapshot.removedRules
            else { throw ProxyFailure.changed }
            try profile.editRules(edit)
            next.update(profile)
            try await self.commit(next, validate: profile, interactive: true)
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
                self.advisor.pauseForManualChoice()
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

    var automaticGroup: String? { advisor.monitors(api) ? advisor.groupName : advisor.pendingGroup }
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
        running && !locked && !testing && !advisor.busy && !advisor.automaticRequested &&
            acceptsAutomatic && automaticSelector(group) != nil && api?.isCurrent == true
    }

    @discardableResult
    func setAutomatic(_ enabled: Bool, in group: ProxyGroup?) -> Task<Void, Never>? {
        if !enabled {
            if automaticGroup != nil { advisor.stopAutomatic() }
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
        } else {
            names = current.nodes
        }
        let temporary = !running
        let token = UUID()
        testID = token
        failure = nil
        measurements.begin(names)
        latency = Task {
            do {
                // The temporary listener is never published as the active core.
                // No profile is saved and no system or tunnel access is requested.
                if temporary {
                    try await prepareCore(interactive: true)
                    try Task.checkCancellation()
                    try await engine.apply(library, previous: library, persist: false)
                }
                guard let controller = await engine.controller else { throw ProxyFailure.start }
                await measure(names, via: controller)
            } catch is CancellationError {
                // A declined download is not a latency failure.
            } catch {
                if !Task.isCancelled { failure = error as? ProxyFailure ?? .start }
            }
            if temporary { await engine.stop() }
            guard token == testID else { return }
            measurements.finish()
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
                measurements.record(delay, for: key)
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
                      record.standby == nil, record.port == library.port,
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
                          self.refreshingUsage == nil,
                          let stale = self.library.profiles.first(where: {
                              guard let minutes = $0.interval, minutes >= 15, $0.subscription != nil else { return false }
                              return $0.updated.timeIntervalSinceNow <= -Double(minutes) * 60 &&
                                  (self.retry[$0.id] ?? .distantPast) < Date()
                          }) {
                    self.refresh(stale.id, automatic: true)
                } else if let api = self.api {
                    self.advisor.resumeManagedIfNeeded(api)
                }
            }
        }
    }
}
