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
        let byID = store.sessionsByID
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
        let badgeTint = activeCount > 0 ? AppPalette.emerald : AppPalette.iris
        return SectionCard(accentTint: badgeTint) {
            VStack(alignment: .leading, spacing: items.isEmpty ? 10 : 12) {
                HStack(spacing: 8) {
                    BentoIconBadge(tint: badgeTint) {
                        Image(systemName: "arrow.trianglehead.2.clockwise.rotate.90")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(badgeTint)
                    }
                    Text(lang.text("Handoffs")).font(.headline).lineLimit(1)
                    if activeCount > 0 {
                        HStack(spacing: 5) {
                            PulsingDot(color: AppPalette.emerald)
                            Text(lang.text("%@ active", lang.number(activeCount)))
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(AppPalette.emerald)
                        }
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(AppPalette.emerald.opacity(0.12), in: Capsule())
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
                    ExpandPillButton(expanded: $expanded, hiddenCount: hiddenCount)
                }
            }
        }
        .animation(reduceMotion ? nil : AppMotion.interactive, value: items.map(\.id))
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
        case .running: AppPalette.emerald
        case .syncing: AppPalette.amber
        case .completed: .secondary
        case .failed: AppPalette.coral
        case .deliveryUnconfirmed: AppPalette.amber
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
                    PulsingDot(color: AppPalette.emerald)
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
                .fill(record.phase.isActive ? AppPalette.emerald.opacity(0.055) : Surface.innerTile)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(record.phase.isActive ? AppPalette.emerald.opacity(0.20) : Color.primary.opacity(0.04), lineWidth: 0.75)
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
            .padding(.horizontal, 8).padding(.vertical, 3.5)
            .background {
                GlassSurface(shape: Capsule(), interactive: true)
                    .allowsHitTesting(false)
            }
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
