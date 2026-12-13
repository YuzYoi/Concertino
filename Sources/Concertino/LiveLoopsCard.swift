import AppKit
import SwiftUI
import ConcertinoCore

extension AutoHandoffs {
    // Keep an existing opt-in revocable when its desktop bridge goes offline.
    // Never transfer it to a new project that reuses the same folder.
    func switchTarget(path: String, connection: DesktopProjectConnection?) -> String? {
        switch connection {
        case .connected(let id): id
        case .offline(let id), .update(let id), .available(let id), .recoverable(let id):
            isEnabled(path: path, project: id) ? id : nil
        case .missing, .conflict, nil: nil
        }
    }
}

/// The next useful step must belong to a project the user can actually open.
enum HandoffSetup: Equatable {
    case ready, checking, needsSharedFolder
    case project(path: String, reason: String, agent: Agent? = nil)

    struct Row: Identifiable {
        let project: Project
        let target: String?
        let status: HandoffSetup
        var id: String { project.path }
    }

    func rows(projects: [Project], connections: [String: DesktopProjectConnection],
              links: [String: ProjectLinkStatus], auto: AutoHandoffs) -> [Row] {
        projects.compactMap { project in
            if let id = auto.switchTarget(path: project.path, connection: connections[project.path]) {
                let status = Self(projects: [project], connections: connections, links: links)
                return Row(project: project, target: id, status: status)
            }
            guard case .project(let path, _, _) = self, path == project.path else { return nil }
            return Row(project: project, target: nil, status: self)
        }
    }

    func description(in lang: AppLanguage) -> String {
        switch self {
        case .ready: lang.text("Connected")
        case .checking: lang.text("Checking MCP configuration")
        case .needsSharedFolder: lang.text("Open the same folder in Codex and Antigravity.")
        case let .project(_, reason, agent):
            [agent?.name, lang.text(reason)].compactMap { $0 }.joined(separator: " · ")
        }
    }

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
    static let compactSpacing: CGFloat = 4
    static let compactRowHeight: CGFloat = 28
    @Environment(\.appLanguage) private var lang
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var store: AppStore
    @Binding var expanded: Bool
    let paired: Bool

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
        let tint = activeCount > 0 ? AppPalette.emerald : AppPalette.iris
        let setup = HandoffSetup(projects: store.library.projects, connections: store.desktopConnections,
                                 links: store.projectLinks)

        let projects = setup.rows(projects: store.library.projects, connections: store.desktopConnections,
                                  links: store.projectLinks, auto: store.autoHandoffs)

        let available = projects.filter { $0.target != nil || activeCount == 0 }
        let singleProject = available.count == 1 ? available.first?.project.path : nil
        let hasDetails = available.count > 1 || !items.isEmpty
        return SectionCard(accentTint: tint) {
            VStack(alignment: .leading, spacing: 8) {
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
                        Text(lang.number(items.count)).font(.caption).foregroundStyle(.secondary).help(lang.text("Last 24 hours"))
                    }
                    CardHelpButton(
                        label: lang.text("How handoffs work"),
                        message: lang.text("With Auto off, ask for a review in chat. With Auto on, either agent can suggest one. Approve in the original chat to use the other agent’s quota.")
                    )
                    if hasDetails {
                        OverviewDisclosure(expanded: $expanded, title: lang.text("Handoffs"))
                    }
                }
                .frame(height: OverviewDisclosure.headerHeight)
                VStack(alignment: .leading, spacing: expanded || items.isEmpty ? 8 : Self.compactSpacing) {
                    ForEach(available.prefix(expanded ? available.count : 1)) { row in
                        projectRow(row, compact: !expanded && !items.isEmpty)
                    }
                    if items.isEmpty && available.isEmpty {
                        Text(setup.description(in: lang)).font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if activeCount > 0 {
                        TimelineView(.periodic(from: .now, by: 1)) { clock in
                            rows(items, singleProject: singleProject, at: clock.date)
                        }
                    } else if !items.isEmpty {
                        rows(items, singleProject: singleProject, at: Date())
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: paired ? OverviewDisclosure.previewHeight : nil, alignment: .leading)
            }
        }
        .onChange(of: hasDetails) { _, more in if !more { expanded = false } }
        .animation(reduceMotion ? nil : AppMotion.interactive, value: items.map(\.id))
        .animation(reduceMotion ? nil : AppMotion.hover, value: setup)
    }

    private func projectRow(_ row: HandoffSetup.Row, compact: Bool) -> some View {
        let path = row.project.path
        let label = store.projectLabel(for: path)
        let pending = store.pendingConnections[path]
        let ready = row.status == .ready && pending == nil
        let status = pending.map { lang.text($0.rawValue) } ?? row.status.description(in: lang)
        let automatic = row.target.map { id in
            Binding(
                get: { store.autoHandoffs.isEnabled(path: path, project: id) },
                set: { store.setAutoHandoffs($0, path: path, project: id) }
            )
        }
        return HandoffProjectRow(label: label, path: path, status: status, ready: ready, automatic: automatic, compact: compact) {
            store.select(.project(path), recordHistory: true)
        }
    }

    private func rows(_ items: [ResolvedHandoff], singleProject: String?, at now: Date) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(items.prefix(expanded ? items.count : 1)) { item in
                HandoffRow(record: item.record, caller: item.caller, target: item.target,
                           now: now, compact: !expanded, singleProject: singleProject)
            }
        }
    }
}

