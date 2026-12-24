import AppKit
import Combine

/// Keep the four original identifiers intact. Additional applications have a
/// separate namespace so an unknown legacy setting never becomes an opt-in.
enum PersonalApp: Hashable, Codable, Sendable {
    case chatGPT, antigravity, muse, gemini
    case mac(String)

    static let suggested: [Self] = [.chatGPT, .antigravity, .muse, .gemini]
    private static let standaloneChatGPT = "com.openai.chat"

    var bundleID: String {
        switch self {
        case .chatGPT: "com.openai.codex"
        case .antigravity: "com.google.antigravity"
        case .muse: "com.meta.endo"
        case .gemini: "com.google.GeminiMacOS"
        case .mac(let identifier): identifier
        }
    }

    // Keep the storage prefix out of Hashable. A single monthly view performs
    // thousands of lookups that should not allocate a new string for each app.
    var rawValue: String {
        if case .mac(let id) = self { return "mac:" + id }
        return bundleID
    }

    init?(rawValue: String) {
        if let app = Self.suggested.first(where: { $0.bundleID == rawValue }) {
            self = app
        } else if rawValue.hasPrefix("mac:"),
                  let app = Self.foreground(String(rawValue.dropFirst(4)), regular: true),
                  case .mac = app {
            self = app
        } else {
            return nil
        }
    }

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        guard let app = Self(rawValue: try value.decode(String.self)) else {
            throw DecodingError.dataCorruptedError(in: value, debugDescription: "Invalid app identifier")
        }
        self = app
    }

    func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        try value.encode(rawValue)
    }

    var additional: Bool {
        if case .mac = self { return true }
        return false
    }

    var name: String {
        switch self {
        case .chatGPT: "ChatGPT"
        case .antigravity: "Antigravity"
        case .muse: "Muse"
        case .gemini: "Gemini"
        case .mac(let identifier): identifier.components(separatedBy: ".").last ?? identifier
        }
    }

    // The two ChatGPT hosts share a row. A Codex turn is not a second app interval.
    static func host(_ identifier: String) -> Self? {
        if identifier == standaloneChatGPT { return .chatGPT }
        return suggested.first { $0.bundleID == identifier }
    }

    static func foreground(_ identifier: String?, regular: Bool) -> Self? {
        guard regular, let id = identifier, !id.isEmpty, id.utf8.count <= 255,
              id.first != ".", id.last != ".",
              id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || ".-_".contains($0)) }) else { return nil }
        return host(id) ?? .mac(id)
    }

    static func ordered(_ apps: Set<Self>) -> [Self] {
        suggested.filter(apps.contains) + apps.subtracting(suggested).sorted { $0.bundleID < $1.bundleID }
    }

    // Launch Services can retain a stale URL or list a copy in the Trash.
    // Keep looking for another installation, including the other ChatGPT host.
    @MainActor static func installations(
        including selected: Set<PersonalApp> = [],
        lookup: (String) -> [URL] = { NSWorkspace.shared.urlsForApplications(withBundleIdentifier: $0) }
    ) -> [Self: URL] {
        var found: [Self: URL] = [:]
        for app in Set(suggested).union(selected) {
            let identifiers = app == .chatGPT ? [app.bundleID, standaloneChatGPT] : [app.bundleID]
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

struct ForegroundSelection: Equatable {
    var selected: Set<PersonalApp> = []
    var allApps = false
    var active: Bool { allApps || !selected.isEmpty }

    func app(_ identifier: String?, regular: Bool) -> PersonalApp? {
        guard active, let app = PersonalApp.foreground(identifier, regular: regular),
              allApps || selected.contains(app) else { return nil }
        return app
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
    static let visibleAppCount = 6
    struct Segment: Identifiable {
        let id: PersonalApp?
        let seconds: TimeInterval
    }
    let range: AppTimeRange
    let dates: [Date]
    let end: Date
    let apps: [PersonalApp]
    private(set) var rankedApps: [PersonalApp] = []
    private var chartSlots: [PersonalApp: Int] = [:]
    private var entries: [PersonalApp: [Date: AppActivityDay]] = [:]
    private var byDate: [Date: AppActivityDay] = [:]
    private var byApp: [PersonalApp: AppActivityDay] = [:]
    private var combined = AppActivityDay()

    init(_ history: ForegroundCounter.History, enabled: Set<PersonalApp>, range: AppTimeRange,
         now: Date, calendar: Calendar = .current) {
        self.range = range
        apps = PersonalApp.ordered(enabled)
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
        // Share calendar conversions across all foreground apps, even on a busy month.
        let days = range == .hours ? [] : dates.map { AppActivityDay.key($0, calendar: calendar) }
        for app in apps {
            guard let values = history[app] else { continue }
            if range == .hours {
                for (minute, value) in values {
                    guard minute >= firstMinute && minute < firstMinute + AppTimeRange.recentMinutes else { continue }
                    let offset = minute - firstMinute
                    add(value, for: app, on: dates[offset / AppTimeRange.binMinutes])
                }
            } else {
                for (date, key) in zip(dates, days) {
                    if let value = values[key] {
                        add(value, for: app, on: date)
                    }
                }
            }
        }
        rankedApps = ranked(on: nil)
        // Reserve the familiar colors of the four original apps when present.
        let leaders = rankedApps.prefix(Self.visibleAppCount)
        for (index, app) in PersonalApp.suggested.enumerated() where leaders.contains(app) {
            chartSlots[app] = index
        }
        let free = (0..<Self.visibleAppCount).filter { !chartSlots.values.contains($0) }
        for (app, slot) in zip(leaders.filter(\.additional), free) { chartSlots[app] = slot }
    }

    func ranked(on date: Date?) -> [PersonalApp] {
        let active = date.map { day in byApp.keys.filter { entries[$0]?[day] != nil } } ?? Array(byApp.keys)
        return active.sorted { a, b in
            let left = total(a, on: date), right = total(b, on: date)
            if left.seconds != right.seconds { return left.seconds > right.seconds }
            if left.switches != right.switches { return left.switches > right.switches }
            return a.bundleID < b.bundleID
        }
    }

    func slot(for app: PersonalApp) -> Int? { chartSlots[app] }

    // One neutral segment accounts for the rest without creating hundreds of tiny views.
    func segments(on date: Date) -> [Segment] {
        var segments: [Segment] = []
        var remaining = total(on: date).seconds
        for app in rankedApps.prefix(Self.visibleAppCount) {
            let seconds = total(app, on: date).seconds
            guard seconds > 0 else { continue }
            segments.append(Segment(id: app, seconds: seconds))
            remaining -= seconds
        }
        if remaining > 0.000001 { segments.append(Segment(id: nil, seconds: remaining)) }
        return segments.reversed()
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
        let active = period.apps.compactMap { recent[$0] }
        var hour = 0.0, last25 = 0.0
        var gap = 0, longestGap = 0
        var concentratedHour = false, concentrated25 = false
        for age in 1...60 {
            var seconds = 0.0
            for samples in active {
                let value = samples[end - age]?.seconds ?? 0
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
    private let frontmost: () -> (identifier: String?, regular: Bool)
    nonisolated private static let key = "personalAppActivity.v1"
    nonisolated private static let minutesKey = "personalAppMinutes.v1"
    private var observers: [AnyCancellable] = []
    private var selection = ForegroundSelection()
    // Live display metadata is never stored in the usage history.
    private var labels: [PersonalApp: (name: String, url: URL?)] = [:]
    private var counter = ForegroundCounter()
    private var lastTrim: Int?
    private enum Pause { case display, computer, user }
    private var pauses = Set<Pause>()
    @Published private(set) var history = ForegroundCounter.History()
    @Published private(set) var minute = ForegroundCounter.minute(Date())
    var now: Date { Date(timeIntervalSince1970: Double(minute) * 60) }
    var today: Date { Calendar.current.startOfDay(for: now) }
    private(set) var recent = ForegroundCounter.History()
    var observing: Bool { !observers.isEmpty }

    // One immutable snapshot per time range. Redrawing a window or hovering
    // a bar should not sort and aggregate a month of app switches again.
    final class Summary {
        fileprivate let enabled: Set<PersonalApp>
        fileprivate let calendar: Calendar
        let period: AppActivityPeriod
        let today: AppActivityDay
        let tip: TimeSuggestion?

        fileprivate init(range: AppTimeRange, enabled: Set<PersonalApp>, calendar: Calendar, now: Date,
                         history: ForegroundCounter.History, recent: ForegroundCounter.History) {
            self.enabled = enabled
            self.calendar = calendar
            period = AppActivityPeriod(range == .hours ? recent : history, enabled: enabled,
                                       range: range, now: now, calendar: calendar)
            if range == .hours {
                // The five-hour chart crosses midnight and excludes the partial
                // minute. Its Today counter must still use the full local day.
                let key = AppActivityDay.key(now, calendar: calendar)
                today = period.apps.reduce(into: AppActivityDay()) { total, app in
                    if let day = history[app]?[key] { total.add(day) }
                }
            } else {
                today = period.total(on: period.end)
            }
            tip = TimeSuggestion.suggestion(for: period, recent: recent, now: now)
        }
    }
    private var summaries: [AppTimeRange: Summary] = [:]

    func summary(for range: AppTimeRange, enabled: Set<PersonalApp>, calendar: Calendar = .current) -> Summary {
        if let cached = summaries[range], cached.enabled == enabled, cached.calendar == calendar { return cached }
        let value = Summary(range: range, enabled: enabled, calendar: calendar, now: now,
                            history: history, recent: recent)
        summaries[range] = value
        return value
    }

    init(defaults: UserDefaults, frontmost: @escaping () -> (String?, Bool) = {
        let app = NSWorkspace.shared.frontmostApplication
        return (app?.bundleIdentifier, app?.activationPolicy == .regular)
    }) {
        self.defaults = defaults
        self.frontmost = frontmost
        history = Self.recorded(in: defaults)
        recent = Self.recorded(in: defaults, minutes: true)
        counter.history = history
        counter.recent = recent
        publish(at: Date())
    }

    // Read the same validated records from a headless query. No tracker
    // or frontmost-application observer is started by a read.
    nonisolated static func recorded(in defaults: UserDefaults, minutes: Bool = false) -> ForegroundCounter.History {
        let key = minutes ? Self.minutesKey : Self.key
        let maxSeconds: TimeInterval = minutes ? 60.001 : 48 * 3600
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
        var result = load(key, maxSeconds: maxSeconds)
        for (app, data) in load(key + ".mac", maxSeconds: maxSeconds) where app.additional {
            result[app] = data
        }
        return result
    }

    func label(for app: PersonalApp, installedAt installed: URL?) -> (name: String, url: URL?) {
        guard app.additional else { return (app.name, installed) }
        if let label = labels[app], installed == nil || installed == label.url { return label }
        let url = installed ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleID)
        let name = url.map { FileManager.default.displayName(atPath: $0.path) } ?? app.name
        let info = (name.hasSuffix(".app") ? String(name.dropLast(4)) : name, url)
        labels[app] = info
        return info
    }

    func configure(_ apps: Set<PersonalApp>, allApps: Bool = false) {
        let next = ForegroundSelection(selected: apps, allApps: allApps)
        guard selection != next else { return }
        if selection.allApps && next.allApps {
            selection = next
            return
        }
        if observing { record(nil, activation: false) }
        observers.removeAll()
        selection = next
        guard next.active else { pauses.removeAll(); return }
        let center = NSWorkspace.shared.notificationCenter
        func observe(_ name: Notification.Name, _ body: @escaping @MainActor (Notification) -> Void) {
            center.publisher(for: name).receive(on: RunLoop.main).sink { notification in
                body(notification)
            }.store(in: &observers)
        }
        observe(NSWorkspace.didActivateApplicationNotification) { [weak self] note in
            guard let self else { return }
            let running = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let app = selection.app(running?.bundleIdentifier, regular: running?.activationPolicy == .regular)
            if pauses.isEmpty, let app, app.additional, let running {
                labels[app] = (running.localizedName ?? app.name, running.bundleURL)
            }
            record(app, activation: true)
        }
        func suspend(_ reason: Pause, _ start: Notification.Name, _ end: Notification.Name) {
            observe(start) { [weak self] _ in
                self?.pauses.insert(reason)
                self?.record(nil, activation: false)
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
        summaries.removeAll()
        counter = ForegroundCounter()
        history = [:]
        recent = [:]
        labels.removeAll()
        for key in [Self.key, Self.minutesKey] {
            defaults.removeObject(forKey: key)
            defaults.removeObject(forKey: key + ".mac")
        }
        checkpoint()
    }

    func checkpoint(at now: Date = Date()) {
        guard observing else { publish(at: now); return }
        guard pauses.isEmpty else { record(nil, activation: false, at: now); return }
        let current = frontmost()
        record(selection.app(current.identifier, regular: current.regular), activation: false, at: now)
    }

    private func record(_ app: PersonalApp?, activation: Bool, at now: Date = Date()) {
        counter.move(to: pauses.isEmpty ? app : nil, at: now, activation: activation)
        publish(at: now)
    }

    private func publish(at now: Date) {
        func save(_ values: ForegroundCounter.History, key: String) {
            if values.isEmpty { defaults.removeObject(forKey: key) }
            else if let data = try? JSONEncoder().encode(values) { defaults.set(data, forKey: key) }
        }
        // Keep the original four-app keys readable by earlier builds.
        func persist(_ values: ForegroundCounter.History, replacing previous: ForegroundCounter.History, key: String) {
            let known = values.filter { !$0.key.additional }
            if known != previous.filter({ !$0.key.additional }) { save(known, key: key) }
            let extra = values.filter { $0.key.additional }
            if extra != previous.filter({ $0.key.additional }) { save(extra, key: key + ".mac") }
        }
        let stamp = ForegroundCounter.minute(now)
        if stamp != lastTrim {
            counter.trim(at: now)
            lastTrim = stamp
        }
        let minutesChanged = recent != counter.recent
        let daysChanged = history != counter.history
        if minutesChanged || daysChanged || minute != stamp { summaries.removeAll() }
        if minutesChanged {
            persist(counter.recent, replacing: recent, key: Self.minutesKey)
            recent = counter.recent
        }
        if minute != stamp { minute = stamp }
        if daysChanged {
            persist(counter.history, replacing: history, key: Self.key)
            history = counter.history
        }
    }
}
