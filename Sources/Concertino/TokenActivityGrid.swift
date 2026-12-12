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
    @ViewState private var mode: ActivityMode = .daily
    @ViewState private var voiceOverEnabled = NSWorkspace.shared.isVoiceOverEnabled

    init(activity: TokenActivity, tint: Color, initialWidth: CGFloat? = nil, title: String = "Token activity") {
        self.activity = activity
        self.title = title
        self.tint = tint
        _width = ViewState(initialValue: initialWidth ?? 350)
    }

    var body: some View {
        let layout = ActivityGridLayout(width: width)
        let oldest = activity.tokens.keys.min().flatMap { activity.dates.firstIndex(of: $0) } ?? activity.dates.count
        let maxOffset = max(0, (activity.dates.count - oldest + 6) / 7 - layout.weeks)
        let lastPage = (maxOffset + layout.weeks - 1) / layout.weeks
        let currentPage = min(page, lastPage)
        let offset = min(currentPage * layout.weeks, maxOffset)
        let calendar = activity.recentWeeks(layout.weeks, endingWeeksAgo: offset)
        ActivityCalendar(activity: calendar, mode: mode, select: { mode = $0 }, tint: tint, title: title,
                         environment: environment, layout: layout,
                         page: currentPage, lastPage: lastPage, voiceOverEnabled: voiceOverEnabled,
                         navigate: { page = $0 })
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { newWidth in
                if abs(newWidth - width) > 0.5 { width = newWidth }
            }
            .onChange(of: lastPage) { _, maximum in page = min(page, maximum) }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)) { _ in
                voiceOverEnabled = NSWorkspace.shared.isVoiceOverEnabled
            }
    }
}

private struct ActivityCalendar: View {
    @Environment(\.appLanguage) private var lang
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let mode: ActivityMode
    let select: (ActivityMode) -> Void
    let activity: TokenActivity
    let series: ActivitySeries
    let tint: Color
    let title: String
    let layout: ActivityGridLayout
    let page: Int
    let lastPage: Int
    let voiceOverEnabled: Bool
    let navigate: (Int) -> Void
    private let borderStrength: Double
    private let thresholds: [Int]

    init(activity: TokenActivity, mode: ActivityMode, select: @escaping (ActivityMode) -> Void,
         tint: Color, title: String, environment: EnvironmentValues, layout: ActivityGridLayout,
         page: Int, lastPage: Int, voiceOverEnabled: Bool, navigate: @escaping (Int) -> Void) {
        self.mode = mode
        self.select = select
        series = ActivitySeries(activity, mode: mode)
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
        let positive = mode == .daily ? activity.tokens.values.filter { $0 > 0 }.sorted() : []
        thresholds = positive.isEmpty ? [] : [0.25, 0.50, 0.75].map {
            positive[Int(ceil(Double(positive.count) * $0)) - 1]
        }
    }

    private var summary: String {
        if activity.isLoading { return lang.text("Reading history…") }
        if activity.isIncomplete && series.total == 0 { return lang.text("Usage unavailable") }
        let value = series.total.formatted(.number.notation(.compactName).precision(.significantDigits(1...3)).locale(lang.locale))
        let format = activity.isIncomplete ? "%@ tokens recorded in %@ weeks" : "%@ tokens in %@ weeks"
        return lang.text(format, value, lang.number(layout.weeks))
    }

    private var period: String {
        let end = min(activity.today, activity.dates.last!)
        let dates = (activity.dates[0]..<end).formatted(
            .interval.year().month(.abbreviated).day().locale(lang.locale)
        )
        return activity.isIncomplete ? dates + "\n" + lang.text("Some usage records are incomplete") : dates
    }

    private var heading: some View {
        Text(lang.text(title)).font(.headline).fixedSize()
    }

    private var total: some View {
        Text(verbatim: summary)
            .font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
            .help(period).accessibilityHint(period)
    }

