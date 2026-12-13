import SwiftUI
import ConcertinoCore

/// Consent applies to one named pair, target and run. Nothing here is persisted.
@MainActor @Observable final class RouteAdvisor {
    enum Phase { case idle, loading, screening, measuring, applying, undoing }
    private(set) var phase = Phase.idle
    private(set) var journal = NetworkJournal()
    private(set) var groups: [RouteSelector] = []
    private(set) var comparison: RouteComparison?
    private(set) var verification: RouteComparison?
    private(set) var undo: RouteComparison?
    private(set) var message: String?
    private(set) var round = 0
    private(set) var screened = 0
    var groupName = "" { didSet { if groupName != oldValue { resetPair() } } }
    var candidate = "" { didSet { if candidate != oldValue { clearResult() } } }
    var target = RouteTarget.cloudflare { didSet { if target != oldValue { clearResult() } } }
    var group: RouteSelector? { groups.first { $0.name == groupName } }
    var choices: [String] { group.map { value in value.routes.filter { $0 != value.selected } } ?? [] }
    var busy: Bool { phase != .idle }
    private var controller: (any RouteController)?
    private var work: Task<Void, Never>?
    private var source: VPNPreferences?
    private var pendingSourceReset = false

    private func clearResult() {
        comparison = nil
        verification = nil
        screened = 0
        message = nil
    }

    private func resetPair() {
        candidate = choices.count == 1 ? choices[0] : ""
        clearResult()
    }

    func cancelRead() {
        guard phase == .loading || phase == .measuring || phase == .screening else { return }
        work?.cancel()
        end()
    }

    func updateSource(_ preferences: VPNPreferences) {
        guard source != preferences else { return }
        source = preferences
        cancelRead()
        if busy { pendingSourceReset = true }
        else { reset() }
    }

    private func reset() {
        pendingSourceReset = false
        controller = nil
        groups = []
        groupName = ""
        undo = nil
        clearResult()
    }

    private func end() {
        phase = .idle
        work = nil
        if pendingSourceReset { reset() }
    }

    func load(_ preferences: VPNPreferences) {
        guard !busy, preferences.source != .system else { return }
        updateSource(preferences)
        phase = .loading
        clearResult()
        work = Task {
            let automatic = preferences.source == .automatic
            let path = automatic ? await VPSDiagnostics.routeProfileRevision(VPSStore.vergeProbe, after: nil).controllerSocket
                : preferences.customPath
            let local = MihomoController.local(configured: path, automatic: automatic)
            let catalog = try? await local?.selectors()
            guard !Task.isCancelled else { return }
            if let local, let catalog, !catalog.isEmpty {
                if local != controller as? MihomoController { undo = nil }
                configure(local, groups: catalog)
            } else {
                groups = []
                if catalog != nil {
                    message = "Choose a manual Mihomo group with at least two proxy nodes."
                } else {
                    message = automatic ? "No compatible local controller detected." :
                        "Cannot read this socket. Check the path and client settings."
                }
            }
            end()
        }
    }

    func configure(_ controller: any RouteController, groups: [RouteSelector]) {
        self.controller = controller
        self.groups = groups
        if group == nil { groupName = groups.first?.name ?? "" }
        resetPair()
    }

    @discardableResult
    func compare(applyIfFaster: Bool) -> Task<Void, Never>? {
        guard !busy, let controller, let group, !choices.isEmpty else { return nil }
        let requested = candidate, service = target
        guard requested.isEmpty ? !applyIfFaster : choices.contains(requested) else { return nil }
        clearResult()
        phase = requested.isEmpty ? .screening : .measuring
        round = 0
        work = Task {
            do {
                let route: String
                if requested.isEmpty {
                    route = try await RouteComparison.shortlistWinner(using: controller, group: group, target: service)
                    try Task.checkCancellation()
                    candidate = route
                    screened = group.shortlist.count
                    phase = .measuring
                } else {
                    route = requested
                }
                let result = try await RouteComparison.measure(using: controller, group: group, candidate: route,
                                                               target: service) { [weak self] value in
                    await self?.showProgress(value)
                }
                guard !Task.isCancelled else { return }
                guard self.group == group, route == candidate, target == service else { end(); return }
                comparison = result
                if applyIfFaster, result.outcome == .trial {
                    await apply(result, controller: controller)
                }
            } catch {
                guard !Task.isCancelled else { return }
                message = error as? RouteComparison.Failure == .insufficient ? "No candidate passed both sites." :
                    "The group changed or is unavailable. Reload the routes."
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
        guard !busy, let result = comparison, let controller, result.outcome == .trial else { return nil }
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
            switch try await result.apply(using: controller) {
            case .verified(let confirmed):
                undo = result
                if let latest = try? await controller.selectors(),
                   let current = latest.first(where: { $0.name == result.group.name }),
                   current.selected == result.candidate, current.routes == result.group.routes {
                    configure(controller, groups: latest)
                    candidate = result.group.selected
                } else {
                    groups = []
                    comparison = nil
                    message = "Could not confirm the active route. Check your proxy client."
                    return
                }
                comparison = nil
                verification = confirmed
                journal.add(.switched)
                message = nil
            case .restored:
                comparison = nil
                message = "Could not confirm the gain. Original route is active."
            case .uncertain:
                comparison = nil
                undo = result
                groups = []
                message = "Couldn’t verify the rollback. Check the route in your proxy app."
            }
        } catch {
            comparison = nil
            message = "Comparison expired or group changed. Reload and compare again."
        }
    }

    @discardableResult
    func restore() -> Task<Void, Never>? {
        guard !busy, let undo, let controller else { return nil }
        phase = .undoing
        work = Task {
            do {
                try await undo.restore(using: controller)
                self.undo = nil
                let latest = (try? await controller.selectors()) ?? []
                configure(controller, groups: latest)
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
