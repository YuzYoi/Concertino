import SwiftUI
import ConcertinoCore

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
    private(set) var automatic = false
    private(set) var nextCheck: Date?
    private(set) var monitor: RouteMonitor
    var groupName = "" { didSet { if groupName != oldValue { resetPair() } } }
    var candidate = "" { didSet { if candidate != oldValue { scopeChanged() } } }
    var target = RouteTarget.cloudflare { didSet { if target != oldValue { scopeChanged() } } }
    var group: RouteSelector? { groups.first { $0.name == groupName } }
    var choices: [String] { group.map { value in value.routes.filter { $0 != value.selected } } ?? [] }
    var busy: Bool { phase != .idle }
    // The timer clears nextCheck before starting its own measurement.
    var awaitingConfirmation: Bool { automatic && monitor.contender != nil && nextCheck != nil }
    var committing: Bool { phase == .applying || phase == .undoing }
    private var controller: (any RouteController)?
    private var work: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var checkDue = false
    private var source: VPNPreferences?
    private var pendingSourceReset = false
    private var terminating = false
    private var managedSocket: String?
    @ObservationIgnored var didSelect: (() -> Void)?

    func resumeAfterCancelledQuit() { terminating = false }

    func setManagedSocket(_ path: String?) {
        guard !committing else { return }
        stopAutomatic()
        cancelRead()
        managedSocket = path
        reset()
    }

    init(timing: RouteMonitor.Timing = .init(), journal: NetworkJournal? = nil) {
        self.journal = journal ?? NetworkJournal()
        monitor = RouteMonitor(timing: timing)
    }

    private func clearResult() {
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

    @discardableResult
    func startAutomatic() -> Task<Void, Never>? {
        guard !terminating, !automatic, !busy, controller != nil, !choices.isEmpty,
              candidate.isEmpty || choices.contains(candidate) else { return nil }
        monitor.reset()
        automatic = true
        return compare()
    }

    func stopAutomatic() {
        guard automatic else { return }
        stopAfterChange()
        // Cancel even during the preflight read. After a write has begun the
        // controller finishes verification or rollback in a protected task.
        if phase == .applying { work?.cancel() }
        cancelRead()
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
        stopAutomatic()
        cancelRead()
        if phase == .applying { work?.cancel() }
        return committing ? work : nil
    }

    func updateSource(_ preferences: VPNPreferences) {
        guard source != preferences else { return }
        source = preferences
        stopAutomatic()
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
            let discover = preferences.source == .automatic && self.managedSocket == nil
            let path = discover ? await VPSDiagnostics.routeProfileRevision(VPSStore.vergeProbe, after: nil).controllerSocket
                : (preferences.source == .automatic ? self.managedSocket : preferences.customPath)
            guard !Task.isCancelled else { return }
            let local = MihomoController.local(configured: path, automatic: discover)
            let catalog = try? await local?.selectors()
            guard !Task.isCancelled else { return }
            if let local, let catalog {
                acceptCatalog(local, groups: catalog, sameSource: local == controller as? MihomoController)
            } else {
                if local == nil || local != controller as? MihomoController {
                    stopAfterChange()
                    reset()
                }
                message = discover ? "No compatible local controller detected." :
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
        if group == nil { groupName = groups.first?.name ?? "" }
        resetPair()
    }

    private func stopAfterChange() {
        automatic = false
        cancelTimer()
        monitor.reset()
    }

    @discardableResult
    func compare() -> Task<Void, Never>? {
        guard !terminating, !busy, !awaitingConfirmation, let controller, let group, !choices.isEmpty else { return nil }
        let selected = candidate, service = target
        let requested = automatic ? monitor.contender ?? selected : selected
        guard requested.isEmpty || choices.contains(requested) else { return nil }
        cancelTimer()
        message = nil
        phase = requested.isEmpty ? .screening : .measuring
        round = 0
        work = Task(priority: automatic ? .utility : .userInitiated) {
            do {
                let route: String
                if requested.isEmpty {
                    route = try await RouteComparison.shortlistWinner(using: controller, group: group, target: service,
                                                                       pass: automatic ? monitor.pass : 0)
                    try Task.checkCancellation()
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
                comparison = result
                verification = nil
                if automatic, monitor.consider(result, started: start) {
                    await apply(result, controller: controller)
                }
            } catch {
                guard !Task.isCancelled else { return }
                clearResult()
                if let local = controller as? MihomoController, !local.isCurrent {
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

    private func showProgress(_ value: Int) {
        if !Task.isCancelled { round = value }
    }

    @discardableResult
    func applyConfirmed() -> Task<Void, Never>? {
        guard !terminating, !automatic, !busy, let result = comparison, let controller, result.outcome == .trial,
              result.group == group, result.target == target, candidate.isEmpty || result.candidate == candidate,
              result.isFresh(at: Date()) else { return nil }
        phase = .applying
        work = Task {
            await apply(result, controller: controller)
            end()
        }
        return work
    }

    private func apply(_ result: RouteComparison, controller: any RouteController) async {
        phase = .applying
        do {
            let change = try await result.apply(using: controller)
            monitor.hold()
            clearResult()
            switch change {
            case .verified(let confirmed):
                // Verification already read the complete selector after its last
                // probe. Preserve that evidence even if the user just turned off.
                lastSwitch = result
                groups = groups.map { $0 == result.group ? result.group.selecting(result.candidate) : $0 }
                if !candidate.isEmpty { candidate = result.group.selected }
                verification = confirmed
                journal.add(.switched)
            case .restored:
                journal.add(.rolledBack)
                message = "Could not confirm the gain. Original route is active."
            case .uncertain:
                stopAfterChange()
                lastSwitch = result
                groups = []
                message = "Couldn’t verify the rollback. Check the route in your proxy app."
            }
        } catch {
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
