import SwiftUI
import ConcertinoCore
import SystemConfiguration

/// Kept in memory. Only a profile-scoped digest is used for historical scores.
struct RoutePath: Equatable, Sendable {
    var service: String
    var interface: String
    var router: String
    var addresses: [String]

    static func current() -> Self? {
        for family in ["IPv4", "IPv6"] {
            let key = "State:/Network/Global/" + family
            guard let state = SCDynamicStoreCopyValue(nil, key as CFString) as? [String: Any],
                  let id = state["PrimaryService"] as? String, let name = state["PrimaryInterface"] as? String
            else { continue }
            let localKey = "State:/Network/Interface/" + name + "/" + family
            let local = SCDynamicStoreCopyValue(nil, localKey as CFString) as? [String: Any]
            let addresses = (local?["Addresses"] as? [String] ?? []).sorted()
            let router = state["Router"] as? String ?? ""
            guard !addresses.isEmpty || !router.isEmpty else { return nil }
            return Self(service: id, interface: name, router: router, addresses: addresses)
        }
        return nil
    }
}

/// Owned by VPSStore, outside the lifetime of the VPN page and library window.
@MainActor @Observable final class RouteAdvisor {
    enum Phase { case idle, loading, screening, measuring, applying, undoing }
    private(set) var phase = Phase.idle
    let journal: NetworkJournal
    private(set) var groups: [RouteSelector] = []
    private(set) var comparison: RouteComparison?
    private(set) var verification: RouteComparison?
    private var lastSwitch: RouteComparison?
    var undo: RouteComparison? {
        guard let lastSwitch, lastSwitch.group.name == groupName else { return nil }
        return lastSwitch
    }
    private(set) var message: String?
    private(set) var round = 0
    private var automaticTarget: RouteTarget?
    var automatic: Bool { automaticTarget != nil }
    /// Keep the opt-out available while a saved choice is waiting for the
    /// network and a fresh, matching controller catalog. This never authorizes a write.
    private(set) var pendingGroup: String?
    var automaticRequested: Bool { automatic || pendingGroup != nil }
    private(set) var nextCheck: Date?
    private(set) var monitor: RouteMonitor
    var groupName = "" { didSet { if groupName != oldValue { resetPair() } } }
    var candidate = "" { didSet { if candidate != oldValue { scopeChanged() } } }
    private var preferredTarget: RouteTarget
    var target: RouteTarget {
        if let automaticTarget { return automaticTarget }
        if pendingGroup != nil, let intent = history.intent, let site = RouteTarget(rawValue: intent.target) { return site }
        return preferredTarget
    }
    private static let targetKey = "network.comparison.site"
    private let defaults: UserDefaults?
    var group: RouteSelector? { groups.first { $0.name == groupName } }
    var choices: [String] { group.map { value in value.routes.filter { $0 != value.selected } } ?? [] }
    var busy: Bool { phase != .idle }
    // The timer clears nextCheck before starting its own measurement.
    var awaitingConfirmation: Bool { automatic && monitor.contender != nil && nextCheck != nil }
    var committing: Bool { phase == .applying || phase == .undoing }
    var pendingCommit: Task<Void, Never>? { committing ? work : nil }
    private var controller: (any RouteController)?
    private var work: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var checkDue = false
    private var source: VPNPreferences?
    private var pendingSourceReset = false
    private var terminating = false
    private var managedSocket: String?
    @ObservationIgnored private var managedAPI: MihomoController?
    @ObservationIgnored private var managedProfile: String?
    @ObservationIgnored private var history: RouteHistory
    @ObservationIgnored private var heartbeat: Task<Void, Never>?
    @ObservationIgnored private var resumePath: RoutePath?
    @ObservationIgnored private var lastResume: ContinuousClock.Instant?
    @ObservationIgnored var didSelect: (() -> Void)?
    @ObservationIgnored var canMeasure: () -> Bool = { true }
    private let readPath: @Sendable () -> RoutePath?
    private var automaticPath: RoutePath?
    private var comparisonPath: RoutePath?

    func resumeAfterCancelledQuit() { terminating = false }

