import AppKit
import SwiftUI
import ConcertinoCore

struct ActivityIcon: View {
    let tint: Color

    var body: some View {
        ZStack {
            Path(ScoreMark.activity.background).fill(tint.opacity(ScoreMark.activity.opacity))
            Path(ScoreMark.activity.foreground).fill(tint)
        }
        .frame(width: 18, height: 18).accessibilityHidden(true)
    }
}

struct TokenActivityGrid: View {
    @Environment(\.self) private var environment
    let activity: TokenActivity
    let tint: Color
    let style: ActivityChartStyle
    let title: String
    @ViewState private var width: CGFloat
    @ViewState private var page = 0
    @ViewState private var dailyPage = 0
    @ViewState private var mode: ActivityMode = .daily
    @ViewState private var voiceOverEnabled = NSWorkspace.shared.isVoiceOverEnabled

    init(activity: TokenActivity, tint: Color, style: ActivityChartStyle,
         initialWidth: CGFloat? = nil, title: String = "Token activity") {
        self.style = style
        self.activity = activity
        self.title = title
        self.tint = tint
        _width = ViewState(initialValue: initialWidth ?? 350)
    }

    var body: some View {
        // A day needs its own note, so the daily score has shorter pages.
        // Browsing it should not move the annual view back by a whole year.
        let position = style == .score && mode == .daily ? $dailyPage : $page
        let future = position.wrappedValue == 0 ? activity.dates.suffix(6).filter { $0 > activity.today }.count : 0
        let layout = ActivityGridLayout(width: width, style: style, mode: mode, futureDays: future)
        let oldest = activity.tokens.keys.min().flatMap { activity.dates.firstIndex(of: $0) } ?? activity.dates.count
        let maxOffset = max(0, (activity.dates.count - oldest + 6) / 7 - layout.weeks)
        let lastPage = (maxOffset + layout.weeks - 1) / layout.weeks
        let currentPage = min(position.wrappedValue, lastPage)
        let offset = min(currentPage * layout.weeks, maxOffset)
        let calendar = activity.recentWeeks(layout.weeks, endingWeeksAgo: offset)
        ActivityCalendar(activity: calendar, mode: mode, select: { mode = $0 }, tint: tint, title: title,
                         environment: environment, layout: layout,
                         page: currentPage, lastPage: lastPage, voiceOverEnabled: voiceOverEnabled,
                         navigate: { position.wrappedValue = $0 })
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { newWidth in
                // Include the final backing pixel as the sidebar settles.
                if abs(newWidth - width) >= environment.pixelLength { width = newWidth }
            }
            .onChange(of: lastPage) { _, maximum in
                if position.wrappedValue > maximum { position.wrappedValue = maximum }
            }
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
    private let score: ActivityScore?

    init(activity: TokenActivity, mode: ActivityMode, select: @escaping (ActivityMode) -> Void,
         tint: Color, title: String, environment: EnvironmentValues, layout: ActivityGridLayout,
         page: Int, lastPage: Int, voiceOverEnabled: Bool, navigate: @escaping (Int) -> Void) {
        self.mode = mode
        self.select = select
        series = ActivitySeries(activity, mode: mode, style: layout.style)
        self.activity = activity
        self.title = title
        self.page = page
        self.lastPage = lastPage
        self.voiceOverEnabled = voiceOverEnabled
        self.navigate = navigate
        self.tint = tint.chartTint(in: environment)
        // A graduated edge keeps very pale accents visible on white without changing their fill.
        let luminance = tint.resolve(in: environment).chartLuminance
        borderStrength = environment.colorScheme == .light ? max(0, Double(luminance) - 0.62) : 0
        self.layout = layout
        score = layout.style == .score
            ? ActivityScore(series: series, layout: layout, tint: self.tint, environment: environment)
            : nil
        let positive = layout.style == .grid && mode == .daily ? activity.tokens.values.filter { $0 > 0 }.sorted() : []
        thresholds = positive.isEmpty ? [] : [0.25, 0.50, 0.75].map {
            positive[Int(ceil(Double(positive.count) * $0)) - 1]
        }
    }

    private var summary: String {
        if activity.isLoading { return lang.text("Reading history…") }
        if activity.isIncomplete && series.total == 0 { return lang.text("Usage unavailable") }
        let value = series.total.formatted(.number.notation(.compactName).precision(.significantDigits(1...3)).locale(lang.locale))
        if layout.dailyNotes {
            let format = activity.isIncomplete ? "%@ tokens recorded in %@ days" : "%@ tokens in %@ days"
            return lang.text(format, value, lang.number(series.samples.count))
        }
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
        HStack(spacing: 5) {
            ActivityIcon(tint: tint)
            Text(lang.text(title)).font(AppTypography.sectionTitle).fixedSize()
        }
    }

    private var total: some View {
        Text(verbatim: summary)
            .font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
            .help(period).accessibilityHint(period)
    }

    private var controls: some View {
        HStack(spacing: 1) {
            // A daily score can have pages when the heatmap fits on one.
            // Keep the same header width when switching between them.
            HStack(spacing: 1) {
                pageButton(earlier: true)
                pageButton(earlier: false)
                Hairline(axis: .vertical).frame(height: 12).padding(.horizontal, 4)
            }
            .opacity(lastPage > 0 ? 1 : 0)
            .accessibilityHidden(lastPage == 0)
            .allowsHitTesting(lastPage > 0)
            ForEach(ActivityMode.allCases, id: \.self) { option in
                ChartModeButton(title: lang.text(option.title), selected: option == mode) {
                    select(option)
                }
                .help(lang.text(option.description))
            }
        }.frame(minHeight: DesignTokens.iconButtonSize).fixedSize()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        heading
                        // A daily score reports days, while the other tabs report weeks.
                        // Budget for both labels before choosing a two-line header.
                        total.fixedSize()
                            .frame(minWidth: lang == .simplifiedChinese || lang == .traditionalChinese ? 126 : 184,
                                   alignment: .leading)
                    }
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
                        Text(month.id.formatted(layout.dailyNotes
                             ? .dateTime.month(.defaultDigits).day().locale(lang.locale)
                             : .dateTime.month(.abbreviated).locale(lang.locale)))
                            .font(.subheadline).foregroundStyle(.secondary)
                            .fixedSize().offset(x: month.x)
                    }
                }
                .frame(width: layout.width, alignment: .leading)
                .accessibilityHidden(true)
            }
            .id(mode)
            .transition(reduceMotion ? .identity : AppMotion.replacement)
        }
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
            if let score {
                staff(in: &context, score: score)
                return
            }
            // The grid resizes with the sidebar. Batch cells of the same shade
            // so even a full year only needs five fills per frame.
            let opacities = [0.0, 0.25, 0.47, 0.72, 1.0]
            let radius = CGSize(width: layout.radius, height: layout.radius)
            var fills = opacities.map { _ in Path() }
            var edges = fills
            for week in 0..<layout.weeks {
                for row in 0..<7 {
                    let shade: Int
                    if mode == .daily {
                        let index = week * 7 + row
                        let count = series.samples.indices.contains(index) ? series.samples[index].count : 0
                        shade = count > 0 ? 1 + thresholds.prefix { count >= $0 }.count : 0
                    } else {
                        shade = series.isFilled(at: week, row: row) ? 4 : 0
                    }
                    let rect = layout.cell(column: week, row: row)
                    fills[shade].addRoundedRect(in: rect, cornerSize: radius)
                    if shade > 0 && borderStrength > 0 {
                        edges[shade].addRoundedRect(in: rect.insetBy(dx: 0.5, dy: 0.5), cornerSize: radius)
                    }
                }
            }
            for (shade, alpha) in opacities.enumerated() where !fills[shade].isEmpty {
                context.fill(fills[shade], with: .color(alpha > 0 ? tint.opacity(alpha) : empty))
                if !edges[shade].isEmpty {
                    context.stroke(edges[shade], with: .color(Color.black.opacity(borderStrength * alpha)), lineWidth: 1)
                }
            }
        }
        .frame(width: layout.width, height: layout.height)
        .overlay {
            ActivityHoverOverlay(series: series, mode: mode, layout: layout, tint: tint, score: score,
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

    private func staff(in context: inout GraphicsContext, score: ActivityScore) {
        var lines = Path()
        let span = layout.height - 2 * layout.staffInset
        for row in 0...4 {
            let y = layout.staffInset + CGFloat(row) * span / 4
            lines.move(to: CGPoint(x: 0, y: y))
            lines.addLine(to: CGPoint(x: layout.width, y: y))
        }
        context.stroke(lines, with: .color(.primary.opacity(contrast == .increased ? 0.27 : 0.11)), lineWidth: 0.65)

        context.fill(score.zeros, with: .color(.secondary.opacity(contrast == .increased ? 0.76 : 0.32)))
        context.stroke(score.missing, with: .color(.secondary), lineWidth: 1)
        context.stroke(score.outlines, with: .color(Surface.canvas), lineWidth: 1.4)
    }
}

// Resolve the configured accent once. Reserve a darker tone for the pointer
// even at peak usage, and keep pale or dark custom swatches legible.
struct ActivityNotePalette {
    private let rgb: Color.Resolved
    private let peak: Double
    private let faint: Double
    private let focus: Double
    var selected: Color { tone(focus) }

    init(tint: Color, environment: EnvironmentValues) {
        let dark = environment.colorScheme == .dark
        let highContrast = environment.colorSchemeContrast == .increased
        let rgb = tint.resolve(in: environment)
        let luma = Double(rgb.chartLuminance)
        self.rgb = rgb
        // Thin stems need contrast even for a pale custom accent. The lightest
        // note has at least 3:1 against white. Reserve a separate hover tone.
        if dark {
            peak = min(0.56, max(highContrast ? 0.40 : 0.30, luma))
            faint = peak + 0.21
            focus = peak * 0.65
        } else {
            peak = min(highContrast ? 0.10 : 0.14, max(0.032, luma))
            faint = peak + (highContrast ? 0.11 : 0.15)
            focus = peak * 0.38
        }
    }

    func color(intensity: Double) -> Color {
        tone(faint + (peak - faint) * min(1, max(0, intensity)))
    }

    // Scale linear components together to preserve the hue. Only mix in
    // white after one channel reaches its maximum (including neutral ink).
    private func tone(_ target: Double) -> Color {
        let brightest = max(rgb.linearRed, rgb.linearGreen, rgb.linearBlue)
        let luma = Double(rgb.chartLuminance)
        let scale = min(1 / max(0.001, Double(brightest)), target / max(0.001, luma))
        let white = max(0, (target - luma * scale) / (1 - luma * scale))
        func channel(_ value: Float) -> Double { Double(value) * scale * (1 - white) + white }
        return Color(.sRGBLinear, red: channel(rgb.linearRed), green: channel(rgb.linearGreen),
                     blue: channel(rgb.linearBlue))
    }
}

private struct ActivityScore {
    struct Note {
        let index: Int
        let path: Path
        let color: Color
    }

    var zeros = Path(), missing = Path(), outlines = Path()
    var notes: [Note] = []
    var anchors: [CGRect] = []
    let selectedColor: Color

    init(series: ActivitySeries, layout: ActivityGridLayout, tint: Color, environment: EnvironmentValues) {
        let palette = ActivityNotePalette(tint: tint, environment: environment)
        selectedColor = palette.selected
        let head = ScoreMark.noteheadCenter
        let scale = layout.noteScale
        let rise = scale * 0.90
        for (index, sample) in series.samples.enumerated() {
            let point = layout.noteCenter(column: index, count: sample.count, peak: series.peak)
            if !sample.hasNote {
                anchors.append(CGRect(x: point.x - 2, y: point.y - 2, width: 4, height: 4))
                if sample.coverage == .complete {
                    zeros.addEllipse(in: CGRect(x: point.x - 1.5, y: point.y - 1.5, width: 3, height: 3))
                } else {
                    missing.move(to: CGPoint(x: point.x - 2, y: point.y))
                    missing.addLine(to: CGPoint(x: point.x + 2, y: point.y))
                }
                continue
            }
            let transform = CGAffineTransform(a: scale, b: 0, c: 0, d: rise,
                                              tx: point.x - head.x * scale, ty: point.y - head.y * rise)
            let glyph = ScoreMark.shared.outline(for: series.note(for: sample), stemDown: point.y < layout.height / 2)
            let path = Path(glyph).applying(transform)
            anchors.append(path.boundingRect)
            outlines.addPath(path)
            notes.append(Note(index: index, path: path, color: palette.color(intensity: series.noteIntensity(for: sample))))
        }
    }
}

private struct ActivityHoverOverlay: View {
    let series: ActivitySeries
    let mode: ActivityMode
    let layout: ActivityGridLayout
    let tint: Color
    let score: ActivityScore?
    let dateLabel: (ActivitySeries.Sample) -> String
    let usageLabel: (ActivitySeries.Sample) -> String
    @ViewState private var hovered: Int?
    @ViewState private var spaceAbove = true

    // Repaint only the hovered day or column on the heatmap.
    private func heatmapHighlight(_ index: Int) -> some View {
        let rect = layout.frame(at: index, mode: mode)
        return Canvas { context, _ in
            for row in 0..<(mode == .daily ? 1 : 7) {
                let lit = mode == .daily ? series.samples[index].count > 0 : series.isFilled(at: index, row: row)
                let path = Path(roundedRect: layout.cell(column: 0, row: row), cornerRadius: layout.radius)
                context.fill(path, with: .color(lit ? .black.opacity(0.22) : tint.opacity(0.2)))
            }
        }
        .frame(width: rect.width, height: rect.height)
        .offset(x: rect.minX, y: rect.minY)
    }

    var body: some View {
        Color.clear
            .background {
                if let score {
                    let selected = hovered
                    // Fill each cached outline exactly once. A second pass over
                    // antialiased edges would change the apparent stem weight.
                    Canvas { context, _ in
                        for note in score.notes {
                            let color = note.index == selected ? score.selectedColor : note.color
                            context.fill(note.path, with: .color(color))
                        }
                    }
                }
            }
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
                    let rect = score?.anchors[hovered] ?? layout.frame(at: hovered, mode: mode)
                    let sample = series.samples[hovered]
                    let canPlaceAbove = spaceAbove
                    let followsNote = score != nil
                    ZStack(alignment: .topLeading) {
                        if score == nil { heatmapHighlight(hovered) }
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
                            if followsNote {
                                let origin = layout.noteTip(for: rect, size: geometry.size)
                                return content.offset(x: origin.x, y: origin.y)
                            }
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
            .onChange(of: layout.style) { _, _ in hovered = nil }
            .onDisappear { hovered = nil }
    }
}
