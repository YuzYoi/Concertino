import SwiftUI
import ConcertinoCore

struct VPSRouteDiagram: View {
    @Environment(\.appLanguage) private var lang
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var playback = RoutePlayback()
    @ViewState private var liveJourney: LiveJourney?

    private struct LiveJourney {
        let route: String
        let started: Date
        let startsAtMac: Bool
    }
    private typealias InletWidths = State<[String: CGFloat]>
    @InletWidths private var inletWidths = [:]
    let server: VPSEndpoint
    let plan: VPSRoutePlan?
    let serverRoutes: [VPSServerRoute]
    let connections: [UInt16: VPSActivity]?
    let lastReadings: [VPSRouteReading]
    let testing: Bool
    let loss: Double?
    let flow: VPSTransferFlow?

    private struct Inlet: Identifiable {
        let id: String
        let title: String
        let port: String?
        let detail: String
    }

    private var inlets: [Inlet] {
        var branches: [Inlet] = []
        if case .proxy(let routes) = plan {
            branches = routes.map { route in
                let reading = lastReadings.first { $0.name == route.name && $0.port == route.port && $0.kind == route.kind }
                let detail = [
                    route.name + " · " + String(route.port),
                    lang.text("Download") + "  " + vpsRate(reading?.downloads, lang: lang),
                    lang.text("Upload") + "  " + vpsRate(reading?.uploads, lang: lang)
                ].joined(separator: "\n")
                return Inlet(id: route.name, title: route.kind, port: String(route.port), detail: detail)
            }
        }
        for entry in serverRoutes {
            let port = String(entry.port)
            guard !branches.contains(where: { $0.title == entry.kind.title && $0.port == port }) else { continue }
            branches.append(Inlet(id: "server:\(entry.kind.rawValue):\(port)", title: entry.kind.title, port: port,
                                  detail: lang.text("Discovered on the VPS via SSH.")))
        }
        if case .ssh = plan {
            branches.append(Inlet(id: "", title: "SSH", port: server.port.map(String.init), detail: server.id))
        }
        if !branches.isEmpty { return branches }
        if case .unavailable = plan {
            return [Inlet(id: "", title: "–", port: nil, detail: lang.text("Could not read the proxy route configuration."))]
        }
        return [Inlet(id: "", title: "…", port: nil, detail: server.id)]
    }

