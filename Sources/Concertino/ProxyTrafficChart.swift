import ConcertinoCore
import SwiftUI

/// Shares the visible Proxy page's connections poll. Never retain a connection,
/// hostname or app identifier for the chart.
struct ProxyTrafficHistory {
    struct Sample {
        let uptime: TimeInterval
        let date: Date
        let rate: VPSByteRate
    }

    static let duration: TimeInterval = 60
    private(set) var totals: VPSApplicationSnapshot.Totals?
    private(set) var samples: [Sample] = []

    mutating func record(_ next: VPSApplicationSnapshot.Totals?) {
        defer { totals = next }
        guard let next, let previous = totals else {
            samples.removeAll()
            return
        }
        let elapsed = next.uptime - previous.uptime
        // Uptime can stop during sleep. Check wall time too, but never use it
        // as the denominator. A reset in either counter starts a new series.
        guard (0.5...8).contains(elapsed),
              abs(next.date.timeIntervalSince(previous.date) - elapsed) <= 1,
              next.upload >= previous.upload, next.download >= previous.download else {
            samples.removeAll()
            return
        }
        var rate = VPSByteRate()
        rate.upload = Double(next.upload - previous.upload) / elapsed
        rate.download = Double(next.download - previous.download) / elapsed
        samples.removeAll { next.uptime - $0.uptime > Self.duration }
        samples.append(Sample(uptime: next.uptime, date: next.date, rate: rate))
    }

    var ceiling: Double {
        let peak = samples.reduce(0.0) { max($0, $1.rate.download, $1.rate.upload) }
        guard peak > 0 else { return 1_000 }
        let step = pow(10.0, floor(log10(peak))) / 2
        return ceil(peak / step) * step
    }

    func position(of sample: Sample) -> Double {
        guard let latest = samples.last else { return 1 }
        return 1 - (latest.uptime - sample.uptime) / Self.duration
    }

    func nearest(to fraction: Double) -> Sample? {
        guard let first = samples.first, fraction >= position(of: first), fraction <= 1 else { return nil }
        return samples.min { abs(position(of: $0) - fraction) < abs(position(of: $1) - fraction) }
    }
}

struct ProxyTrafficChart: View {
    @Environment(\.appLanguage) private var lang
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate
    @ViewState private var hover: TimeInterval?
    let history: ProxyTrafficHistory

    var body: some View {
        let selected = hover.flatMap { time in history.samples.first { $0.uptime == time } }
        let rate = (selected ?? history.samples.last)?.rate
        let ceiling = history.ceiling
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
            GridRow {
                Text(selected?.date.formatted(.dateTime.hour().minute().second().locale(lang.locale))
                     ?? lang.text("Last 60 seconds"))
                    .foregroundStyle(.secondary).monospacedDigit()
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
                        var target: TimeInterval?
                        if case .active(let point) = phase, proxy.size.width > 6 {
                            let fraction = min(1, max(0, (point.x - 3) / (proxy.size.width - 6)))
                            target = history.nearest(to: fraction)?.uptime
                        }
                        if hover != target { hover = target }
                    }
                }
                .padding(.vertical, 6)
                VStack(alignment: .trailing, spacing: 0) {
                    Text(verbatim: VPSByteRate.formatted(ceiling, locale: lang.locale))
                    Spacer()
                    Text(verbatim: "0")
                }
                .font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                .frame(width: 68, alignment: .trailing)
                .accessibilityHidden(true)
            }
            .frame(height: 84)
            if let totals = history.totals {
                GridRow {
                    Text(lang.text("Since Mihomo started")).foregroundStyle(.secondary)
                    TransferReading(direction: .download, value: bytes(totals.download))
                    TransferReading(direction: .upload, value: bytes(totals.upload))
                }
                .accessibilityElement(children: .combine)
                .help(lang.text("Totals reset when Mihomo restarts or its counters are cleared."))
            }
        }
        .font(.callout)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(lang.text("Mihomo traffic"))
    }

    private func bytes(_ value: UInt64) -> String {
        Int64(clamping: value).formatted(.byteCount(style: .binary, spellsOutZero: false).locale(lang.locale))
    }

    private func draw(in context: inout GraphicsContext, size: CGSize, ceiling: Double,
                      selected: ProxyTrafficHistory.Sample?) {
        let width = max(0, size.width - 6)
        func x(_ sample: ProxyTrafficHistory.Sample) -> CGFloat { 3 + width * history.position(of: sample) }
        func rule(_ start: CGPoint, _ end: CGPoint, opacity: Double, dash: [CGFloat] = []) {
            var path = Path()
            path.move(to: start)
            path.addLine(to: end)
            context.stroke(path, with: .color(.primary.opacity(opacity)), style: StrokeStyle(lineWidth: 0.7, dash: dash))
        }
        for y in [0, size.height / 2, size.height] {
            rule(.init(x: 0, y: y), .init(x: size.width, y: y), opacity: 0.13, dash: y == size.height ? [] : [3, 4])
        }
        guard let first = history.samples.first, let latest = history.samples.last else { return }
        if let selected {
            rule(.init(x: x(selected), y: 0), .init(x: x(selected), y: size.height), opacity: 0.35)
        }
        for direction in [VPSTransferFlow.Direction.download, .upload] {
            let color = TransferColor.color(direction: direction, dark: scheme == .dark)
            func point(_ sample: ProxyTrafficHistory.Sample) -> CGPoint {
                let bytes = direction == .download ? sample.rate.download : sample.rate.upload
                return CGPoint(x: x(sample), y: size.height * (1 - bytes / ceiling))
            }
            var line = Path()
            var prior = point(first)
            line.move(to: prior)
            for sample in history.samples.dropFirst() {
                let next = point(sample)
                // Horizontal tangents keep the curve between measured values.
                let mid = (prior.x + next.x) / 2
                line.addCurve(to: next, control1: CGPoint(x: mid, y: prior.y), control2: CGPoint(x: mid, y: next.y))
                prior = next
            }
            var area = line
            area.addLine(to: CGPoint(x: x(latest), y: size.height))
            area.addLine(to: CGPoint(x: x(first), y: size.height))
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
