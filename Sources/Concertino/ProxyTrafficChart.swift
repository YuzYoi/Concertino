import ConcertinoCore
import SwiftUI

struct ProxyTrafficPanel: View {
    @Environment(\.appLanguage) private var lang
    @Environment(\.detailLayout) private var pageLayout
    @ScaledMetric(relativeTo: .callout) private var plotHeight: CGFloat = 122
    let monitor: ProxyTrafficMonitor
    let automatic: Bool

    var body: some View {
        let history = monitor.history.filtered(monitor.route)
        let hasWeek = monitor.saving && !monitor.history.days.isEmpty
        let hasTrace = !monitor.history.samples.isEmpty
        let week = hasWeek && (monitor.weekly || !hasTrace)
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    title.fixedSize()
                    Spacer(minLength: 0)
                    controls(periods: hasTrace && hasWeek)
                }
                VStack(alignment: .leading, spacing: 4) {
                    title
                    controls(periods: hasTrace && hasWeek)
                }
            }.frame(minHeight: 26)
            if week || hasTrace {
                // Give both tabs one footprint. On narrow windows the live
                // plot yields room to its second line of values inside it.
                let extraHeight = 6 * pageLayout.extra
                Group {
                    if week ? history.days.isEmpty : history.samples.isEmpty {
                        Text(lang.text("No readings")).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                    } else if week { ProxyTrafficWeek(days: history.days, extraHeight: extraHeight) }
                    else { ProxyTrafficChart(history: history) }
                }
                .frame(height: plotHeight + extraHeight)
            }
        }
        .font(.callout)
    }

    private var title: some View {
        HStack(spacing: 8) {
            CardIcon(kind: .traffic, color: AppPalette.ocean)
            Text(lang.text("Network traffic")).font(AppTypography.sectionTitle)
                .accessibilityAddTraits(.isHeader)
            if automatic { SummaryLabel(text: lang.text("Automatic"), dot: AppPalette.emerald) }
        }
    }

    private func controls(periods: Bool) -> some View {
        @Bindable var monitor = monitor
        return HStack(spacing: 9) {
            ChartModePicker(selection: $monitor.route, modes: ProxyTrafficHistory.Route.allCases,
                            label: lang.text("Network traffic")) { route in
                lang.text(route == .all ? "All" : route == .proxy ? "Proxy" : "Direct")
            }
            .help(lang.text("All includes traffic whose route could not be identified."))
            if periods {
                Divider().frame(height: 13)
                ChartModePicker(selection: $monitor.weekly, modes: [false, true],
                                label: lang.text("Mihomo traffic")) { weekly in
                    lang.text(weekly ? "7 days" : "5 min")
                }
            }
        }
    }
}

func trafficBytes(_ value: UInt64, in lang: AppLanguage) -> String {
    // ByteCountFormatStyle.binary divides by 1024 but labels GiB as GB.
    let units = ["B", "KiB", "MiB", "GiB", "TiB", "PiB", "EiB"]
    let index = max(0, (63 - value.leadingZeroBitCount) / 10)
    let amount = Double(value) / Double(UInt64(1) << (index * 10))
    return amount.formatted(.number.precision(.fractionLength(0...2)).locale(lang.locale)) + " " + units[index]
}

struct ProfileTrafficDetails: View {
    @Environment(\.appLanguage) private var lang
    let today: ProxyTrafficHistory.ProfileTraffic?
    let week: ProxyTrafficHistory.ProfileTraffic?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(lang.text("Proxied traffic on this Mac")).font(AppTypography.sectionTitle)
            Grid(alignment: .trailing, horizontalSpacing: 18, verticalSpacing: 8) {
                GridRow {
                    Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                    Text(lang.text("Today"))
                    Text(lang.text("Last 7 Days"))
                }.font(.subheadline).foregroundStyle(.secondary)
                row(lang.text("Download"), today?.download, week?.download)
                row(lang.text("Upload"), today?.upload, week?.upload)
                Divider().gridCellUnsizedAxes(.horizontal)
                row(lang.text("Total transferred"), today?.bytes, week?.bytes).fontWeight(.medium)
            }
            .font(.callout).monospacedDigit()
            .frame(minWidth: 306).fixedSize()
            VStack(alignment: .leading, spacing: 4) {
                if [today, week].compactMap({ $0 }).contains(where: { $0.download == nil }) {
                    Text(lang.text("Some earlier records contain only the total."))
                }
                Text(lang.text("Days start at local midnight. Only confirmed proxy traffic is counted here."))
            }
            .font(.subheadline).foregroundStyle(.secondary)
            .frame(width: 306, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
    }

    private func row(_ title: String, _ day: UInt64?, _ week: UInt64?) -> some View {
        GridRow {
            Text(verbatim: title).frame(maxWidth: .infinity, alignment: .leading)
            Text(verbatim: day.map { trafficBytes($0, in: lang) } ?? "—")
            Text(verbatim: week.map { trafficBytes($0, in: lang) } ?? "—")
        }
    }
}

struct ProfileTrafficHeading: View {
    @Environment(\.appLanguage) private var lang
    let value: String

