import Foundation

public struct TokenActivity: Sendable {
    public enum Coverage { case complete, loading, incomplete }
    public static let historyWeeks = 52
    public private(set) var dates: [Date]
    public let asOf: Date
    public let today: Date
    public private(set) var tokens: [Date: Int] = [:]
    private let calendar: Calendar
    private var uncertain: Set<Date> = []
    private(set) var pendingThrough: Date?

    public init(asOf: Date, calendar: Calendar = .current, earliestRecord: Date? = nil) {
        self.asOf = asOf
        self.calendar = calendar
        let today = calendar.startOfDay(for: asOf)
        self.today = today
        let weekday = (calendar.component(.weekday, from: today) + 5) % 7
        let monday = calendar.date(byAdding: .day, value: -weekday, to: today)!
        let daysBack = earliestRecord.map { calendar.dateComponents([.day], from: calendar.startOfDay(for: $0), to: monday).day ?? 0 } ?? 0
        let weeks = max(Self.historyWeeks, 1 + (max(0, daysBack) + 6) / 7)
        let first = calendar.date(byAdding: .day, value: -7 * (weeks - 1), to: monday)!
        dates = (0..<(7 * weeks)).map { calendar.date(byAdding: .day, value: $0, to: first)! }
        pendingThrough = today
    }

    public var isLoading: Bool { pendingThrough != nil }
    public var isIncomplete: Bool { !uncertain.isEmpty }

    public func recentWeeks(_ count: Int, endingWeeksAgo offset: Int = 0) -> Self {
        let weeks = min(max(1, count), dates.count / 7)
        guard weeks < dates.count / 7 else { return self }
        var visible = self
        let end = dates.count - min(max(0, offset), dates.count / 7 - weeks) * 7
        visible.dates = Array(dates[(end - weeks * 7)..<end])
        let first = visible.dates[0]
        let range = first...visible.dates[visible.dates.count - 1]
        visible.tokens = tokens.filter { range.contains($0.key) }
        visible.uncertain = uncertain.filter { range.contains($0) }
        if let pendingThrough, pendingThrough < first { visible.pendingThrough = nil }
        return visible
    }

    public func coverage(on day: Date) -> Coverage {
        if let pendingThrough, day <= pendingThrough { return .loading }
        return uncertain.contains(day) ? .incomplete : .complete
    }

    mutating func add(_ events: [UsageEvent], seen: inout Set<String>) {
        for event in events where event.date >= dates[0] && event.date <= asOf {
            if let id = event.requestID, !seen.insert(id).inserted { continue }
            tokens[calendar.startOfDay(for: event.date), default: 0] += event.tokens
        }
    }

    mutating func markIncomplete(from start: Date?, through end: Date) {
        let first = start.map(calendar.startOfDay(for:)) ?? dates[0]
        uncertain.formUnion(dates.filter { $0 >= first && $0 <= min(today, end) })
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
    }

    func read(_ session: Session, stamp: UsageFileStamp) throws -> Metering {
        let file = directory?.appendingPathComponent("\(session.agent.rawValue)-\(session.uuid).plist")
        if let file, let data = try? Data(contentsOf: file),
           let record = try? PropertyListDecoder().decode(Record.self, from: data),
           record.stamp == stamp, record.source == session.sourceFile, record.created == session.created {
            return record.metering
        }
        let metering: Metering
        switch session.agent {
        case .codex: metering = try CodexSource.usage(in: session)
        case .antigravity: metering = try AntigravitySource.usage(in: ReadDatabase(session.sourceFile))
        }
        if let directory, let file, UsageFileStamp(session.sourceFile) == stamp {
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            let record = Record(stamp: stamp, source: session.sourceFile, created: session.created, metering: metering)
            if let data = try? encoder.encode(record) {
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try? data.write(to: file, options: .atomic)
            }
        }
        return metering
    }
}
