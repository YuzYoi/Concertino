import SwiftUI
import ConcertinoCore

struct TokenActivityGrid: View {
    @Environment(\.appLanguage) private var lang
    let activity: TokenActivity
    let tint: Color
    @ViewState private var hovered: Int?

    private let side: CGFloat = 10
    private let gap: CGFloat = 3
    private var pitch: CGFloat { side + gap }
    private var gridWidth: CGFloat { CGFloat(TokenActivity.weeks) * pitch - gap }
    private var gridHeight: CGFloat { 7 * pitch - gap }
    private let thresholds: [Int]

    init(activity: TokenActivity, tint: Color) {
        self.activity = activity
        self.tint = tint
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
        return lang.text("%@ tokens in 26 weeks", (activity.isIncomplete ? "≥ " : "") + value)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(lang.text("Token activity")).font(.headline)
                Spacer()
                Text(summary).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            HStack(alignment: .top, spacing: gap) {
                VStack(spacing: gap) {
                    ForEach(0..<7) { i in
                        Text(i.isMultiple(of: 2) ? activity.dates[i].formatted(.dateTime.weekday(.narrow).locale(lang.locale)) : "").font(.system(size: 8))
                            .frame(width: 15, height: side)
                    }
                }.foregroundStyle(.tertiary).accessibilityHidden(true)
                grid
            }
            HStack {
                Text(activity.dates[0].formatted(.dateTime.month().day().locale(lang.locale)))
                Spacer()
                Text(activity.today.formatted(.dateTime.month().day().locale(lang.locale)))
            }.font(.caption2).foregroundStyle(.secondary).frame(width: 15 + gap + gridWidth)
        }
        .onDisappear { hovered = nil }
        .onChange(of: activity.dates.first) { _, _ in hovered = nil }
    }

    private var grid: some View {
        HStack(spacing: gap) {
            ForEach(0..<TokenActivity.weeks, id: \.self) { week in
                VStack(spacing: gap) {
                    ForEach(0..<7) { weekday in
                        let index = week * 7 + weekday, day = activity.dates[index]
                        let future = day > activity.today
                        RoundedRectangle(cornerRadius: 2.2)
                            .fill(future ? .clear : paint(day))
                            .overlay {
                                if index == hovered { RoundedRectangle(cornerRadius: 2.2).strokeBorder(Color.primary.opacity(0.7)) }
                            }
                            .frame(width: side, height: side)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(dayLabel(day)).accessibilityValue(usageLabel(day))
                            .accessibilityHidden(future)
                    }
                }
            }
        }
        .frame(width: gridWidth, height: gridHeight)
        .overlay {
            ActivityPointerRegion { point in
                let selected = point.flatMap(dayIndex(at:))
                if selected != hovered { hovered = selected }
            }.accessibilityHidden(true)
        }
        .overlay(alignment: .topLeading) {
            if let hovered { tooltip(at: hovered).allowsHitTesting(false).accessibilityHidden(true) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(lang.text("Daily token usage"))
    }

    private func dayIndex(at point: CGPoint) -> Int? {
        let column = Int(floor((point.x + gap / 2) / pitch))
        let row = Int(floor((point.y + gap / 2) / pitch))
        guard (0..<TokenActivity.weeks).contains(column), (0..<7).contains(row) else { return nil }
        let index = column * 7 + row
        return activity.dates[index] <= activity.today ? index : nil
    }

    private func tooltip(at index: Int) -> some View {
        let day = activity.dates[index], height: CGFloat = 39
        let x = CGFloat(index / 7) * pitch + side / 2
        let y = CGFloat(index % 7) * pitch
        let availableWidth = gridWidth
        let top = y >= height + gap ? y - height - gap : min(gridHeight - height, y + side + gap)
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
