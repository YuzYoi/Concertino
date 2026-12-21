import AppKit
import Combine

/// Foreground samples use the host app's bundle ID, independently of token and session access.
enum PersonalApp: String, CaseIterable, Codable, Sendable {
    // ChatGPT also hosts Codex. A foreground interval belongs to exactly one Mac application.
    case chatGPT = "com.openai.codex"
    case antigravity = "com.google.antigravity"
    case muse = "com.meta.endo"
    case gemini = "com.google.GeminiMacOS"

    var name: String {
        switch self {
        case .chatGPT: "ChatGPT"
        case .antigravity: "Antigravity"
        case .muse: "Muse"
        case .gemini: "Gemini"
        }
    }

    private static let standaloneChatGPT = "com.openai.chat"

    static func host(_ identifier: String) -> Self? {
        identifier == standaloneChatGPT ? .chatGPT : Self(rawValue: identifier)
    }

    // Launch Services can retain a stale URL or list a copy in the Trash.
    // Keep looking for another installation, including the other ChatGPT host.
    @MainActor static func installations(
        lookup: (String) -> [URL] = { NSWorkspace.shared.urlsForApplications(withBundleIdentifier: $0) }
    ) -> [Self: URL] {
        var found: [Self: URL] = [:]
        for app in allCases {
            let identifiers = app == .chatGPT ? [app.rawValue, standaloneChatGPT] : [app.rawValue]
            for id in identifiers {
                if let url = lookup(id).first(where: { url in
                    url.isFileURL && !url.pathComponents.contains { $0 == ".Trash" || $0 == ".Trashes" }
                        && FileManager.default.fileExists(atPath: url.path)
                }) {
                    found[app] = url
                    break
                }
            }
        }
        return found
    }
}

struct AppActivityDay: Codable, Equatable, Sendable {
    var seconds: TimeInterval = 0
    var switches = 0

    mutating func add(_ other: Self) {
        seconds += other.seconds
        switches += other.switches
    }

    static func key(_ date: Date, calendar: Calendar) -> Int {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return (parts.year ?? 0) * 10_000 + (parts.month ?? 0) * 100 + (parts.day ?? 0)
    }
}

enum AppTimeRange: CaseIterable {
    case hours, week, month

    static let recentMinutes = 300
    static let binMinutes = 10
    static let retentionDays = 30

    var label: String {
        switch self {
        case .hours: "5 hours"
        case .week: "7 days"
        case .month: "30 days"
        }
    }

    var title: String {
        switch self {
        case .hours: "Last 5 Hours"
        case .week: "Last 7 Days"
        case .month: "Last 30 Days"
        }
    }
}

/// Minute totals cover only the recent window. Longer periods use local dates,
/// so a 23- or 25-hour day is still a single bar.
struct AppActivityPeriod {
    let range: AppTimeRange
    let dates: [Date]
    let end: Date
    let apps: [PersonalApp]
    private var entries: [PersonalApp: [Date: AppActivityDay]] = [:]
    private var byDate: [Date: AppActivityDay] = [:]
    private var byApp: [PersonalApp: AppActivityDay] = [:]
    private var combined = AppActivityDay()

    init(_ history: ForegroundCounter.History, enabled: Set<PersonalApp>, range: AppTimeRange,
         now: Date, calendar: Calendar = .current) {
        self.range = range
        apps = PersonalApp.allCases.filter(enabled.contains)
        let firstMinute = ForegroundCounter.minute(now) - AppTimeRange.recentMinutes
        if range == .hours {
            // Use complete minutes only. The current partial minute appears at the next tick.
            end = Date(timeIntervalSince1970: Double(firstMinute + AppTimeRange.recentMinutes) * 60)
            dates = stride(from: 0, to: AppTimeRange.recentMinutes, by: AppTimeRange.binMinutes).map {
                Date(timeIntervalSince1970: Double(firstMinute + $0) * 60)
            }
        } else {
            let count = range == .month ? AppTimeRange.retentionDays : 7
            let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: now) ?? now
            end = calendar.startOfDay(for: now)
            dates = ((1 - count)...0).map {
                calendar.startOfDay(for: calendar.date(byAdding: .day, value: $0, to: noon) ?? now)
            }
        }
        for app in apps {
            guard let values = history[app] else { continue }
            if range == .hours {
                for (minute, value) in values {
                    guard minute >= firstMinute && minute < firstMinute + AppTimeRange.recentMinutes else { continue }
                    let offset = minute - firstMinute
                    add(value, for: app, on: dates[offset / AppTimeRange.binMinutes])
                }
            } else {
                for date in dates {
                    if let value = values[AppActivityDay.key(date, calendar: calendar)] {
                        add(value, for: app, on: date)
                    }
                }
            }
        }
    }

    private mutating func add(_ value: AppActivityDay, for app: PersonalApp, on date: Date) {
        guard value.seconds > 0 || value.switches > 0 else { return }
        entries[app, default: [:]][date, default: AppActivityDay()].add(value)
        byDate[date, default: AppActivityDay()].add(value)
        byApp[app, default: AppActivityDay()].add(value)
        combined.add(value)
    }

    func total(_ app: PersonalApp? = nil, on date: Date? = nil) -> AppActivityDay {
        if let date {
            if let app { return entries[app]?[date] ?? AppActivityDay() }
            return byDate[date] ?? AppActivityDay()
        }
        if let app { return byApp[app] ?? AppActivityDay() }
        return combined
    }

    func activeDays(_ app: PersonalApp) -> Int {
        range == .hours ? 0 : entries[app]?.count ?? 0
    }
}

