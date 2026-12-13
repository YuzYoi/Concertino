import SwiftUI
import ConcertinoCore

struct PersonalAppIcon: View {
    let app: PersonalApp
    var body: some View {
        if let path = app.installation?.path {
            Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().scaledToFit()
        } else {
            Image(systemName: "app")
        }
    }
}

private extension PersonalApp {
    var tint: Color {
        switch self {
        case .chatGPT: AppPalette.timeViolet
        case .antigravity: AppPalette.timeCloud
        case .muse: AppPalette.timeBerry
        case .gemini: AppPalette.timeGreen
        }
    }
}

private extension AppPalette {
    static let timeViolet = dynamic(light: (139, 92, 246), dark: (170, 131, 255))
    static let timeCloud = dynamic(light: (67, 185, 250), dark: (87, 196, 255))
    static let timeBerry = dynamic(light: (246, 96, 151), dark: (255, 119, 170))
    static let timeGreen = dynamic(light: (23, 192, 135), dark: (57, 218, 161))
}

struct AppActivityView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @ObservedObject var monitor: AppActivityMonitor
    var compact = false
    @ViewState private var range: AppTimeRange = .month

    var body: some View {
        let enabled = store.workspace.recordedApps
        let days = AppActivityPeriod(monitor.history, enabled: enabled, range: range == .month && !compact ? .month : .week,
                                     now: monitor.now)
        if compact {
            overview(days)
        } else {
            DetailScrollView {
                VStack(alignment: .leading, spacing: DetailLayout.pageSpacing) {
                    HStack {
                        DetailPageTitle(title: lang.text("Time"), symbol: "clock")
                        Spacer()
                        Button(lang.text("Data sources")) { store.openSettings(.sources) }
                            .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 12))
                    }
                    .frame(height: DetailLayout.pageTitleHeight)
                    let period = range == .hours
                        ? AppActivityPeriod(monitor.recent, enabled: enabled, range: .hours, now: monitor.now)
                        : days
                    TimeDetails(period: period, today: days.total(on: monitor.today), range: $range)
                    if let tip = TimeSuggestion.suggestion(for: period, recent: monitor.recent, now: monitor.now) {
                        TimeSuggestionView(tip: tip, range: range)
                    }
                }
                .frame(maxWidth: DesignTokens.contentMaxWidth, alignment: .leading)
                .padding(.horizontal, DetailLayout.pageInset)
                .padding(.top, DetailLayout.pageTopInset).padding(.bottom, 28)
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func overview(_ period: AppActivityPeriod) -> some View {
        let today = period.total(on: monitor.today)
        return Button { store.select(.appActivity, recordHistory: true) } label: {
            SectionCard {
                HStack(spacing: 10) {
                    CardIcon(kind: .recent, color: AppPalette.iris)
                    Text(lang.text("Time")).font(AppTypography.sectionTitle)
                    ForEach(period.apps, id: \.self) { app in
                        PersonalAppIcon(app: app).frame(width: 18, height: 18)
                            .help(app.name + " · " + lang.duration(period.total(app, on: monitor.today).seconds))
                    }
                    Spacer(minLength: 4)
                    Text(lang.text("Today")).font(.callout).foregroundStyle(.secondary)
                    Text(verbatim: lang.duration(today.seconds)).font(.body).monospacedDigit()
                    Text(lang.text(today.switches == 1 ? "%@ switch" : "%@ switches", lang.number(today.switches))).font(.callout).foregroundStyle(.secondary)
                    Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.secondary)
                }.lineLimit(1)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

private struct TimeSuggestionView: View {
    @Environment(\.appLanguage) private var lang
    let tip: TimeSuggestion
    let range: AppTimeRange

    private var message: (symbol: String, observation: String, action: String) {
        switch tip {
        case .move(let minutes):
            ("figure.walk", lang.text("%@ min of foreground time in the past hour.", lang.number(minutes)),
             lang.text("Take 5–10 minutes away from the screen to walk or stretch."))
        case .lookAway(let minutes):
            ("eye", lang.text("%@ min of foreground time in the past 25 minutes.", lang.number(minutes)),
             lang.text("Look at something about 6 metres away for 20 seconds."))
        case .planBreaks(let days):
            ("clock", lang.text("At least an hour of app time on %@ of the last %@ days.",
                                lang.number(days), lang.number(range == .week ? 7 : 30)),
             lang.text("On longer days, plan a short break from the screen each hour."))
        }
    }

    var body: some View {
        let value = message
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: value.symbol).foregroundStyle(.secondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: value.action).font(.body)
                Text(verbatim: value.observation).font(.callout).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, DesignTokens.cardPadding).padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

private struct TimeDetails: View {
    @Environment(\.appLanguage) private var lang
    let period: AppActivityPeriod
    let today: AppActivityDay
    @Binding var range: AppTimeRange
    @ViewState private var selected: Int?
    @ViewState private var hovered: Int?

    private var activeDay: Date? {
        guard let index = selected ?? hovered, period.dates.indices.contains(index) else { return nil }
        return period.dates[index]
    }

    var body: some View {
        Group {
            SectionCard {
                VStack(alignment: .leading, spacing: 18) {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: 16) {
                            totals.fixedSize()
                            Spacer(minLength: 0)
                            rangePicker.fixedSize().padding(.trailing, -6)
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            rangePicker.padding(.leading, -6)
                            totals
                        }
                    }
                    TimePlot(period: period, selected: $selected, hovered: $hovered)
                }
            }
            breakdown
        }
        .onChange(of: period.range) { _, _ in reset() }
        .onChange(of: period.end) { _, _ in
            if period.range != .hours { reset() }
        }
        .onKeyPress(.escape) {
            guard selected != nil else { return .ignored }
            reset()
            return .handled
        }
    }

    private func reset() { selected = nil; hovered = nil }

    private var rangePicker: some View {
        HStack(spacing: 1) {
            ForEach(AppTimeRange.allCases, id: \.self) { item in
                ChartModeButton(title: lang.text(item.label), selected: item == range) {
                    reset()
                    range = item
                }
            }
        }
        .fixedSize()
    }

    private var totals: some View {
        HStack(spacing: 18) {
            metric("Today", today.seconds)
            Hairline(axis: .vertical).frame(height: 42)
            metric(range.title, period.total().seconds)
        }
    }

    private func metric(_ title: String, _ seconds: TimeInterval) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(lang.text(title)).font(.callout).foregroundStyle(.secondary)
            Text(verbatim: lang.duration(seconds, compact: true))
                .font(.system(size: 23, design: .rounded))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.78)
        }
    }

    private func periodLabel(on date: Date?) -> String {
        let start = date ?? period.dates[0]
        guard range == .hours else { return lang.usageDates(start...(date ?? period.end)) }
        let end = date.map { $0.addingTimeInterval(Double(AppTimeRange.binMinutes * 60)) } ?? period.end
        return lang.clockInterval(start, end)
    }

    private var breakdown: some View {
        SectionCard {
            // Measure the actual language, including dates that span two years.
            ViewThatFits(in: .horizontal) {
                rows(compact: false)
                rows(compact: true)
                VStack(alignment: .leading, spacing: 10) {
                    dateHeading
                    rows(compact: true, separateDate: true)
                }
            }
        }
    }

    private var dateHeading: some View {
        HStack(spacing: 6) {
            Text(verbatim: periodLabel(on: activeDay))
                .font(.callout).foregroundStyle(.secondary)
            if selected != nil {
                Button { reset() } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).help(lang.text("Show full period"))
                    .accessibilityLabel(lang.text("Show full period"))
            }
        }.fixedSize()
    }

    private func rows(compact: Bool, separateDate: Bool = false) -> some View {
        let total = period.total(on: activeDay)
        let showsDays = range != .hours && activeDay == nil
        let meterWidth: CGFloat = compact ? 36 : 56
        return Grid(alignment: .trailing, horizontalSpacing: compact ? 12 : 20, verticalSpacing: 0) {
            GridRow(alignment: .firstTextBaseline) {
                Group {
                    if separateDate { Text(lang.text("App")) }
                    else {
                        ZStack(alignment: .leading) {
                            Text(verbatim: periodLabel(on: nil)).font(.callout).fixedSize().hidden()
                            dateHeading
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if range != .hours {
                    Text(lang.text("Active days")).fixedSize()
                        .frame(minWidth: compact ? 0 : 84, alignment: .trailing)
                        .opacity(showsDays ? 1 : 0).accessibilityHidden(!showsDays)
                }
                Text(lang.text("Foreground time")).fixedSize()
                    .frame(minWidth: compact ? 0 : 106, alignment: .trailing)
                Text(lang.text("Share")).fixedSize()
                    .frame(minWidth: meterWidth + 44, alignment: .trailing)
                Text(lang.text("Switches")).fixedSize()
                    .frame(minWidth: compact ? 0 : 74, alignment: .trailing)
            }
            .font(.callout).foregroundStyle(.secondary)
            .padding(.bottom, 10)
            Hairline().gridCellUnsizedAxes(.horizontal)
            ForEach(period.apps, id: \.self) { app in
                let sample = period.total(app, on: activeDay)
                GridRow {
                    HStack(spacing: 8) {
                        PersonalAppIcon(app: app).frame(width: 20, height: 20).accessibilityHidden(true)
                        Text(verbatim: app.name).font(.body)
                    }.fixedSize().gridColumnAlignment(.leading)
                    if range != .hours {
                        Text(verbatim: lang.number(period.activeDays(app)))
                            .opacity(showsDays ? 1 : 0).accessibilityHidden(!showsDays)
                    }
                    Text(verbatim: lang.duration(sample.seconds, compact: true))
                        .fixedSize()
                        .accessibilityLabel(lang.duration(sample.seconds))
                    HStack(spacing: 6) {
                        if total.seconds > 0 {
                            Capsule().fill(Color.primary.opacity(0.07))
                                .frame(width: meterWidth, height: 4)
                                .overlay(alignment: .leading) {
                                    if sample.seconds > 0 {
                                        Capsule().fill(app.tint)
                                            .frame(width: max(2, meterWidth * sample.seconds / total.seconds))
                                    }
                                }
                                .accessibilityHidden(true)
                        }
                        Text(verbatim: share(sample.seconds, of: total.seconds))
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 38, alignment: .trailing)
                    }
                    Text(verbatim: lang.number(sample.switches))
                }
                .padding(.top, app == period.apps.first ? 10 : 7)
                .padding(.bottom, app == period.apps.last ? 0 : 7)
            }
        }
        .lineLimit(1).monospacedDigit()
    }

    private func share(_ time: TimeInterval, of total: TimeInterval) -> String {
        guard total > 0 else { return "—" }
        let value = 100 * time / total
        return time > 0 && value < 1 ? "<" + lang.percent(1) : lang.percent(value)
    }
}

extension AppLanguage {
    func clockInterval(_ start: Date, _ end: Date) -> String {
        timeTick(start) + " – " + timeTick(end)
    }

    func timeTick(_ value: Date) -> String {
        value.formatted(Date.VerbatimFormatStyle(
            format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
            locale: locale, timeZone: .current, calendar: .current))
    }
}

private struct TimePlot: View {
    @Environment(\.appLanguage) private var lang
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let period: AppActivityPeriod
    @Binding var selected: Int?
    @Binding var hovered: Int?
    private var height: CGFloat { isWeek ? 117 : 128 }
    private var isWeek: Bool { period.range == .week }

    private var scale: TimeInterval {
        let peak = period.dates.map { period.total(on: $0).seconds }.max() ?? 0
        guard peak > 0 else { return period.range == .hours ? 600 : 3600 }
        let ticks: [TimeInterval] = [30, 60, 120, 300, 600, 1200, 1800, 3600, 7200, 10800, 14400, 21600, 28800, 43200, 57600, 86400]
        return ticks.first(where: { $0 >= peak }) ?? peak
    }

    var body: some View {
        let limit = scale
        GeometryReader { geometry in
            let width = max(0, geometry.size.width - (isWeek ? 0 : 42))
            let stride = width / CGFloat(period.dates.count)
            ZStack(alignment: .topLeading) {
                // The weekly chart labels each bar directly. Keep those labels clear.
                ForEach((isWeek ? 2 : 0)...2, id: \.self) { line in
                    let y = CGFloat(line) * height / 2
                    Path { path in
                        path.move(to: CGPoint(x: 0, y: y))
                        path.addLine(to: CGPoint(x: width, y: y))
                    }
                    .stroke(Color.primary.opacity(0.13), style: StrokeStyle(lineWidth: 0.8, dash: line == 2 ? [] : [3, 3]))
                    if !isWeek {
                        Text(verbatim: line == 2 ? "0" : compact(limit * Double(2 - line) / 2))
                            .frame(width: 39, alignment: .trailing).position(x: width + 22, y: y)
                    }
                }
                if !isWeek {
                    axis
                        .frame(width: width).offset(y: height + 9)
                }
                HStack(spacing: 0) {
                    ForEach(period.dates.indices, id: \.self) { index in
                        column(index, stride: stride, limit: limit)
                    }
                }
                .animation(reduceMotion ? nil : AppMotion.hover, value: selected ?? hovered)
            }
            .font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
        }
        .frame(height: height + 26).padding(.top, isWeek ? 16 : 5)
    }

    private var axis: some View {
        let hours = period.range == .hours
        let steps = hours ? 5 : 4
        return HStack(spacing: 0) {
            ForEach(0...steps, id: \.self) { index in
                if index > 0 { Spacer(minLength: 2) }
                let date = index == steps ? period.end : period.dates[index * period.dates.count / steps]
                let stamp = hours
                    ? lang.timeTick(date)
                    : date.formatted(.dateTime.month(.abbreviated).day().locale(lang.locale))
                Text(verbatim: stamp).lineLimit(1).minimumScaleFactor(0.82)
            }
        }
        .accessibilityHidden(true)
    }

    private func column(_ index: Int, stride: CGFloat, limit: TimeInterval) -> some View {
        let date = period.dates[index]
        let day = period.total(on: date)
        let focus = selected ?? hovered
        let active = focus == index
        let width = min(isWeek ? 22 : 16, stride * 0.68)
        let barHeight = max(2, height * day.seconds / limit)
        let label = period.range == .hours
            ? lang.clockInterval(date, date.addingTimeInterval(Double(AppTimeRange.binMinutes * 60)))
            : date.formatted(.dateTime.month(.abbreviated).day().weekday(.abbreviated).locale(lang.locale))
        return Button {
            selected = selected == index ? nil : index
            hovered = nil
        } label: {
            VStack(spacing: 0) {
                ZStack(alignment: .bottom) {
                    if active {
                        RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.055))
                            .frame(width: min(width + 8, stride), height: height + 3)
                    }
                    VStack(spacing: 0) {
                        if isWeek && day.seconds > 0 {
                            Text(verbatim: compact(day.seconds))
                                .lineLimit(1).minimumScaleFactor(0.8).padding(.bottom, 5)
                        }
                        VStack(spacing: 0) {
                            if day.seconds == 0 {
                                Color.primary.opacity(0.12).frame(height: 2)
                            } else {
                                ForEach(period.apps.reversed(), id: \.self) { app in
                                    app.tint.frame(height: barHeight * period.total(app, on: date).seconds / day.seconds)
                                }
                            }
                        }
                        .frame(width: width)
                        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 2, topTrailingRadius: 2))
                        .opacity(focus == nil || active ? 1 : 0.76)
                    }
                }
                .frame(width: stride, height: height, alignment: .bottom)
                if isWeek {
                    Text(date.formatted(.dateTime.weekday(.abbreviated).locale(lang.locale)))
                        .fontWeight(active ? .medium : .regular).padding(.top, 9)
                }
            }
            .frame(width: stride, height: height + 24, alignment: .top)
            .foregroundStyle(active ? .primary : .secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { hovered = index } else if hovered == index { hovered = nil }
        }
        .accessibilityLabel(label)
        .accessibilityValue(lang.duration(day.seconds) + ", " +
            lang.text(day.switches == 1 ? "%@ switch" : "%@ switches", lang.number(day.switches)))
        .accessibilityAddTraits(selected == index ? .isSelected : [])
    }

    private func compact(_ seconds: TimeInterval) -> String {
        lang.duration(seconds, compact: true)
    }
}
