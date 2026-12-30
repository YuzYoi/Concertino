import SwiftUI
import ConcertinoCore

/// Assignment and return lanes. A line becomes active only when the step
/// actually starts, including when several roles share one client.
struct EnsembleDiagram: View {
    enum Selection: Hashable { case brief, role(EnsembleRole), result }

    struct Geometry {
        static let iconSize: CGFloat = 32
        static let captionGap: CGFloat = 4
        static let captionHeight: CGFloat = 14
        static let laneHeight: CGFloat = 58
        let width: CGFloat
        let count: Int
        var rowHeight: CGFloat { Self.laneHeight + 10 }
        var height: CGFloat { max(96, CGFloat(count) * rowHeight + 12) }
        var endpoint: CGFloat { min(54, max(38, width * 0.095)) }
        var badge: CGFloat { max(0, min(420, max(186, width * 0.56), width - 2 * (endpoint + 43))) }
        var source: CGPoint { CGPoint(x: endpoint, y: height / 2) }
        var output: CGPoint { CGPoint(x: width - endpoint, y: source.y) }
        // Wrapped assignments can have different heights. Center the fork
        // between the outer connection points, independent of the captions.
        static func reviewAxis(cards: [CGRect], height: CGFloat) -> CGFloat {
            guard let first = cards.first, let last = cards.last else { return height / 2 }
            return (first.midY + last.midY) / 2
        }
        func branch(_ index: Int) -> CGPoint {
            CGPoint(x: width / 2, y: height / 2 + (CGFloat(index) - CGFloat(count - 1) / 2) * rowHeight)
        }
        func edges(_ index: Int) -> (inlet: RouteEdge, outlet: RouteEdge) {
            let center = branch(index)
            let frame = CGRect(x: center.x - badge / 2, y: center.y - Self.laneHeight / 2,
                               width: badge, height: Self.laneHeight)
            return edges(to: frame, axis: source.y)
        }
        func edges(to card: CGRect, axis: CGFloat) -> (inlet: RouteEdge, outlet: RouteEdge) {
            let inset = endpoint + Self.iconSize / 2 + 1
            return (RouteEdge(from: CGPoint(x: inset, y: axis), to: CGPoint(x: card.minX, y: card.midY)),
                    RouteEdge(from: CGPoint(x: card.maxX, y: card.midY), to: CGPoint(x: width - inset, y: axis)))
        }
    }

    @EnvironmentObject private var store: AppStore
    @Environment(\.colorScheme) private var scheme
    @Environment(\.appLanguage) private var lang
    @Environment(\.accessibilityReduceMotion) private var reduced
    let record: EnsembleRecord
    private var flow: EnsembleFlow { record.flow }
    @Binding var selection: Selection?

    var body: some View {
        if flow.stage == .confirming {
            review
        } else {
            progress
        }
    }

    // Before sending, the entire assignment must be readable. Connect to
    // the laid-out cards so a wrapped task does not need a second list.
    private struct CardBounds: PreferenceKey {
        static var defaultValue: [Anchor<CGRect>] { [] }
        static func reduce(value: inout [Anchor<CGRect>], nextValue: () -> [Anchor<CGRect>]) {
            value += nextValue()
        }
    }