    func setManagedSocket(_ path: String?, api: MihomoController?, profile: String?, groupNames: [String]) {
        guard !committing else { return }
        suspendAutomatic()
        cancelRead()
        managedSocket = path
        managedAPI = api
        managedProfile = profile
        pendingGroup = nil
        if acceptsManagedSource, let intent = history.intent, intent.profile == profile, api != nil {
            pendingGroup = groupNames.first(where: intent.matchesName)
        }
        resumePath = nil
        lastResume = nil
        reset()
    }

    init(timing: RouteMonitor.Timing = .init(), journal: NetworkJournal? = nil, defaults: UserDefaults? = nil,
         readPath: @escaping @Sendable () -> RoutePath? = { RoutePath.current() }) {
        self.readPath = readPath
        self.defaults = defaults
        preferredTarget = defaults?.string(forKey: Self.targetKey).flatMap(RouteTarget.init(rawValue:)) ?? .cloudflare
        self.history = RouteHistory(defaults: defaults)
        self.journal = journal ?? NetworkJournal()
        monitor = RouteMonitor(timing: timing)
    }

    // Resuming a saved group uses its own target without rewriting this preference.
    func selectTarget(_ site: RouteTarget) {
        guard !busy, !automaticRequested, !terminating, site != preferredTarget else { return }
        preferredTarget = site
        clearResult()
        defaults?.set(site.rawValue, forKey: Self.targetKey)
    }

    private func clearResult() {
        comparisonPath = nil
        comparison = nil
        verification = nil
        message = nil
    }

    private func scopeChanged() {
        if automatic && !committing { stopAutomatic() }
        clearResult()
    }

    private func resetPair() {
        candidate = choices.count == 1 ? choices[0] : ""
        scopeChanged()
    }

    private func cancelTimer() {
        timer?.cancel()
        timer = nil
        nextCheck = nil
        checkDue = false
    }

    var acceptsManagedSource: Bool { source == nil || source?.source == .automatic }

    func monitors(_ api: MihomoController?) -> Bool {
        guard automatic, let api else { return false }
        return controller as? MihomoController == api
    }

    /// The status item may be opened before the diagnostics page. Bind
    /// consent to its exact running controller, group and current selection.
    @discardableResult
    func startManaged(_ api: MihomoController, group name: String, selected: String) -> Task<Void, Never>? {
        guard !terminating, !busy, !automaticRequested, acceptsManagedSource, api.isCurrent, canMeasure() else { return nil }
        if source == nil { source = VPNPreferences() }
        phase = .loading
        work = Task {
            let catalog = try? await api.selectors()
            guard !Task.isCancelled else { return }
            end()
            guard !terminating, canMeasure(), acceptsManagedSource, api.isCurrent, let catalog,
                  catalog.contains(where: { $0.name == name && $0.selected == selected }) else {
                message = "The group changed or is unavailable. Reload the routes."
                return
            }
            acceptCatalog(api, groups: catalog, sameSource: api == controller as? MihomoController)
            groupName = name
            candidate = choices.count == 1 ? choices[0] : ""
            await startAutomatic()?.value
        }
        return work
    }

    @discardableResult
    func startAutomatic(resuming site: RouteTarget? = nil) -> Task<Void, Never>? {
        guard !terminating, !automatic, !busy, pendingGroup == nil || site != nil,
              controller != nil, !choices.isEmpty,
              candidate.isEmpty || choices.contains(candidate) else { return nil }
        guard canMeasure(), let path = readPath() else {
            message = "Check the network connection and try again."
            return nil
        }
        automaticPath = path
        monitor.reset()
        if let site, site != target { clearResult() }
        automaticTarget = site ?? preferredTarget
        pendingGroup = nil
        if let profile = managedProfile, let group, monitors(managedAPI), acceptsManagedSource {
            let pause = history.intent?.profile == profile ? history.intent?.pauseUntil : nil
            history.intent = RouteHistory.Intent(profile: profile, group: group, target: target,
                                                candidate: candidate, pauseUntil: pause)
            if let pause, pause.timeIntervalSinceNow > 0 { monitor.hold(remaining: pause.timeIntervalSinceNow) }
            startHeartbeat()
        }
        return compare()
    }

