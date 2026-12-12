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
        // The monitor places active turns first, then problems, then completed turns.
        let needsAttention = items.contains { $0.record.phase.needsAttention }
        let previewCount = max(2, activeCount + (needsAttention ? 1 : 0))
        let visible = expanded ? items : Array(items.prefix(previewCount))
        let hiddenCount = max(0, items.count - previewCount)
        let tint = activeCount > 0 ? AppPalette.emerald : AppPalette.iris
        let project = activeProject

        return SectionCard(accentTint: tint) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    CardIcon(kind: .handoffs, color: tint)
                    Text(lang.text("Handoffs")).font(.headline).lineLimit(1)
                    Spacer(minLength: 6)
                    if activeCount > 0 {
                        SummaryLabel(
                            text: lang.text("%@ active", lang.number(activeCount)),
                            dot: AppPalette.emerald
                        )
                    } else if !items.isEmpty {
                        SummaryLabel(text: lang.text("Last 24 hours"))
                    } else if project != nil {
                        SummaryLabel(text: lang.text("Idle"))
                    }
                }

                if items.isEmpty && project == nil {
                    Text(lang.text("Ask Codex or Antigravity to continue a task in the other app."))
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if activeCount > 0 {
                    TimelineView(.periodic(from: .now, by: 1)) { clock in
                        rows(visible, at: clock.date)
                    }
                } else if !items.isEmpty {
                    rows(visible, at: Date())
                }

                if hiddenCount > 0 {
                    ExpandListButton(expanded: $expanded, hiddenCount: hiddenCount)
                }

                quickHandoffBar(project)
            }
        }
        .animation(reduceMotion ? nil : AppMotion.interactive, value: items.map(\.id))
    }

    private func projectLabel(_ project: Project) -> String {
        store.duplicateProjectNames.contains(project.name) ? displayPath(project.path) : project.name
    }

    @ViewBuilder
    private func quickHandoffBar(_ selection: Project?) -> some View {
        if let project = selection {
            HStack(spacing: 6) {
                Button {
                    withAnimation(reduceMotion ? nil : AppMotion.interactive) {
                        quickDirection = quickDirection == .antigravityToCodex ? .codexToAntigravity : .antigravityToCodex
                    }
                } label: {
                    HStack(spacing: 4) {
                        AgentIcon(agent: quickDirection.sourceAgent, size: 14)
                        Image(systemName: "arrow.right")
                            .font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                        AgentIcon(agent: quickDirection.targetAgent, size: 14)
                    }
                }
                .buttonStyle(InlineActionStyle())
                .help(lang.text("Switch handoff direction"))
                .accessibilityLabel(lang.text("Switch handoff direction"))
                .accessibilityValue(lang.text("From %@ to %@", quickDirection.sourceAgent.name, quickDirection.targetAgent.name))

                Hairline(axis: .vertical).frame(height: 13)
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
                            Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.secondary).accessibilityHidden(true)
                            Text(verbatim: projectLabel(project)).font(.callout).lineLimit(1).truncationMode(.middle)
                        }
                    }
                    .menuStyle(.button).buttonStyle(InlineActionStyle()).menuIndicator(.hidden)
                    .help(displayPath(project.path))
                } else {
                    Text(verbatim: projectLabel(project)).font(.callout).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).help(displayPath(project.path))
                }

                Spacer(minLength: 4)

                Button {
                    let target = quickDirection.targetAgent.name
                    let prompt = lang.text("Hand off this task to %@ in project %@ via Concertino.", target, projectLabel(project))
                    store.copy(prompt, feedback: "Handoff prompt copied")
                } label: {
                    Label(lang.text("Copy prompt"), systemImage: "doc.on.doc")
                        .font(.callout.weight(.medium)).foregroundStyle(Color.accentColor)
                }
                .buttonStyle(InlineActionStyle())
                .fixedSize(horizontal: true, vertical: false)
                .help(lang.text("Copy a ready-to-paste handoff prompt"))
            }
        } else if let firstProject = store.library.projects.first {
            Button {
                store.select(.project(firstProject.path), recordHistory: true)
            } label: {
                Label(lang.text("Connect a project"), systemImage: "link.badge.plus")
                    .font(.callout.weight(.medium)).foregroundStyle(Color.accentColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(InlineActionStyle())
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
                    sessionButton(agent: record.direction.sourceAgent, url: callerURL, title: caller?.title)
                }
                if let targetString = record.targetURI, let targetURL = URL(string: targetString) {
                    sessionButton(agent: record.direction.targetAgent, url: targetURL, title: target?.title, isTarget: true)
                }
                if let nativeLink = target?.originalLink {
                    Button { NSWorkspace.shared.open(nativeLink) } label: {
                        Image(systemName: "arrow.up.forward.app")
                            .font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                            .frame(width: 14)
                    }
                    .buttonStyle(InlineActionStyle())
                    .accessibilityLabel(lang.text("Open in %@", record.direction.targetAgent.name))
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

    private func sessionButton(agent: Agent, url: URL, title: String?, isTarget: Bool = false) -> some View {
        Button { store.receive(url) } label: {
            HStack(spacing: 4) {
                Text(verbatim: agent.name)
                    .font(.caption.weight(.medium))
                    .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                if isTarget {
                    Image(systemName: "arrow.up.forward")
                        .font(.system(size: 8, weight: .semibold)).foregroundStyle(.tertiary)
                }
            }
            .foregroundStyle(Color.accentColor)
        }
        .buttonStyle(InlineActionStyle())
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
