import AppKit
import Combine
import ConcertinoCore

/// These are personal Mac apps, separate from coding agents and their token meters.
enum PersonalApp: String, CaseIterable, Codable, Sendable {
    case muse = "com.meta.endo"
    case gemini = "com.google.GeminiMacOS"

    var name: String { self == .muse ? "Muse" : "Gemini" }

    @MainActor var installation: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: rawValue) }
}

struct AppActivityDay: Codable, Equatable, Sendable {
    var seconds: TimeInterval = 0
    var switches = 0

    static func key(_ date: Date, calendar: Calendar) -> Int {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return (parts.year ?? 0) * 10_000 + (parts.month ?? 0) * 100 + (parts.day ?? 0)
    }
}

struct ForegroundCounter {
    typealias History = [PersonalApp: [Int: AppActivityDay]]
    var history = History()
    private(set) var current: PersonalApp?
    private var since: Date?

    /// Charge the previous foreground interval first. A timer tick, launch or wake is not a switch.
    mutating func move(to app: PersonalApp?, at now: Date, activation: Bool,
                       calendar: Calendar = .current) {
        if let current, var start = since, now > start, now.timeIntervalSince(start) <= 90 {
            // The checkpoint timer fires every 30 seconds. Never bill a long suspension or clock jump.
            while start < now {
                let key = AppActivityDay.key(start, calendar: calendar)
                let end = min(now, calendar.dateInterval(of: .day, for: start)?.end ?? now)
                guard end > start else { break }
                history[current, default: [:]][key, default: AppActivityDay()].seconds += end.timeIntervalSince(start)
                start = end
            }
        }
        if activation, let app, current != app {
            let key = AppActivityDay.key(now, calendar: calendar)
            history[app, default: [:]][key, default: AppActivityDay()].switches += 1
        }
        current = app
        since = now
    }

    mutating func trim(at now: Date, calendar: Calendar = .current) {
        let days = Set(TokenActivity.lastSevenDays(through: now, calendar: calendar).map {
            AppActivityDay.key($0, calendar: calendar)
        })
        history = history.compactMapValues { records in
            let kept = records.filter { days.contains($0.key) }
            return kept.isEmpty ? nil : kept
        }
    }
}

@MainActor
final class AppActivityMonitor: ObservableObject {
    private let defaults: UserDefaults
    private static let key = "personalAppActivity.v1"
    private var observers: [AnyCancellable] = []
    private var enabled: Set<PersonalApp> = []
    private var counter = ForegroundCounter()
    private enum Pause { case display, computer, user }
    private var pauses = Set<Pause>()
    @Published private(set) var history = ForegroundCounter.History()
    @Published private(set) var today = Calendar.current.startOfDay(for: Date())
    var observing: Bool { !observers.isEmpty }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode(ForegroundCounter.History.self, from: data) {
            history = saved
            counter.history = saved
            publish(at: Date())
        }
    }

    func configure(_ apps: Set<PersonalApp>) {
        guard enabled != apps else { return }
        if observing { update(nil, activation: false) }
        observers.removeAll()
        enabled = apps
        guard !apps.isEmpty else { pauses.removeAll(); return }
        let center = NSWorkspace.shared.notificationCenter
        func observe(_ name: Notification.Name, _ body: @escaping @MainActor (Notification) -> Void) {
            center.publisher(for: name).receive(on: RunLoop.main).sink { notification in
                body(notification)
            }.store(in: &observers)
        }
        observe(NSWorkspace.didActivateApplicationNotification) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            self?.update(app?.bundleIdentifier, activation: true)
        }
        func suspend(_ reason: Pause, _ start: Notification.Name, _ end: Notification.Name) {
            observe(start) { [weak self] _ in
                self?.pauses.insert(reason)
                self?.update(nil, activation: false)
            }
            observe(end) { [weak self] _ in
                self?.pauses.remove(reason)
                self?.checkpoint()
            }
        }
        suspend(.display, NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification)
        suspend(.computer, NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification)
        suspend(.user, NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification)
        Timer.publish(every: 30, tolerance: 3, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in self?.checkpoint() }.store(in: &observers)
        checkpoint()
    }

    func clear() {
        counter = ForegroundCounter()
        history = [:]
        defaults.removeObject(forKey: Self.key)
        checkpoint()
    }

    func checkpoint(at now: Date = Date()) {
        guard observing else { publish(at: now); return }
        update(pauses.isEmpty ? NSWorkspace.shared.frontmostApplication?.bundleIdentifier : nil, activation: false, at: now)
    }

    private func update(_ identifier: String?, activation: Bool, at now: Date = Date()) {
        let app = identifier.flatMap(PersonalApp.init(rawValue:))
        counter.move(to: app.flatMap { enabled.contains($0) && pauses.isEmpty ? $0 : nil },
                     at: now, activation: activation)
        publish(at: now)
    }

    private func publish(at now: Date) {
        let day = Calendar.current.startOfDay(for: now)
        if today != day { today = day }
        counter.trim(at: now)
        guard history != counter.history else { return }
        history = counter.history
        if history.isEmpty { defaults.removeObject(forKey: Self.key) }
        else if let data = try? JSONEncoder().encode(history) { defaults.set(data, forKey: Self.key) }
    }
}