    func stopAutomatic() {
        if acceptsManagedSource { history.intent = nil }
        if pendingGroup != nil {
            pendingGroup = nil
            cancelRead()
            clearResult()
        }
        suspendAutomatic()
    }

    func suspendAutomatic() {
        guard automatic else { return }
        stopAfterChange(preserveIntent: true)
        // Cancel even during the preflight read. After a write has begun the
        // controller finishes verification or rollback in a protected task.
        if phase == .applying { work?.cancel() }
        cancelRead()
    }

    func pauseForManualChoice() {
        guard let profile = managedProfile, history.intent?.profile == profile else { stopAutomatic(); return }
        history.intent?.pinned = nil
        history.intent?.pauseUntil = Date().addingTimeInterval(monitor.timing.cooldown)
        monitor.hold()
        suspendAutomatic()
        resumePath = nil
        lastResume = nil
        clearResult()
    }

    /// The core watchdog calls this after launch, a reload or an explicit
    /// manual choice. Require the same path on two polls before probing.
    func resumeManagedIfNeeded(_ api: MihomoController) {
        guard !terminating, !busy, !automatic, acceptsManagedSource,
              let intent = history.intent, intent.profile == managedProfile,
              managedAPI == api, api.isCurrent, canMeasure() else { return }
        guard let path = readPath() else { resumePath = nil; return }
        guard resumePath == path else { resumePath = path; lastResume = nil; return }
        if let lastResume, lastResume.duration(to: .now) < .seconds(30) { return }
        lastResume = .now
        phase = .loading
        work = Task {
            let catalog = try? await api.selectors()
            guard !Task.isCancelled else { return }
            end()
            guard !terminating, managedAPI == api, api.isCurrent, acceptsManagedSource, canMeasure(),
                  readPath() == path, history.intent?.group == intent.group, let catalog else { return }
            guard let match = intent.match(catalog), let site = RouteTarget(rawValue: intent.target) else {
                history.intent = nil
                pendingGroup = nil
                message = "Routes changed. Auto-switch is off."
                return
            }
            if source == nil { source = VPNPreferences() }
            configure(api, groups: catalog)
            groupName = match.group.name
            candidate = match.candidate
            await startAutomatic(resuming: site)?.value
        }
    }

    var historyScope: RouteHistory.Scope? {
        guard acceptsManagedSource, monitors(managedAPI), let profile = managedProfile, let group,
              let path = automaticPath, readPath() == path else { return nil }
        return RouteHistory.Scope(profile: profile, path: path, group: group.name, target: target)
    }

    func recordTransfers(_ routes: [VPSRouteReading], in scope: RouteHistory.Scope, at date: Date) {
        guard historyScope == scope, let group else { return }
        let members = Set(group.routes)
        history.observe(routes.filter { members.contains($0.name) }, in: scope, at: date)
        history.save()
    }

