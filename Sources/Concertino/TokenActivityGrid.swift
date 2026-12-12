import AppKit
import SwiftUI
import ConcertinoCore

struct TokenActivityGrid: View {
    @Environment(\.self) private var environment
    let activity: TokenActivity
    let tint: Color
    let title: String
    @ViewState private var width: CGFloat
    @ViewState private var page = 0
    @ViewState private var voiceOverEnabled = NSWorkspace.shared.isVoiceOverEnabled

    init(activity: TokenActivity, tint: Color, initialWidth: CGFloat? = nil, title: String = "Token activity") {
        self.activity = activity
        self.title = title
        self.tint = tint
        let fallback = 26 * ActivityGridLayout.pitch + ActivityGridLayout.labelWidth
        _width = ViewState(initialValue: initialWidth.map { max(ActivityGridLayout.side + ActivityGridLayout.labelWidth, $0) } ?? fallback)
    }

    var body: some View {
        let layout = ActivityGridLayout(width: width)
        let oldest = activity.tokens.keys.min().flatMap { activity.dates.firstIndex(of: $0) } ?? activity.dates.count
        let maxOffset = max(0, (activity.dates.count - oldest + 6) / 7 - layout.weeks)
        let lastPage = (maxOffset + layout.weeks - 1) / layout.weeks
        let currentPage = min(page, lastPage)
        let offset = min(currentPage * layout.weeks, maxOffset)
        let calendar = activity.recentWeeks(layout.weeks, endingWeeksAgo: offset)
        ActivityCalendar(activity: calendar, tint: tint, title: title, environment: environment, layout: layout,
                         page: currentPage, lastPage: lastPage, voiceOverEnabled: voiceOverEnabled,
                         navigate: { page = $0 })
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { newWidth in
                if abs(newWidth - width) > 0.5 { width = newWidth }
            }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)) { _ in
                voiceOverEnabled = NSWorkspace.shared.isVoiceOverEnabled
            }
    }
}

private struct ActivityGridLayout {
    static let side: CGFloat = 10
    static let gap: CGFloat = 3
    static let pitch = side + gap
    static let labelWidth: CGFloat = 15
    let weeks: Int
    let gridWidth: CGFloat
    var columnPitch: CGFloat { weeks > 1 ? (gridWidth - Self.side) / CGFloat(weeks - 1) : Self.pitch }
    var gridHeight: CGFloat { 7 * Self.pitch - Self.gap }

    init(width: CGFloat) {
        let available = max(Self.side, width - Self.labelWidth - Self.gap)
        weeks = min(TokenActivity.historyWeeks, max(1, Int((available + Self.gap) / Self.pitch)))
        gridWidth = weeks == 1 ? Self.side : available
    }
}

private struct ActivityCalendar: View {
    @Environment(\.appLanguage) private var lang
    @Environment(\.colorSchemeContrast) private var contrast
    let activity: TokenActivity
    let tint: Color
    let title: String
    let layout: ActivityGridLayout
    let page: Int
    let lastPage: Int
    let voiceOverEnabled: Bool
    let navigate: (Int) -> Void
    private let borderStrength: Double
    private let thresholds: [Int]

    init(activity: TokenActivity, tint: Color, title: String, environment: EnvironmentValues, layout: ActivityGridLayout,
         page: Int, lastPage: Int, voiceOverEnabled: Bool, navigate: @escaping (Int) -> Void) {
        self.activity = activity
        self.title = title
        self.page = page
        self.lastPage = lastPage
        self.voiceOverEnabled = voiceOverEnabled
        self.navigate = navigate
        let rgb = tint.resolve(in: environment)
        let luminance = 0.2126 * rgb.linearRed + 0.7152 * rgb.linearGreen + 0.0722 * rgb.linearBlue
        if environment.colorScheme == .dark, luminance < 0.30 {
            let mix = (0.30 - luminance) / (1 - luminance)
            func lift(_ value: Float) -> Double { Double(value + (1 - value) * mix) }
            self.tint = Color(.sRGBLinear, red: lift(rgb.linearRed), green: lift(rgb.linearGreen), blue: lift(rgb.linearBlue))
        } else {
            self.tint = tint
        }
        // A graduated edge keeps very pale accents visible on white without changing their fill.
        borderStrength = environment.colorScheme == .light ? max(0, Double(luminance) - 0.62) : 0
        self.layout = layout
        let positive = activity.tokens.values.filter { $0 > 0 }.sorted()
        thresholds = positive.isEmpty ? [] : [0.25, 0.50, 0.75].map {
            positive[Int(ceil(Double(positive.count) * $0)) - 1]
        }
    }

