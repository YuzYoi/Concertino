import SwiftUI
import ConcertinoCore

struct VPSRouteDiagram: View {
    @Environment(\.appLanguage) private var lang
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var flowStarted = Date()
    let server: VPSEndpoint
    let routes: [VPSRouteReading]?
    let loss: Double?
    let flow: VPSTransferFlow?

    private var connections: [RouteLink] {
        guard let routes, !routes.isEmpty else {
            return [RouteLink(id: "", title: routes == nil ? "…" : "SSH", detail: server.id)]
        }
        return routes.map { route in
            RouteLink(id: route.name, title: route.kind, detail: [
                route.name + " · " + String(route.port),
                lang.text("Download") + "  " + vpsRate(route.downloads, lang: lang),
                lang.text("Upload") + "  " + vpsRate(route.uploads, lang: lang)
            ].joined(separator: "\n"))
        }
    }

    var body: some View {
        let links = connections
        let target = server.testTarget
        let https = RouteLink(id: "https", title: "HTTPS", detail: lang.text("Transfers pass through the VPS to %@.", target.address))
        let macDetail = lang.text("Concertino runs the tests on this Mac.") + "\n" + lang.text("Ping loss") + "  " + (loss.map(lang.percent) ?? "–")
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: flow == nil || reduceMotion)) { clock in
            let motion = RoutePlayback(direction: flow?.direction, elapsed: clock.date.timeIntervalSince(flowStarted), reduceMotion: reduceMotion)
            HStack(spacing: 0) {
                node("Mac", subtitle: "Concertino", detail: macDetail, scale: motion.scale(at: .mac)) {
                    if let computer = Self.computer {
                        Image(nsImage: computer).resizable().interpolation(.high).scaledToFit()
                    } else {
                        Image(systemName: "laptopcomputer").foregroundStyle(.indigo.gradient)
                    }
                }
                RouteConnections(links: links, activeID: flow.map { $0.route ?? "" }, leg: .tunnel, motion: motion)
                node("VPS", subtitle: lang.text("Relay"), detail: server.name + "\n" + server.id, scale: motion.scale(at: .vps)) {
                    Image(systemName: "server.rack").resizable().scaledToFit()
                        .symbolRenderingMode(.palette).foregroundStyle(.teal, .indigo)
                }
                RouteConnections(links: [https], activeID: flow.map { _ in "https" }, leg: .https, motion: motion)
                node(target == .standard ? "Cloudflare" : target.host, subtitle: lang.text("Test target"),
                     detail: target.address + "\n4 MiB · HTTPS", scale: motion.scale(at: .target)) {
                    if target == .standard, let logo = SiteIcons.images["cloudflare"] {
                        Image(nsImage: logo).resizable().interpolation(.high).scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    } else {
                        Image(systemName: "network").resizable().scaledToFit().foregroundStyle(.orange.gradient)
                    }
                }
            }
        }
        .frame(height: max(74, CGFloat(links.count) * 24 + 18))
        .onChange(of: flow, initial: true) { _, _ in flowStarted = Date() }
    }

    private static let computer = NSImage(named: NSImage.computerName)

    private func node<Icon: View>(_ title: String, subtitle: String, detail: String, scale: CGFloat,
                                  @ViewBuilder icon: @escaping () -> Icon) -> some View {
        RouteControl(title: title, detail: detail) {
            VStack(spacing: 2) {
                icon().frame(width: 30, height: 22).accessibilityHidden(true)
                Text(verbatim: title).font(.caption.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                Text(verbatim: subtitle).font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(.horizontal, 7).padding(.vertical, 5)
            .frame(minWidth: 48, maxWidth: 92)
            .background(Surface.paper, in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Surface.rule) }
            .scaleEffect(scale)
        }.fixedSize().zIndex(1)
    }
}

// A single note traverses both links. The node response shares its arrival time
// so successive probes and direction changes cannot leave separate timers running.
private struct RoutePlayback {
    enum Node { case mac, vps, target }
    enum Leg { case tunnel, https }
    let direction: VPSTransferFlow.Direction?
    let elapsed: TimeInterval
    let reduceMotion: Bool

    private let travel = 0.36
    private let handoff = 0.09
    private let pulse = 0.21

    private var phase: TimeInterval {
        max(0, elapsed).truncatingRemainder(dividingBy: 2 * travel + handoff + pulse)
    }

