import SwiftUI
import ConcertinoCore

struct VPSRouteDiagram: View {
    @Environment(\.appLanguage) private var lang
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var playback = RoutePlayback()
    let server: VPSEndpoint
    let routes: [VPSRouteReading]?
    let loss: Double?
    let flow: VPSTransferFlow?

    private struct Inlet: Identifiable {
        let id: String
        let title: String
        let port: String?
        let detail: String
    }

    private var inlets: [Inlet] {
        guard let routes, !routes.isEmpty else {
            let title = routes == nil ? "…" : "SSH"
            let port = routes == nil ? nil : server.port.map(String.init)
            return [Inlet(id: "", title: title, port: port, detail: server.id)]
        }
        return routes.map { route in
            let detail = [
                route.name + " · " + String(route.port),
                lang.text("Download") + "  " + vpsRate(route.downloads, lang: lang),
                lang.text("Upload") + "  " + vpsRate(route.uploads, lang: lang)
            ].joined(separator: "\n")
            return Inlet(id: route.name, title: route.kind, port: String(route.port), detail: detail)
        }
    }

    var body: some View {
        let branches = inlets
        let target = server.testTarget
        let macDetail = lang.text("Concertino runs the tests on this Mac.") + "\n" + lang.text("Ping loss") + "  " + (loss.map(lang.percent) ?? "–")
        GeometryReader { geo in
            let graph = RouteLayout(size: geo.size, count: branches.count)
            TimelineView(.animation(minimumInterval: 1.0 / 60, paused: flow == nil || reduceMotion)) { clock in
                let active = flow.flatMap { event in branches.firstIndex { $0.id == (event.route ?? "") } }
                let phase = active == nil || reduceMotion ? nil : playback.phase(at: clock.date)
                let dash = reduceMotion ? 0 : playback.dashOffset(at: clock.date)
                ZStack(alignment: .topLeading) {
                    ForEach(Array(branches.enumerated()), id: \.element.id) { index, _ in
                        let path = graph.tunnel(index)
                        connection(path, active: active == index, dash: dash)
                    }
                    connection(graph.https, active: active != nil, dash: dash)
                    if let phase, (0...1).contains(phase), let active {
                        let point = graph.point(at: phase, branch: active)
                        Image(systemName: "music.note").font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(.primary).position(x: point.x, y: point.y - 2.5)
                            .accessibilityHidden(true).allowsHitTesting(false)
                    } else if reduceMotion, active != nil, let flow {
                        Image(systemName: flow.direction == .upload ? "chevron.right" : "chevron.left")
                            .font(.system(size: 7, weight: .bold)).padding(2).background(Surface.paper)
                            .position(x: (graph.vps.x + graph.target.x) / 2, y: graph.vps.y)
                            .accessibilityHidden(true).allowsHitTesting(false)
                    }
                    ForEach(Array(branches.enumerated()), id: \.element.id) { index, branch in
                        let point = graph.inlet(index)
                        RouteControl(title: [branch.title, branch.port].compactMap { $0 }.joined(separator: " · "), detail: branch.detail) {
                            HStack(spacing: 4) {
                                Text(verbatim: branch.title).fontWeight(.medium)
                                if let port = branch.port {
                                    Text(verbatim: port).font(.system(size: 9, design: .monospaced)).foregroundStyle(.secondary)
                                }
                            }
                            .font(.system(size: 10)).lineLimit(1).padding(.horizontal, 6).frame(minHeight: 20)
                            .background(Surface.paper, in: Capsule())
                            .overlay { Capsule().strokeBorder(active == index ? Color.primary : Surface.rule, lineWidth: 1) }
                        }
                        .scaleEffect(playback.scale(at: RouteLayout.branchFraction, phase: active == index ? phase : nil))
                        .position(point)
                    }
                    RouteControl(title: "HTTPS", detail: lang.text("Transfers pass through the VPS to %@.", target.address)) {
                        Text(verbatim: "HTTPS").font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary)
                            .frame(minWidth: 32, minHeight: 18)
                    }
                    .position(x: (graph.vps.x + graph.target.x) / 2, y: graph.vps.y - 10)
                    device("Concertino", detail: macDetail, center: graph.mac, width: graph.labelWidth,
                           scale: playback.scale(at: 0, phase: phase)) {
                        if let computer = Self.computer {
                            Image(nsImage: computer).resizable().interpolation(.high).scaledToFit().frame(width: 25, height: 23)
                        } else {
                            Image(systemName: "laptopcomputer").foregroundStyle(.indigo)
                        }
                    }
                    device("VPS", detail: lang.text("Relay") + " · " + server.name + "\n" + server.id,
                           center: graph.vps, width: graph.labelWidth, scale: playback.scale(at: RouteLayout.relayFraction, phase: phase)) {
                        Image(systemName: "server.rack").font(.system(size: 17, weight: .medium)).foregroundStyle(.teal)
                    }
                    device(target == .standard ? "Cloudflare" : target.host, detail: lang.text("Test target") + "\n" + target.address,
                           center: graph.target, width: graph.labelWidth, scale: playback.scale(at: 1, phase: phase)) {
                        if target == .standard, let logo = SiteIcons.images["cloudflare"] {
                            Image(nsImage: logo).resizable().interpolation(.high).scaledToFit()
                                .frame(width: 19, height: 19).clipShape(RoundedRectangle(cornerRadius: 4))
                        } else {
                            Image(systemName: "network").font(.system(size: 17)).foregroundStyle(.orange)
                        }
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            }
        }
        .frame(height: max(65, CGFloat(branches.count - 1) * RouteLayout.pitch + 33))
        .onChange(of: flow, initial: true) { _, next in playback.switchTo(next, at: Date()) }
    }

    private static let computer = NSImage(named: NSImage.computerName)

    private func connection(_ path: Path, active: Bool, dash: CGFloat) -> some View {
        path.stroke(active ? Color.primary : Color.secondary.opacity(0.42),
                    style: StrokeStyle(lineWidth: active ? 1.15 : 1, lineCap: .round,
                                       dash: active ? [3, 4] : [], dashPhase: dash))
            .allowsHitTesting(false).accessibilityHidden(true)
    }

    private func device<Icon: View>(_ title: String, detail: String, center: CGPoint, width: CGFloat,
                                    scale: CGFloat, @ViewBuilder icon: @escaping () -> Icon) -> some View {
        RouteControl(title: title, detail: detail) {
            VStack(spacing: 3) {
                icon().frame(width: 30, height: 28)
                    .background(Surface.paper, in: RoundedRectangle(cornerRadius: 7))
                    .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(Surface.rule) }
                    .scaleEffect(scale)
                Text(verbatim: title).font(.caption.weight(.medium)).lineLimit(1).truncationMode(.middle)
                    .frame(width: width, height: 13)
            }
        }
        // The edge meets the center of the icon; the caption sits below it.
        .position(x: center.x, y: center.y + 8)
    }
}