    private var review: some View {
        VStack(spacing: 10) {
            ForEach(flow.steps) { step in
                EnsembleTaskDetail(record: record, step: step)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 11).padding(.vertical, 8)
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.13), lineWidth: 1))
                    .anchorPreference(key: CardBounds.self, value: .bounds) { [$0] }
            }
        }
        .frame(maxWidth: 530)
        .padding(.horizontal, 96).padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: 96)
        .backgroundPreferenceValue(CardBounds.self) { bounds in
            GeometryReader { frame in
                let geometry = Geometry(width: frame.size.width, count: flow.steps.count)
                let cards = bounds.map { frame[$0] }
                let y = Geometry.reviewAxis(cards: cards, height: frame.size.height)
                let left = CGPoint(x: geometry.endpoint, y: y)
                let right = CGPoint(x: frame.size.width - geometry.endpoint, y: y)
                Canvas { context, _ in
                    for card in cards {
                        let lane = geometry.edges(to: card, axis: y)
                        for edge in [lane.inlet, lane.outlet] {
                            context.stroke(edge.path, with: .color(.primary.opacity(0.17)), lineWidth: 0.9)
                        }
                    }
                }
                .allowsHitTesting(false).accessibilityHidden(true)
                endpoints(left, right, width: geometry.endpoint * 2)
            }
        }
    }

    private var progress: some View {
        GeometryReader { frame in
            let layout = Geometry(width: frame.size.width, count: flow.steps.count)
            let lanes = flow.steps.indices.map { layout.edges($0) }
            let motion = !reduced && store.contentVisible && (flow.stage == .summarizing || flow.steps.contains { $0.state == .running })
            let colors = flow.steps.map { store.profileMark(for: .agent($0.client), in: scheme) }
            ZStack(alignment: .topLeading) {
                TimelineView(.animation(minimumInterval: 1.0 / 24, paused: !motion)) { tick in
                    Canvas { context, _ in
                        for (index, step) in flow.steps.enumerated() {
                            let lane = lanes[index]
                            let running = step.state == .running
                            let returned = step.state == .done
                            let collecting = flow.stage == .summarizing && returned
                            let phase = tick.date.timeIntervalSinceReferenceDate / 2.35 + Double(index) * 0.18
                            let position = phase - floor(phase)
                            for (edge, active, finished) in [(lane.inlet, running, returned), (lane.outlet, collecting, returned)] {
                                let ink = active || finished ? colors[index] : Color.primary
                                let tone: Double = active ? 0.78 : (finished ? 0.48 : 0.17)
                                context.stroke(edge.path, with: .color(ink.opacity(tone)),
                                               style: StrokeStyle(lineWidth: active ? 1.15 : 0.9, lineCap: .round,
                                                                  dash: active ? [3, 4] : []))
                                if active && motion && edge.length > 12 {
                                    RouteNote.draw(RouteNote.sequence[index % RouteNote.sequence.count],
                                                   color: colors[index], at: edge.point(at: position),
                                                   opacity: min(1, 8 * min(position, 1 - position)), in: &context)
                                }
                            }
                        }
                    }
                    .allowsHitTesting(false).accessibilityHidden(true)
                }
                endpoints(layout.source, layout.output, width: layout.endpoint * 2)
                ForEach(Array(flow.steps.enumerated()), id: \.element.id) { index, step in
                    lane(step, width: layout.badge).position(layout.branch(index))
                }
            }
        }
        .frame(height: Geometry(width: 0, count: flow.steps.count).height)
    }

    @ViewBuilder private func endpoints(_ source: CGPoint, _ output: CGPoint, width: CGFloat) -> some View {
        endpoint(.brief, title: "Designer", at: source, width: width) {
            if let agent = flow.designer { AgentIcon(agent: agent, size: .title) }
        }
        endpoint(.result, title: lang.text("Result"), at: output, width: width) {
            Image(systemName: flow.stage == .done ? "checkmark.rectangle.stack" : "list.clipboard")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(flow.stage == .done ? Color.primary : .secondary)
        }
    }

    private func endpoint<Icon: View>(_ item: Selection, title: String, at point: CGPoint, width: CGFloat,
                                      @ViewBuilder icon: () -> Icon) -> some View {
        Button { select(item) } label: {
            VStack(spacing: Geometry.captionGap) {
                icon().frame(width: Geometry.iconSize, height: Geometry.iconSize)
                    .background(PagePaint(.canvas, over: Surface.card), in: RoundedRectangle(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(
                        selection == item ? Color.primary.opacity(0.48) : Surface.rule, lineWidth: 1))
                Text(verbatim: title).font(.caption).lineLimit(1).frame(height: Geometry.captionHeight)
            }
            .frame(width: width).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .position(x: point.x, y: point.y + (Geometry.captionGap + Geometry.captionHeight) / 2)
        .accessibilityAddTraits(selection == item ? .isSelected : [])
    }

    private func lane(_ step: EnsembleFlow.Step, width: CGFloat) -> some View {
        let active = step.state == .running
        let picked = selection == .role(step.role)
        let status = lang.text(step.state.title)
        let agent = step.client
        let value = step.state == .done ? record.results[step.role] : nil
        let content = Self.excerpt(value ?? record.steps[step.role] ?? status, result: value != nil)
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let tint = store.profileMark(for: .agent(agent), in: scheme)
        let border = active || picked ? tint.opacity(0.72) : Color.primary.opacity(0.13)
        return Button { select(.role(step.role)) } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    EnsembleGlyph(role: step.role)
                    Text(lang.text(step.role.rawValue)).lineLimit(1).layoutPriority(1)
                    Spacer(minLength: 2)
                    AgentIcon(agent: agent, size: .inline)
                    if width >= 244 { Text(verbatim: agent.name).font(.callout).foregroundStyle(.secondary).lineLimit(1) }
                    Group {
                        if step.state == .done {
                            Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(tint)
                        } else if step.state == .stopped {
                            Image(systemName: "stop.fill").font(.system(size: 8)).foregroundStyle(.secondary)
                        } else {
                            Circle().fill(active ? tint : Color.secondary.opacity(0.34)).frame(width: 6, height: 6)
                        }
                    }
                    .frame(width: 11)
                }
                Text(verbatim: content)
                    .font(.callout)
                    .foregroundStyle(active ? Color.primary : Color.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 11)
            .frame(width: max(0, width), height: Geometry.laneHeight)
            .background {
                shape.fill(PagePaint(.canvas, over: Surface.card))
                    .overlay { shape.fill(tint.opacity(picked ? 0.10 : 0)) }
            }
            .overlay(shape.strokeBorder(border, lineWidth: 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .help([lang.text(step.role.rawValue), agent.name, status].joined(separator: " · "))
        .accessibilityLabel(lang.text(step.role.rawValue) + " · " + agent.name)
        .accessibilityValue(status + " · " + content)
        .accessibilityAddTraits(picked ? .isSelected : [])
    }

    /// Keep layout independent of response length. The inspector always
    /// shows the full original assignment and the full result.
    static func excerpt(_ text: String, result: Bool = false) -> String {
        let prefix = text.prefix(240)
        var line = prefix.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if result && prefix.contains("**") {
            line = line.replacingOccurrences(of: #"\*\*([^*]+)\*\*"#, with: "$1", options: .regularExpression)
        }
        return line
    }

    private func select(_ item: Selection) { selection = selection == item ? nil : item }
}