    /// The expensive speed test is never started here. Read anonymous byte
    /// counters from our own core and check liveness between full comparisons.
    private func startHeartbeat() {
        heartbeat?.cancel()
        guard let api = managedAPI else { return }
        let interval = monitor.timing.heartbeat / 2
        heartbeat = Task(priority: .utility) { [weak self] in
            var previous: RouteTraffic?
            var lastAlarm: ContinuousClock.Instant?
            var due = false
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(interval)) } catch { return }
                guard let self, self.monitors(api) else { return }
                guard !self.busy, !self.awaitingConfirmation, self.canMeasure() else { previous = nil; continue }
                guard let scope = self.historyScope, let group = self.group else { self.pathChanged(); return }
                let sample = try? await api.routeTraffic(in: group.name)
                guard !Task.isCancelled, self.historyScope == scope, self.group == group else { previous = nil; continue }
                if let sample, let previous {
                    let members = Set(group.routes)
                    self.history.observe(sample.rates(since: previous).filter { members.contains($0.key) }, in: scope)
                }
                previous = sample
                due.toggle()
                guard !due, !self.busy, !self.awaitingConfirmation, self.canMeasure() else { continue }
                if let lastAlarm, lastAlarm.duration(to: .now) < .seconds(self.monitor.alarmInterval) { continue }
                let site = self.target
                guard await api.delay(route: group.selected, target: site) == nil,
                      !Task.isCancelled, await api.delay(route: group.selected, target: site.reference) == nil,
                      !Task.isCancelled, self.historyScope == scope, self.group == group,
                      !self.busy, !self.awaitingConfirmation, self.canMeasure() else { continue }
                // An alarm only pulls the next comparison forward. It never
                // substitutes for either of the independent confirmation runs.
                lastAlarm = .now
                self.compare()
            }
        }
    }

    private func scheduleCheck() {
        guard automatic, !terminating, !busy else { return }
        let delay = monitor.retryInterval
        nextCheck = Date().addingTimeInterval(delay)
        timer = Task(priority: .utility) { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard !Task.isCancelled, let self, self.automatic else { return }
            self.timer = nil
            self.nextCheck = nil
            if self.busy { self.checkDue = true }
            else { self.compare() }
        }
    }

    func cancelRead() {
        // Dismissing a page can only cancel a foreground diagnostic.
        guard !automatic, busy, !committing else { return }
        work?.cancel()
        end()
    }

    func shutdown() -> Task<Void, Never>? {
        terminating = true
        suspendAutomatic()
        cancelRead()
        if phase == .applying { work?.cancel() }
        return pendingCommit
    }

    func updateSource(_ preferences: VPNPreferences) {
        guard source != preferences else { return }
        if preferences.source != .automatic { history.intent = nil; pendingGroup = nil }
        source = preferences
        suspendAutomatic()
        cancelRead()
        if committing {
            if phase == .applying { work?.cancel() }
            pendingSourceReset = true
        } else { reset() }
    }

    private func reset() {
        pendingSourceReset = false
        controller = nil
        groups = []
        groupName = ""
        lastSwitch = nil
        clearResult()
    }

    private func end() {
        let selected = committing
        phase = .idle
        if selected { didSelect?() }
        work = nil
        if pendingSourceReset { reset() }
        if automatic && checkDue { compare() }
        else if automatic && timer == nil { scheduleCheck() }
    }

    func load(_ preferences: VPNPreferences) {
        guard !terminating, !busy, preferences.source != .system else { return }
        updateSource(preferences)
        phase = .loading
        work = Task {
            let path = preferences.source == .automatic ? self.managedSocket : preferences.customPath
            let local = MihomoController.local(configured: path)
            let catalog = try? await local?.selectors()
            guard !Task.isCancelled else { return }
            if let local, let catalog {
                acceptCatalog(local, groups: catalog, sameSource: local == controller as? MihomoController)
            } else {
                if local == nil || local != controller as? MihomoController {
                    stopAfterChange()
                    reset()
                }
                message = preferences.source == .automatic ? "No compatible local controller detected." :
                    "Cannot read this socket. Check the path and client settings."
            }
            end()
        }
    }

    /// A normal refresh keeps the selection, samples, and original timer.
    /// A new socket, a manual switch or a membership change invalidates consent.
    func acceptCatalog(_ local: any RouteController, groups catalog: [RouteSelector], sameSource: Bool) {
        // A manual edit invalidates undo even while another group is on screen.
        if let lastSwitch, !sameSource || !catalog.contains(lastSwitch.group.selecting(lastSwitch.candidate)) {
            self.lastSwitch = nil
        }
        if sameSource, let group, catalog.contains(group) {
            groups = catalog
            message = nil
        } else {
            let wasMonitoring = automatic
            configure(local, groups: catalog)
            if wasMonitoring { message = "Routes changed. Auto-switch is off." }
        }
        if catalog.isEmpty { message = "Choose a manual Mihomo group with at least two proxy nodes." }
    }

    func configure(_ controller: any RouteController, groups: [RouteSelector]) {
        stopAfterChange()
        self.controller = controller
        self.groups = groups
        if let pendingGroup, groups.contains(where: { $0.name == pendingGroup }) { groupName = pendingGroup }
        else if group == nil { groupName = groups.first?.name ?? "" }
        resetPair()
    }

    private func stopAfterChange(preserveIntent: Bool = false) {
        if monitors(managedAPI), acceptsManagedSource {
            if preserveIntent, history.intent != nil { pendingGroup = groupName }
            else { history.intent = nil; pendingGroup = nil }
        }
        heartbeat?.cancel()
        heartbeat = nil
        let previous = automaticTarget
        automaticTarget = nil
        if let previous, previous != target { clearResult() }
        automaticPath = nil
        cancelTimer()
        monitor.reset()
    }

    @discardableResult
    func compare() -> Task<Void, Never>? {
        guard !terminating, !busy, pendingGroup == nil, !awaitingConfirmation,
              let controller, let group, !choices.isEmpty else { return nil }
        guard canMeasure() else {
            if automatic { monitor.missed(); cancelTimer(); scheduleCheck() }
            return nil
        }
        guard let path = readPath(), !automatic || automaticPath == path else {
            pathChanged()
            return nil
        }
        let selected = candidate, service = target
        let requested = automatic ? monitor.contender ?? selected : selected
        let scope = historyScope
        guard requested.isEmpty || choices.contains(requested) else { return nil }
        cancelTimer()
        message = nil
        phase = requested.isEmpty ? .screening : .measuring
        round = 0
        work = Task(priority: automatic ? .utility : .userInitiated) {
            do {
                let route: String
                var readings = [RouteComparison.Screen]()
                if requested.isEmpty {
                    var preferred: [String] = []
                    if let scope, choices.count > 8 {
                        let snapshot = history.ranking(), names = choices
                        let ranking = Task.detached(priority: .utility) { snapshot.preferred(names, in: scope) }
                        preferred = await withTaskCancellationHandler { await ranking.value } onCancel: { ranking.cancel() }
                        try Task.checkCancellation()
                    }
                    readings = try await RouteComparison.screen(using: controller, group: group, target: service,
                                                                 pass: automatic ? monitor.pass : 0, preferred: preferred)
                    try Task.checkCancellation()
                    guard let best = history.best(readings, in: scope, current: group.selected)
                    else { throw RouteComparison.Failure.insufficient }
                    route = best
                    phase = .measuring
                } else {
                    route = requested
                }
                let start = ContinuousClock.now
                let result = try await RouteComparison.measure(using: controller, group: group, candidate: route,
                                                               target: service) { [weak self] value in
                    await self?.showProgress(value)
                }
                guard !Task.isCancelled else { return }
                guard self.group == group, candidate == selected, target == service else { end(); return }
                guard readPath() == path else { pathChanged(); end(); return }
                guard canMeasure() else { monitor.missed(); end(); return }
                comparisonPath = path
                comparison = result
                verification = nil
                if let scope, historyScope == scope {
                    // The paired run replaces its winner's screening score.
                    // Never train on a failed site shared by both routes.
                    if result.outcome != .unreachable {
                        readings.removeAll { $0.name == route }
                        let a = result.primary, b = result.reference
                        func entry(_ node: String, _ primary: LatencySeries, _ reference: LatencySeries) -> RouteComparison.Screen {
                            guard primary.failures == 0, reference.failures == 0,
                                  let main = primary.median, let check = reference.median else {
                                return .init(name: node, score: nil)
                            }
                            return .init(name: node, score: 2 * main + check)
                        }
                        readings.append(entry(group.selected, a.current, b.current))
                        readings.append(entry(route, a.candidate, b.candidate))
                        history.observe(readings, in: scope)
                        history.save()
                    }
                    if result.outcome == .trial, history.regression(from: group.selected, to: route, in: scope) {
                        monitor.declined()
                        message = "Keeping this node because the alternative had lower transfer speeds."
                        end()
                        return
                    }
                }
                let previous = monitor.previous
                if automatic, monitor.consider(result, started: start) {
                    await apply(result, controller: controller, confirming: previous)
                }
            } catch {
                guard !Task.isCancelled else { return }
                clearResult()
                if readPath() != path {
                    pathChanged()
                } else if let local = controller as? MihomoController, !local.isCurrent {
                    stopAfterChange()
                    reset()
                    message = "No compatible local controller detected."
                } else if error as? RouteComparison.Failure == .changed {
                    let wasMonitoring = automatic
                    stopAfterChange()
                    let updated = try? await controller.selectors()
                    guard !Task.isCancelled else { return }
                    configure(controller, groups: updated ?? [])
                    lastSwitch = nil
                    message = wasMonitoring ? "Routes changed. Auto-switch is off." :
                        "The group changed or is unavailable. Reload the routes."
                } else {
                    if automatic { monitor.missed() }
                    message = error as? RouteComparison.Failure == .insufficient ? "No candidate passed both sites." :
                        "The group changed or is unavailable. Reload the routes."
                }
            }
            end()
        }
        return work
    }

    private func pathChanged() {
        let resuming = automatic && monitors(managedAPI) && history.intent != nil
        stopAfterChange(preserveIntent: resuming)
        resumePath = nil
        lastResume = nil
        clearResult()
        message = resuming ? "Network changed. Waiting for a stable connection." : "Network changed. Run a new comparison."
    }

    private func showProgress(_ value: Int) {
        if !Task.isCancelled { round = value }
    }

    @discardableResult
    func applyConfirmed() -> Task<Void, Never>? {
        guard !terminating, !automaticRequested, !busy, let result = comparison, let controller, result.outcome == .trial,
              result.group == group, result.target == target, candidate.isEmpty || result.candidate == candidate,
              result.isFresh(at: Date()), canMeasure() else { return nil }
        guard let comparisonPath, comparisonPath == readPath() else { pathChanged(); return nil }
        phase = .applying
        work = Task {
            await apply(result, controller: controller)
            end()
        }
        return work
    }

    private func apply(_ result: RouteComparison, controller: any RouteController, confirming first: RouteComparison? = nil) async {
        phase = .applying
        do {
            guard let path = comparisonPath else { pathChanged(); return }
            let change = try await result.apply(using: controller, confirming: first) { [readPath] in readPath() == path }
            let rescue: Bool
            if case .backup = change { rescue = true } else { rescue = result.outcome == .failover }
            monitor.hold(rescue: rescue)
            clearResult()
            switch change {
            case .verified, .backup:
                // Verification already read the complete selector after its last
                // probe. Preserve that evidence even if the user just turned off.
                lastSwitch = result
                groups = groups.map { $0 == result.group ? result.group.selecting(result.candidate) : $0 }
                if !candidate.isEmpty { candidate = result.group.selected }
                if case .verified(let confirmed) = change {
                    // The protected write can finish after monitoring has been
                    // turned off. Keep undo, but never relabel the samples.
                    verification = confirmed.target == target ? confirmed : nil
                } else { message = "Switched to a verified backup." }
                if automatic, let group, let profile = managedProfile, monitors(managedAPI) {
                    history.intent = RouteHistory.Intent(profile: profile, group: group, target: target, candidate: candidate,
                                                         pauseUntil: Date().addingTimeInterval(monitor.timing.cooldown))
                }
                journal.add(.switched)
            case .restored:
                journal.add(.rolledBack)
                message = "Could not confirm the gain. Original route is active."
            case .uncertain:
                stopAfterChange()
                lastSwitch = result
                groups = []
                message = "Couldn’t verify the rollback. Check the route in your proxy app."
                return
            }
            if readPath() != path { pathChanged() }
        } catch {
            if let comparisonPath, comparisonPath != readPath() { pathChanged(); return }
            stopAfterChange()
            clearResult()
            if !Task.isCancelled { message = "Comparison expired or group changed. Reload and compare again." }
        }
    }

    @discardableResult
    func restore() -> Task<Void, Never>? {
        guard !terminating, !busy, let undo, let controller else { return nil }
        stopAutomatic()
        phase = .undoing
        work = Task {
            do {
                try await undo.restore(using: controller)
                self.lastSwitch = nil
                let latest = (try? await controller.selectors()) ?? []
                configure(controller, groups: latest)
                monitor.hold()
                journal.add(.restored)
                message = "Original route restored."
            } catch {
                message = "Couldn’t verify the rollback. Check the route in your proxy app."
            }
            end()
        }
        return work
    }
}
