import Foundation

public struct TokenActivity: Sendable {
    public enum Coverage { case complete, loading, incomplete }
    public static let historyWeeks = 52
    private static let maximumWeeks = 520
    public private(set) var dates: [Date]
    public let asOf: Date
    public let today: Date
    public private(set) var tokens: [Date: Int] = [:]
    private let calendar: Calendar
    private let earliestVisibleDay: Date
    private var uncertain: [ClosedRange<Date>] = []
    private(set) var pendingThrough: Date?

    public init(asOf: Date, calendar: Calendar = .current, earliestRecord: Date? = nil) {
        self.asOf = asOf
        self.calendar = calendar
        let today = calendar.startOfDay(for: asOf)
        self.today = today
        let weekday = (calendar.component(.weekday, from: today) + 5) % 7
        let monday = Self.day(-weekday, from: today, in: calendar)
        let first = Self.day(-7 * (Self.historyWeeks - 1), from: monday, in: calendar)
        earliestVisibleDay = Self.day(-7 * (Self.maximumWeeks - 1), from: monday, in: calendar)
        dates = (0..<(7 * Self.historyWeeks)).map { Self.day($0, from: first, in: calendar) }
        pendingThrough = today
        if let earliestRecord { extendHistory(to: calendar.startOfDay(for: earliestRecord)) }
    }

    public var isLoading: Bool { pendingThrough != nil }
    public var isIncomplete: Bool { uncertain.contains { $0.overlaps(dates[0]...dates[dates.count - 1]) } }

    // Merge full calendars before paging. Each source already deduplicates its own requests.
    public func combined(with other: Self) -> Self? {
        guard asOf == other.asOf, calendar == other.calendar, dates.last == other.dates.last else { return nil }
        var result = self
        if other.dates.count > dates.count { result.dates = other.dates }
        for (day, count) in other.tokens { result.accumulate(count, on: day) }
        result.uncertain += other.uncertain
        result.pendingThrough = [pendingThrough, other.pendingThrough].compactMap { $0 }.max()
        return result
    }

    public func recentWeeks(_ count: Int, endingWeeksAgo offset: Int = 0) -> Self {
        let weeks = min(max(1, count), dates.count / 7)
        guard weeks < dates.count / 7 else { return self }
        var visible = self
        let end = dates.count - min(max(0, offset), dates.count / 7 - weeks) * 7
        visible.dates = Array(dates[(end - weeks * 7)..<end])
        let first = visible.dates[0]
        let range = first...visible.dates[visible.dates.count - 1]
        visible.tokens = tokens.filter { range.contains($0.key) }
        visible.uncertain = uncertain.filter { $0.overlaps(range) }
        if let pendingThrough, pendingThrough < first { visible.pendingThrough = nil }
        return visible
    }

    public func coverage(on day: Date) -> Coverage {
        if let pendingThrough, day <= pendingThrough { return .loading }
        return uncertain.contains { $0.contains(day) } ? .incomplete : .complete
    }

    mutating func add(_ events: [UsageEvent], seen: inout Set<String>) {
        var earliest = dates[0]
        var previousDay: DateInterval?
        for event in events where event.date.timeIntervalSince1970 > 0 && event.date <= asOf {
            if let id = event.requestID, !seen.insert(id).inserted { continue }
            // Half-open local days preserve exact midnights and DST boundaries.
            if previousDay.map({ event.date < $0.start || event.date >= $0.end }) != false {
                previousDay = calendar.dateInterval(of: .day, for: event.date)
            }
            let day = previousDay?.start ?? calendar.startOfDay(for: event.date)
            guard day >= earliestVisibleDay else { continue }
            accumulate(event.tokens, on: day)
            earliest = min(earliest, day)
        }
        extendHistory(to: earliest)
    }

    // A corrupt record must not wrap a daily total or crash a subsequent
    // merge. Keep the known lower bound and mark just that day incomplete.
    private mutating func accumulate(_ count: Int, on day: Date) {
        let current = tokens[day, default: 0]
        guard count >= 0, count <= Int.max - current else {
            if count > 0 { tokens[day] = .max }
            if uncertain.last != day...day { uncertain.append(day...day) }
            return
        }
        tokens[day] = current + count
    }

    // A session's first metered request can predate the oldest timestamp in its index.
    private mutating func extendHistory(to day: Date) {
        let first = dates[0]
        let oldest = max(day, earliestVisibleDay)
        guard oldest < first else { return }
        let calendar = self.calendar
        let midday = { (date: Date) in calendar.date(bySettingHour: 12, minute: 0, second: 0, of: date) ?? date }
        guard let gap = calendar.dateComponents([.day], from: midday(oldest), to: midday(first)).day else { return }
        let count = min(((gap + 6) / 7) * 7, Self.maximumWeeks * 7 - dates.count)
        dates.insert(contentsOf: (-count..<0).map { Self.day($0, from: first, in: calendar) }, at: 0)
    }

    /// Seven local midnights, oldest first. The last day is today, even at midnight.
    public static func lastSevenDays(through date: Date, calendar: Calendar = .current) -> [Date] {
        (-6...0).map { day($0, from: date, in: calendar) }
    }

    private static func day(_ offset: Int, from date: Date, in calendar: Calendar) -> Date {
        let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: date) ?? date
        return calendar.startOfDay(for: calendar.date(byAdding: .day, value: offset, to: noon) ?? date)
    }

    mutating func markIncomplete(from start: Date?, through end: Date) {
        let first = start.map(calendar.startOfDay(for:)) ?? .distantPast
        let last = min(today, calendar.startOfDay(for: end))
        if first <= last { uncertain.append(first...last) }
    }

    mutating func remaining(through date: Date?) {
        pendingThrough = date.map { calendar.startOfDay(for: min($0, asOf)) }
    }
}