    private func opacity(_ day: Date) -> Double {
        let count = activity.tokens[day, default: 0]
        guard count > 0 else { return 0 }
        let level = thresholds.filter { count >= $0 }.count
        return [0.27, 0.48, 0.72, 1][level]
    }

    private func dayLabel(_ day: Date) -> String {
        day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().year().locale(lang.locale))
    }

    private func usageLabel(_ day: Date) -> String {
        let count = activity.tokens[day, default: 0]
        let value = lang.tokens(count, compact: true)
        switch activity.coverage(on: day) {
        case .complete: return value
        case .loading: return count == 0 ? lang.text("Loading usage…") : lang.text("%@ so far", value)
        case .incomplete: return count == 0 ? lang.text("Usage unavailable") : lang.text("At least %@", value)
        }
    }

    private var summary: String {
        if activity.isLoading { return lang.text("Reading history…") }
        let total = activity.tokens.values.reduce(0, +)
        if activity.isIncomplete && total == 0 { return lang.text("Usage unavailable") }
        let value = total.formatted(.number.notation(.compactName).locale(lang.locale))
        return lang.text("%@ tokens in %@ weeks", (activity.isIncomplete ? "≥ " : "") + value, lang.number(layout.weeks))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(lang.text(title)).font(.headline)
                Spacer()
                Text(summary).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            HStack(alignment: .top, spacing: ActivityGridLayout.gap) {
                VStack(spacing: ActivityGridLayout.gap) {
                    ForEach(0..<7) { i in
                        Text(i.isMultiple(of: 2) ? activity.dates[i].formatted(.dateTime.weekday(.narrow).locale(lang.locale)) : "").font(.system(size: 8))
                            .frame(width: ActivityGridLayout.labelWidth, height: ActivityGridLayout.side)
                    }
                }.foregroundStyle(.tertiary).accessibilityHidden(true)
                grid
            }
            HStack {
                if lastPage > 0 {
                    pageButton(earlier: true)
                }
                Text(activity.dates[0].formatted(.dateTime.month().day().locale(lang.locale)))
                Spacer()
                Text(min(activity.today, activity.dates.last!).formatted(.dateTime.month().day().locale(lang.locale)))
                if lastPage > 0 {
                    pageButton(earlier: false)
                }
            }.font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func pageButton(earlier: Bool) -> some View {
        let title = lang.text(earlier ? "Earlier weeks" : "Later weeks")
        return Button {
            navigate(earlier ? page + 1 : page - 1)
        } label: {
            Image(systemName: earlier ? "chevron.backward" : "chevron.forward")
                .frame(width: 18, height: 16).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(earlier ? page == lastPage : page == 0)
        .help(title).accessibilityLabel(title)
    }

    private var grid: some View {
        let emptyColor = Color(nsColor: .quaternaryLabelColor).opacity(contrast == .increased ? 0.8 : 0.44)
        return Canvas { context, _ in
            let side = ActivityGridLayout.side
            let corner = CGSize(width: 2.2, height: 2.2)
            for week in 0..<layout.weeks {
                let x = CGFloat(week) * layout.columnPitch
                for weekday in 0..<7 {
                    let index = week * 7 + weekday
                    let day = activity.dates[index]
                    guard day <= activity.today else { continue }
                    let rect = CGRect(x: x, y: CGFloat(weekday) * ActivityGridLayout.pitch, width: side, height: side)
                    let path = Path(roundedRect: rect, cornerSize: corner)
                    let alpha = opacity(day)
                    context.fill(path, with: .color(alpha > 0 ? tint.opacity(alpha) : emptyColor))
                    if alpha > 0 && borderStrength > 0 {
                        let inset = Path(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerSize: corner)
                        context.stroke(inset, with: .color(Color.black.opacity(borderStrength * alpha)), lineWidth: 1)
                    }
                }
            }
        }
        .frame(width: layout.gridWidth, height: layout.gridHeight)
        .overlay {
            ActivityHoverOverlay(activity: activity, layout: layout, dayLabel: dayLabel, usageLabel: usageLabel)
        }
        .accessibilityRepresentation {
            if voiceOverEnabled {
                accessibilityGrid
            } else {
                Color.clear
                    .frame(width: layout.gridWidth, height: layout.gridHeight)
                    .accessibilityElement()
                    .accessibilityLabel(lang.text("Daily token usage"))
                    .accessibilityValue(summary)
            }
        }
    }

    private var accessibilityGrid: some View {
        let columnGap = max(0, layout.columnPitch - ActivityGridLayout.side)
        return HStack(alignment: .top, spacing: columnGap) {
            ForEach(0..<layout.weeks, id: \.self) { week in
                VStack(alignment: .leading, spacing: ActivityGridLayout.gap) {
                    ForEach(0..<7, id: \.self) { weekday in
                        let index = week * 7 + weekday
                        let day = activity.dates[index]
                        if day <= activity.today {
                            Color.clear
                                .frame(width: ActivityGridLayout.side, height: ActivityGridLayout.side)
                                .accessibilityElement()
                                .accessibilityLabel(dayLabel(day))
                                .accessibilityValue(usageLabel(day))
                        } else {
                            Color.clear
                                .frame(width: ActivityGridLayout.side, height: ActivityGridLayout.side)
                                .accessibilityHidden(true)
                        }
                    }
                }
            }
        }
        .frame(width: layout.gridWidth, height: layout.gridHeight, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(lang.text("Daily token usage"))
        .accessibilityValue(summary)
    }
}

private struct ActivityHoverOverlay: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let activity: TokenActivity
    let layout: ActivityGridLayout
    let dayLabel: (Date) -> String
    let usageLabel: (Date) -> String
    @ViewState private var hovered: Int?

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .frame(width: layout.gridWidth, height: layout.gridHeight)
            .onContinuousHover(coordinateSpace: .local) { phase in
                switch phase {
                case .active(let point):
                    let selected = dayIndex(at: point)
                    if selected != hovered { hovered = selected }
                case .ended:
                    if hovered != nil { hovered = nil }
                }
            }
            .overlay(alignment: .topLeading) {
                if let hovered, activity.dates.indices.contains(hovered) {
                    let col = CGFloat(hovered / 7)
                    let row = CGFloat(hovered % 7)
                    ZStack(alignment: .topLeading) {
                        RoundedRectangle(cornerRadius: 2.2)
                            .strokeBorder(Color.primary.opacity(0.75), lineWidth: 1.2)
                            .frame(width: ActivityGridLayout.side, height: ActivityGridLayout.side)
                            .offset(x: col * layout.columnPitch, y: row * ActivityGridLayout.pitch)
                        tooltip(at: hovered)
                    }
                    .allowsHitTesting(false)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: hovered)
                }
            }
            .accessibilityHidden(true)
            .onDisappear { hovered = nil }
            .onChange(of: activity.dates.first) { _, _ in hovered = nil }
    }

    private func dayIndex(at point: CGPoint) -> Int? {
        guard point.x >= -2, point.x <= layout.gridWidth + 2,
              point.y >= -2, point.y <= layout.gridHeight + 2 else { return nil }
        let rawCol = Int(floor((point.x + (layout.columnPitch - ActivityGridLayout.side) / 2) / layout.columnPitch))
        let rawRow = Int(floor((point.y + ActivityGridLayout.gap / 2) / ActivityGridLayout.pitch))
        let column = min(layout.weeks - 1, max(0, rawCol))
        let row = min(6, max(0, rawRow))
        let index = column * 7 + row
        guard activity.dates.indices.contains(index) else { return nil }
        return activity.dates[index] <= activity.today ? index : nil
    }

    private func tooltip(at index: Int) -> some View {
        let day = activity.dates[index], height: CGFloat = 39
        let x = CGFloat(index / 7) * layout.columnPitch + ActivityGridLayout.side / 2
        let y = CGFloat(index % 7) * ActivityGridLayout.pitch
        let availableWidth = layout.gridWidth
        let gap = ActivityGridLayout.gap
        let top = y >= height + gap ? y - height - gap : min(layout.gridHeight - height, y + ActivityGridLayout.side + gap)
        return VStack(alignment: .leading, spacing: 1) {
            Text(dayLabel(day)).font(.caption).foregroundStyle(.secondary)
            Text(usageLabel(day)).font(.system(size: 12, weight: .semibold)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.75)
        }
        .padding(.horizontal, 9).frame(height: height)
        .background {
            GlassSurface(shape: RoundedRectangle(cornerRadius: 8, style: .continuous), shadowRadius: 5)
        }
        .visualEffect { content, geometry in
            let width = geometry.size.width
            return content.offset(x: min(max(0, x - width / 2), max(0, availableWidth - width)), y: top)
        }
    }
}
