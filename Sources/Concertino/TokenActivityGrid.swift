import SwiftUI
import ConcertinoCore

struct TokenActivityGrid: View {
    @Environment(\.self) private var environment
    let activity: TokenActivity
    let tint: Color
    @ViewState private var width: CGFloat = 26 * ActivityGridLayout.pitch + ActivityGridLayout.labelWidth

    var body: some View {
        let layout = ActivityGridLayout(width: width)
        ActivityCalendar(activity: activity.recentWeeks(layout.weeks), tint: chartTint, layout: layout)
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width = $0 }
    }

    private var chartTint: Color {
        let rgb = tint.resolve(in: environment)
        let luminance = 0.2126 * rgb.linearRed + 0.7152 * rgb.linearGreen + 0.0722 * rgb.linearBlue
        // Leave enough contrast for the faintest occupied cell as well as the solid one.
        let dark = environment.colorScheme == .dark
        let target: Float = dark ? 0.30 : 0.22
        guard dark ? luminance < target : luminance > target else { return tint }
        let endpoint: Float = dark ? 1 : 0
        let mix = (target - luminance) / (endpoint - luminance)
        func channel(_ value: Float) -> Double { Double(value + (endpoint - value) * mix) }
        return Color(.sRGBLinear, red: channel(rgb.linearRed), green: channel(rgb.linearGreen), blue: channel(rgb.linearBlue))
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
    @ViewState private var hovered: Int?
    let activity: TokenActivity
    let tint: Color
    let layout: ActivityGridLayout
    private let thresholds: [Int]

    init(activity: TokenActivity, tint: Color, layout: ActivityGridLayout) {
        self.activity = activity
        self.tint = tint
        self.layout = layout
        let positive = activity.tokens.values.filter { $0 > 0 }.sorted()
        thresholds = positive.isEmpty ? [] : [0.25, 0.50, 0.75].map {
            positive[Int(ceil(Double(positive.count) * $0)) - 1]
        }
    }

    private func paint(_ day: Date) -> Color {
        let count = activity.tokens[day, default: 0]
        guard count > 0 else { return Color(nsColor: .quaternaryLabelColor).opacity(0.44) }
        let level = thresholds.filter { count >= $0 }.count
        return tint.opacity([0.27, 0.48, 0.72, 1][level])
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
                Text(lang.text("Token activity")).font(.headline)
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
                Text(activity.dates[0].formatted(.dateTime.month().day().locale(lang.locale)))
                Spacer()
                Text(activity.today.formatted(.dateTime.month().day().locale(lang.locale)))
            }.font(.caption2).foregroundStyle(.secondary)
        }
        .onDisappear { hovered = nil }
        .onChange(of: activity.dates.first) { _, _ in hovered = nil }
    }

    private var grid: some View {
        HStack(spacing: layout.columnPitch - ActivityGridLayout.side) {
            ForEach(0..<layout.weeks, id: \.self) { week in
                VStack(spacing: ActivityGridLayout.gap) {
                    ForEach(0..<7) { weekday in
                        let index = week * 7 + weekday, day = activity.dates[index]
                        let future = day > activity.today
                        RoundedRectangle(cornerRadius: 2.2)
                            .fill(future ? .clear : paint(day))
                            .overlay {
                                if index == hovered { RoundedRectangle(cornerRadius: 2.2).strokeBorder(Color.primary.opacity(0.7)) }
                            }
                            .frame(width: ActivityGridLayout.side, height: ActivityGridLayout.side)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(dayLabel(day)).accessibilityValue(usageLabel(day))
                            .accessibilityHidden(future)
                    }
                }
            }
        }
        .frame(width: layout.gridWidth, height: layout.gridHeight)
        .overlay {
            ActivityPointerRegion { point in
                let selected = point.flatMap(dayIndex(at:))
                if selected != hovered { hovered = selected }
            }.accessibilityHidden(true)
        }
        .overlay(alignment: .topLeading) {
            if let hovered, activity.dates.indices.contains(hovered) {
                tooltip(at: hovered).allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(lang.text("Daily token usage"))
    }

    private func dayIndex(at point: CGPoint) -> Int? {
        let column = Int(floor((point.x + (layout.columnPitch - ActivityGridLayout.side) / 2) / layout.columnPitch))
        let row = Int(floor((point.y + ActivityGridLayout.gap / 2) / ActivityGridLayout.pitch))
        guard (0..<layout.weeks).contains(column), (0..<7).contains(row) else { return nil }
        let index = column * 7 + row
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
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7))
        .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(Color.primary.opacity(0.12)) }
        .shadow(color: .black.opacity(0.16), radius: 3, y: 1)
        .visualEffect { content, geometry in
            let width = geometry.size.width
            return content.offset(x: min(max(0, x - width / 2), max(0, availableWidth - width)), y: top)
        }
    }
}

private struct ActivityPointerRegion: NSViewRepresentable {
    let moved: (CGPoint?) -> Void

    func makeNSView(context: Context) -> TrackingView {
        let view = TrackingView()
        view.addTrackingArea(NSTrackingArea(rect: .zero,
            options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved],
            owner: view, userInfo: nil))
        return view
    }
    func updateNSView(_ view: TrackingView, context: Context) { view.moved = moved }

    final class TrackingView: NSView {
        var moved: ((CGPoint?) -> Void)?
        override var isFlipped: Bool { true }

        override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
        override func mouseMoved(with event: NSEvent) {
            moved?(convert(event.locationInWindow, from: nil))
        }
        override func mouseExited(with event: NSEvent) { moved?(nil) }
    }
}
