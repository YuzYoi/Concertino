import ConcertinoCore
import SwiftUI

struct ProxyTrafficPanel: View {
    @Environment(\.appLanguage) private var lang
    let monitor: ProxyTrafficMonitor
    let showsTraffic: Bool
    let automatic: Bool

    var body: some View {
        let history = monitor.history
        let hasWeek = showsTraffic && monitor.saving && !history.days.isEmpty
        let hasTrace = showsTraffic && !history.samples.isEmpty
        let week = hasWeek && (monitor.weekly || !hasTrace)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                CardIcon(kind: .rhythm, color: AppPalette.ocean)
                Text(lang.text("Network diagnostics")).font(AppTypography.sectionTitle)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if automatic { SummaryLabel(text: lang.text("Automatic"), dot: AppPalette.emerald) }
                if hasTrace && hasWeek {
                    SettingsModePicker(selection: Binding(get: { monitor.weekly }, set: { monitor.weekly = $0 }),
                        modes: [false, true], label: lang.text("Mihomo traffic"), symbol: nil) {
                            lang.text($0 ? "7 days" : "5 min")
                        }
                        .font(.callout).controlSize(.mini).frame(width: 126)
                }
            }.frame(minHeight: 22)
            if week {
                ProxyTrafficWeek(days: history.days)
            } else if hasTrace {
                ProxyTrafficChart(history: history)
            }
        }
        .font(.callout)
    }
}

func trafficBytes(_ value: UInt64, in lang: AppLanguage) -> String {
    Int64(clamping: value).formatted(.byteCount(style: .binary, spellsOutZero: false).locale(lang.locale))
}

private struct TrafficValues: View {
    @Environment(\.appLanguage) private var lang
    let title: String
    let volume: ProxyTrafficHistory.Volume?

    var body: some View {
        GridRow {
            Text(verbatim: title).foregroundStyle(.secondary).monospacedDigit()
                .frame(maxWidth: .infinity, alignment: .leading)
            TransferReading(direction: .download, value: volume.map { trafficBytes($0.download, in: lang) })
            TransferReading(direction: .upload, value: volume.map { trafficBytes($0.upload, in: lang) })
        }
        .accessibilityElement(children: .combine)
    }
}

private func trafficTotal(_ values: [UInt64?]) -> UInt64? {
    let readings = values.compactMap { $0 }
    return readings.isEmpty ? nil : readings.reduce(0) { $0 + min(.max - $0, $1) }
}

struct ProfileTrafficTile: View {
    @Environment(\.appLanguage) private var lang
    let monitor: ProxyTrafficMonitor
    let scope: String

    var body: some View {
        let days = monitor.history.days
        let dates = TokenActivity.lastSevenDays(through: Date())
        let values = dates.map { days[$0]?.profiles?[scope] }
        let peak = max(1, values.compactMap { $0 }.max() ?? 0)
        let today = values[6].map { trafficBytes($0, in: lang) }
        let total = trafficTotal(values).map { trafficBytes($0, in: lang) }
        let hint = lang.text("Uploads and downloads recorded on this Mac for this profile. Your provider reports the balance separately.")
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(verbatim: today ?? "—").font(AppTypography.total(24)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.65)
                Text(lang.text("Today")).font(.subheadline).foregroundStyle(.secondary).fixedSize()
            }
            .accessibilityElement(children: .ignore).accessibilityLabel(lang.text("Today"))
            .accessibilityValue(today ?? lang.text("No readings"))
            HStack(alignment: .bottom, spacing: 5) {
                ForEach(values.indices, id: \.self) { i in
                    DailyUsageBar(fraction: CGFloat(values[i] ?? 0) / CGFloat(peak), tint: AppPalette.cobalt,
                                  height: 30, width: 11, today: i == values.count - 1)
                        .frame(height: 30, alignment: .bottom)
                        .contentShape(Rectangle())
                        .help(dates[i].formatted(.dateTime.month().day().locale(lang.locale)) + " · " +
                            (values[i].map { trafficBytes($0, in: lang) } ?? lang.text("No readings")))
                }
            }
            .accessibilityHidden(true)
            HStack(alignment: .lastTextBaseline, spacing: 4) {
                Text(lang.text("Last 7 Days"))
                Text(verbatim: total ?? "—").monospacedDigit()
            }
            .font(.subheadline).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.75)
            .accessibilityElement(children: .ignore).accessibilityLabel(lang.text("Last 7 Days"))
            .accessibilityValue(total ?? lang.text("No readings"))
        }
        .help(hint).accessibilityElement(children: .contain).accessibilityHint(hint)
    }
}

