import Foundation
import Observation

/// A manual check can join a scheduled request, even when the panel was
/// opened while the request was already running. Only the panel can install.
@MainActor @Observable final class DailyUpdateCheck {
    private static let preference = "checkForAppUpdatesDaily"
    private static let lastAttempt = "lastAppUpdateCheck"
    private static let badge = "appUpdateAvailableForBuild"
    private let defaults: UserDefaults
    private let build: Int?
    private let fetch: @MainActor () async -> AppUpdate
    private var pending: Task<AppUpdate, Never>?
    private var generation = 0
    private var automaticOnly = false
    private var stopped = false

    var enabled: Bool {
        didSet {
            defaults.set(enabled, forKey: Self.preference)
            if !enabled && automaticOnly { cancel() }
        }
    }
    private(set) var available: Bool
    // A manual check can report an update even when sidebar notifications are off.
    var showsBadge: Bool { enabled && available }

    init(defaults: UserDefaults, build: Int? = AppRelease.current?.buildNumber,
         fetch: @escaping @MainActor () async -> AppUpdate = { await AppUpdate.check() }) {
        self.defaults = defaults
        self.build = build
        self.fetch = fetch
        enabled = defaults.object(forKey: Self.preference) as? Bool ?? true
        available = build != nil && defaults.object(forKey: Self.badge) as? Int == build
    }

    @discardableResult
    func checkIfDue(now: Date = Date()) -> Task<AppUpdate, Never>? {
        guard enabled, !stopped, pending == nil else { return nil }
        if let last = defaults.object(forKey: Self.lastAttempt) as? Date,
           now.timeIntervalSince(last) < 24 * 60 * 60 {
            // A corrected clock should neither trigger a second check nor postpone it indefinitely.
            if last > now { defaults.set(now, forKey: Self.lastAttempt) }
            return nil
        }
        return start(automatic: true, now: now)
    }

    func check(now: Date = Date()) async -> AppUpdate {
        guard !stopped, !Task.isCancelled else { return AppUpdate(status: .failed) }
        if let pending {
            automaticOnly = false
            return await pending.value
        }
        return await start(automatic: false, now: now).value
    }

    private func start(automatic: Bool, now: Date) -> Task<AppUpdate, Never> {
        // Record attempts before suspension. A failing endpoint, a relaunch or
        // several wake notifications must not turn the minute timer into a retry loop.
        defaults.set(now, forKey: Self.lastAttempt)
        automaticOnly = automatic
        generation &+= 1
        let request = generation
        let task = Task(priority: automatic ? .utility : .userInitiated) { [weak self, fetch] in
            defer {
                if self?.generation == request { self?.pending = nil }
            }
            guard !Task.isCancelled else { return AppUpdate(status: .failed) }
            let result = await fetch()
            guard !Task.isCancelled else { return AppUpdate(status: .failed) }
            self?.finish(result)
            return result
        }
        pending = task
        return task
    }

    private func finish(_ result: AppUpdate) {
        switch result.status {
        case .available:
            available = true
            defaults.set(build, forKey: Self.badge)
        case .current, .ahead, .noPublicRelease:
            available = false
            defaults.removeObject(forKey: Self.badge)
        default: break // A temporary failure says nothing about a known update.
        }
    }

    private func cancel() {
        pending?.cancel()
        pending = nil
    }

    func stop() {
        stopped = true
        cancel()
    }
}