struct HandoffProjectRow: View {
    @Environment(\.appLanguage) private var lang
    let label: String
    let path: String
    let status: String
    let ready: Bool
    let automatic: Binding<Bool>?
    var compact = false
    let open: () -> Void

    private let entryInset: CGFloat = 6
    private let iconWidth: CGFloat = 18
    private let iconSpacing: CGFloat = 8
    private let controlHeight: CGFloat = 28

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 0) {
                    projectButton.fixedSize()
                    Spacer(minLength: 10)
                    connection.fixedSize()
                }

                VStack(alignment: .leading, spacing: 1) {
                    projectButton.help(displayPath(path))
                    connection.padding(.leading, iconWidth + iconSpacing)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let automatic {
                Toggle(isOn: automatic) {
                    Text(lang.text("Auto")).font(.callout).foregroundStyle(.secondary)
                }
                .toggleStyle(.switch)
                .controlSize(.mini)
                .fixedSize()
                .frame(minHeight: controlHeight)
                .disabled(!ready && !automatic.wrappedValue)
                .accessibilityLabel(lang.text("Suggest reviews for %@", label))
                .help(lang.text("Ask before sending a review to the other agent."))
            }
        }
    }

    private var projectButton: some View {
        Button(action: open) {
            HStack(spacing: iconSpacing) {
                Image(systemName: "folder").foregroundStyle(.secondary)
                    .frame(width: iconWidth)
                HStack(spacing: 5) {
                    Text(verbatim: label).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                    Image(systemName: "chevron.forward")
                        .font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, entryInset)
            .frame(minHeight: controlHeight)
        }
        .buttonStyle(DetailRowStyle())
        .accessibilityLabel(lang.text("Open project %@", label))
        .accessibilityValue(status)
        .padding(.leading, -entryInset)
    }

    private var connection: some View {
        HStack(spacing: 5) {
            Circle().fill(ready ? AppPalette.emerald : Color.secondary).frame(width: 6, height: 6)
            Text(verbatim: status).font(.subheadline).foregroundStyle(.secondary)
                .lineLimit(compact ? 1 : nil).help(status)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityHidden(true)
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
    let compact: Bool
    let singleProject: String?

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

    private var statusLabel: String {
        switch record.phase {
        case .running:
            return lang.text("Running · %@", lang.duration(now.timeIntervalSince(record.startedAt)))
        case .syncing:
            return lang.text("Syncing")
        case .awaitingRetry:
            return lang.text("Awaiting retry")
        case .endedWithoutReply:
            return lang.text("Ended without reply")
        case .completed:
            let elapsed = record.updatedAt.timeIntervalSince(record.startedAt)
            return !compact && elapsed >= 2 ? lang.text("Completed · %@", lang.duration(elapsed)) : lang.text("Completed")
        case .failed:
            return lang.text("Failed")
        case .deliveryUnconfirmed:
            return lang.text("Unconfirmed")
        }
    }

    private var projectLabel: String? {
        let root = record.projectPath ?? target?.roots.first ?? caller?.roots.first
        guard root != singleProject else { return nil }
        return root.map(store.projectLabel(for:))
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

    private var title: String? {
        if let projectLabel { return projectLabel }
        if record.isIndependentReview { return lang.text("Independent review") }
        return compact ? summaryText : nil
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
                if let title {
                    Text(verbatim: title)
                        .font(.callout.weight(.medium))
                        .lineLimit(1).truncationMode(.tail)
                        .help([projectLabel, summaryText].compactMap { $0 }.joined(separator: "\n"))
                }
                Spacer(minLength: 6)
                Text(statusLabel)
                    .font(.caption2.weight(record.phase.isActive ? .semibold : .medium))
                    .foregroundStyle(record.phase.isActive ? statusColor : .secondary)
                    .monospacedDigit().lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }

            if !compact {
                HStack(spacing: 10) {
                    if let error = record.error, record.phase == .failed {
                        Text(verbatim: error).foregroundStyle(AppPalette.coral).lineLimit(2).help(error)
                    } else if let summaryText {
                        Text(verbatim: summaryText).lineLimit(1).help(summaryText)
                    }
                    Spacer(minLength: 0)
                    if !record.phase.isActive {
                        Text(lang.timestamp(record.updatedAt)).fixedSize()
                    } else if let model = record.model {
                        Text(verbatim: model).lineLimit(1).help(model)
                    }
                }
                .font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .frame(minHeight: compact ? LiveLoopsCard.compactRowHeight : nil)
        .accessibilityElement(children: .combine)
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