    var body: some View {
        // Keep the unit attached to the reading. A truncated Text can report
        // that it fits, so compare the intrinsic widths of complete labels.
        ViewThatFits(in: .horizontal) {
            inline(24)
            inline(20)
            inline(18)
            inline(16)
            VStack(alignment: .leading, spacing: 2) {
                caption
                amount(18)
            }
        }
        .frame(minHeight: 29, alignment: .bottomLeading)
        .contentShape(Rectangle())
    }

    private func inline(_ size: CGFloat) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            amount(size)
            caption
        }
    }

    private func amount(_ size: CGFloat) -> some View {
        Text(verbatim: value).font(AppTypography.total(size)).monospacedDigit().fixedSize()
    }

    private var caption: some View {
        Text(lang.text("Today")).font(.subheadline).foregroundStyle(.secondary).fixedSize()
    }
}

struct ProfileTrafficTile: View {
    @Environment(\.appLanguage) private var lang
    let monitor: ProxyTrafficMonitor
    let scope: String
    @ViewState private var showingDetails = false

    var body: some View {
        let days = monitor.history.days
        let dates = TokenActivity.lastSevenDays(through: Date())
        let readings = dates.map { days[$0]?.proxyTraffic(for: scope) }
        let values = readings.map { $0?.bytes }
        let week = ProxyTrafficHistory.ProfileTraffic.sum(readings)
        let peak = max(1, values.compactMap { $0 }.max() ?? 0)
        let today = readings.last ?? nil
        let todayText = today.map { trafficBytes($0.bytes, in: lang) }
        let total = week.map { trafficBytes($0.bytes, in: lang) }
        let hint = lang.text("Only uploads and downloads observed through this profile’s proxy nodes. Your provider reports the balance separately.")
        VStack(alignment: .leading, spacing: 6) {
            Button { showingDetails.toggle() } label: {
                ProfileTrafficHeading(value: todayText ?? "—")
            }
            .buttonStyle(.plain)
            .accessibilityLabel(lang.text("Proxied traffic on this Mac"))
            .accessibilityValue(lang.text("Today") + " " + (todayText ?? lang.text("No readings")))
            .help(hint)
            .popover(isPresented: $showingDetails) {
                ProfileTrafficDetails(today: today, week: week)
            }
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
                ViewThatFits(in: .horizontal) {
                    Text(lang.text("Last 7 Days")).fixedSize()
                    Text(lang.text("7 days")).fixedSize()
                }
                Text(verbatim: total ?? "—").monospacedDigit().fixedSize()
            }
            .font(.subheadline).foregroundStyle(.secondary)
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
    let extraHeight: CGFloat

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
                TransferReading(direction: .download, value: volume.map { trafficBytes($0.download, in: lang) })
                TransferReading(direction: .upload, value: volume.map { trafficBytes($0.upload, in: lang) })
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
                          height: 60 + extraHeight, today: today, active: selected == date, dimmed: selected != nil && selected != date)
                .frame(maxWidth: 54 + extraHeight / 4)
            Text(today ? lang.text("Today") : date.formatted(.dateTime.weekday(.abbreviated).locale(lang.locale)))
                .font(.caption).foregroundStyle(selected == date ? .primary : .secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 100 + extraHeight, alignment: .bottom)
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
        let ceiling = history.ceiling
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                GeometryReader { proxy in
                    Canvas { context, size in
                        draw(in: &context, size: size, ceiling: ceiling, selected: selected)
                    }
                    .overlay(alignment: .topLeading) {
                        if let selected {
                            HStack(spacing: 10) {
                                Text(verbatim: clock(selected.date)).foregroundStyle(.secondary)
                                TransferSpeed(direction: .download, value: selected.download)
                                TransferSpeed(direction: .upload, value: selected.upload)
                            }
                            .font(.caption).monospacedDigit().fixedSize()
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9))
                            .visualEffect { content, geometry in
                                let x = 3 + max(0, proxy.size.width - 6) * history.position(of: selected.date)
                                let width = geometry.size.width
                                return content.offset(x: min(max(0, x - width / 2), max(0, proxy.size.width - width)), y: -5)
                            }
                            .allowsHitTesting(false)
                        }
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
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 0) {
                    speed.fixedSize()
                    Spacer(minLength: 20)
                    accumulated.fixedSize()
                }
                VStack(alignment: .leading, spacing: 7) {
                    speed
                    accumulated
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .font(.callout)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(lang.text("Mihomo traffic"))
    }

    private var speed: some View {
        HStack(spacing: 12) {
            Text(lang.text("Live speed")).foregroundStyle(.secondary)
            TransferSpeed(direction: .download, value: history.live?.download)
            TransferSpeed(direction: .upload, value: history.live?.upload)
        }
        .accessibilityElement(children: .combine)
    }

    private var accumulated: some View {
        let recent = history.recentVolume
        return HStack(spacing: 12) {
            Text(lang.text(recent == nil ? "Since Mihomo started" : "Last 5 minutes")).foregroundStyle(.secondary)
            TransferReading(direction: .download, value: (recent?.download ?? history.totals?.download).map { trafficBytes($0, in: lang) })
            TransferReading(direction: .upload, value: (recent?.upload ?? history.totals?.upload).map { trafficBytes($0, in: lang) })
        }
        .accessibilityElement(children: .combine)
        .help(lang.text(recent == nil ? "Totals reset when Mihomo restarts or its counters are cleared."
                                      : "All includes traffic whose route could not be identified."))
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