struct ProxyTrafficWeek: View {
    @Environment(\.appLanguage) private var lang
    @ViewState private var selected: Date?
    let days: [Date: ProxyTrafficHistory.Volume]

    var body: some View {
        let dates = TokenActivity.lastSevenDays(through: Date())
        let active = selected.flatMap { dates.contains($0) ? $0 : nil }
        let amounts = dates.compactMap { days[$0] }
        let total = amounts.reduce(into: ProxyTrafficHistory.Volume()) { $0.add($1) }
        let peak = max(1, amounts.map(\.bytes).max() ?? 0)
        let volume = active == nil ? total : active.flatMap { days[$0] }
        let title = active?.formatted(.dateTime.month(.abbreviated).day().locale(lang.locale)) ?? lang.text("Last 7 Days")
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 10) {
                Text(verbatim: title).foregroundStyle(.secondary)
                Text(verbatim: volume.map { trafficBytes($0.bytes, in: lang) } ?? "—").fontWeight(.medium)
                Spacer(minLength: 0)
                Label(volume.map { trafficBytes($0.download, in: lang) } ?? "—", systemImage: "arrow.down")
                Label(volume.map { trafficBytes($0.upload, in: lang) } ?? "—", systemImage: "arrow.up")
            }
            .lineLimit(1).monospacedDigit().minimumScaleFactor(0.8)
            .help(lang.text("Traffic recorded across profiles on this Mac, including today. A dash means no readings."))
            HStack(alignment: .bottom, spacing: 6) {
                ForEach(dates, id: \.self) { date in
                    column(date: date, peak: peak, today: date == dates.last)
                }
            }
        }
        .font(.callout)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(lang.text("Mihomo traffic"))
    }

    private func column(date: Date, peak: UInt64, today: Bool) -> some View {
        let volume = days[date]
        let detail = volume.map {
            lang.text("Download") + " " + trafficBytes($0.download, in: lang) + ", " +
            lang.text("Upload") + " " + trafficBytes($0.upload, in: lang)
        } ?? lang.text("No readings")
        return VStack(spacing: 5) {
            Text(verbatim: volume.map { trafficBytes($0.bytes, in: lang) } ?? "—")
                .font(.subheadline).monospacedDigit().lineLimit(1).minimumScaleFactor(0.74)
                .foregroundStyle(today || selected == date ? .primary : .secondary)
            DailyUsageBar(fraction: CGFloat(volume?.bytes ?? 0) / CGFloat(peak), tint: AppPalette.cobalt,
                          height: 60, today: today, active: selected == date, dimmed: selected != nil && selected != date)
                .frame(maxWidth: 54)
            Text(today ? lang.text("Today") : date.formatted(.dateTime.weekday(.abbreviated).locale(lang.locale)))
                .font(.caption).foregroundStyle(selected == date ? .primary : .secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 100, alignment: .bottom)
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { selected = date } else if selected == date { selected = nil }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(date.formatted(.dateTime.month().day().locale(lang.locale)))
        .accessibilityValue(detail)
    }
}

struct ProxyTrafficChart: View {
    @Environment(\.appLanguage) private var lang
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate
    @ViewState private var hover: Double?
    let history: ProxyTrafficHistory

