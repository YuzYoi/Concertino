import AppKit
import SwiftUI
import ConcertinoCore

struct LiveLoopsCard: View {
    @Environment(\.appLanguage) private var lang
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var store: AppStore
    @ViewState private var expanded = false
    @ViewState private var quickDirection: AgentLoopRecord.Direction = .antigravityToCodex
    @ViewState private var selectedProjectPath: String?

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

    private var connectedProjects: [Project] {
        store.library.projects.filter { store.projectLinks[$0.path] == .connected }
    }

    private var activeProject: Project? {
        if let path = selectedProjectPath, let match = connectedProjects.first(where: { $0.path == path }) {
            return match
        }
        return connectedProjects.first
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
            VStack(alignment: .leading, spacing: 11) {
                HStack(spacing: 8) {
                    CardIcon(kind: .handoffs, color: badgeTint)
                    Text(lang.text("Handoffs")).font(.headline).lineLimit(1)
                    if activeCount > 0 {
                        SummaryPill(
                            text: lang.text("%@ active", lang.number(activeCount)),
                            dot: AppPalette.emerald, tint: AppPalette.emerald
                        )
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

                quickHandoffBar
            }
        }
        .animation(reduceMotion ? nil : AppMotion.interactive, value: items.map(\.id))
    }

    private func projectLabel(_ project: Project) -> String {
        store.duplicateProjectNames.contains(project.name) ? displayPath(project.path) : project.name
    }

    @ViewBuilder
    private var quickHandoffBar: some View {
        if let project = activeProject {
            HStack(spacing: 6) {
                Button {
                    withAnimation(reduceMotion ? nil : AppMotion.interactive) {
                        quickDirection = quickDirection == .antigravityToCodex ? .codexToAntigravity : .antigravityToCodex
                    }
                } label: {
                    HStack(spacing: 4) {
                        AgentIcon(agent: quickDirection.sourceAgent, size: 12)
                        Image(systemName: "arrow.right")
                            .font(.system(size: 8.5, weight: .bold)).foregroundStyle(.tertiary)
                        AgentIcon(agent: quickDirection.targetAgent, size: 12)
                    }
                    .padding(.horizontal, 9).padding(.vertical, 4.5)
                    .background(Surface.innerTile, in: Capsule())
                    .overlay { Capsule().strokeBorder(Surface.rule, lineWidth: 0.5) }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(lang.text("Switch handoff direction"))
                .accessibilityLabel(lang.text("Switch handoff direction"))
                .accessibilityValue(lang.text("From %@ to %@", quickDirection.sourceAgent.name, quickDirection.targetAgent.name))

                if connectedProjects.count > 1 {
                    Menu {
                        ForEach(connectedProjects) { item in
                            Button {
                                selectedProjectPath = item.path
                            } label: {
                                if item.path == project.path { Label(projectLabel(item), systemImage: "checkmark") }
                                else { Text(verbatim: projectLabel(item)) }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Circle().fill(AppPalette.emerald).frame(width: 5.5, height: 5.5)
                            Text(verbatim: projectLabel(project)).font(.caption2.weight(.medium)).lineLimit(1)
                            Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 9).padding(.vertical, 4.5)
                        .background(Surface.innerTile, in: Capsule())
                        .overlay { Capsule().strokeBorder(Surface.rule, lineWidth: 0.5) }
                    }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                } else {
                    HStack(spacing: 4) {
                        Circle().fill(AppPalette.emerald).frame(width: 5.5, height: 5.5)
                        Text(verbatim: projectLabel(project)).font(.caption2.weight(.medium)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .padding(.horizontal, 4)
                }

                Spacer(minLength: 4)

                Button {
                    let target = quickDirection.targetAgent.name
                    let prompt = lang.text("Hand off this task to %@ in project %@ via Concertino.", target, projectLabel(project))
                    store.copy(prompt, feedback: "Handoff prompt copied")
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "doc.on.doc").font(.system(size: 9.5, weight: .semibold))
                        Text(lang.text("Copy prompt")).font(.caption2.weight(.medium)).lineLimit(1)
                    }
                    .foregroundStyle(.primary.opacity(0.86))
                    .padding(.horizontal, 9).padding(.vertical, 4.5)
                    .background(AppPalette.iris.opacity(0.10), in: Capsule())
                    .overlay { Capsule().strokeBorder(AppPalette.iris.opacity(0.20), lineWidth: 0.5) }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(lang.text("Copy a ready-to-paste handoff prompt"))
            }
            .padding(.top, 2)
        } else if let firstProject = store.library.projects.first {
            HStack {
                Button {
                    store.select(.project(firstProject.path), recordHistory: true)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "link.badge.plus").font(.system(size: 10, weight: .semibold)).foregroundStyle(AppPalette.emerald)
                        Text(lang.text("Connect a project to enable handoffs"))
                            .font(.caption2.weight(.medium)).foregroundStyle(.primary.opacity(0.84)).lineLimit(1)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 4.5)
                    .background(AppPalette.emerald.opacity(0.10), in: Capsule())
                    .overlay { Capsule().strokeBorder(AppPalette.emerald.opacity(0.20), lineWidth: 0.5) }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                Spacer(minLength: 0)
            }
        }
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
        case .syncing, .awaitingRetry: AppPalette.amber
        case .endedWithoutReply: .secondary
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
        case .awaitingRetry:
            return lang.text("Awaiting retry")
        case .endedWithoutReply:
            return lang.text("Ended without reply")
        case .completed:
            let secs = Int(record.updatedAt.timeIntervalSince(record.startedAt))
            return secs >= 2 ? lang.text("Completed · %@s", lang.number(secs)) : lang.text("Completed")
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
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(lang.text("From %@ to %@", record.direction.sourceAgent.name, record.direction.targetAgent.name))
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
                    .font(.caption).foregroundStyle(AppPalette.coral)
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
                if let nativeLink = target?.originalLink {
                    Button { NSWorkspace.shared.open(nativeLink) } label: {
                        Image(systemName: "arrow.up.forward.app")
                            .font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                            .frame(width: 22, height: 22)
                            .background(Surface.card, in: Circle())
                            .overlay { Circle().strokeBorder(Surface.rule, lineWidth: 0.5) }
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help(lang.text("Open in %@", record.direction.targetAgent.name))
                }
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(record.phase.isActive ? AppPalette.emerald.opacity(0.055) : Surface.innerTile)
        )
        .overlay {
            if record.phase.isActive {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(AppPalette.emerald.opacity(0.18), lineWidth: 0.5)
            }
        }
        .contextMenu {
            if let uri = record.targetURI ?? Optional(record.callerURI) {
                Button(lang.text("Copy session link")) { store.copy(uri, feedback: "Session link copied") }
            }
            if let nativeLink = target?.originalLink {
                Button(lang.text("Open in %@", record.direction.targetAgent.name)) { NSWorkspace.shared.open(nativeLink) }
            }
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
            .background(Surface.card, in: Capsule())
            .overlay { Capsule().strokeBorder(Surface.rule, lineWidth: 0.5) }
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
