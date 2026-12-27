import Foundation

/// The distribution of an agent's requests across local working hours. Does
/// not infer quota consumption from tokens or foreground time. Memory only.
public struct UsageSchedule: Sendable {
    private struct Segment: Sendable {
        let start: Date
        let end: Date
        let weight: Double
        let prior: Double
        var total: Double { prior + end.timeIntervalSince(start) * weight }
    }

    private let hours: [Segment]
    public let timeZone: TimeZone

    init?(profile: Profile, through now: Date, calendar: Calendar = .current) {
        guard profile.available, !profile.readings.isEmpty || !profile.retainedEvents.isEmpty else { return nil }
        let today = calendar.startOfDay(for: now)
        let days = (0...29).compactMap { calendar.date(byAdding: .day, value: $0 - 29, to: today) }
        guard days.count == 30 else { return nil }

        // One vote per active quarter hour. Long prompts, retries and multiple
        // agents in one session must not turn a short burst into an entire day.
        var slots = Set<Int>()
        for reading in profile.readings where reading.tokens > 0 && reading.date >= days[0] && reading.date < today {
            slots.insert(Int(floor(reading.date.timeIntervalSince1970 / 900)))
        }
        for event in profile.retainedEvents where event.tokens > 0 && event.date >= days[0] && event.date < today {
            slots.insert(Int(floor(event.date.timeIntervalSince1970 / 900)))
        }
        guard slots.count >= 12 else { return nil }

        var counts = [Double](repeating: 0, count: 7 * 24)
        var coverage = [Double](repeating: 0, count: 7)
        var activeDays = 0
        var samples = 0
        let occupied = slots.sorted().map { Date(timeIntervalSince1970: Double($0) * 900) }
        var index = 0
        for (start, end) in zip(days, days.dropFirst()) {
            let previous = index
            while index < occupied.count && occupied[index] < end { index += 1 }
            let last = Date(timeIntervalSinceReferenceDate: end.timeIntervalSinceReferenceDate.nextDown)
            guard !profile.hasIncompleteUsage(since: start, through: last, includingStart: true) else { continue }
            if index > previous { activeDays += 1 }
            // Silence before the first observed day is not evidence of a day off.
            guard activeDays > 0 else { continue }
            let weekday = calendar.component(.weekday, from: start) - 1
            coverage[weekday] += 1
            for slot in occupied[previous..<index] {
                let hour = calendar.component(.hour, from: slot)
                counts[weekday * 24 + hour] += 1
                samples += 1
            }
        }
        guard activeDays >= 4, samples >= 12 else { return nil }

        // Pool weekdays with the overall hourly distribution. Untested days
        // inherit that distribution, observed days off gradually lose weight.
        let daysSeen = coverage.reduce(0, +)
        var typical = [Double](repeating: 0, count: 24)
        for i in counts.indices { typical[i % 24] += counts[i] / daysSeen }
        for i in counts.indices { counts[i] = (counts[i] + typical[i % 24]) / (coverage[i / 24] + 1) }
        let average = counts.reduce(0, +) / Double(counts.count)
        let confidence = min(0.94, Double(activeDays) / 10, Double(samples) / 48)
        let weights = counts.indices.map { i in
            // Smooth adjacent hours across midnight. Keep some weight for off-hours.
            let neighbors = counts[(i + counts.count - 1) % counts.count] + counts[(i + 1) % counts.count]
            return 1 - confidence + confidence * (counts[i] * 0.8 + neighbors * 0.1) / average
        }

        // Prepare a local hour axis once per scan, off the UI thread. Use
        // actual hour boundaries so repeated or skipped hours stay distinct.
        var segments = [Segment]()
        var cursor = today.addingTimeInterval(-8 * 86400)
        let limit = today.addingTimeInterval(9 * 86400)
        while cursor < limit {
            guard let interval = calendar.dateInterval(of: .hour, for: cursor), interval.end > cursor else { return nil }
            let index = (calendar.component(.weekday, from: cursor) - 1) * 24 + calendar.component(.hour, from: cursor)
            segments.append(Segment(start: cursor, end: interval.end, weight: weights[index],
                                    prior: segments.last?.total ?? 0))
            cursor = interval.end
        }
        hours = segments
        timeZone = calendar.timeZone
    }

    private func first(matching test: (Segment) -> Bool) -> Segment? {
        var low = 0, high = hours.count
        while low < high {
            let middle = (low + high) / 2
            if test(hours[middle]) { high = middle } else { low = middle + 1 }
        }
        return low < hours.count ? hours[low] : nil
    }

    private func position(_ date: Date) -> Double? {
        guard let hour = first(matching: { $0.end >= date }), hour.start <= date else { return nil }
        return hour.prior + date.timeIntervalSince(hour.start) * hour.weight
    }

    /// Work-weighted seconds. A typical full week still sums to seven days.
    public func exposure(from start: Date, to end: Date) -> Double? {
        guard end >= start, let a = position(start), let b = position(end) else { return nil }
        return b - a
    }

    public func date(after start: Date, exposure: Double) -> Date? {
        guard exposure >= 0, let initial = position(start) else { return nil }
        let target = initial + exposure
        guard let hour = first(matching: { $0.total >= target }) else { return nil }
        return hour.start.addingTimeInterval((target - hour.prior) / hour.weight)
    }
}