    private func clock(_ time: Date) -> String {
        time.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute().second().locale(lang.locale))
    }

    var body: some View {
        let selected = hover.flatMap(history.nearest)
        let rate = hover == nil ? history.live : selected?.rate
        let ceiling = history.ceiling
        let range = history.bounds.map { clock($0.lowerBound) + " – " + clock($0.upperBound) }
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 7) {
            GridRow {
                Text(verbatim: selected.map { clock($0.date) } ?? range ?? lang.text("Live"))
                    .foregroundStyle(.secondary).monospacedDigit().lineLimit(1).minimumScaleFactor(0.84)
                    .frame(maxWidth: .infinity, alignment: .leading)
                TransferSpeed(direction: .download, value: rate?.download)
                TransferSpeed(direction: .upload, value: rate?.upload)
            }
            HStack(spacing: 8) {
                GeometryReader { proxy in
                    Canvas { context, size in
                        draw(in: &context, size: size, ceiling: ceiling, selected: selected)
                    }
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        if case .active(let point) = phase, proxy.size.width > 6 {
                            hover = min(1, max(0, (point.x - 3) / (proxy.size.width - 6)))
                        } else { hover = nil }
                    }
                }
                .padding(.vertical, 6)
                VStack(alignment: .trailing, spacing: 0) {
                    Text(verbatim: VPSByteRate.formatted(ceiling, locale: lang.locale))
                    Spacer()
                    Text(verbatim: "0")
                }
                .font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                .frame(width: 65, alignment: .trailing)
                .accessibilityHidden(true)
            }.frame(height: 86)
            TrafficValues(title: lang.text("Since Mihomo started"),
                          volume: history.totals.map { .init(download: $0.download, upload: $0.upload) })
                .help(lang.text("Totals reset when Mihomo restarts or its counters are cleared."))
        }
        .font(.callout)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(lang.text("Mihomo traffic"))
    }

    private func draw(in context: inout GraphicsContext, size: CGSize, ceiling: Double,
                      selected: ProxyTrafficHistory.Sample?) {
        let width = max(0, size.width - 6)
        func x(_ date: Date) -> CGFloat { 3 + width * history.position(of: date) }
        func rule(_ start: CGPoint, _ end: CGPoint, opacity: Double, dash: [CGFloat] = []) {
            var path = Path()
            path.move(to: start)
            path.addLine(to: end)
            context.stroke(path, with: .color(.primary.opacity(opacity)), style: StrokeStyle(lineWidth: 0.7, dash: dash))
        }
        for y in [0, size.height / 2, size.height] {
            rule(.init(x: 0, y: y), .init(x: size.width, y: y), opacity: 0.13, dash: y == size.height ? [] : [3, 4])
        }
        guard let latest = history.samples.last else { return }
        if let selected {
            rule(.init(x: x(selected.date), y: 0), .init(x: x(selected.date), y: size.height), opacity: 0.35)
        }
        for direction in [VPSTransferFlow.Direction.download, .upload] {
            let color = TransferColor.color(direction: direction, dark: scheme == .dark)
            func point(_ sample: ProxyTrafficHistory.Sample) -> CGPoint {
                let bytes = direction == .download ? sample.download : sample.upload
                return CGPoint(x: x(sample.date), y: size.height * (1 - bytes / ceiling))
            }
            var line = Path(), area = Path()
            var prior: CGPoint?
            var previous: Date?
            for sample in history.samples {
                let next = point(sample)
                if let prior, previous == sample.start {
                    let mid = (prior.x + next.x) / 2
                    let c1 = CGPoint(x: mid, y: prior.y), c2 = CGPoint(x: mid, y: next.y)
                    line.addCurve(to: next, control1: c1, control2: c2)
                    area.addCurve(to: next, control1: c1, control2: c2)
                } else {
                    if let prior { area.addLine(to: CGPoint(x: prior.x, y: size.height)); area.closeSubpath() }
                    let first = CGPoint(x: x(sample.start), y: next.y)
                    line.move(to: first)
                    line.addLine(to: next)
                    area.move(to: CGPoint(x: first.x, y: size.height))
                    area.addLine(to: first)
                    area.addLine(to: next)
                }
                prior = next
                previous = sample.date
            }
            area.addLine(to: CGPoint(x: x(latest.date), y: size.height))
            area.closeSubpath()
            context.fill(area, with: .linearGradient(Gradient(colors: [color.opacity(0.18), color.opacity(0.01)]),
                                                      startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            let dash: [CGFloat] = differentiate && direction == .upload ? [4, 4] : []
            context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 1.6, lineCap: .round, dash: dash))
            let dot = point(selected ?? latest)
            context.fill(Path(ellipseIn: CGRect(x: dot.x - 3, y: dot.y - 3, width: 6, height: 6)), with: .color(color))
        }
    }
}
