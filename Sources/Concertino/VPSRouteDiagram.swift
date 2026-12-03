import SwiftUI
import ConcertinoCore

struct VPSRouteDiagram: View {
    @Environment(\.appLanguage) private var lang
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var playback = RoutePlayback()
    private typealias InletWidths = State<[String: CGFloat]>
    @InletWidths private var inletWidths = [:]
    @ViewState private var liveStarts: [LiveNote: Date] = [:]
    let server: VPSEndpoint
    let plan: VPSRoutePlan?
    let serverRoutes: [VPSServerRoute]
    let connections: [UInt16: VPSActivity]?
    var applicationRates: [VPSApplicationRate]? = nil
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
        let rowCount = max(branches.count, testing ? 1 : (applicationRates?.count ?? 0))
        let ports = branches.map { $0.port.flatMap(UInt16.init) }
        let live: [VPSActivity?] = branches.indices.map { index in
            guard branches[index].title != "SSH", let port = ports[index],
                  ports.filter({ $0 == port }).count == 1 else { return nil }
            return connections?[port]
        }
        let notes: [LiveNote] = reduceMotion || testing ? [] : branches.indices.flatMap { index in
            LiveNote.active(on: ports[index], activity: live[index] ?? .connected)
        }
        let macDetail = lang.text("Concertino runs the tests on this Mac.") + "\n" + lang.text("Ping loss") + "  " + (loss.map(lang.percent) ?? "–")
        GeometryReader { geo in
            let graph = RouteLayout(size: geo.size, count: branches.count)
            let https = graph.https.path
            let tracks = branches.enumerated().map { index, branch in
                graph.track(index, badgeWidth: inletWidths[branch.id] ?? 64)
            }
            TimelineView(.animation(minimumInterval: flow == nil ? 1.0 / 30 : 1.0 / 60, paused: (flow == nil && notes.isEmpty) || reduceMotion)) { clock in
                let active = flow.flatMap { event in branches.firstIndex { $0.id == (event.route ?? "") } }
                let flight = reduceMotion || active == nil ? nil : playback.note(at: clock.date)
                let branchIndex = flight.flatMap { note in branches.firstIndex { $0.id == (note.flow.route ?? "") } }
                let frame = branchIndex.flatMap { index in flight.map {
                    tracks[index].frame(at: $0.age, forward: $0.flow.direction == .upload, through: .target, opacity: $0.opacity)
                } }
                let liveFrames = notes.compactMap { note -> LiveFrame? in
                    guard let start = liveStarts[note], let index = ports.firstIndex(of: note.port) else { return nil }
                    let age = max(0, clock.date.timeIntervalSince(start))
                    return LiveFrame(id: note, inlet: index, frame: tracks[index].frame(at: age, forward: note.direction == .upload, through: .vps))
                }
                let dash = reduceMotion ? 0 : playback.dashOffset(at: clock.date)
                ZStack(alignment: .topLeading) {
                    ForEach(Array(branches.enumerated()), id: \.element.id) { index, _ in
                        let activity = live[index] ?? .connected
                        let moving = !activity.isEmpty
                        let phase = reduceMotion ? 0 : (clock.date.timeIntervalSinceReferenceDate * 10).truncatingRemainder(dividingBy: 7)
                        connection(tracks[index].tunnel, active: active == index || moving,
                                   dash: moving ? (activity == .receiving ? phase : -phase) : dash, connected: live[index] != nil)
                    }
                    if testing {
                        connection(https, active: active != nil, dash: dash).transition(.opacity)
                    }
                    ForEach(liveFrames) { live in
                        if let point = live.frame.point {
                            RouteNote(note: live.frame.note, direction: live.id.direction).opacity(live.frame.opacity).position(point)
                                .accessibilityHidden(true).allowsHitTesting(false)
                        }
                    }
                    if let flight, let frame, let point = frame.point {
                        RouteNote(note: frame.note, direction: flight.flow.direction).opacity(frame.opacity).position(point)
                            .accessibilityHidden(true).allowsHitTesting(false)
                    } else if reduceMotion, active != nil, let flow {
                        Image(systemName: flow.direction == .upload ? "chevron.right" : "chevron.left")
                            .foregroundStyle(TransferColor(direction: flow.direction))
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
                            .overlay { Capsule().strokeBorder(active == index || live[index] != nil ? Color.primary : nodeBorder, lineWidth: 1) }
                        }
                        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width in
                            inletWidths[branch.id] = width
                        }
                        .scaleEffect(arrivalScale(at: .inlet, test: index == branchIndex ? frame : nil, live: liveFrames, inlet: index))
                        .position(point)
                    }
                    device("Concertino", detail: macDetail, center: graph.mac, width: graph.labelWidth,
                           scale: arrivalScale(at: .mac, test: frame, live: liveFrames)) {
                        if let computer = Self.computer {
                            Image(nsImage: computer).resizable().interpolation(.high).scaledToFit().frame(width: 25, height: 23)
                        } else {
                            Image(systemName: "laptopcomputer").foregroundStyle(.indigo)
                        }
                    }
                    device("VPS", detail: lang.text("Relay") + " · " + server.name + "\n" + server.id,
                           center: graph.vps, width: graph.labelWidth, scale: arrivalScale(at: .vps, test: frame, live: liveFrames)) {
                        Image(systemName: "server.rack").font(.system(size: 17, weight: .medium)).foregroundStyle(.teal)
                    }
                    if testing {
                        Group {
                            RouteControl(title: "HTTPS", detail: lang.text("Transfers pass through the VPS to %@.", VPSTestTarget.host)) {
                                Text(verbatim: "HTTPS").font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary)
                                    .frame(minWidth: 32, minHeight: 18)
                            }
                            .position(x: (graph.vps.x + graph.target.x) / 2, y: graph.vps.y - 10)
                            device("Cloudflare", detail: lang.text("Test target") + "\n" + VPSTestTarget.host,
                                   center: graph.target, width: graph.labelWidth, scale: frame?.scale(at: .target) ?? 1) {
                                if let logo = SiteIcons.images["cloudflare"] {
                                    Image(nsImage: logo).resizable().interpolation(.high).scaledToFit()
                                        .frame(width: 19, height: 19).clipShape(RoundedRectangle(cornerRadius: 4))
                                } else {
                                    Image(systemName: "network").font(.system(size: 17)).foregroundStyle(.orange)
                                }
                            }
                        }
                        .transition(reduceMotion ? .identity : .opacity.combined(with: .offset(y: 4)))
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            }
            if !testing {
                ApplicationOutlets(apps: applicationRates, graph: graph)
                    .transition(reduceMotion ? .identity : .opacity)
            }
        }
        .frame(height: max(65, CGFloat(rowCount - 1) * RouteLayout.pitch + 45))
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: testing)
        .onChange(of: flow, initial: true) { _, next in playback.switchTo(next, at: Date()) }
        .onChange(of: notes, initial: true) { _, next in
            let now = Date()
            liveStarts = Dictionary(uniqueKeysWithValues: next.map { ($0, liveStarts[$0] ?? now) })
        }
    }

    private static let computer = NSImage(named: NSImage.computerName)

    private var nodeBorder: Color {
        colorScheme == .dark ? Color.primary.opacity(0.24) : Surface.rule
    }

    private func arrivalScale(at node: RouteNode, test: RouteTrack.Frame?, live: [LiveFrame], inlet: Int? = nil) -> CGFloat {
        var scale = test?.scale(at: node) ?? 1
        for note in live where inlet == nil || inlet == note.inlet {
            scale = max(scale, note.frame.scale(at: node))
        }
        return scale
    }

    private func connection(_ path: Path, active: Bool, dash: CGFloat, connected: Bool = false) -> some View {
        let idle = Color.secondary.opacity(colorScheme == .dark ? 0.75 : 0.42)
        return path.stroke(active || connected ? Color.primary : idle,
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
                    .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(nodeBorder) }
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

    func outlet(_ index: Int, count: Int) -> CGPoint {
        CGPoint(x: target.x, y: target.y + (CGFloat(index) - CGFloat(count - 1) / 2) * Self.pitch)
    }

    func outletEdge(to point: CGPoint) -> RouteEdge {
        RouteEdge(from: port(vps, 14.5), to: port(point, -14.5))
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
    var origin: RouteNode = .mac
    private static let speed: CGFloat = 62
    private static let handoff = 0.28
    var tunnel: Path {
        var path = edges[0].path
        path.addPath(edges[1].path)
        return path
    }

    struct Frame {
        var point: CGPoint?
        var note: ScoreMark.Note = .eighth
        var opacity = 1.0
        var node: RouteNode?
        var lift: CGFloat = 0

        func scale(at vertex: RouteNode) -> CGFloat { vertex == node ? 1 + lift : 1 }
    }

    func frame(at age: TimeInterval, forward: Bool, through end: RouteNode, opacity: Double = 1) -> Frame {
        let segments = edges.prefix(end.rawValue - origin.rawValue)
        let cycle = segments.reduce(0) { $0 + $1.length / Self.speed + Self.handoff }
        var elapsed = age.truncatingRemainder(dividingBy: cycle)
        for step in segments.indices {
            let index = forward ? step : segments.count - 1 - step
            let edge = edges[index]
            let travel = edge.length / Self.speed
            if elapsed < travel {
                let t = elapsed / travel
                let fade = min(1, min(elapsed, travel - elapsed) / 0.09)
                // Keep one glyph in flight and change it while hidden at the next node.
                let hops = Int(age / cycle) * segments.count + step
                let first: ScoreMark.Note = forward ? .eighth : .half
                let notes = ScoreMark.Note.allCases
                let note = notes[(first.rawValue + hops) % notes.count]
                return Frame(point: edge.point(at: forward ? t : 1 - t), note: note, opacity: opacity * fade)
            }
            elapsed -= travel
            if elapsed < Self.handoff {
                let node = RouteNode(rawValue: origin.rawValue + (forward ? index + 1 : index))
                let lift = sin(.pi * elapsed / Self.handoff)
                let amplitude = node == .inlet ? 0.055 : 0.085
                return Frame(node: node, lift: amplitude * lift * lift * opacity)
            }
            elapsed -= Self.handoff
        }
        return Frame()
    }
}

/// Apps at the right are local consumers of this exit: downloads move toward the app.
private struct ApplicationOutlets: View {
    let apps: [VPSApplicationRate]?
    let graph: RouteLayout
    @Environment(\.appLanguage) private var lang
    var body: some View {
        let outlets = apps ?? []
        ZStack(alignment: .topLeading) {
            if outlets.isEmpty {
                let label = lang.text(apps == nil ? "App activity unavailable" : "No apps observed")
                Image(systemName: "app.dashed").foregroundStyle(.tertiary)
                    .accessibilityLabel(label).help(label)
                    .position(graph.target)
                Text(verbatim: lang.text(apps == nil ? "Unidentified" : "No apps")).font(.caption).foregroundStyle(.secondary)
                    .position(x: graph.target.x, y: graph.target.y + 21)
            }
            ForEach(Array(outlets.enumerated()), id: \.element.id) { index, app in
                let point = graph.outlet(index, count: outlets.count)
                ApplicationOutlet(app: app, point: point, edge: graph.outletEdge(to: point), width: graph.labelWidth)
            }
        }.frame(width: graph.size.width, height: graph.size.height, alignment: .topLeading)
    }
}

private struct ApplicationOutlet: View {
    let app: VPSApplicationRate
    let point: CGPoint
    let edge: RouteEdge
    let width: CGFloat
    @Environment(\.appLanguage) private var lang
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var starts: [VPSTransferFlow.Direction: Date] = [:]
    @ViewState private var showing = false
    private var title: String {
        URL(fileURLWithPath: app.bundlePath).deletingPathExtension().lastPathComponent
    }
    private func rate(_ value: Double) -> String {
        VPSByteRate.formatted(value, locale: lang.locale)
    }

    var body: some View {
        let direction = app.rate.activity
        let track = RouteTrack(edges: [edge], origin: .vps)
        ZStack(alignment: .topLeading) {
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: direction.isEmpty || reduceMotion)) { clock in
                let phase = reduceMotion ? 0 : (clock.date.timeIntervalSinceReferenceDate * 10).truncatingRemainder(dividingBy: 7)
                ZStack(alignment: .topLeading) {
                    edge.path.stroke(direction.isEmpty ? Color.secondary : .primary, style:
                        StrokeStyle(lineWidth: 1, lineCap: .round, dash: direction.isEmpty ? [] : [3, 4],
                                    dashPhase: direction == .sending ? phase : -phase))
                    ForEach([VPSTransferFlow.Direction.download, .upload], id: \.self) { way in
                        if direction.contains(way == .upload ? .sending : .receiving), let start = starts[way] {
                            if reduceMotion {
                                Image(systemName: way == .upload ? "chevron.left" : "chevron.right")
                                    .font(.system(size: 8, weight: .bold)).foregroundStyle(TransferColor(direction: way))
                                    .position(edge.point(at: way == .upload ? 0.4 : 0.6))
                            } else {
                                let frame = track.frame(at: max(0, clock.date.timeIntervalSince(start)),
                                                        forward: way == .download, through: .target)
                                if let location = frame.point {
                                    RouteNote(note: frame.note, direction: way).opacity(frame.opacity).position(location)
                                }
                            }
                        }
                    }
                }
            }.allowsHitTesting(false).accessibilityHidden(true)
            Button { showing.toggle() } label: {
                VStack(spacing: 3) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: app.bundlePath))
                        .resizable().interpolation(.high).scaledToFit()
                        .frame(width: 24, height: 24).frame(width: 30, height: 28)
                    Text(verbatim: title).font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8).truncationMode(.tail)
                        .frame(width: width, height: 13)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel(lang.text("Apps using this VPS") + " · " + title)
                .help(title)
                .popover(isPresented: $showing) { details }
                .position(x: point.x, y: point.y + 8)
        }
        .onChange(of: direction, initial: true) { _, next in
            let now = Date()
            starts = starts.filter { next.contains($0.key == .upload ? .sending : .receiving) }
            if next.contains(.sending), starts[.upload] == nil { starts[.upload] = now }
            if next.contains(.receiving), starts[.download] == nil { starts[.download] = now }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(lang.text("Apps using this VPS")).fontWeight(.semibold)
            Text(verbatim: title)
            Text(verbatim: "↓ " + rate(app.rate.download) + "   ↑ " + rate(app.rate.upload))
                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
        }.padding(12)
    }
}