/// Estimates from selected apps only. A gap means no observation, never proof of rest.
enum TimeSuggestion: Equatable {
    case move(minutes: Int)
    case lookAway(minutes: Int)
    case planBreaks(days: Int)

    static func suggestion(for period: AppActivityPeriod, recent: ForegroundCounter.History,
                           now: Date) -> Self? {
        guard !period.apps.isEmpty else { return nil }
        // Exclude this partial minute. A single foreground minute can span several app switches.
        let end = ForegroundCounter.minute(now)
        var hour = 0.0, last25 = 0.0
        var gap = 0, longestGap = 0
        var concentratedHour = false, concentrated25 = false
        for age in 1...60 {
            var seconds = 0.0
            for app in period.apps {
                let value = recent[app]?[end - age]?.seconds ?? 0
                if value.isFinite { seconds += max(0, value) }
            }
            seconds = min(seconds, 60)
            hour += seconds
            gap = seconds < 10 ? gap + 1 : 0
            longestGap = max(gap, longestGap)
            // Older empty minutes before this run must not cancel a prompt.
            // Continue counting the full windows for the displayed totals.
            if age == 2 && gap == 2 { break }
            if age <= 25 {
                last25 += seconds
                if longestGap < 2 && last25 >= 20 * 60 { concentrated25 = true }
            }
            if longestGap < 5 && hour >= 50 * 60 { concentratedHour = true }
        }
        // Conservative display triggers, not medical cutoffs. Prefer one actionable tip.
        if concentratedHour { return .move(minutes: Int(hour / 60)) }
        if concentrated25 { return .lookAway(minutes: Int(last25 / 60)) }

        // Only daily totals survive beyond five hours. Use them for planning, never for a streak.
        guard period.range != .hours else { return nil }
        let days = period.dates.filter { period.total(on: $0).seconds >= 3600 }.count
        return days >= 3 ? .planBreaks(days: days) : nil
    }
}

struct ForegroundCounter {
    typealias History = [PersonalApp: [Int: AppActivityDay]]
    var history = History()
    var recent = History()

    static func minute(_ date: Date) -> Int { Int(floor(date.timeIntervalSince1970 / 60)) }

    private(set) var current: PersonalApp?
    private var since: Date?

    /// Charge the previous foreground interval first. A timer tick, launch or wake is not a switch.
    mutating func move(to app: PersonalApp?, at now: Date, activation: Bool,
                       calendar: Calendar = .current) {
        if let current, var start = since, now > start, now.timeIntervalSince(start) <= 90 {
            // The checkpoint timer fires every 30 seconds. Never bill a long suspension or clock jump.
            while start < now {
                let key = AppActivityDay.key(start, calendar: calendar)
                let minute = Self.minute(start)
                let nextMinute = Date(timeIntervalSince1970: Double(minute + 1) * 60)
                let end = min(now, nextMinute, calendar.dateInterval(of: .day, for: start)?.end ?? now)
                guard end > start else { break }
                history[current, default: [:]][key, default: AppActivityDay()].seconds += end.timeIntervalSince(start)
                recent[current, default: [:]][minute, default: AppActivityDay()].seconds += end.timeIntervalSince(start)
                start = end
            }
        }
        if activation, let app, current != app {
            let key = AppActivityDay.key(now, calendar: calendar)
            history[app, default: [:]][key, default: AppActivityDay()].switches += 1
            recent[app, default: [:]][Self.minute(now), default: AppActivityDay()].switches += 1
        }
        current = app
        since = now
    }