    var body: some View {
        let branches = inlets
        let ports = branches.compactMap { $0.port.flatMap(UInt16.init) }
        let live: [VPSActivity?] = branches.map { branch in
            guard branch.title != "SSH", let port = branch.port.flatMap(UInt16.init),
                  ports.filter({ $0 == port }).count == 1 else { return nil }
            return connections?[port]
        }
        let busy = branches.indices.filter { !testing && live[$0]?.isEmpty == false }
        let liveIndex = busy.first { branches[$0].id == liveJourney?.route }
        let target = server.testTarget
        let macDetail = lang.text("Concertino runs the tests on this Mac.") + "\n" + lang.text("Ping loss") + "  " + (loss.map(lang.percent) ?? "–")
        GeometryReader { geo in
            let graph = RouteLayout(size: geo.size, count: branches.count)
            let https = graph.https.path
            let tracks = branches.enumerated().map { index, branch in
                graph.track(index, badgeWidth: inletWidths[branch.id] ?? 64)
            }
            TimelineView(.animation(minimumInterval: flow == nil ? 1.0 / 30 : 1.0 / 60, paused: (flow == nil && liveIndex == nil) || reduceMotion)) { clock in
                let active = flow.flatMap { event in branches.firstIndex { $0.id == (event.route ?? "") } }
                let flight = reduceMotion || active == nil ? nil : playback.note(at: clock.date)
                let branch = flight.flatMap { note in branches.firstIndex { $0.id == (note.flow.route ?? "") } }
                let testFrame = branch.flatMap { index in flight.map {
                    tracks[index].frame(at: $0.age, forward: $0.flow.direction == .upload, through: .target, opacity: $0.opacity)
                } }
                let liveFrame: RouteTrack.Frame? = reduceMotion ? nil : liveIndex.flatMap { index in
                    liveJourney.map { journey in
                        tracks[index].shuttle(at: clock.date.timeIntervalSince(journey.started), startsAtMac: journey.startsAtMac)
                    }
                }
                let frame = reduceMotion ? nil : (testFrame ?? liveFrame)
                let animatedIndex = branch ?? liveIndex
                let dash = reduceMotion ? 0 : playback.dashOffset(at: clock.date)
                ZStack(alignment: .topLeading) {
                    ForEach(Array(branches.enumerated()), id: \.element.id) { index, _ in
                        connection(tracks[index].tunnel, active: active == index || liveIndex == index,
                                   dash: liveIndex == index ? (liveFrame?.dashPhase ?? 0) : dash, connected: live[index] != nil)
                    }
                    connection(https, active: active != nil, dash: dash)
                    if let frame, let point = frame.point {
                        RouteNote().opacity(frame.opacity).position(point)
                            .accessibilityHidden(true).allowsHitTesting(false)
                    } else if reduceMotion, active != nil, let flow {
                        Image(systemName: flow.direction == .upload ? "chevron.right" : "chevron.left")
                            .font(.system(size: 7, weight: .bold)).padding(2).background(Surface.paper)
                            .position(x: (graph.vps.x + graph.target.x) / 2, y: graph.vps.y)
                            .accessibilityHidden(true).allowsHitTesting(false)
                    }
                    ForEach(Array(branches.enumerated()), id: \.element.id) { index, branch in
                        let point = graph.inlet(index)
                        let status: String? = {
                            guard branch.title == "AnyTLS" || branch.title == "VLESS" else { return nil }
                            if testing { return nil }
                            if let port = branch.port.flatMap(UInt16.init), ports.filter({ $0 == port }).count > 1 {
                                return lang.text("Multiple routes share this port.")
                            }
                            if let activity = live[index] {
                                return lang.text(activity.isEmpty ? "TCP connection to this port" : "TCP traffic on this port")
                            }
                            return lang.text(connections == nil ? "Connection status unavailable" : "No TCP connection observed")
                        }()
                        RouteControl(title: [branch.title, branch.port].compactMap { $0 }.joined(separator: " · "), detail: [status, branch.detail].compactMap { $0 }.joined(separator: "\n")) {
                            HStack(spacing: 4) {
                                if live[index] != nil { Circle().fill(Color.primary).frame(width: 4, height: 4) }
                                Text(verbatim: branch.title).fontWeight(.medium)
                                if let port = branch.port {
                                    Text(verbatim: port).font(.system(size: 9, design: .monospaced)).foregroundStyle(.secondary)
                                }
                            }
                            .font(.system(size: 10)).lineLimit(1).padding(.horizontal, 6).frame(minHeight: 20)
                            .background(Surface.paper, in: Capsule())
                            .overlay { Capsule().strokeBorder(active == index || live[index] != nil ? Color.primary : Surface.rule, lineWidth: 1) }
                        }
                        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width in
                            inletWidths[branch.id] = width
                        }
                        .scaleEffect(index == animatedIndex ? frame?.scale(at: .inlet) ?? 1 : 1)
                        .position(point)
                    }
                    RouteControl(title: "HTTPS", detail: lang.text("Transfers pass through the VPS to %@.", target.address)) {
                        Text(verbatim: "HTTPS").font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary)
                            .frame(minWidth: 32, minHeight: 18)
                    }
                    .position(x: (graph.vps.x + graph.target.x) / 2, y: graph.vps.y - 10)
                    device("Concertino", detail: macDetail, center: graph.mac, width: graph.labelWidth,
                           scale: frame?.scale(at: .mac) ?? 1) {
                        if let computer = Self.computer {
                            Image(nsImage: computer).resizable().interpolation(.high).scaledToFit().frame(width: 25, height: 23)
                        } else {
                            Image(systemName: "laptopcomputer").foregroundStyle(.indigo)
                        }
                    }
                    device("VPS", detail: lang.text("Relay") + " · " + server.name + "\n" + server.id,
                           center: graph.vps, width: graph.labelWidth, scale: frame?.scale(at: .vps) ?? 1) {
                        Image(systemName: "server.rack").font(.system(size: 17, weight: .medium)).foregroundStyle(.teal)
                    }
                    device(target == .standard ? "Cloudflare" : target.host, detail: lang.text("Test target") + "\n" + target.address,
                           center: graph.target, width: graph.labelWidth, scale: frame?.scale(at: .target) ?? 1) {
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
        .onChange(of: busy.map { branches[$0].id }, initial: true) { _, routes in
            if let journey = liveJourney, routes.contains(journey.route) { return }
            liveJourney = busy.first.map { index in
                LiveJourney(route: branches[index].id, started: Date(), startsAtMac: live[index] != .receiving)
            }
        }
        .onChange(of: flow, initial: true) { _, next in playback.switchTo(next, at: Date()) }
    }

    private static let computer = NSImage(named: NSImage.computerName)

    private func connection(_ path: Path, active: Bool, dash: CGFloat, connected: Bool = false) -> some View {
        path.stroke(active || connected ? Color.primary : Color.secondary.opacity(0.42),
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
    static let pitch: CGFloat = 54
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

    // Each bend is visible between the edges of the two controls.
    func track(_ branch: Int, badgeWidth: CGFloat) -> RouteTrack {
        let middle = inlet(branch)
        let half = badgeWidth / 2 - 0.5
        let incoming = RouteEdge(from: port(mac, 14.5), to: port(middle, -half))
        let outgoing = RouteEdge(from: port(middle, half), to: port(vps, -14.5))
        return RouteTrack(edges: [incoming, outgoing, https])
    }

    var https: RouteEdge { RouteEdge(from: port(vps, 14.5), to: port(target, -14.5)) }

    private func port(_ center: CGPoint, _ inset: CGFloat) -> CGPoint {
        CGPoint(x: center.x + inset, y: center.y)
    }
}

private struct RouteEdge {
    let path: Path
    private let samples: [(distance: CGFloat, point: CGPoint)]
    let length: CGFloat

    init(from start: CGPoint, to end: CGPoint) {
        var path = Path()
        path.move(to: start)
        if start.y == end.y {
            path.addLine(to: end)
            length = abs(end.x - start.x)
            samples = [(0, start), (length, end)]
        } else {
            let handle = (end.x - start.x) * 0.52
            let c1 = CGPoint(x: start.x + handle, y: start.y)
            let c2 = CGPoint(x: end.x - handle, y: end.y)
            path.addCurve(to: end, control1: c1, control2: c2)

            // Sample the cubic once per layout so equal time steps cover equal
            // distances, including where the curve turns most sharply.
            var table: [(distance: CGFloat, point: CGPoint)] = [(0, start)]
            var distance: CGFloat = 0
            var previous = start
            for step in 1...40 {
                let t = CGFloat(step) / 40
                let u = 1 - t
                let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
                let x = a * start.x + b * c1.x + c * c2.x + d * end.x
                let y = a * start.y + b * c1.y + c * c2.y + d * end.y
                let point = CGPoint(x: x, y: y)
                distance += hypot(point.x - previous.x, point.y - previous.y)
                table.append((distance, point))
                previous = point
            }
            samples = table
            length = distance
        }
        self.path = path
    }

    func point(at fraction: CGFloat) -> CGPoint {
        let distance = fraction * length
        guard let next = samples.firstIndex(where: { $0.distance >= distance }) else { return samples[samples.count - 1].point }
        guard next > 0 else { return samples[0].point }
        let a = samples[next - 1], b = samples[next]
        let t = (distance - a.distance) / (b.distance - a.distance)
        return CGPoint(x: a.point.x + t * (b.point.x - a.point.x), y: a.point.y + t * (b.point.y - a.point.y))
    }
}

private enum RouteNode: Int { case mac, inlet, vps, target }

private struct RouteTrack {
    let edges: [RouteEdge]
    private static let speed: CGFloat = 62
    private static let handoff = 0.28
    var tunnel: Path {
        var path = edges[0].path
        path.addPath(edges[1].path)
        return path
    }

    struct Frame {
        var point: CGPoint?
        var opacity = 1.0
        var node: RouteNode?
        var lift: CGFloat = 0
        var dashPhase: CGFloat = 0

        func scale(at vertex: RouteNode) -> CGFloat { vertex == node ? 1 + lift : 1 }
    }

    // Treat the protocol badge as a short hidden part of one continuous tunnel.
    // A cosine eases the same glyph to a stop at each endpoint before it returns.
    func shuttle(at age: TimeInterval, startsAtMac: Bool) -> Frame {
        let incoming = edges[0], outgoing = edges[1]
        let crossing = Self.speed * Self.handoff
        let length = incoming.length + crossing + outgoing.length
        let leg = length / Self.speed * 1.25
        let phase = max(0, age).truncatingRemainder(dividingBy: 2 * leg) * .pi / leg
        let fraction = (1 - cos(phase)) / 2
        let distance = length * (startsAtMac ? fraction : 1 - fraction)
        var frame = Frame()
        frame.dashPhase = (-distance * 0.22).truncatingRemainder(dividingBy: 7)
        if distance < incoming.length {
            frame.point = incoming.point(at: distance / incoming.length)
        } else if distance < incoming.length + crossing {
            let t = (distance - incoming.length) / crossing
            let left = incoming.point(at: 1), right = outgoing.point(at: 0)
            frame.point = CGPoint(x: left.x + (right.x - left.x) * t, y: left.y)
        } else {
            frame.point = outgoing.point(at: (distance - incoming.length - crossing) / outgoing.length)
        }
        let nearEnd = min(distance, length - distance)
        if nearEnd < 6 {
            frame.node = distance < length / 2 ? .mac : .vps
            frame.lift = 0.045 * (1 - nearEnd / 6)
        }
        return frame
    }

    func frame(at age: TimeInterval, forward: Bool, through end: RouteNode, opacity: Double = 1) -> Frame {
        let segments = edges.prefix(end.rawValue)
        let cycle = segments.reduce(0) { $0 + $1.length / Self.speed + Self.handoff }
        var elapsed = age.truncatingRemainder(dividingBy: cycle)
        for step in segments.indices {
            let index = forward ? step : segments.count - 1 - step
            let edge = edges[index]
            let travel = edge.length / Self.speed
            if elapsed < travel {
                let t = elapsed / travel
                let fade = min(1, min(elapsed, travel - elapsed) / 0.09)
                return Frame(point: edge.point(at: forward ? t : 1 - t), opacity: opacity * fade)
            }
            elapsed -= travel
            if elapsed < Self.handoff {
                let node = RouteNode(rawValue: forward ? index + 1 : index)
                let lift = sin(.pi * elapsed / Self.handoff)
                return Frame(node: node, lift: 0.055 * lift * lift * opacity)
            }
            elapsed -= Self.handoff
        }
        return Frame()
    }
}

// The oval's center anchors the glyph to the curve, with the stem always upright.
private struct RouteNote: View {
    var body: some View {
        Canvas { context, size in
            context.translateBy(x: size.width / 2, y: size.height / 2)
            var head = Path(ellipseIn: CGRect(x: -2.6, y: -1.8, width: 5.2, height: 3.6))
            head = head.applying(CGAffineTransform(rotationAngle: -.pi / 7))
            var tail = Path()
            tail.move(to: CGPoint(x: 2.1, y: -0.6))
            tail.addLine(to: CGPoint(x: 2.1, y: -8.7))
            tail.addQuadCurve(to: CGPoint(x: 4.1, y: -3.4), control: CGPoint(x: 6.1, y: -6.2))
            let stem = tail.strokedPath(StrokeStyle(lineWidth: 0.95, lineCap: .round, lineJoin: .round))
            head.addPath(stem)
            context.stroke(head, with: .color(Surface.paper), lineWidth: 1.6)
            context.fill(head, with: .color(.primary))
        }
        .frame(width: 16, height: 20)
    }
}

private final class RoutePlayback: ObservableObject {
    struct Note {
        let flow: VPSTransferFlow
        let age: TimeInterval
        let opacity: Double
    }

    private let fade = 0.13
    @Published private var flow: VPSTransferFlow?
    private var outgoing: Note?
    private var start = Date()
    private var dashOrigin = 0.0

    func dashOffset(at now: Date) -> CGFloat {
        guard let flow else { return 0 }
        let distance = max(0, now.timeIntervalSince(start)) * 17
        return (dashOrigin + (flow.direction == .upload ? -distance : distance)).truncatingRemainder(dividingBy: 7)
    }

    func switchTo(_ next: VPSTransferFlow?, at now: Date) {
        guard next != flow else { return }
        outgoing = next == nil ? nil : note(at: now)
        dashOrigin = dashOffset(at: now)
        start = now
        flow = next
    }

    func note(at now: Date) -> Note? {
        guard let flow else { return nil }
        let elapsed = max(0, now.timeIntervalSince(start))
        if let outgoing, elapsed < fade {
            return Note(flow: outgoing.flow, age: outgoing.age + elapsed,
                        opacity: outgoing.opacity * (1 - elapsed / fade))
        }
        let age = max(0, elapsed - (outgoing == nil ? 0 : fade))
        return Note(flow: flow, age: age, opacity: min(1, age / fade))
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
