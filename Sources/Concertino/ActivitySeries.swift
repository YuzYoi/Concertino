import Foundation
import ConcertinoCore

enum ActivityChartStyle: String, CaseIterable {
    case score = "Sheet music"
    case grid = "Heatmap"
}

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

/// Only include elapsed days of the current week. A missing reading remains
/// missing when it is aggregated.
struct ActivitySeries {
    struct Sample {
        let start: Date
        let end: Date
        let count: Int
        let increment: Int
        let coverage: TokenActivity.Coverage

        // A week with no new tokens still has the previous running total.
        var hasNote: Bool { count > 0 }
    }

    let samples: [Sample]
    let total: Int
    let peak: Int
    private let mode: ActivityMode
    private let noteThresholds: (whole: Int, half: Int, quarter: Int, eighth: Int)?

    // Only the daily view encodes usage in the color. On the longer views
    // the position already represents the value.
    func noteIntensity(for sample: Sample) -> Double {
        guard sample.hasNote, peak > 0 else { return 0 }
        guard mode == .daily else { return 1 }
        return (Double(sample.count) / Double(peak)).squareRoot()
    }

    // Pitch is quantitative. The note shape reflects the individual day or
    // week's relative activity, even when pitch is a running total.
    func note(for sample: Sample) -> ScoreMark.Note {
        if sample.increment == 0 { return .whole }
        guard let limits = noteThresholds else { return .quarter }
        if sample.increment <= limits.whole { return .whole }
        if sample.increment <= limits.half { return .half }
        if sample.increment <= limits.quarter { return .quarter }
        if sample.increment <= limits.eighth { return .eighth }
        return .sixteenth
    }

    // A positive column always has at least one cell. All lit cells share
    // a single color, including the top one.
    func filledRows(at index: Int) -> Int {
        guard peak > 0, samples.indices.contains(index), samples[index].count > 0 else { return 0 }
        return max(1, Int((7 * Double(samples[index].count) / Double(peak)).rounded()))
    }

    func isFilled(at index: Int, row: Int) -> Bool {
        (0..<7).contains(row) && row >= 7 - filledRows(at: index)
    }

    init(_ activity: TokenActivity, mode: ActivityMode, style: ActivityChartStyle = .score) {
        self.mode = mode
        var values: [Sample] = []
        var sum = 0, running = 0
        var start = activity.dates[0]
        var coverage = TokenActivity.Coverage.complete
        for (index, date) in activity.dates.enumerated() where date <= activity.today {
            let count = activity.tokens[date, default: 0]
            sum += min(Int.max - sum, count)
            if mode == .daily || (mode == .weekly && index.isMultiple(of: 7)) {
                running = 0
                coverage = .complete
                start = date
            }
            running += min(Int.max - running, count)
            switch activity.coverage(on: date) {
            case .loading: coverage = .loading
            case .incomplete where coverage == .complete: coverage = .incomplete
            default: break
            }
            if mode != .daily && index % 7 != 6 && date != activity.today { continue }
            let previous = mode == .cumulative ? values.last?.count ?? 0 : 0
            values.append(Sample(start: start, end: date, count: running, increment: running - previous, coverage: coverage))
        }
        samples = values
        total = sum
        peak = values.lazy.map(\.count).max() ?? 0
        // Ignore silent periods and avoid a single spike turning the rest of
        // the score into identical notes. Equal readings keep the same shape.
        let active = style == .score ? values.lazy.map(\.increment).filter { $0 > 0 }.sorted() : []
        if active.count < 4 || active.first == active.last {
            noteThresholds = nil
        } else {
            // Only the busiest few periods get a double flag. Keep room for
            // a single flag on short pages, too.
            let last = active.count - 1
            let high = active.count == 4 ? last : Int(Double(last) * 0.96)
            noteThresholds = (whole: active[Int(Double(last) * 0.15)],
                              half: active[Int(Double(last) * 0.40)],
                              quarter: active[min(high - 1, Int(Double(last) * 0.80))],
                              eighth: active[high])
        }
    }
}