    mutating func trim(at now: Date, calendar: Calendar = .current) {
        func keep(_ source: History, in span: ClosedRange<Int>) -> History {
            source.compactMapValues { records in
                let kept = records.filter { span.contains($0.key) }
                return kept.isEmpty ? nil : kept
            }
        }
        let minute = Self.minute(now)
        recent = keep(recent, in: (minute - AppTimeRange.recentMinutes)...minute)
        let start = calendar.date(byAdding: .day, value: 1 - AppTimeRange.retentionDays, to: now) ?? now
        let oldest = AppActivityDay.key(start, calendar: calendar)
        let today = AppActivityDay.key(now, calendar: calendar)
        if oldest <= today {
            history = keep(history, in: oldest...today)
        } else {
            // Some calendars restart the year number at an era boundary.
            let keys = Set((0..<AppTimeRange.retentionDays).compactMap {
                calendar.date(byAdding: .day, value: -$0, to: now).map { AppActivityDay.key($0, calendar: calendar) }
            })
            history = history.compactMapValues { records in
                let kept = records.filter { keys.contains($0.key) }
                return kept.isEmpty ? nil : kept
            }
        }
    }
}

@MainActor
final class AppActivityMonitor: ObservableObject {
    private let defaults: UserDefaults
    private static let key = "personalAppActivity.v1"
    private static let minutesKey = "personalAppMinutes.v1"
    private var observers: [AnyCancellable] = []
    private var enabled: Set<PersonalApp> = []
    private var counter = ForegroundCounter()
    private enum Pause { case display, computer, user }
    private var pauses = Set<Pause>()
    @Published private(set) var history = ForegroundCounter.History()
    @Published private(set) var minute = ForegroundCounter.minute(Date())
    var now: Date { Date(timeIntervalSince1970: Double(minute) * 60) }
    var today: Date { Calendar.current.startOfDay(for: now) }
    private(set) var recent = ForegroundCounter.History()
    var observing: Bool { !observers.isEmpty }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        func load(_ key: String, maxSeconds: TimeInterval) -> ForegroundCounter.History {
            guard let data = defaults.data(forKey: key),
                  let saved = try? JSONDecoder().decode(ForegroundCounter.History.self, from: data) else { return [:] }
            // Discard damaged samples before adding counts or formatting durations.
            return saved.compactMapValues { records in
                let valid = records.filter { _, value in
                    (0...maxSeconds).contains(value.seconds) && UInt32(exactly: value.switches) != nil
                }
                return valid.isEmpty ? nil : valid
            }
        }
        // Allow for long local days and changes of time zone.
        history = load(Self.key, maxSeconds: 48 * 3600)
        recent = load(Self.minutesKey, maxSeconds: 60.001)
        counter.history = history
        counter.recent = recent
        publish(at: Date())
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
        recent = [:]
        defaults.removeObject(forKey: Self.key)
        defaults.removeObject(forKey: Self.minutesKey)
        checkpoint()
    }

    func checkpoint(at now: Date = Date()) {
        guard observing else { publish(at: now); return }
        update(pauses.isEmpty ? NSWorkspace.shared.frontmostApplication?.bundleIdentifier : nil, activation: false, at: now)
    }

    private func update(_ identifier: String?, activation: Bool, at now: Date = Date()) {
        let app = identifier.flatMap(PersonalApp.host)
        counter.move(to: app.flatMap { enabled.contains($0) && pauses.isEmpty ? $0 : nil },
                     at: now, activation: activation)
        publish(at: now)
    }

    private func publish(at now: Date) {
        func save(_ values: ForegroundCounter.History, key: String) {
            if values.isEmpty { defaults.removeObject(forKey: key) }
            else if let data = try? JSONEncoder().encode(values) { defaults.set(data, forKey: key) }
        }
        let stamp = ForegroundCounter.minute(now)
        counter.trim(at: now)
        if recent != counter.recent {
            recent = counter.recent
            save(recent, key: Self.minutesKey)
        }
        if minute != stamp { minute = stamp }
        if history != counter.history {
            history = counter.history
            save(history, key: Self.key)
        }
    }
}
