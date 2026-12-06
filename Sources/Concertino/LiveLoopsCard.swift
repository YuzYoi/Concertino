import SwiftUI
import ConcertinoCore

struct LiveLoopsCard: View {
    @Environment(\.appLanguage) private var lang
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var store: AppStore
    @ViewState private var expanded = false

    private struct ResolvedHandoff: Identifiable {
        let record: AgentLoopRecord
        let caller: Session?
        let target: Session?
        var id: String { record.id }
    }

    private var handoffs: [ResolvedHandoff] {
        let byID = Dictionary(uniqueKeysWithValues: store.library.sessions.map { ($0.id, $0) })
        return store.agentLoops.compactMap { record in
            let caller = URL(string: record.callerURI).flatMap(Session.id(from:)).flatMap { byID[$0] }
            let target = record.targetURI.flatMap(URL.init(string:)).flatMap(Session.id(from:)).flatMap { byID[$0] }
            if !record.phase.isActive {
                if caller?.archived == true || target?.archived == true { return nil }
                if caller == nil && target == nil { return nil }
            }
            return ResolvedHandoff(record: record, caller: caller, target: target)
        }
    }

    var body: some View {
        let items = handoffs
        let activeCount = items.filter(\.record.phase.isActive).count
        let visible: [ResolvedHandoff] = {
            if expanded { return items }
            let active = items.filter(\.record.phase.isActive)
            let recent = items.filter { !$0.record.phase.isActive }.prefix(max(0, 2 - active.count))
            return active + recent
        }()
        let hiddenCount = max(0, items.count - visible.count)
        return SectionCard(accentTint: activeCount > 0 ? .green : .indigo) {
            VStack(alignment: .leading, spacing: items.isEmpty ? 10 : 12) {
                HStack(spacing: 8) {
                    BentoIconBadge(tint: activeCount > 0 ? .green : .indigo) {
                        Image(systemName: "arrow.trianglehead.2.clockwise.rotate.90")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(activeCount > 0 ? Color.green : Color.indigo)
                    }
                    Text(lang.text("Handoffs")).font(.headline).lineLimit(1)
                    if activeCount > 0 {
                        HStack(spacing: 5) {
                            PulsingDot(color: .green)
                            Text(lang.text("%@ active", lang.number(activeCount)))
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.green)
                        }
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(Color.green.opacity(0.14), in: Capsule())
                    }
                    Spacer(minLength: 6)
                    Text(lang.text(items.isEmpty ? "Idle" : "Last 24 hours"))
                        .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }

                if items.isEmpty {
                    Text(lang.text("No recent Codex and Antigravity handoffs. Ask either agent in a connected project to start or continue a chat in the other."))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if activeCount > 0 {
                    TimelineView(.periodic(from: .now, by: 1)) { clock in
                        rows(visible, at: clock.date)
                    }
                } else {
                    rows(visible, at: Date())
                }

                if hiddenCount > 0 || (expanded && items.count > 2) {
                    Button {
                        withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
                            expanded.toggle()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(expanded ? lang.text("Show less") : lang.text("Show %@ more", lang.number(hiddenCount)))
                                .font(.caption.weight(.medium))
                            Image(systemName: expanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 9, weight: .semibold))
                        }
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .background(Surface.innerTile, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.22), value: items.map(\.id))
    }

    private func rows(_ items: [ResolvedHandoff], at now: Date) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(items) { item in
                HandoffRow(record: item.record, caller: item.caller, target: item.target, now: now)
            }
        }
    }
}

private struct HandoffRow: View {
    @Environment(\.appLanguage) private var lang
    @EnvironmentObject private var store: AppStore
    let record: AgentLoopRecord
    let caller: Session?
    let target: Session?
    let now: Date

    private var statusColor: Color {
        switch record.phase {
        case .running: .green
        case .syncing: .orange
        case .completed: .secondary
        case .failed: .red
        case .deliveryUnconfirmed: .orange
        }
    }

    private var statusLabel: String {
        switch record.phase {
        case .running:
            let elapsed = max(0, Int(now.timeIntervalSince(record.startedAt)))
            return lang.text("Running · %@s", lang.number(elapsed))
        case .syncing:
            return lang.text("Syncing")
        case .completed:
            return lang.text("Completed")
        case .failed:
            return lang.text("Failed")
        case .deliveryUnconfirmed:
            return lang.text("Unconfirmed")
        }
    }

