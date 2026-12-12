import AppKit
import SwiftUI
import ConcertinoCore

/// The next useful step must belong to a project the user can actually open.
enum HandoffSetup: Equatable {
    case ready, checking, needsSharedFolder
    case project(path: String, reason: String, agent: Agent? = nil)

    init(projects: [Project], connections: [String: DesktopProjectConnection], links: [String: ProjectLinkStatus]) {
        let paths = projects.map(\.path)
        if paths.contains(where: { links[$0] == .connected && connections[$0]?.isConnected == true }) {
            self = .ready
            return
        }
        // Fix an existing connection before suggesting a new one. A project
        // with only a Codex registration can lack any Connect control.
        if let path = paths.first(where: { connections[$0]?.isConnected == true }) {
            switch links[path] {
            case .hookIssue(let hook):
                self = .project(path: path, reason: hook.issue?.title ?? "Unverified", agent: .codex)
            case .otherBuild(let agent):
                self = .project(path: path, reason: "Other build", agent: agent)
            case .waitingForClients:
                self = .project(path: path, reason: "Check MCP connections")
            default: self = .checking
            }
            return
        }
        for path in paths {
            switch connections[path] {
            case .offline: self = .project(path: path, reason: "Offline", agent: .antigravity)
            case .update: self = .project(path: path, reason: "Update required", agent: .antigravity)
            default: continue
            }
            return
        }
        for project in projects where project.agents.contains(.codex) {
            switch connections[project.path] {
            case .available, .recoverable:
                self = .project(path: project.path, reason: "Connect a project")
                return
            default: continue
            }
        }
        if let path = paths.first(where: { connections[$0] == .conflict }) {
            self = .project(path: path, reason: "Check Antigravity project")
        } else {
            self = paths.contains(where: { connections[$0] == nil }) ? .checking : .needsSharedFolder
        }
    }
}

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
        // The monitor places active turns first, then problems, then completed turns.
        let needsAttention = items.contains { $0.record.phase.needsAttention }
        let previewCount = max(2, activeCount + (needsAttention ? 1 : 0))
        let visible = expanded ? items : Array(items.prefix(previewCount))
        let hiddenCount = max(0, items.count - previewCount)
        let tint = activeCount > 0 ? AppPalette.emerald : AppPalette.iris
        let setup = HandoffSetup(projects: store.library.projects, connections: store.desktopConnections,
                                 links: store.projectLinks)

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
                    }
                    CardHelpButton(
                        label: lang.text("How handoffs work"),
                        message: lang.text("With Auto off, ask for a review in chat. With Auto on, either agent can suggest one. Approve in the original chat to use the other agent’s quota.")
                    )
                }

                ForEach(store.library.projects) { project in
                    if case let .connected(id) = store.desktopConnections[project.path] {
                        handoffSwitch(for: project, id: id)
                    }
                }

                if items.isEmpty {
                    setupHint(setup)
                } else if activeCount > 0 {
                    TimelineView(.periodic(from: .now, by: 1)) { clock in
                        rows(visible, at: clock.date)
                    }
                } else {
                    rows(visible, at: Date())
                }

                if hiddenCount > 0 {
                    ExpandListButton(expanded: $expanded, hiddenCount: hiddenCount)
                }

                if !items.isEmpty, activeCount == 0, case .project = setup {
                    setupHint(setup)
                }
            }
        }
        .animation(reduceMotion ? nil : AppMotion.interactive, value: items.map(\.id))
        .animation(reduceMotion ? nil : AppMotion.hover, value: setup)
    }

    private func handoffSwitch(for project: Project, id: String) -> some View {
        let path = project.path
        let label = store.duplicateProjectNames.contains(project.name) ? displayPath(path) : project.name
        let enabled = store.autoHandoffs.isEnabled(path: path, project: id)
        let ready = store.projectLinks[path] == .connected && store.pendingConnections[path] == nil
        return HStack(spacing: 7) {
            Image(systemName: "folder").foregroundStyle(.secondary).accessibilityHidden(true)
            Text(verbatim: label).lineLimit(1).truncationMode(.middle).help(displayPath(path))
            Spacer(minLength: 6)
            Toggle(isOn: Binding(
                get: { enabled },
                set: { store.setAutoHandoffs($0, path: path, project: id) }
            )) {
                Text(lang.text("Auto")).font(.callout).foregroundStyle(.secondary)
            }
            .toggleStyle(.switch)
            .controlSize(.mini)
            .fixedSize()
            .disabled(!ready && !enabled)
            .accessibilityLabel(lang.text("Suggest reviews for %@", label))
            .help(lang.text("Ask before sending a review to the other agent."))
        }
        .font(.callout)
        .frame(minHeight: DesignTokens.sessionMetadataHeight)
    }

    private func setupHint(_ setup: HandoffSetup) -> some View {
        Group {
            switch setup {
            case .ready: EmptyView()
            case .checking:
                Text(lang.text("Checking MCP configuration"))
            case .needsSharedFolder:
                Text(lang.text("Open the same folder in Codex and Antigravity."))
            case let .project(path, reason, agent):
                let status = Text(verbatim: [agent?.name, lang.text(reason)].compactMap { $0 }.joined(separator: " · "))
                let name = URL(fileURLWithPath: path).lastPathComponent
                let label = store.duplicateProjectNames.contains(name) ? displayPath(path) : name
                let openProject = Button { store.select(.project(path), recordHistory: true) } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "folder")
                        Text(verbatim: label).lineLimit(1).truncationMode(.middle)
                        Image(systemName: "chevron.forward").font(.caption2)
                    }
                    .fontWeight(.medium).foregroundStyle(Color.primary)
                }
                .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 12))
                .help(displayPath(path))
                .accessibilityLabel(lang.text("Open project %@", label))
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 0) {
                        status.fixedSize()
                        Spacer(minLength: 8)
                        openProject.fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        status
                        openProject
                    }
                }
            }
        }
        .font(.callout).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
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
    @Environment(\.colorScheme) private var scheme
    @EnvironmentObject private var store: AppStore
    let record: AgentLoopRecord
    let caller: Session?
    let target: Session?
    let now: Date

    private var statusColor: Color {
        switch record.phase {
        case .running: scheme == .light ? Color(red: 0.01, green: 0.44, blue: 0.28) : AppPalette.emerald
        case .syncing, .awaitingRetry: AppPalette.amber
        case .endedWithoutReply: .secondary
        case .completed: .secondary
        case .failed: AppPalette.coral
        case .deliveryUnconfirmed: AppPalette.amber
        }
    }

    private var openLabel: String {
        record.direction.targetAgent == .antigravity
            ? lang.text("Open project in Antigravity")
            : lang.text("Open in %@", record.direction.targetAgent.name)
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
            return record.isIndependentReview ? lang.text("Independent review · %@", prompt) : prompt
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

            HStack(spacing: 5) {
                if !record.phase.isActive {
                    ViewThatFits(in: .horizontal) {
                        Text(lang.timestamp(record.updatedAt)).fixedSize()
                        Text(lang.compactDateOrTime(record.updatedAt, relativeTo: now))
                    }
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    .help(lang.timestamp(record.updatedAt))
                } else if let model = record.model {
                    Text(verbatim: model).font(.caption2).foregroundStyle(.secondary).lineLimit(1).help(model)
                }
                Spacer(minLength: 4)
                if let callerURL = URL(string: record.callerURI) {
                    sessionButton(agent: record.direction.sourceAgent, url: callerURL, title: caller?.title)
                }
                if let targetString = record.targetURI, let targetURL = URL(string: targetString) {
                    sessionButton(agent: record.direction.targetAgent, url: targetURL, title: target?.title)
                }
                if let nativeLink = target?.originalLink {
                    Button { NSWorkspace.shared.open(nativeLink) } label: {
                        Image(systemName: "arrow.up.forward.app")
                            .font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                            .frame(width: 14)
                    }
                    .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 9))
                    .accessibilityLabel(openLabel)
                    .help(openLabel)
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
            Button(lang.text("Copy session link")) {
                store.copy(record.targetURI ?? record.callerURI, feedback: "Session link copied")
            }
            if let nativeLink = target?.originalLink {
                Button(openLabel) { NSWorkspace.shared.open(nativeLink) }
            }
        }
    }

    private func sessionButton(agent: Agent, url: URL, title: String?) -> some View {
        let label = lang.text("View %@ in Concertino", agent.name)
        return Button { store.receive(url) } label: {
            Text(verbatim: agent.name).font(.caption.weight(.medium))
                .foregroundStyle(Color.accentColor).fixedSize()
        }
        .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 11))
        .accessibilityLabel(label)
        .help(title.map { label + "\n" + $0 } ?? label)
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
