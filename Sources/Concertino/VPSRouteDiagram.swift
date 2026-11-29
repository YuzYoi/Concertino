import SwiftUI
import ConcertinoCore

struct VPSRouteDiagram: View {
    @Environment(\.appLanguage) private var lang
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
        HStack(spacing: 0) {
            node("Mac", symbol: "laptopcomputer", detail: lang.text("Ping loss") + "  " + (loss.map(lang.percent) ?? "–"))
            RouteConnections(links: links, activeID: flow.map { $0.route ?? "" }, direction: flow?.direction)
            node("VPS", symbol: "server.rack", detail: server.name + "\n" + server.id)
            RouteConnections(links: [RouteLink(id: "https", title: "HTTPS", detail: lang.text("Transfers pass through the VPS to %@.", target.address))],
                             activeID: flow.map { _ in "https" }, direction: flow?.direction)
            node(target == .standard ? "Cloudflare" : target.host, symbol: "cloud", detail: target.address + "\n4 MiB · HTTPS")
        }
        .frame(height: max(60, CGFloat(links.count) * 24 + 16))
    }

    private func node(_ title: String, symbol: String, detail: String) -> some View {
        RouteControl(title: title, detail: detail) {
            VStack(spacing: 3) {
                Image(systemName: symbol).font(.system(size: 14)).foregroundStyle(.secondary)
                Text(verbatim: title).font(.caption.weight(.medium)).lineLimit(1).truncationMode(.middle)
            }
            .padding(.horizontal, 6).padding(.vertical, 5)
            .frame(maxWidth: 90)
            .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(Surface.rule) }
        }.fixedSize()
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let links: [RouteLink]
    let activeID: String?
    let direction: VPSTransferFlow.Direction?

    var body: some View {
        GeometryReader { geo in
            ZStack {
                ForEach(Array(links.enumerated()), id: \.element.id) { index, link in
                    let offset = (CGFloat(index) - CGFloat(links.count - 1) / 2) * 24
                    let lane = RouteCurve(size: geo.size, offset: offset)
                    let active = activeID == link.id
                    lane.path().stroke(active ? Color.accentColor.opacity(0.75) : .secondary.opacity(0.55),
                                       style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [2.5, 3.5]))
                        .allowsHitTesting(false)
                    if active, let direction {
                        if reduceMotion {
                            RouteNote(lane: lane, phase: 0.23)
                        } else {
                            MovingRouteNote(lane: lane, direction: direction).id(direction)
                        }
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

private struct MovingRouteNote: View {
    let lane: RouteCurve
    let direction: VPSTransferFlow.Direction
    @ViewState private var start = Date()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { clock in
            let phase = max(0, clock.date.timeIntervalSince(start) / 1.5)
            RouteNote(lane: lane, phase: direction == .upload ? phase : -phase)
        }
    }
}

private struct RouteNote: View {
    let lane: RouteCurve
    let phase: Double

    var body: some View {
        Canvas { context, size in
            var note = Path()
            note.addEllipse(in: CGRect(x: -2.2, y: -1.5, width: 4.4, height: 3))
            var stem = Path()
            stem.move(to: CGPoint(x: 1.8, y: 0))
            stem.addLine(to: CGPoint(x: 1.8, y: -7))
            stem.addQuadCurve(to: CGPoint(x: 4.5, y: -3), control: CGPoint(x: 4.5, y: -5.5))
            let t = phase - floor(phase)
            context.opacity = min(1, min(t, 1 - t) * 12)
            context.translateBy(x: t * size.width, y: lane.y(at: t))
            context.scaleBy(x: 0.76, y: 0.76)
            context.fill(note, with: .color(.accentColor))
            context.stroke(stem, with: .color(.accentColor), style: StrokeStyle(lineWidth: 1.1, lineCap: .round))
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
