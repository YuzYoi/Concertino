import Foundation
@testable import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

enum ActivitySeriesChecks {
    private static func hourlyUsage() throws {
        let iso = ISO8601DateFormatter()
        func buckets(_ zone: String, through now: String, _ entries: [(String, Int)]) -> HourlyTokens {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: zone)!
            var result = HourlyTokens(through: iso.date(from: now)!, calendar: calendar)
            for (stamp, tokens) in entries {
                result.add(UsageEvent(date: iso.date(from: stamp)!, tokens: tokens, requestID: nil))
            }
            return result
        }
        let midnight = [("2026-01-01T14:59:59Z", 2), ("2026-01-01T15:00:00Z", 3),
                        ("2026-01-01T16:30:00Z", 5), ("2026-01-01T16:30:01Z", 7)]
        let tokyo = buckets("Asia/Tokyo", through: "2026-01-01T16:30:00Z", midnight)
        let utc = buckets("UTC", through: "2026-01-01T16:30:00Z", midnight)
        try expect(tokyo.today.count == 24 && tokyo.today[0] == 3 && tokyo.today[1] == 5 &&
                   tokyo.today.reduce(0, +) == 8 && tokyo.week.reduce(0, +) == 10 &&
                   utc.today.reduce(0, +) == 10 && utc.today[14] == 2,
                   "Today starts exactly at local midnight and excludes future events after a time-zone change")
        let spring = buckets("America/New_York", through: "2026-03-08T08:00:00Z",
                             [("2026-03-08T06:30:00Z", 2), ("2026-03-08T07:30:00Z", 5)])
        let autumn = buckets("America/New_York", through: "2026-11-01T08:00:00Z",
                             [("2026-11-01T06:30:00Z", 5), ("2026-11-01T05:30:00Z", 2)])
        try expect(spring.today[1] == 2 && spring.today[2] == 0 && spring.today[3] == 5 &&
                   autumn.today[1] == 7 && autumn.today.reduce(0, +) == 7,
                   "DST skips leave an empty column and repeated local hours share one column")
        let widths = ProfileView.segmentWidths(counts: [1_000_000_000, 1, 1], width: 300)
        try expect(widths == [288, 4, 4] && ProfileView.segmentWidths(counts: [0, 0, 1], width: 9) == [0, 0, 9],
                   "Small positive categories fit in the legend bar without phantom gaps")
    }

    static func run() throws {
        try hourlyUsage()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let asOf = calendar.date(from: DateComponents(year: 2026, month: 3, day: 11, hour: 12))!
        var activity = TokenActivity(asOf: asOf, calendar: calendar)
        let page = activity.recentWeeks(2)
        var seen = Set<String>()
        let rows = [(0, 5), (6, 13), (7, 7), (9, 6)]
        activity.add(rows.map { i, n in UsageEvent(date: page.dates[i], tokens: n, requestID: nil) }, seen: &seen)
        activity.remaining(through: nil)
        let days = ActivitySeries(activity.recentWeeks(2), mode: .daily)
        let weeks = ActivitySeries(activity.recentWeeks(2), mode: .weekly)
        let running = ActivitySeries(activity.recentWeeks(2), mode: .cumulative)
        try expect(days.samples.count == 10 && days.samples.last?.end == activity.today,
                   "Do not turn the rest of this week into zero-use days")
        try expect(weeks.samples.map(\.count) == [18, 13] && weeks.samples[0].end == page.dates[6]
                   && weeks.samples[1].start == page.dates[7] && weeks.samples[1].end == activity.today,
                   "Week boundaries must use calendar days across daylight saving time")
        try expect(days.total == 31 && weeks.total == 31 && running.total == 31
                   && running.samples.map(\.count) == [18, 31] && running.samples.map(\.increment) == [18, 13],
                   "Switching chart modes must preserve the visible total")
        let shapes: [ScoreMark.Note] = [.whole, .half, .quarter, .eighth, .sixteenth]
        let idle = days.samples[1]
        try expect(days.samples.filter(\.hasNote).count == rows.count && !idle.hasNote,
                   "An idle day before or after a busy one must stay empty")
        try expect(days.noteIntensity(for: idle) == 0 && days.noteIntensity(for: days.samples[6]) == 1 &&
                   days.noteIntensity(for: days.samples[0]) < days.noteIntensity(for: days.samples[7]),
                   "Daily note shading should span idle through peak usage")
        let ordered = days.samples.filter { $0.increment > 0 }.sorted { $0.increment < $1.increment }
        try expect(ordered.map { days.note(for: $0) } == Array(shapes.prefix(4)),
                   "A short page still shows whole, half, quarter and eighth notes")
        var varied = TokenActivity(asOf: asOf, calendar: calendar)
        let fourWeeks = varied.recentWeeks(4)
        varied.add([12, 3, 9, 5].enumerated().map {
            UsageEvent(date: fourWeeks.dates[$0.offset * 7], tokens: $0.element, requestID: nil)
        }, seen: &seen)
        varied.remaining(through: nil)
        for mode in [ActivityMode.weekly, .cumulative] {
            let chart = ActivitySeries(varied.recentWeeks(4), mode: mode)
            try expect(chart.samples.map { chart.note(for: $0) } == [.eighth, .whole, .quarter, .half],
                       "Running totals and weekly readings use the same notes for the same weekly increments")
            let ink = chart.samples.map { chart.noteIntensity(for: $0) }
            try expect(ink.allSatisfy { $0 == 1 },
                       "All visible notes use one tint in the weekly and cumulative views")
        }
        varied.add([UsageEvent(date: fourWeeks.dates[1], tokens: 16, requestID: nil)], seen: &seen)
        let complete = ActivitySeries(varied.recentWeeks(4), mode: .daily)
        let peaks = complete.samples.filter { $0.increment > 0 }.sorted { $0.increment < $1.increment }
        try expect(peaks.map { complete.note(for: $0) } == shapes,
                   "A double flag belongs to the highest readings on one stem and one notehead")
        try expect(weeks.filledRows(at: 0) == 7 && weeks.filledRows(at: 1) == 5
                   && running.filledRows(at: 0) == 4 && running.filledRows(at: 1) == 7,
                   "Weekly and cumulative columns should round to whole cells on the seven-row grid")
        var sparse = TokenActivity(asOf: asOf, calendar: calendar)
        let six = sparse.recentWeeks(6)
        sparse.add([UsageEvent(date: six.dates[7], tokens: 1, requestID: nil),
                    UsageEvent(date: six.dates[28], tokens: 999_999, requestID: nil)], seen: &seen)
        sparse.remaining(through: nil)
        let cumulative = ActivitySeries(sparse.recentWeeks(6), mode: .cumulative)
        let sparseWeeks = ActivitySeries(sparse.recentWeeks(6), mode: .weekly)
        try expect(cumulative.samples.map(\.count) == [0, 1, 1, 1, 1_000_000, 1_000_000] &&
                   cumulative.samples.dropFirst().allSatisfy { $0.hasNote && cumulative.noteIntensity(for: $0) == 1 } &&
                   cumulative.samples.filter { $0.increment == 0 && $0.hasNote }.allSatisfy { cumulative.note(for: $0) == .whole } &&
                   cumulative.samples.indices.map { cumulative.filledRows(at: $0) } == [0, 1, 1, 1, 7, 7],
                   "A quiet week holds the last nonzero total, even across a large increase or a partial final week")
        try expect(sparseWeeks.samples.map(\.hasNote) == [false, true, false, false, true, false] &&
                   sparseWeeks.samples.indices.map { sparseWeeks.filledRows(at: $0) } == [0, 1, 0, 0, 7, 0],
                   "The weekly view must not inherit earlier totals")
        let long = ActivitySeries(activity, mode: .weekly)
        try expect(long.filledRows(at: 0) == 0 && long.samples.count == 52,
                   "Empty weeks should not light any cells")
        try expect(long.filledRows(at: -1) == 0 && long.filledRows(at: 52) == 0
                   && ActivityGridLayout(width: .infinity).height.isFinite,
                   "A resize or page change must tolerate a stale selection or unbounded width")
        let old = activity.recentWeeks(1, endingWeeksAgo: 1)
        let current = activity.recentWeeks(1)
        try expect(ActivitySeries(old, mode: .weekly).samples.last?.end == page.dates[6]
                   && ActivitySeries(current, mode: .cumulative).samples.map(\.count) == [13],
                   "Cumulative counts must restart on each page and exclude off-page days")

        activity.markIncomplete(from: page.dates[2], through: page.dates[2])
        let partial = activity.recentWeeks(2)
        try expect(ActivitySeries(partial, mode: .weekly).samples.map(\.coverage) == [.incomplete, .complete]
                   && ActivitySeries(partial, mode: .cumulative).samples.last?.coverage == .incomplete
                   && ActivitySeries(partial, mode: .daily).samples[1].coverage == .complete,
                   "A missing day must affect that week and subsequent running totals only")
        activity.remaining(through: page.dates[1])
        try expect(ActivitySeries(activity.recentWeeks(2), mode: .weekly).samples[0].coverage == .loading,
                   "A loading range should not be mistaken for a completed week")

        let minimumYear = ActivityGridLayout.minimumYearWidth
        try expect(ActivityGridLayout(width: minimumYear - 0.5).weeks == TokenActivity.historyWeeks - 1 &&
                   ActivityGridLayout(width: minimumYear).weeks == TokenActivity.historyWeeks &&
                   ActivityGridLayout(width: minimumYear, style: .score, mode: .cumulative).weeks == TokenActivity.historyWeeks,
                   "Putting totals beside the activity chart must leave room for the full year")
        let full = ActivityGridLayout(width: 1042)
        try expect(full.weeks == 52 && full.side > 15 && full.gap > 3,
                   "On wide screens cells and gutters should grow together")
        let tags = full.months(in: activity, calendar: calendar)
        try expect(tags.count == 12 && Set(tags.map { calendar.component(.month, from: $0.id) }).count == 12,
                   "Avoid repeating the boundary month on a rolling year")
        for width: CGFloat in [248, 445, 662, 698, 942, 1042] {
            let layout = ActivityGridLayout(width: width)
            let visible = activity.recentWeeks(layout.weeks)
            let horizontal = layout.frame(at: 7, mode: .daily)
            let vertical = layout.frame(at: 1, mode: .daily)
            try expect(horizontal.minX == vertical.minY && horizontal.width == vertical.height
                       && abs(layout.pitch * CGFloat(layout.weeks) - layout.gap - width) < 0.01,
                       "Heatmap rows and columns should have identical spacing")
            for week in [0, layout.weeks / 2, layout.weeks - 1] {
                let notes = [0, 1, 3, 4].map { layout.noteCenter(column: week, count: $0, peak: 4) }
                try expect(notes[0].y == layout.height - layout.staffInset &&
                           abs(notes[3].y - layout.staffInset) < 0.001 &&
                           zip(notes, notes.dropFirst()).allSatisfy { $0.y > $1.y } &&
                           notes.allSatisfy { layout.index(at: $0, mode: .weekly, count: layout.weeks) == week },
                           "Weekly noteheads must reflect the exact amount and select the same week at every width")
                try expect(layout.noteCenter(column: week, count: 0, peak: 0) == notes[0],
                           "An idle week stays on the bottom line without dividing by zero")
            }
            for mode in ActivityMode.allCases {
                let notes = ActivityGridLayout(width: width, style: .score, mode: mode, futureDays: 4)
                for x in [CGFloat(5), width / 2, width - 5] {
                    for y in [CGFloat(6), notes.height / 2, notes.height - 6] {
                        let glyph = CGRect(x: x - 3, y: y - 3, width: 6, height: 6)
                        let size = CGSize(width: min(144, width * 0.45), height: 40)
                        let tip = CGRect(origin: notes.noteTip(for: glyph, size: size), size: size)
                        try expect(tip.minX >= 0 && tip.maxX <= width + 0.01 &&
                                   abs(tip.maxY + 4 - glyph.minY) < 0.001,
                                   "The tip stays four points above every glyph, even above the highest staff line")
                    }
                }
                for shape in shapes {
                    for down in [true, false] {
                        let box = ScoreMark.shared.outline(for: shape, stemDown: down).boundingBoxOfPath
                        let head = ScoreMark.noteheadCenter
                        try expect(!box.isEmpty && (box.maxX - head.x) * notes.noteScale < 0.65 * notes.pitch &&
                                   (head.x - box.minX) * notes.noteScale < 0.34 * notes.pitch,
                                   "The widest head and single flag must not overlap the next note")
                    }
                }
                let window = activity.recentWeeks(notes.weeks)
                let score = ActivitySeries(window, mode: mode)
                try expect(score.samples.count == notes.columns && notes.height == layout.height &&
                           score.samples.last?.end == activity.today,
                           "A daily score uses one column per elapsed day and keeps the other charts’ height")
                let labels = notes.months(in: window, calendar: calendar)
                let spacing: CGFloat = mode == .daily ? 52 : 40
                try expect(!labels.isEmpty && zip(labels, labels.dropFirst()).allSatisfy { $1.x - $0.x >= spacing },
                           "Daily score date labels must not overlap")
                for (i, sample) in score.samples.enumerated() {
                    let point = notes.noteCenter(column: i, count: sample.count, peak: score.peak)
                    try expect(point.x >= 0 && point.x <= width && notes.index(at: point, mode: mode, count: notes.columns) == i,
                               "The tooltip must report the note under the cursor")
                    if mode != .daily {
                        let lit = (0...6).filter { score.isFilled(at: i, row: $0) }
                        try expect(lit == Array((7 - score.filledRows(at: i))..<7),
                                   "The filled cells should form one continuous stack from the bottom")
                    }
                }
                let count = ActivitySeries(visible, mode: mode).samples.count
                for i in 0..<count {
                    let frame = layout.frame(at: i, mode: mode)
                    let center = CGPoint(x: frame.midX, y: frame.midY)
                    try expect(frame.maxX <= width + 0.01 && frame.maxY <= layout.height + 0.01
                               && layout.index(at: center, mode: mode, count: count) == i,
                               "A plot mark is clipped or the hover value belongs to another date")
                }
                let months = layout.months(in: visible, calendar: calendar)
                try expect(!months.isEmpty && months.last!.x + 32 <= width
                           && zip(months, months.dropFirst()).allSatisfy { $1.x - $0.x >= 40 },
                           "Month labels collide at a compact width")
            }
            let future = CGPoint(x: width, y: layout.height)
            try expect(layout.index(at: future, mode: .daily, count: layout.weeks * 7 - 4) == nil,
                       "A future day showed a usage tooltip")
        }
    }
}