// Each cache file holds only timestamped usage metadata. Independent atomic writes let a
// later launch resume a large archive without retaining transcripts or rereading every log.
struct ActivityFileCache: Sendable {
    let directory: URL?

    private struct Record: Codable {
        let stamp: UsageFileStamp
        let source: URL
        let created: Date?
        let metering: Metering
        let codexMeteringVersion: Int?

        // Older Codex caches could apply the same observation twice before
        // downstream deduplication. Only reread affected, still-present logs.
        var needsCounterRepair: Bool {
            guard metering.quotas.values.allSatisfy({
                Quota.validMinutes.contains($0.minutes) && (0...100).contains($0.usedPercent) &&
                ($0.resets.map { $0.timeIntervalSince1970.isFinite && $0.timeIntervalSince1970 >= 0 } ?? true)
            }) else { return true }
            var seen = Set<Substring>()
            for event in metering.events {
                if let id = event.requestID, !seen.insert(CodexSource.observation(id)).inserted { return true }
                if let input = event.inputTokens, let read = event.cachedTokens, let output = event.outputTokens,
                   input + read + output != event.tokens { return true }
            }
            return false
        }

        func canReuse(version: Int, activityOnly: Bool) -> Bool {
            // A cache written by an older decoder may contain invalid counters.
            let range = Metering.counterRange
            guard range.contains(metering.unattributed),
                  range.contains(metering.cursor?.previous ?? 0),
                  range.contains(metering.cursor?.pendingTokens ?? 0),
                  metering.events.allSatisfy(\.validCounters) else { return false }
            if codexMeteringVersion == version { return true }
            // In v2 and v3, a fork's inherited increments could affect the
            // baseline without leaving an event in the cache. Only trust the
            // old keys when no events could have been filtered out. v2 also
            // lacks reliable pricing details.
            guard version == 4, codexMeteringVersion == 3 || (activityOnly && codexMeteringVersion == 2) else {
                return false
            }
            guard created == nil, metering.unattributed == 0 else { return false }
            return metering.events.allSatisfy { $0.requestID?.contains("/-") == false }
        }
    }

    /// Read only the usage counters of an absent source. Reject unrecognized
    /// layouts, other profiles, old metering rules and still-present files.
    func detachedEvents(named name: String, agent: Agent, root: URL, uuid: String) -> [UsageEvent]? {
        guard let file = directory?.appendingPathComponent(name),
              let stamp = UsageFileStamp(file), (1...128 * 1024 * 1024).contains(stamp.size),
              let bytes = try? Data(contentsOf: file, options: .mappedIfSafe),
              let record = try? PropertyListDecoder().decode(Record.self, from: bytes),
              record.source.isFileURL, record.metering.invalidUsage != true,
              record.codexMeteringVersion == (agent == .codex ? 4 : 2),
              record.canReuse(version: agent == .codex ? 4 : 2, activityOnly: false) else { return nil }
        let source = record.source.standardizedFileURL
        // Directory enumeration can report /private/var for a root under
        // /var. Resolve the trusted root, since the old file no longer exists.
        var roots = [root.standardizedFileURL]
        if let physical = realpath(root.path, nil) {
            roots.append(URL(fileURLWithPath: String(cString: physical), isDirectory: true))
            free(physical)
        }
        switch agent {
        case .codex:
            guard roots.contains(where: { home in
                ["sessions", "archived_sessions"].contains { source.path.hasPrefix(home.path + "/" + $0 + "/") }
            }), ["jsonl", "zst"].contains(source.pathExtension) else { return nil }
        case .antigravity:
            guard roots.contains(where: { home in
                [AntigravitySource.Origin.desktop, .cli].contains {
                    AntigravitySource.nativeBody(for: $0, conversation: uuid, at: home).path == source.path
                }
            }) else { return nil }
        }
        guard !FileManager.default.fileExists(atPath: source.path) else { return nil }
        return record.metering.events
    }

    func read(_ session: Session, stamp: UsageFileStamp, activityOnly: Bool = false,
              quotaSince: Date? = nil) throws -> Metering {
        let file = directory?.appendingPathComponent("\(session.agent.rawValue)-\(session.uuid).plist")
        let source = session.meteringFile
        let codexMeteringVersion = session.agent == .codex ? 4 : 2
        var prior: (meter: Metering, size: Int)?
        if let file, let data = try? Data(contentsOf: file),
           let record = try? PropertyListDecoder().decode(Record.self, from: data),
           record.source == source, record.created == session.created,
           record.canReuse(version: codexMeteringVersion, activityOnly: activityOnly),
           session.agent != .codex || !record.needsCounterRepair {
            var cached = record.metering
            if session.agent == .codex, !activityOnly, let quotaSince,
               let latest = cached.latestQuotaReport, latest >= quotaSince,
               record.stamp.size <= stamp.size,
               let recent = try? CodexSource.recentQuotas(in: session, size: record.stamp.size, since: quotaSince) {
                cached.restoreQuotaChanges(recent)
            }
            if record.stamp == stamp { return cached }
            if record.stamp.size < stamp.size, record.codexMeteringVersion == codexMeteringVersion {
                prior = (cached, record.stamp.size)
            }
        }
        let metering: Metering
        switch session.agent {
        case .codex: metering = try CodexSource.usage(in: session, prior: prior)
        case .antigravity: metering = try AntigravitySource.usage(in: ReadDatabase(source))
        }
        if let directory, let file, UsageFileStamp(source) == stamp {
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            let record = Record(stamp: stamp, source: source, created: session.created,
                                metering: metering, codexMeteringVersion: codexMeteringVersion)
            if let data = try? encoder.encode(record) {
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try? data.write(to: file, options: .atomic)
            }
        }
        return metering
    }
}