    private var controls: some View {
        HStack(spacing: 1) {
            ForEach(ActivityMode.allCases, id: \.self) { option in
                let selected = option == mode
                Button { select(option) } label: {
                    Text(lang.text(option.title))
                        .font(.callout.weight(selected ? .semibold : .regular))
                        .foregroundStyle(selected ? Color.primary : Color.secondary)
                }
                .buttonStyle(InlineActionStyle(inset: 6))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .help(lang.text(option.description))
            }
            if lastPage > 0 {
                Hairline(axis: .vertical).frame(height: 12).padding(.horizontal, 4)
                pageButton(earlier: true)
                pageButton(earlier: false)
            }
        }.fixedSize()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    heading
                    total.fixedSize()
                    Spacer(minLength: 0)
                    controls
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack { heading; Spacer(minLength: 0); controls }
                    total
                }
                VStack(alignment: .leading, spacing: 4) { heading; total; controls }
            }
            VStack(spacing: 8) {
                plot
                ZStack(alignment: .leading) {
                    ForEach(layout.months(in: activity)) { month in
                        Text(month.id.formatted(.dateTime.month(.abbreviated).locale(lang.locale)))
                            .font(.subheadline).foregroundStyle(.secondary)
                            .fixedSize().offset(x: month.x)
                    }
                }
                .frame(width: layout.width, alignment: .leading)
                .accessibilityHidden(true)
            }
            .id(mode)
            .transition(reduceMotion ? .identity : .opacity)
        }
        .animation(reduceMotion ? nil : AppMotion.page, value: mode)
    }

    private func pageButton(earlier: Bool) -> some View {
        let label = lang.text(earlier ? "Earlier weeks" : "Later weeks")
        return Button {
            navigate(earlier ? page + 1 : page - 1)
        } label: {
            Image(systemName: earlier ? "chevron.backward" : "chevron.forward")
                .font(.system(size: 10, weight: .medium))
                .frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(DetailIconStyle()).disabled(earlier ? page == lastPage : page == 0)
        .help(label).accessibilityLabel(label)
    }

    private func dateLabel(_ sample: ActivitySeries.Sample) -> String {
        let style = Date.FormatStyle().month(.abbreviated).day().locale(lang.locale)
        switch mode {
        case .daily:
            return sample.end.formatted(page == 0 ? style : style.year())
        case .weekly:
            return lang.text("Week of %@", sample.start.formatted(style.year()))
        case .cumulative:
            let completeWeek = Calendar.current.component(.weekday, from: sample.end) == 1
            return lang.text(completeWeek ? "Through week of %@" : "Through %@", sample.end.formatted(style.year()))
        }
    }

    private func usageLabel(_ sample: ActivitySeries.Sample) -> String {
        let value = lang.tokens(sample.count, compact: true)
        switch sample.coverage {
        case .complete: return value
        case .loading: return sample.count == 0 ? lang.text("Loading usage…") : lang.text("%@ so far", value)
        case .incomplete: return sample.count == 0 ? lang.text("Usage unavailable") : lang.text("At least %@", value)
        }
    }

    private var plot: some View {
        let empty = Color(nsColor: .quaternaryLabelColor).opacity(contrast == .increased ? 0.8 : 0.44)
        return Canvas { context, _ in
            for week in 0..<layout.weeks {
                let levels = mode == .daily ? 0 : series.filledRows(at: week)
                for row in 0..<7 {
                    let alpha: Double
                    if mode == .daily {
                        let index = week * 7 + row
                        let count = series.samples.indices.contains(index) ? series.samples[index].count : 0
                        let level = thresholds.filter { count >= $0 }.count
                        alpha = count > 0 ? [0.25, 0.47, 0.72, 1][level] : 0
                    } else {
                        alpha = row >= 7 - levels ? 1 : 0
                    }
                    let rect = layout.cell(column: week, row: row)
                    let path = Path(roundedRect: rect, cornerRadius: layout.radius)
                    context.fill(path, with: .color(alpha > 0 ? tint.opacity(alpha) : empty))
                    if alpha > 0 && borderStrength > 0 {
                        let inset = Path(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerRadius: layout.radius)
                        context.stroke(inset, with: .color(Color.black.opacity(borderStrength * alpha)), lineWidth: 1)
                    }
                }
            }
        }
        .frame(width: layout.width, height: layout.height)
        .overlay {
            ActivityHoverOverlay(series: series, mode: mode, layout: layout, tint: tint, empty: empty,
                                 dateLabel: dateLabel, usageLabel: usageLabel)
        }
        .accessibilityRepresentation {
            ZStack(alignment: .topLeading) {
                if voiceOverEnabled {
                    ForEach(series.samples.indices, id: \.self) { i in
                        let rect = layout.frame(at: i, mode: mode)
                        let sample = series.samples[i]
                        Color.clear.frame(width: rect.width, height: rect.height)
                            .accessibilityElement()
                            .accessibilityLabel(dateLabel(sample))
                            .accessibilityValue(usageLabel(sample))
                            .offset(x: rect.minX, y: rect.minY)
                    }
                }
            }
            .frame(width: layout.width, height: layout.height, alignment: .topLeading)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(lang.text(mode.description))
            .accessibilityValue(summary)
        }
    }
}

