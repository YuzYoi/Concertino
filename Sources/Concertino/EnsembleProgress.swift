import ConcertinoCore
import SwiftUI

struct EnsembleProgress: View {
    @Environment(\.appLanguage) private var lang
    @ObservedObject var coordinator: EnsembleStore
    let run: EnsembleStore.Run

    var body: some View {
        let record = EnsembleRecord(run, phase: coordinator.phase)
        SectionCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(lang.text(record.flow.title)).font(AppTypography.sectionTitle)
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
                    if coordinator.phase.locked {
                        Button(lang.text(coordinator.phase == .confirming ? "Cancel" : "Stop next steps")) {
                            coordinator.stop()
                        }.buttonStyle(InlineActionStyle(appearance: .tinted))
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
                    Divider()
                    HStack(spacing: 12) {
                        Text(lang.text("Confirm to share the listed tasks and required results. Assigned clients use quota."))
                            .font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Button(lang.text("Confirm and run")) { coordinator.approve() }
                            .buttonStyle(InlineActionStyle(appearance: .primary, inset: 12))
                            .fixedSize()
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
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
                    if !record.summary.isEmpty { Text(verbatim: record.summary).textSelection(.enabled) }
                    if selection != .brief {
                        DisclosureGroup(lang.text("Original request")) {
                            Text(verbatim: record.goal).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
                        }
                        .foregroundStyle(.secondary)
                    }
                }
                EnsembleDiagram(record: record, selection: $selection)
                if selection == .brief {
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
    @ViewState private var records: [EnsembleRecord] = []
    @ViewState private var expanded: UUID?
    @ViewState private var deleting: UUID?
    @ViewState private var issue = false

    var body: some View {
        let items = records.filter { $0.id != coordinator.run?.id }
        VStack(alignment: .leading, spacing: 0) {
            if !items.isEmpty || issue || coordinator.historyIssue {
                SectionCard {
                    VStack(alignment: .leading, spacing: 9) {
                        Text(lang.text("Recent runs")).font(AppTypography.sectionTitle)
                        if issue || coordinator.historyIssue {
                            Text(lang.text("Could not update Ensemble history.")).foregroundStyle(.secondary)
                        }
                        ForEach(items) { record in
                            Divider()
                            row(record)
                            if expanded == record.id {
                                EnsembleRecordBody(record: record).id(record.id)
                            }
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
        HStack(spacing: 8) {
            Button {
                expanded = expanded == record.id ? nil : record.id
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: expanded == record.id ? "chevron.down" : "chevron.forward")
                        .font(.caption).frame(width: 12).foregroundStyle(.secondary)
                    Text(verbatim: record.goal).lineLimit(1)
                    Spacer(minLength: 6)
                    Text(lang.text(record.flow.title)).foregroundStyle(.secondary).fixedSize(horizontal: true, vertical: false)
                    Text(record.started, format: .dateTime.month().day().hour().minute())
                        .foregroundStyle(.secondary).monospacedDigit()
                }
                .frame(minHeight: 26)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button { deleting = record.id } label: {
                Image(systemName: "trash").frame(width: 24, height: 24).foregroundStyle(.secondary)
            }
            .buttonStyle(.plain).help(lang.text("Delete")).accessibilityLabel(lang.text("Delete"))
        }
        .font(.callout)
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
