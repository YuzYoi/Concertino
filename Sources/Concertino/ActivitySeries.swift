import Foundation
import ConcertinoCore

enum ActivityMode: CaseIterable {
    case daily, weekly, cumulative

    var title: String {
        switch self {
        case .daily: "Daily"
        case .weekly: "Weekly activity"
        case .cumulative: "Cumulative"
        }
    }

    var description: String {
        switch self {
        case .daily: "Daily token usage"
        case .weekly: "Weekly token usage"
        case .cumulative: "Running total from the first day shown"
        }
    }
}

/// All three views use the same page. Only include elapsed days of the
/// current week. A missing reading remains missing when it is aggregated.
struct ActivitySeries {
    struct Sample {
        let start: Date
        let end: Date
        let count: Int
        let coverage: TokenActivity.Coverage
    }

    let samples: [Sample]
    let total: Int
    let peak: Int

    // A nonzero week always has a visible mark, even beside a heavy week.
    // A running total uses the last visible week's total as the same scale.
    func filledRows(at index: Int) -> Int {
        guard peak > 0, samples.indices.contains(index), samples[index].count > 0 else { return 0 }
        return max(1, Int((7 * Double(samples[index].count) / Double(peak)).rounded()))
    }

    init(_ activity: TokenActivity, mode: ActivityMode) {
        var values: [Sample] = []
        var sum = 0, running = 0
        var start = activity.dates[0]
        var coverage = TokenActivity.Coverage.complete
        for (index, date) in activity.dates.enumerated() where date <= activity.today {
            let count = activity.tokens[date, default: 0]
            sum += count
            if mode == .daily || (mode == .weekly && index.isMultiple(of: 7)) {
                running = 0
                coverage = .complete
                start = date
            }
            running += count
            switch activity.coverage(on: date) {
            case .loading: coverage = .loading
            case .incomplete where coverage == .complete: coverage = .incomplete
            default: break
            }
            if mode != .daily && index % 7 != 6 && date != activity.today { continue }
            values.append(Sample(start: start, end: date, count: running, coverage: coverage))
        }
        samples = values
        total = sum
        peak = values.map(\.count).max() ?? 0
    }
}

/// Each week uses the same pitch as each weekday. Beyond 52 columns the
/// entire grid scales uniformly instead of widening just the horizontal gaps.
struct ActivityGridLayout {
    let weeks: Int
    let width: CGFloat
    let pitch: CGFloat
    var gap: CGFloat { pitch * 0.22 }
    var side: CGFloat { pitch - gap }
    var height: CGFloat { pitch * 7 - gap }
    var radius: CGFloat { side * 0.32 }

    init(width: CGFloat) {
        self.width = width.isFinite ? max(1, width) : 1
        weeks = max(1, Int(min(CGFloat(TokenActivity.historyWeeks), self.width / 13.25)))
        pitch = self.width / (CGFloat(weeks) - 0.22)
    }

    func cell(column: Int, row: Int) -> CGRect {
        CGRect(x: CGFloat(column) * pitch, y: CGFloat(row) * pitch, width: side, height: side)
    }

    func frame(at index: Int, mode: ActivityMode) -> CGRect {
        if mode == .daily { return cell(column: index / 7, row: index % 7) }
        return CGRect(x: CGFloat(index) * pitch, y: 0, width: side, height: height)
    }

    // Keep the head at the measured height. Only the stem changes direction.
    var staffInset: CGFloat { pitch * 0.5 }
    func noteCenter(week: Int, count: Int, peak: Int) -> CGPoint {
        let ratio = CGFloat(count) / CGFloat(max(1, peak))
        return CGPoint(x: cell(column: week, row: 0).midX,
                       y: height - staffInset - (height - 2 * staffInset) * ratio)
    }

    func index(at point: CGPoint, mode: ActivityMode, count: Int) -> Int? {
        guard count > 0, (0...width).contains(point.x), (0...height).contains(point.y) else { return nil }
        let column = min(weeks - 1, Int((point.x + gap / 2) / pitch))
        switch mode {
        case .daily:
            let index = column * 7 + min(6, Int((point.y + gap / 2) / pitch))
            return index < count ? index : nil
        case .weekly, .cumulative: return column < count ? column : nil
        }
    }

    struct MonthMark: Identifiable {
        let id: Date
        let x: CGFloat
    }

    func months(in activity: TokenActivity, calendar: Calendar = .current) -> [MonthMark] {
        let days = activity.dates.prefix { $0 <= activity.today }
        guard let first = days.first, let last = days.last else { return [] }
        var marks: [MonthMark] = []
        // A rolling year can begin and end in the same month. Label it once
        // at the recent end, and favor recent labels if space gets tight.
        let repeatsMonth = calendar.component(.month, from: first) == calendar.component(.month, from: last)
            && !calendar.isDate(first, equalTo: last, toGranularity: .year)
        for index in days.indices.reversed() {
            let date = days[index]
            guard index == 0 ? !repeatsMonth : calendar.component(.day, from: date) == 1 else { continue }
            let x = pitch * CGFloat(index / 7)
            let start = min(x, max(0, width - 32))
            if let next = marks.last, next.x - start < 40 { continue }
            marks.append(MonthMark(id: date, x: start))
        }
        return marks.reversed()
    }
}