private struct ActivityHoverOverlay: View {
    let series: ActivitySeries
    let mode: ActivityMode
    let layout: ActivityGridLayout
    let tint: Color
    let empty: Color
    let dateLabel: (ActivitySeries.Sample) -> String
    let usageLabel: (ActivitySeries.Sample) -> String
    @ViewState private var hovered: Int?
    @ViewState private var spaceAbove = true

    // Repaint only the hovered day or column. Do not rebuild 364 cells on
    // every mouse movement or change the sample selected under the pointer.
    private func highlight(_ index: Int) -> some View {
        let rect = layout.frame(at: index, mode: mode)
        let levels = series.filledRows(at: index)
        return Canvas { context, _ in
            for row in 0..<(mode == .daily ? 1 : 7) {
                let lit = mode == .daily ? series.samples[index].count > 0 : row >= 7 - levels
                let path = Path(roundedRect: layout.cell(column: 0, row: row), cornerRadius: layout.radius)
                context.fill(path, with: .color(lit ? tint : empty))
                context.fill(path, with: .color(lit ? .black.opacity(0.22) : tint.opacity(0.2)))
            }
        }
        .frame(width: rect.width, height: rect.height)
        .offset(x: rect.minX, y: rect.minY)
    }

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .onContinuousHover(coordinateSpace: .local) { phase in
                switch phase {
                case .active(let point):
                    let next = layout.index(at: point, mode: mode, count: series.samples.count)
                    if hovered != next { hovered = next }
                case .ended: hovered = nil
                }
            }
            .onGeometryChange(for: Bool.self, of: { $0.frame(in: .scrollView).minY >= 52 }) { spaceAbove = $0 }
            .overlay(alignment: .topLeading) {
                if let hovered, series.samples.indices.contains(hovered) {
                    let rect = layout.frame(at: hovered, mode: mode)
                    let sample = series.samples[hovered]
                    let canPlaceAbove = spaceAbove
                    ZStack(alignment: .topLeading) {
                        highlight(hovered)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(dateLabel(sample))
                            Text(usageLabel(sample)).monospacedDigit()
                        }
                        .font(.callout).foregroundStyle(.white).fixedSize()
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background {
                            let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
                            shape.fill(Color(red: 0.105, green: 0.115, blue: 0.125))
                                .overlay { shape.strokeBorder(.white.opacity(0.1), lineWidth: 0.75) }
                                .shadow(color: .black.opacity(0.16), radius: 9, y: 4)
                        }
                        .visualEffect { content, geometry in
                            let x = min(max(0, rect.midX - geometry.size.width / 2), max(0, layout.width - geometry.size.width))
                            let above = rect.minY - geometry.size.height - 4
                            return content.offset(x: x, y: canPlaceAbove || above >= 0 ? above : rect.maxY + 4)
                        }
                    }
                    .allowsHitTesting(false)
                }
            }
            .accessibilityHidden(true)
            .onChange(of: series.samples.first?.start) { _, _ in hovered = nil }
            .onChange(of: layout.width) { _, _ in hovered = nil }
            .onDisappear { hovered = nil }
    }
}
