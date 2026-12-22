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
            case .antigravityHookIssue(let hook):
                self = .project(path: path, reason: hook.issue?.title ?? "Unverified", agent: .antigravity)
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
    static let compactSpacing: CGFloat = 6
    static let compactRowHeight: CGFloat = 24
    @Environment(\.appLanguage) private var lang
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var store: AppStore
    @Binding var expanded: Bool
    let paired: Bool
    let wide: Bool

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
        let previewLimit = items.isEmpty ? 2 : 1
        let twoProjects = !expanded && items.isEmpty && available.count >= 2
        let hasDetails = available.count > previewLimit || !items.isEmpty
        let spacing: CGFloat = twoProjects ? 4 : (expanded || items.isEmpty ? 8 : Self.compactSpacing)
        return SectionCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    CardIcon(kind: .handoffs, color: tint)
                    Text(lang.text("Handoffs")).font(AppTypography.sectionTitle).lineLimit(1)
                    CardHelpButton(
                        label: lang.text("How handoffs work"),
                        message: lang.text("Ask for a review in chat. Auto lets either agent suggest one. Approving it uses the other agent’s quota.")
                    )
                    Spacer(minLength: 4)
                    if activeCount > 1 {
                        Text(lang.text("%@ active", lang.number(activeCount)))
                            .font(.subheadline).foregroundStyle(.secondary)
                    } else if expanded && !items.isEmpty {
                        Text(lang.text("Last 24 hours")).font(.subheadline).foregroundStyle(.secondary)
                    }
                    if hasDetails {
                        OverviewDisclosure(expanded: $expanded, title: lang.text("Handoffs"))
                    }
                }
                .frame(height: OverviewDisclosure.headerHeight)
                VStack(alignment: .leading, spacing: spacing) {
                    ForEach(available.prefix(expanded ? available.count : previewLimit)) { row in
                        projectRow(row, compact: !expanded && (!items.isEmpty || twoProjects),
                                   showRoute: singleProject != nil && items.isEmpty)
                    }
                    if items.isEmpty && available.isEmpty {
                        Text(setup.description(in: lang)).font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !available.isEmpty && !items.isEmpty { Hairline() }
                    if activeCount > 0 && store.isShowing(.overview) {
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

    private func projectRow(_ row: HandoffSetup.Row, compact: Bool, showRoute: Bool) -> some View {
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
        return HandoffProjectRow(label: label, path: path, status: status, ready: ready, automatic: automatic,
                                 compact: compact, expanded: expanded, showRoute: showRoute) {
            store.select(.project(path), recordHistory: true)
        }
    }

    private func rows(_ items: [ResolvedHandoff], singleProject: String?, at now: Date) -> some View {
        Grid(alignment: .trailing, horizontalSpacing: 18, verticalSpacing: 0) {
            ForEach(items.prefix(expanded ? items.count : 1)) { item in
                HandoffRow(record: item.record, caller: item.caller, target: item.target, now: now,
                           compact: !expanded, wide: wide, singleProject: singleProject)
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
    var expanded = false
    var showRoute = false
    let open: () -> Void

    private let entryInset: CGFloat = 6
    private let controlHeight: CGFloat = 28

    var body: some View {
        if showRoute && ready {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 12) {
                    projectButton.help(displayPath(path))
                    Spacer(minLength: 0)
                    reviewSwitch
                }
                Hairline()
                HStack(spacing: 10) {
                    ViewThatFits(in: .horizontal) {
                        route(names: true)
                        route(names: false)
                    }
                    Spacer(minLength: 0)
                    connection
                }.frame(minHeight: 22)
            }
        } else {
            projectRow
        }
    }

    private func route(names: Bool) -> some View {
        HStack(spacing: 5) {
            AgentIcon(agent: .codex, size: .inline)
            if names { Text(Agent.codex.name) }
            Image(systemName: "arrow.left.arrow.right").font(.caption2)
                .foregroundStyle(.secondary).padding(.horizontal, 2)
            AgentIcon(agent: .antigravity, size: .inline)
            if names { Text(Agent.antigravity.name) }
        }
        .font(.callout).fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(lang.text("Codex and Antigravity"))
    }

    private var projectRow: some View {
        HStack(spacing: 16) {
            ViewThatFits(in: .horizontal) {
                if compact && ready {
                    HStack(spacing: 8) {
                        projectButton
                        Spacer(minLength: 0)
                        connection.fixedSize()
                    }
                } else if expanded {
                    HStack(spacing: 14) {
                        projectButton
                        connection
                    }
                    .fixedSize()
                }
                VStack(alignment: .leading, spacing: compact ? 0 : 2) {
                    projectButton
                    connection
                }
            }
            .help(displayPath(path))
            .frame(maxWidth: .infinity, alignment: .leading)

            reviewSwitch
        }
    }

    @ViewBuilder private var reviewSwitch: some View {
        if let automatic {
            Toggle(isOn: automatic) {
                Text(lang.text("Manual")).hidden()
                    .overlay(alignment: .trailing) {
                        Text(lang.text(automatic.wrappedValue ? "Auto" : "Manual")).fixedSize()
                    }
                    .font(.callout).foregroundStyle(.secondary)
            }
            .toggleStyle(AppSwitchStyle(labeled: true))
            .controlSize(.mini)
            .fixedSize()
            .frame(minHeight: controlHeight)
            .disabled(!ready && !automatic.wrappedValue)
            .accessibilityLabel(lang.text("Suggest reviews for %@", label))
            .accessibilityValue(lang.text(automatic.wrappedValue ? "Auto" : "Manual"))
            .help(lang.text("Suggest a review for regressions or conflicting tests. Send only after approval."))
        }
    }

    private var projectButton: some View {
        Button(action: open) {
            HStack(spacing: 5) {
                Text(verbatim: label).font(.body).lineLimit(1)
                    .truncationMode(label.contains("/") ? .middle : .tail)
                Image(systemName: "chevron.forward")
                    .font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, entryInset)
            .frame(minHeight: 21)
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

extension AgentLoopRecord.Phase {
    func label(in lang: AppLanguage) -> String {
        switch self {
        case .running: lang.text("Running")
        case .syncing: lang.text("Syncing")
        case .awaitingRetry: lang.text("Awaiting retry")
        case .endedWithoutReply: lang.text("Ended without reply")
        case .completed: lang.text("Completed")
        case .replied: lang.text("Replied")
        case .failed: lang.text("Failed")
        case .deliveryUnconfirmed: lang.text("Unconfirmed")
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
    let compact: Bool
    let wide: Bool
    let singleProject: String?

    private var statusColor: Color {
        switch record.phase {
        case .running: scheme == .light ? Color(red: 0.01, green: 0.44, blue: 0.28) : AppPalette.emerald
        case .syncing, .awaitingRetry: AppPalette.amber
        case .endedWithoutReply: .secondary
        case .completed, .replied: .secondary
        case .failed: AppPalette.coral
        case .deliveryUnconfirmed: AppPalette.amber
        }
    }

    private var statusLabel: String {
        record.phase == .running && compact ? lang.text("Running · %@", elapsed) : record.phase.label(in: lang)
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

    private var elapsed: String {
        let end = record.phase.isActive ? now : record.updatedAt
        return lang.duration(end.timeIntervalSince(record.startedAt), compact: true)
    }

    private var direction: some View {
        HStack(spacing: 4) {
            AgentIcon(agent: record.direction.sourceAgent, size: .inline)
            Image(systemName: "arrow.right")
                .font(.system(size: 8, weight: .bold)).foregroundStyle(.tertiary)
            AgentIcon(agent: record.direction.targetAgent, size: .inline)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(lang.text("From %@ to %@", record.direction.sourceAgent.name, record.direction.targetAgent.name))
    }

    private var status: some View {
        HStack(spacing: 5) {
            if record.phase == .running { PulsingDot(color: AppPalette.emerald) }
            if record.phase == .failed || record.phase == .deliveryUnconfirmed {
                Image(systemName: "exclamationmark.triangle").font(.caption).accessibilityHidden(true)
            }
            if record.phase == .replied {
                Text(verbatim: statusLabel)
                    .help(lang.text("A reply was found, but the final handoff receipt is missing."))
            } else {
                Text(verbatim: statusLabel)
            }
        }
        .foregroundStyle(statusColor)
        .font(.subheadline).monospacedDigit().fixedSize()
    }

    private var duration: some View {
        Text(verbatim: elapsed).frame(minWidth: 65, alignment: .trailing)
            .font(.subheadline).monospacedDigit().foregroundStyle(.secondary).fixedSize()
    }

    private var time: some View {
        let date = record.phase.isActive ? record.startedAt : record.updatedAt
        let timestamp = lang.timestamp(date)
        let today = Calendar.current.isDate(date, inSameDayAs: now)
        return Text(verbatim: today ? lang.compactDateOrTime(date, relativeTo: now) : timestamp)
            .frame(minWidth: 58, alignment: .trailing)
            .font(.subheadline).monospacedDigit().foregroundStyle(.secondary).fixedSize()
            .help(timestamp).accessibilityLabel(timestamp)
    }

    private var summary: some View {
        let review = record.isSuggestedReview ? lang.text("Auto") : record.isIndependentReview ? lang.text("Independent review") : nil
        let title = compact ? projectLabel ?? review ?? summaryText : summaryText ?? review ?? projectLabel
        return HStack(alignment: .top, spacing: 10) {
            direction.frame(width: 44, height: 16)
            VStack(alignment: .leading, spacing: 3) {
                if let title {
                    Text(verbatim: title).font(.callout).lineLimit(compact ? 1 : 2)
                        .fixedSize(horizontal: false, vertical: true)
                        .help([projectLabel, review, summaryText].compactMap { $0 }.joined(separator: "\n"))
                }
                if !compact {
                    let detail = [projectLabel == title ? nil : projectLabel, record.isSuggestedReview && review != title ? review : nil,
                                  record.phase.isActive ? record.model : nil]
                        .compactMap { $0 }.joined(separator: " · ")
                    if !detail.isEmpty {
                        Text(verbatim: detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(1).help(detail)
                    }
                    if record.phase == .failed, let error = record.error {
                        Text(verbatim: error).font(.subheadline).foregroundStyle(AppPalette.coral).lineLimit(2).help(error)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func linked<Label: View>(@ViewBuilder _ label: () -> Label) -> some View {
        if let session = target ?? caller {
            Button { store.openInLibrary(session.id, rememberRoute: true) } label: {
                label().padding(.horizontal, 6)
            }
            .buttonStyle(DetailRowStyle()).padding(.horizontal, -6)
            .accessibilityHint(lang.text("Open session") + " · " + session.clientName)
        } else {
            label().accessibilityElement(children: .combine)
        }
    }

    var body: some View {
        if compact {
            linked {
                HStack(spacing: 8) {
                    summary
                    status
                }
                .frame(minHeight: LiveLoopsCard.compactRowHeight)
            }
        } else if wide {
            GridRow(alignment: .firstTextBaseline) {
                linked { summary.padding(.vertical, 7) }
                status
                duration
                time
            }
        } else {
            linked {
                VStack(alignment: .leading, spacing: 5) {
                    summary
                    HStack(spacing: 12) {
                        status
                        Spacer(minLength: 0)
                        duration
                        time
                    }
                    .padding(.leading, 54)
                }
                .padding(.vertical, 6)
            }
        }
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