private struct RouteLayout {
    static let branchFraction = 0.34
    static let relayFraction = 0.67
    static let pitch: CGFloat = 34
    let size: CGSize
    let count: Int

    var labelWidth: CGFloat { min(88, size.width * 0.192) }
    private var span: CGFloat { size.width - labelWidth }
    private var midY: CGFloat { (size.height - 9) / 2 }
    private func x(_ fraction: CGFloat) -> CGFloat { labelWidth / 2 + span * fraction }
    var mac: CGPoint { CGPoint(x: x(0), y: midY) }
    var vps: CGPoint { CGPoint(x: x(Self.relayFraction), y: midY) }
    var target: CGPoint { CGPoint(x: x(1), y: midY) }

    func inlet(_ index: Int) -> CGPoint {
        let offset = (CGFloat(index) - CGFloat(count - 1) / 2) * Self.pitch
        return CGPoint(x: x(Self.branchFraction), y: midY + offset)
    }

    func tunnel(_ branch: Int) -> Path {
        let middle = inlet(branch)
        var path = Path()
        path.move(to: mac)
        curve(&path, from: mac, to: middle)
        curve(&path, from: middle, to: vps)
        return path
    }

    var https: Path {
        var path = Path()
        path.move(to: vps)
        path.addLine(to: target)
        return path
    }

