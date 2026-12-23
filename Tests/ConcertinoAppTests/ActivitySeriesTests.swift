import Foundation
@testable import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

enum ActivitySeriesChecks {
    static func run() throws {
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
                   && running.samples.map(\.count) == [18, 31],
                   "Switching chart modes must preserve the visible total")
        try expect(weeks.filledRows(at: 0) == 7 && weeks.filledRows(at: 1) == 5
                   && running.filledRows(at: 0) == 4 && running.filledRows(at: 1) == 7,
                   "Daily columns and weekly or cumulative stacks must share a seven-row canvas")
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
                let notes = [0, 1, 3, 4].map { layout.noteCenter(week: week, count: $0, peak: 4) }
                try expect(notes[0].y == layout.height - layout.staffInset &&
                           abs(notes[3].y - layout.staffInset) < 0.001 &&
                           zip(notes, notes.dropFirst()).allSatisfy { $0.y > $1.y } &&
                           notes.allSatisfy { layout.index(at: $0, mode: .weekly, count: layout.weeks) == week },
                           "Weekly noteheads must reflect the exact amount and select the same week at every width")
                try expect(layout.noteCenter(week: week, count: 0, peak: 0) == notes[0],
                           "An idle week stays on the bottom line without dividing by zero")
            }
            for mode in ActivityMode.allCases {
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