    var dashPhase: CGFloat {
        guard !reduceMotion, let direction else { return 0 }
        let offset = (max(0, elapsed) * 20).truncatingRemainder(dividingBy: 6)
        return direction == .upload ? -offset : offset
    }

    func note(on leg: Leg) -> CGFloat? {
        guard let direction else { return nil }
        let first = (direction == .upload) == (leg == .tunnel)
        if reduceMotion { return first ? 0.3 : nil }
        let progress = (phase - (first ? 0 : travel + handoff)) / travel
        guard (0...1).contains(progress) else { return nil }
        return direction == .upload ? progress : 1 - progress
    }

    func scale(at node: Node) -> CGFloat {
        guard !reduceMotion, let direction else { return 1 }
        let arrival: TimeInterval
        switch (node, direction) {
        case (.vps, _): arrival = travel
        case (.mac, .download), (.target, .upload): arrival = 2 * travel + handoff
        default: return 1
        }
        let t = (phase - arrival) / pulse
        guard (0...1).contains(t) else { return 1 }
        let lift = sin(.pi * t)
        return 1 + 0.085 * lift * lift
    }
}

private struct RouteLink: Identifiable {
    let id: String
    let title: String
    let detail: String
}

// Both the stroke and the moving note use this curve in the available column width.
private struct RouteCurve {
    let size: CGSize
    let offset: CGFloat

    func y(at fraction: CGFloat) -> CGFloat {
        let t = 1 - abs(2 * fraction - 1)
        return size.height / 2 + offset * t * t * (3 - 2 * t)
    }

    func path() -> Path {
        let width = size.width, center = size.height / 2, lane = center + offset
        var path = Path()
        path.move(to: CGPoint(x: 0, y: center))
        path.addCurve(to: CGPoint(x: width / 2, y: lane),
                      control1: CGPoint(x: width / 6, y: center), control2: CGPoint(x: width / 3, y: lane))
        path.addCurve(to: CGPoint(x: width, y: center),
                      control1: CGPoint(x: width * 2 / 3, y: lane), control2: CGPoint(x: width * 5 / 6, y: center))
        return path
    }
}

private struct RouteConnections: View {
    let links: [RouteLink]
    let activeID: String?
    let leg: RoutePlayback.Leg
    let motion: RoutePlayback

    var body: some View {
        GeometryReader { geo in
            ZStack {
                ForEach(Array(links.enumerated()), id: \.element.id) { index, link in
                    let offset = (CGFloat(index) - CGFloat(links.count - 1) / 2) * 24
                    let lane = RouteCurve(size: geo.size, offset: offset)
                    let active = activeID == link.id
                    lane.path().stroke(active ? Color.primary : Color.secondary.opacity(0.38),
                                       style: StrokeStyle(lineWidth: active ? 1.2 : 1, lineCap: .round,
                                                          dash: active ? [2.5, 3.5] : [], dashPhase: active ? motion.dashPhase : 0))
                        .allowsHitTesting(false)
                    if active, let progress = motion.note(on: leg) {
                        RouteNote(lane: lane, progress: progress)
                    }
                    RouteControl(title: link.title, detail: link.detail) {
                        Text(verbatim: link.title).font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary).lineLimit(1)
                            .frame(maxWidth: .infinity, minHeight: 24)
                    }
                    .position(x: geo.size.width / 2, y: lane.y(at: 0.5) + (offset > 0 ? 11 : -11))
                }
            }
        }
    }
}

private struct RouteNote: View {
    let lane: RouteCurve
    let progress: CGFloat

    var body: some View {
        Canvas { context, size in
            var note = Path()
            note.addEllipse(in: CGRect(x: -2.2, y: -1.5, width: 4.4, height: 3))
            var stem = Path()
            stem.move(to: CGPoint(x: 1.8, y: 0))
            stem.addLine(to: CGPoint(x: 1.8, y: -7))
            stem.addQuadCurve(to: CGPoint(x: 4.5, y: -3), control: CGPoint(x: 4.5, y: -5.5))
            let t = progress
            context.opacity = min(1, min(t, 1 - t) * 12)
            context.translateBy(x: t * size.width, y: lane.y(at: t))
            context.scaleBy(x: 0.76, y: 0.76)
            context.fill(note, with: .color(.primary))
            context.stroke(stem, with: .color(.primary), style: StrokeStyle(lineWidth: 1.1, lineCap: .round))
        }.allowsHitTesting(false).accessibilityHidden(true)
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