    private func curve(_ path: inout Path, from start: CGPoint, to end: CGPoint) {
        let third = (end.x - start.x) / 3
        path.addCurve(to: end, control1: CGPoint(x: start.x + third, y: start.y),
                      control2: CGPoint(x: end.x - third, y: end.y))
    }

    func point(at fraction: CGFloat, branch: Int) -> CGPoint {
        if fraction >= Self.relayFraction { return CGPoint(x: x(fraction), y: midY) }
        let middle = inlet(branch)
        let (start, end) = fraction < Self.branchFraction ? (mac, middle) : (middle, vps)
        let t = (x(fraction) - start.x) / max(1, end.x - start.x)
        let smooth = t * t * (3 - 2 * t)
        return CGPoint(x: x(fraction), y: start.y + (end.y - start.y) * smooth)
    }
}

// The note represents transfer direction. Its pace is independent of measured throughput.
private final class RoutePlayback: ObservableObject {
    private let travel = 3.6
    private let pulse = 0.32
    @Published private var flow: VPSTransferFlow?
    private var start = Date()
    private var origin = 0.0
    private var dashOrigin = 0.0

    func dashOffset(at now: Date) -> CGFloat {
        guard let flow else { return 0 }
        let distance = max(0, now.timeIntervalSince(start)) * 17
        return (dashOrigin + (flow.direction == .upload ? -distance : distance)).truncatingRemainder(dividingBy: 7)
    }

    func switchTo(_ next: VPSTransferFlow?, at now: Date) {
        guard next != flow else { return }
        let position = min(1, max(0, phase(at: now)))
        dashOrigin = dashOffset(at: now)
        if let previous = flow, let next, previous.route == next.route || position >= RouteLayout.relayFraction {
            origin = position
        } else {
            origin = next?.direction == .download ? 1 : 0
        }
        start = now
        flow = next
    }

    func phase(at now: Date) -> Double {
        guard let flow else { return 0 }
        let forward = flow.direction == .upload
        let elapsed = max(0, now.timeIntervalSince(start))
        let ramp = 0.18
        let movingTime = elapsed < ramp ? elapsed * elapsed / (2 * ramp) : elapsed - ramp / 2
        let distance = (forward ? origin : 1 - origin) + movingTime / travel
        let phase = distance.truncatingRemainder(dividingBy: 1 + pulse / travel)
        return forward ? phase : 1 - phase
    }

    func scale(at vertex: Double, phase: Double?) -> CGFloat {
        guard let flow, let phase else { return 1 }
        let forward = flow.direction == .upload
        guard vertex != (forward ? 0 : 1) else { return 1 }
        let t = (phase - vertex) * (forward ? 1 : -1) * travel / pulse
        guard (0...1).contains(t) else { return 1 }
        let lift = sin(.pi * t)
        return 1 + 0.065 * lift * lift
    }
}

private struct RouteControl<Label: View>: View {
    let title: String
    let detail: String
    @ViewBuilder let label: () -> Label
    @ViewState private var showing = false

    var body: some View {
        Button { showing.toggle() } label: { label().contentShape(Rectangle()) }
            .buttonStyle(.plain).accessibilityLabel(title).accessibilityHint(detail)
            .popover(isPresented: $showing) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: title).fontWeight(.semibold)
                    Text(verbatim: detail).foregroundStyle(.secondary).textSelection(.enabled)
                }.font(.callout).padding(12).frame(idealWidth: 190, maxWidth: 245, alignment: .leading)
            }
    }
}