/// Grid cells remain square. Scores use the same height as the grid but
/// leave space for the outermost flags, even at a compact width.
struct ActivityGridLayout {
    private static let minimumPitch: CGFloat = 13.25
    static let minimumYearWidth = CGFloat(TokenActivity.historyWeeks) * minimumPitch

    let weeks: Int
    let columns: Int
    let width: CGFloat
    let pitch: CGFloat
    let style: ActivityChartStyle
    let dailyNotes: Bool
    let height: CGFloat
    let notePitch: CGFloat
    var gap: CGFloat { pitch * 0.22 }
    var side: CGFloat { pitch - gap }
    var radius: CGFloat { side * 0.32 }

    init(width: CGFloat, style: ActivityChartStyle = .grid, mode: ActivityMode = .daily, futureDays: Int = 0) {
        self.width = width.isFinite ? max(1, width) : 1
        self.style = style
        dailyNotes = style == .score && mode == .daily
        let capacity = max(1, Int(min(CGFloat(TokenActivity.historyWeeks), self.width / Self.minimumPitch)))
        weeks = dailyNotes ? max(1, capacity / 7) : capacity
        columns = dailyNotes ? weeks * 7 - min(6, max(0, futureDays)) : weeks
        pitch = self.width / (CGFloat(columns) + (style == .score ? 0.4 : -0.22))
        notePitch = self.width / (CGFloat(capacity) - 0.22)
        height = notePitch * 6.78
    }

    func cell(column: Int, row: Int) -> CGRect {
        CGRect(x: CGFloat(column) * pitch, y: CGFloat(row) * pitch, width: side, height: side)
    }

    func frame(at index: Int, mode: ActivityMode) -> CGRect {
        if style == .score {
            return CGRect(x: (CGFloat(index) + 0.2) * pitch, y: 0, width: pitch, height: height)
        }
        if mode == .daily { return cell(column: index / 7, row: index % 7) }
        return CGRect(x: CGFloat(index) * pitch, y: 0, width: side, height: height)
    }

    // Keep the head at the measured height. Only the stem changes direction.
    var staffInset: CGFloat { notePitch * 0.5 }
    var noteScale: CGFloat { min(0.202, min(notePitch, pitch) * 0.0139) }
    func noteCenter(column: Int, count: Int, peak: Int) -> CGPoint {
        let ratio = CGFloat(count) / CGFloat(max(1, peak))
        return CGPoint(x: frame(at: column, mode: .weekly).midX,
                       y: height - staffInset - (height - 2 * staffInset) * ratio)
    }

    // Anchor to the rendered glyph, independently of its tall hit target.
    func noteTip(for rect: CGRect, size: CGSize) -> CGPoint {
        let x = min(max(0, rect.midX - size.width / 2), max(0, width - size.width))
        // Moving a note up by a point moves the bubble up by the same point.
        // The plot's top edge is not a boundary for this overlay.
        return CGPoint(x: x, y: rect.minY - size.height - 4)
    }

    func index(at point: CGPoint, mode: ActivityMode, count: Int) -> Int? {
        guard count > 0, (0...width).contains(point.x), (0...height).contains(point.y) else { return nil }
        let offset = style == .score ? -0.2 * pitch : gap / 2
        let column = min(columns - 1, max(0, Int((point.x + offset) / pitch)))
        if dailyNotes { return column < count ? column : nil }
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
            if dailyNotes {
                guard index.isMultiple(of: 7) else { continue }
            } else {
                guard index == 0 ? !repeatsMonth : calendar.component(.day, from: date) == 1 else { continue }
            }
            let x = pitch * CGFloat(dailyNotes ? index : index / 7)
            let start = min(x, max(0, width - (dailyNotes ? 44 : 32)))
            if let next = marks.last, next.x - start < (dailyNotes ? 52 : 40) { continue }
            marks.append(MonthMark(id: date, x: start))
        }
        return marks.reversed()
    }
}