private struct LiveNote: Hashable {
    let port: UInt16
    let direction: VPSTransferFlow.Direction

    static func active(on port: UInt16?, activity: VPSActivity) -> [Self] {
        guard let port else { return [] }
        var notes: [Self] = []
        if activity.contains(.sending) { notes.append(Self(port: port, direction: .upload)) }
        if activity.contains(.receiving) { notes.append(Self(port: port, direction: .download)) }
        return notes
    }
}

private struct LiveFrame: Identifiable {
    let id: LiveNote
    let inlet: Int
    let frame: RouteTrack.Frame
}

struct TransferColor: ShapeStyle {
    let direction: VPSTransferFlow.Direction

    func resolve(in environment: EnvironmentValues) -> Color {
        let dark = environment.colorScheme == .dark
        switch direction {
        case .upload:
            // Apple Music's mask icon uses #FA233B.
            return dark ? Color(.sRGB, red: 1, green: 101 / 255, blue: 122 / 255)
                        : Color(.sRGB, red: 250 / 255, green: 35 / 255, blue: 59 / 255)
        case .download:
            return dark ? Color(.sRGB, red: 100 / 255, green: 168 / 255, blue: 1)
                        : Color(.sRGB, red: 0, green: 109 / 255, blue: 248 / 255)
        }
    }
}

private struct RouteNote: View {
    let note: ScoreMark.Note
    let direction: VPSTransferFlow.Direction
    // Center each Bravura notehead on the route. All five share the same scale.
    private static let glyphs = ScoreMark.Note.allCases.map { note in
        let scale: CGFloat = 0.13
        let head = ScoreMark.noteheadCenter
        let transform = CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: -head.x * scale, ty: -head.y * scale)
        return Path(ScoreMark.shared.outline(for: note)).applying(transform)
    }

    var body: some View {
        Canvas { context, size in
            context.translateBy(x: size.width / 2, y: size.height / 2)
            let glyph = Self.glyphs[note.rawValue]
            context.stroke(glyph, with: .color(Surface.paper), lineWidth: 1.6)
            context.fill(glyph, with: .style(TransferColor(direction: direction)))
        }
        .frame(width: 20, height: 30)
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