    private var projectLabel: String? {
        let root = record.projectPath ?? target?.roots.first ?? caller?.roots.first
        return root.map { URL(fileURLWithPath: $0).lastPathComponent }
    }

    private var summaryText: String? {
        if record.phase.isActive, let prompt = record.promptPreview, !prompt.isEmpty {
            return prompt
        }
        if let title = target?.title, !title.isEmpty, title != "Untitled session" {
            return title
        }
        if let title = caller?.title, !title.isEmpty, title != "Untitled session" {
            return title
        }
        return record.promptPreview
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if record.phase == .running {
                    PulsingDot(color: .green)
                } else {
                    Circle().fill(statusColor.opacity(0.85)).frame(width: 6, height: 6)
                }
                HStack(spacing: 4) {
                    AgentIcon(agent: record.direction.sourceAgent, size: 13)
                    Image(systemName: "arrow.right")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                    AgentIcon(agent: record.direction.targetAgent, size: 13)
                }
                if let projectLabel {
                    Text(verbatim: projectLabel)
                        .font(.caption.weight(.semibold)).foregroundStyle(.primary)
                        .lineLimit(1).truncationMode(.tail)
                }
                Spacer(minLength: 6)
                Text(statusLabel)
                    .font(.caption2.weight(record.phase.isActive ? .semibold : .medium))
                    .foregroundStyle(record.phase.isActive ? statusColor : .secondary)
                    .monospacedDigit().lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }

            if let error = record.error, record.phase == .failed {
                Text(verbatim: error)
                    .font(.caption).foregroundStyle(.red)
                    .lineLimit(2)
            } else if let summaryText {
                Text(verbatim: summaryText)
                    .font(.caption).foregroundStyle(.primary.opacity(0.82))
                    .lineLimit(1).truncationMode(.tail)
            }

            HStack(spacing: 6) {
                if !record.phase.isActive {
                    Text(lang.timestamp(record.updatedAt))
                        .font(.caption2).foregroundStyle(.tertiary)
                        .lineLimit(1).minimumScaleFactor(0.8)
                } else if let model = record.model {
                    Text(verbatim: model).font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                }
                Spacer(minLength: 4)
                if let callerURL = URL(string: record.callerURI) {
                    handoffChip(agent: record.direction.sourceAgent, url: callerURL, title: caller?.title)
                }
                if let targetString = record.targetURI, let targetURL = URL(string: targetString) {
                    handoffChip(agent: record.direction.targetAgent, url: targetURL, title: target?.title, isTarget: true)
                }
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(record.phase.isActive ? Color.green.opacity(0.06) : Surface.innerTile)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(record.phase.isActive ? Color.green.opacity(0.22) : Color.primary.opacity(0.04), lineWidth: 0.75)
        }
    }

    private func handoffChip(agent: Agent, url: URL, title: String?, isTarget: Bool = false) -> some View {
        Button { store.receive(url) } label: {
            HStack(spacing: 4) {
                AgentIcon(agent: agent, size: 11)
                Text(verbatim: agent.name)
                    .font(.caption2.weight(.medium)).foregroundStyle(.primary)
                    .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                if isTarget {
                    Image(systemName: "arrow.up.forward")
                        .font(.system(size: 8, weight: .semibold)).foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(Surface.card, in: Capsule())
            .overlay { Capsule().strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.6) }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(title.map { "\(agent.name) · \($0)" } ?? agent.name)
    }
}

private struct PulsingDot: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let color: Color
    @ViewState private var pulsing = false

    var body: some View {
        ZStack {
            if !reduceMotion {
                Circle()
                    .fill(color.opacity(0.32))
                    .frame(width: 11, height: 11)
                    .scaleEffect(pulsing ? 1.35 : 0.75)
                    .opacity(pulsing ? 0 : 0.8)
                    .animation(.easeOut(duration: 1.4).repeatForever(autoreverses: false), value: pulsing)
            }
            Circle().fill(color).frame(width: 7, height: 7)
        }
        .frame(width: 11, height: 11)
        .onAppear { pulsing = true }
    }
}
