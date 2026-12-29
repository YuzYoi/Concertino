import ConcertinoCore
import SwiftUI

struct EnsembleProgress: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @ObservedObject var coordinator: EnsembleStore
    let run: EnsembleStore.Run

    var body: some View {
        let record = EnsembleRecord(run, phase: coordinator.phase)
        SectionCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    StudioRunStatus(flow: record.flow).font(AppTypography.sectionTitle)
                    if let designer = run.assignments[.designer] {
                        Hairline(axis: .vertical).frame(height: 12)
                        HStack(spacing: 5) {
                            Text(verbatim: EnsembleRole.designer.rawValue).foregroundStyle(.secondary)
                            AgentIcon(agent: designer, size: .inline)
                            Text(verbatim: designer.name)
                        }
                        .font(.callout).accessibilityElement(children: .combine)
                    }
                    Spacer()
                    if coordinator.phase.locked && coordinator.phase != .confirming {
                        Button(lang.text("Stop next steps")) {
                            coordinator.stop()
                        }.buttonStyle(InlineActionStyle())
                    }
                }
                EnsembleRecordBody(record: record).id(run.id)
                if case .notSent(let reason) = coordinator.phase {
                    Text(lang.text(reason.rawValue)).textSelection(.enabled)
                } else if case .failed(let message) = coordinator.phase, record.flow.writerBusy != true {
                    Text(lang.diagnostic(message)).textSelection(.enabled)
                } else if coordinator.phase == .stopped {
                    Text(lang.text("Sent tasks may still finish in the original clients.")).foregroundStyle(.secondary)
                }
                if coordinator.phase == .confirming {
                    Text(lang.text("Confirm to share the listed tasks and required results. Assigned clients use quota."))
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    ViewThatFits(in: .horizontal) {
                        HStack {
                            conversationLinks.fixedSize()
                            Spacer(minLength: 8)
                            confirmationActions
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            conversationLinks
                            confirmationActions.frame(maxWidth: .infinity, alignment: .trailing)
                        }
                    }
                } else {
                    conversationLinks
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var confirmationActions: some View {
        HStack(spacing: 6) {
            Button(lang.text("Cancel")) { coordinator.stop() }
                .buttonStyle(InlineActionStyle(inset: 10, minimumHeight: 30))
            Button(lang.text("Confirm and run")) { coordinator.approve() }
                .buttonStyle(InlineActionStyle(appearance: .primary, inset: 12))
        }
        .fixedSize()
    }

    /// Only this live run has verified session IDs. A saved run deliberately
    /// carries no such link. Never infer a recipient from a similar title.
    private var conversationLinks: some View {
        let sessions = Agent.allCases.compactMap { agent -> Session? in
            guard let session = run.sessions[agent], let current = store.sessionsByID[session.id],
                  current.roots.contains(run.request.project.path), current.sourceFile == session.sourceFile,
                  current.projectID == session.projectID, current.codexProjectID == session.codexProjectID,
                  store.workspace.enabledAgents.contains(agent) else { return nil }
            return current
        }
        return Group {
            if !sessions.isEmpty {
                HStack(spacing: 6) {
                    ForEach(sessions) { session in
                        let title = session.displayTitle(in: lang)
                        Button { store.openInLibrary(session.id, rememberRoute: true) } label: {
                            HStack(spacing: 5) {
                                AgentIcon(agent: session.agent, size: .inline)
                                Text(verbatim: session.agent.name)
                                Image(systemName: "arrow.up.right").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(InlineActionStyle(inset: 5))
                        .help(lang.text("Open conversation") + " · " + title)
                        .accessibilityLabel(lang.text("Open conversation") + " · " + session.agent.name)
                        .accessibilityValue(title)
                    }
                }
                .font(.callout)
            }
        }
    }
}

private struct StudioRunStatus: View {
    @Environment(\.appLanguage) private var lang
    let flow: EnsembleFlow

    var body: some View {
        HStack(spacing: 6) {
            if flow.stage.terminal {
                Image(systemName: flow.stage == .done ? "checkmark.circle"
                      : flow.stage == .stopped ? "stop.circle" : "exclamationmark.triangle")
                    .foregroundStyle(flow.stage == .done ? Color.green : flow.stage == .stopped ? .secondary : .orange)
                    .accessibilityHidden(true)
            }
            Text(lang.text(flow.title))
            if !flow.steps.isEmpty && flow.stage != .confirming {
                let completed = lang.number(flow.completedCount), count = lang.number(flow.steps.count)
                Text(verbatim: completed + "/" + count)
                    .font(.callout).monospacedDigit().foregroundStyle(.secondary)
                    .accessibilityLabel(lang.text("%@ of %@ tasks completed", completed, count))
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// One in-place inspector for a live run and its read-only record. Keep
/// every task visible before approval, including those waiting on others.
private struct EnsembleRecordBody: View {
    @Environment(\.appLanguage) private var lang
    @ViewState private var selection: EnsembleDiagram.Selection?
    let record: EnsembleRecord

    private var review: Bool { record.flow.stage == .confirming }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if record.flow.steps.isEmpty {
                Text(verbatim: record.goal).foregroundStyle(.secondary).textSelection(.enabled)
            } else {
                if review {
                    if !record.summary.isEmpty && record.summary != record.goal {
                        Text(verbatim: record.summary).textSelection(.enabled)
                    }
                    // The Designer endpoint and the disclosure show the same request.
                    DisclosureGroup(lang.text("Original request"), isExpanded: Binding(
                        get: { selection == .brief }, set: { selection = $0 ? .brief : nil }
                    )) {
                        Text(verbatim: record.goal).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
                    }
                    .foregroundStyle(.secondary)
                }
                EnsembleDiagram(record: record, selection: $selection)
                if selection == .brief && !review {
                    detail("Original request", record.goal)
                } else if case .role(let role) = selection, !review,
                          let step = record.flow.steps.first(where: { $0.role == role }) {
                    EnsembleTaskDetail(record: record, step: step)
                } else if selection == .result && record.final.isEmpty {
                    detail("Result", lang.text(record.flow.title))
                } else if !review && record.final.isEmpty {
                    Text(verbatim: record.summary.isEmpty ? record.goal : record.summary)
                        .textSelection(.enabled).foregroundStyle(.secondary)
                }
            }
            if !record.final.isEmpty && (selection == nil || selection == .result || record.flow.steps.isEmpty) {
                if !record.flow.steps.isEmpty { Divider() }
                EnsembleOutput(text: record.final)
            }
            if record.flow.writerBusy == true {
                Text(lang.text("Codex has this conversation open. The blocked message was not sent. Check completed tasks before continuing in Codex."))
                    .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func detail(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(lang.text(title)).fontWeight(.medium)
            Text(verbatim: value).textSelection(.enabled)
        }
    }

}

/// Reuse the reader's native tables, text selection and inline formatting.
/// The original request and the tasks being approved stay verbatim.
private struct EnsembleOutput: View {
    @Environment(\.detailLayout) private var layout
    @ViewState private var documents = MessageDocuments()
    let text: String

    var body: some View {
        MessageBody(text: text, terms: [], documents: documents, typography: layout.readerTypography,
                    assistantSession: nil, canPreviewHTML: false)
            .equatable()
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct EnsembleTaskDetail: View {
    @Environment(\.appLanguage) private var lang
    let record: EnsembleRecord
    let step: EnsembleFlow.Step

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                EnsembleGlyph(role: step.role)
                Text(lang.text(step.role.rawValue)).fontWeight(.medium)
                if record.flow.stage != .confirming {
                    Text(lang.text(step.state.title)).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if step.relayed { Text(lang.text("Taking over")).foregroundStyle(.secondary) }
                AgentIcon(agent: step.client, size: .inline)
                Text(verbatim: step.client.name)
            }
            if !step.after.isEmpty {
                let names = step.after.map { lang.text($0.rawValue) }.joined(separator: " · ")
                Text(lang.text("After %@", names)).font(.callout).foregroundStyle(.secondary)
            }
            if let text = record.steps[step.role] { Text(verbatim: text).textSelection(.enabled) }
            if let output = record.results[step.role] {
                Text(lang.text("Result")).fontWeight(.medium)
                EnsembleOutput(text: output)
            }
        }
        .padding(.vertical, 2)
    }
}

struct EnsembleHistoryList: View {
    @Environment(\.appLanguage) private var lang
    @ObservedObject var coordinator: EnsembleStore
    let archive: EnsembleHistory
    let width: CGFloat
    @ViewState private var records: [EnsembleRecord] = []
    @ViewState private var expanded: UUID?
    @ViewState private var deleting: UUID?
    @ViewState private var issue = false
    @ViewState private var showAll = false
    @ViewState private var search = ""
    @ViewState private var hovered: UUID?
    @FocusState private var searching: Bool
    @FocusState private var focused: UUID?
    private static let previewCount = 4

    var body: some View {
        let items = records.filter { $0.id != coordinator.run?.id }
        let filtered = search.isEmpty ? items : items.filter { $0.matchesRequest(search) }
        let collapsed = !showAll && search.isEmpty
        let visible = filtered.prefix(collapsed ? Self.previewCount : filtered.count)
        VStack(alignment: .leading, spacing: 0) {
            if !items.isEmpty || issue || coordinator.historyIssue {
                SectionCard {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 12) {
                            Text(lang.text("Recent runs")).font(AppTypography.sectionTitle)
                                .accessibilityAddTraits(.isHeader)
                            Spacer(minLength: 0)
                            if items.count > Self.previewCount || !search.isEmpty {
                                LibrarySearchField(label: "Search requests", prompt: "Search requests",
                                                   text: $search, focused: $searching)
                                    .frame(maxWidth: 216)
                                    .onExitCommand { search = ""; searching = false }
                            }
                        }
                        if issue || coordinator.historyIssue {
                            Text(lang.text("Could not update Ensemble history.")).foregroundStyle(.secondary)
                        }
                        if !items.isEmpty && visible.isEmpty {
                            Text(lang.text("No matching results")).foregroundStyle(.secondary).padding(.vertical, 8)
                        }
                        ForEach(visible) { record in
                            row(record)
                            if expanded == record.id {
                                EnsembleRecordBody(record: record).id(record.id)
                                    .padding(.vertical, 7)
                                Hairline()
                            }
                        }
                        if items.count > Self.previewCount && search.isEmpty {
                            Button { showAll.toggle() } label: {
                                HStack(spacing: 5) {
                                    Text(lang.text(showAll ? "Show less" : "Show more"))
                                    Image(systemName: showAll ? "chevron.up" : "chevron.down").font(.caption)
                                }
                                .font(.callout)
                            }
                            .buttonStyle(InlineActionStyle())
                        }
                    }
                }
            }
        }
        .task(id: coordinator.historyRevision) { await refresh() }
        .onReceive(DistributedNotificationCenter.default().publisher(for: EnsembleHistory.didChange)
            .receive(on: RunLoop.main)) { _ in coordinator.refreshHistory() }
        .confirmationDialog(lang.text("Delete this Ensemble record?"),
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { id in
            Button(lang.text("Delete"), role: .destructive) {
                Task { await refresh(removing: id) }
            }
            Button(lang.text("Cancel"), role: .cancel) {}
        } message: { _ in
            Text(lang.text("The original conversations will be kept."))
        }
    }

    private func row(_ record: EnsembleRecord) -> some View {
        let open = expanded == record.id
        let revealDelete = open || hovered == record.id || focused == record.id
        let stacked = width < 595
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
                             : AnyLayout(HStackLayout(spacing: 8))
        return HStack(spacing: 4) {
            Button {
                expanded = open ? nil : record.id
            } label: {
                layout {
                    HStack(spacing: 8) {
                        Image(systemName: open ? "chevron.down" : "chevron.forward")
                            .font(.caption).frame(width: 12).foregroundStyle(.secondary).accessibilityHidden(true)
                        if let agent = record.flow.designer {
                            AgentIcon(agent: agent, size: .inline).accessibilityLabel(agent.name)
                        }
                        Text(verbatim: EnsembleDiagram.excerpt(record.goal)).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    HStack(spacing: 8) {
                        StudioRunStatus(flow: record.flow)
                        Text(verbatim: lang.timestamp(record.started))
                            .monospacedDigit().lineLimit(1)
                            .frame(minWidth: 122, alignment: .trailing)
                    }
                    .foregroundStyle(.secondary).fixedSize(horizontal: true, vertical: false)
                    .padding(.leading, stacked ? 20 : 0)
                }
                .padding(.horizontal, 7).frame(minHeight: stacked ? 46 : 32)
            }
            .buttonStyle(DetailRowStyle(selected: open))
            .help(EnsembleDiagram.excerpt(record.goal))
            .accessibilityAddTraits(open ? .isSelected : [])
            Button { deleting = record.id } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(DetailIconStyle()).help(lang.text("Delete"))
            .accessibilityLabel(lang.text("Delete") + " · " + EnsembleDiagram.excerpt(record.goal))
            .focused($focused, equals: record.id)
            .opacity(revealDelete ? 1 : 0)
            .allowsHitTesting(revealDelete)
        }
        .font(.callout)
        .contentShape(Rectangle())
        .onHover { over in
            if over { hovered = record.id }
            else if hovered == record.id { hovered = nil }
        }
    }

    @MainActor private func refresh(removing id: UUID? = nil) async {
        do {
            let loaded: [EnsembleRecord] = try await withCheckedThrowingContinuation { continuation in
                EnsembleHistory.io.async { [archive] in
                    continuation.resume(with: Result {
                        if let id { try archive.remove(id) }
                        return try archive.read()
                    })
                }
            }
            guard !Task.isCancelled else { return }
            records = loaded
            issue = false
        } catch { if !Task.isCancelled { issue = true } }
    }
}
