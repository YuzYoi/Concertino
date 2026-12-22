import ConcertinoCore
import SwiftUI

struct ProjectMemoryRequest: Identifiable {
    let id = UUID()
    let path: String
    var note: ProjectNote?
    var shortened = false
}

extension ProjectMemoryRequest {
    init(path: String, session: Session, message: Message) {
        let note = ProjectNote(session: session, message: message, text: String(message.displayText.prefix(800)), kind: .decision)
        self.init(path: path, note: note, shortened: message.displayText.utf8.count > note.text.utf8.count)
    }
}

@MainActor final class NotebookModel: ObservableObject {
    @Published private(set) var book: ProjectNotebook?
    @Published private(set) var failure: String?
    @Published private(set) var busy = false
    @Published private(set) var needsReload = false

    func load(_ path: String) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            book = try await Task.detached(priority: .userInitiated) { try ProjectNotebook.load(project: path) }.value
            needsReload = false
            failure = nil
        } catch {
            needsReload = true
            failure = "Project memory could not be read. Your saved data was left intact."
        }
    }

    func save(_ change: ProjectNotebook.Change) async -> Bool {
        guard let current = book, !busy, !needsReload else { return false }
        busy = true
        defer { busy = false }
        do {
            book = try await Task.detached(priority: .userInitiated) { try current.saving(change) }.value
            failure = nil
            return true
        } catch ProjectNotebook.Failure.conflict {
            failure = "Project memory has changed. Reload before editing."
            needsReload = true
        } catch ProjectNotebook.Failure.busy {
            failure = "Project memory is busy. Try saving again."
        } catch { failure = "Could not save project memory." }
        return false
    }
}

struct ProjectMemoryPanel: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = NotebookModel()
    @ViewState private var draft: ProjectNote?
    @ViewState private var replaces: UUID?
    @ViewState private var history = false
    @ViewState private var recovered = false
    @ViewState private var removing: ProjectNote?
    @ViewState private var suggestions: [WorkSummary] = []
    private let path: String
    private let seeded: Bool
    private let shortened: Bool

    init(_ request: ProjectMemoryRequest) {
        path = request.path
        seeded = request.note != nil
        shortened = request.shortened
        _draft = ViewState(initialValue: request.note)
    }

    private var sources: Set<String> { Set(store.projectsByPath[path]?.sessions.map(\.id) ?? []) }

    private func load() async {
        let previous = model.book
        await model.load(path)
        if let previous, !model.needsReload, let current = model.book, let draft {
            let preserved = draft.reloaded(from: previous, to: current)
            if preserved.id != draft.id {
                recovered = true
                self.draft = preserved
            }
            // The user must see a replacement decision again before retiring it.
            replaces = nil
        }
        let agents = store.workspace.enabledAgents
        let ids = sources
        let now = Date()
        suggestions = await Task.detached(priority: .utility) {
            WorkSummary.read(agents: agents, during: now.addingTimeInterval(-7 * 86400)...now)
                .filter { ids.contains($0.sessionID) && $0.status == .completed }
                .sorted { $0.date > $1.date }
        }.value
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            LibraryPanelHeader(title: "Project memory")
            Text(verbatim: store.projectLabel(for: path)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            if let error = model.failure {
                HStack {
                    Text(lang.text(error)).foregroundStyle(.secondary)
                    Spacer()
                    if model.needsReload {
                        Button(lang.text("Reload")) { Task { await load() } }
                            .buttonStyle(InlineActionStyle(appearance: .tinted)).disabled(model.busy)
                    }
                }
            }
            if let book = model.book {
                if let draft = Binding($draft) {
                    editor(draft, book: book)
                } else {
                    list(book).disabled(model.needsReload || model.busy)
                }
            } else if model.busy {
                DetailLoadingIndicator()
            }
            Spacer(minLength: 0)
        }
        .padding(22).frame(width: 552, height: 460).background(Surface.paper)
        .interactiveDismissDisabled(model.busy)
        .task { await load() }
        .alert(lang.text("Delete this note?"), isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), presenting: removing) { item in
            Button(lang.text("Cancel"), role: .cancel) {}
            Button(lang.text("Delete"), role: .destructive) {
                Task { _ = await model.save(.remove(item.id)) }
            }
        }
    }

    private func list(_ book: ProjectNotebook) -> some View {
        let items = book.visible(to: store.workspace.enabledAgents, includeReplaced: history)
        let ids = sources
        let saved = Dictionary(grouping: book.notes, by: \.sessionID).mapValues { Set($0.map(\.text)) }
        let proposals = suggestions.lazy.filter { summary in
            ids.contains(summary.sessionID) && saved[summary.sessionID]?.contains(summary.summary) != true
        }.prefix(3)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(lang.text("Saved on this Mac")).font(AppTypography.sectionTitle)
                Spacer()
                if book.visible(to: store.workspace.enabledAgents, includeReplaced: true).contains(where: { $0.replacedBy != nil }) {
                    Toggle(lang.text("Show superseded"), isOn: $history).toggleStyle(.checkbox).font(.callout)
                }
            }
            Hairline()
            DetailScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if items.isEmpty {
                        Text(lang.text("Decisions, fixes and next steps saved from conversations will appear here."))
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.vertical, 10)
                    }
                    ForEach(items) { item in
                        noteRow(item, hasSource: ids.contains(item.sessionID))
                    }
                    if !proposals.isEmpty {
                        Text(lang.text("Suggested from assistant summaries")).font(AppTypography.sectionTitle)
                        ForEach(Array(proposals.enumerated()), id: \.offset) { _, summary in
                            if let session = store.sessionsByID[summary.sessionID] {
                                HStack(spacing: 10) {
                                    Text(verbatim: summary.summary).lineLimit(3)
                                    Spacer(minLength: 0)
                                    Button(lang.text("Review")) {
                                        draft = ProjectNote(session: session, text: summary.summary, kind: .resolved)
                                    }.buttonStyle(InlineActionStyle(appearance: .tinted, inset: 12)).fixedSize()
                                }
                            }
                        }
                    }
                }.padding(.trailing, 8)
            }
        }
    }

    private func noteRow(_ item: ProjectNote, hasSource: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text(lang.text(item.replacedBy == nil ? item.kind.rawValue : "Superseded")).font(.callout.weight(.medium))
                Text(lang.timestamp(item.updated)).font(.caption).foregroundStyle(.secondary)
                if hasSource {
                    ForEach(store.detectedAgents.filter { item.recipients.contains($0) }, id: \.self) { agent in
                        OpticalIcon(source: .agent(agent), symbolSize: 12, weight: .regular, boxSize: 14)
                            .foregroundStyle(.secondary)
                            .help(lang.text("Available for handoffs to %@", agent.name))
                            .accessibilityLabel(lang.text("Available for handoffs to %@", agent.name))
                    }
                }
                Spacer()
                if hasSource {
                    Button(lang.text("Source")) {
                        dismiss()
                        if let address = item.address { store.openMessage(address) }
                        else { store.openInLibrary(item.sessionID, rememberRoute: true) }
                    }.buttonStyle(TextActionStyle())
                } else { Text(lang.text("Source unavailable")).font(.callout).lineLimit(1).foregroundStyle(.secondary) }
                HeaderIconMenu {
                    if item.replacedBy == nil {
                        Button(lang.text("Edit")) {
                            var editable = item
                            editable.recipients.formIntersection(store.detectedAgents)
                            draft = editable
                        }
                    }
                    Button(lang.text("Delete"), role: .destructive) { removing = item }
                } label: { Image(systemName: "ellipsis") }
            }
            Text(verbatim: item.text).textSelection(.enabled).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
        }.opacity(item.replacedBy == nil ? 1 : 0.68)
    }

    private func editor(_ binding: Binding<ProjectNote>, book: ProjectNotebook) -> some View {
        let note = binding.wrappedValue
        let decisions = book.visible(to: store.workspace.enabledAgents).filter { $0.kind == .decision && $0.id != note.id }
        let old = decisions.first { $0.id == replaces }
        return VStack(alignment: .leading, spacing: 12) {
            SettingsModePicker(selection: binding.kind, modes: ProjectNote.Kind.allCases,
                               label: lang.text("Note type"), symbol: nil, title: { lang.text($0.rawValue) })
            if seeded {
                Text(lang.text("This note links to the original message. You choose which notes to include in each handoff."))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if recovered {
                Text(lang.text("This note changed elsewhere. Your edits are a new private draft."))
                    .font(.caption).foregroundStyle(.secondary)
            } else if shortened {
                Text(lang.text("The draft starts with the first 800 characters."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            TextEditor(text: binding.text)
                .font(.body).scrollContentBackground(.hidden).padding(7)
                .overlay { RoundedRectangle(cornerRadius: 10).stroke(Surface.rule) }
                .frame(minHeight: 68, maxHeight: .infinity).accessibilityLabel(lang.text("Note"))
            HStack {
                if note.kind == .decision && !decisions.isEmpty {
                    InlineValueMenu(title: lang.text("Replaces"), value: old.map { lang.text("Replaces %@", String($0.text.prefix(36))) } ?? lang.text("Keep other decisions")) {
                        Button(lang.text("Keep other decisions")) { replaces = nil }
                        Divider()
                        ForEach(decisions) { item in
                            Button(String(item.text.prefix(70))) { replaces = item.id }
                        }
                    }
                }
                Spacer()
                Text(verbatim: "\(note.text.count) / 800").font(.caption).fixedSize()
                    .foregroundStyle(note.text.count > 800 ? Color.red : .secondary)
            }
            HStack(spacing: 14) {
                Text(lang.text("Available for handoffs to")).foregroundStyle(.secondary)
                ForEach(store.detectedAgents, id: \.self) { agent in
                    Toggle(agent.name, isOn: Binding(get: { binding.wrappedValue.recipients.contains(agent) }, set: { allowed in
                        if allowed { binding.wrappedValue.recipients.insert(agent) }
                        else { binding.wrappedValue.recipients.remove(agent) }
                    })).toggleStyle(.checkbox)
                }
            }.font(.callout)
            HStack {
                Text(lang.text("Nothing is sent automatically.")).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(lang.text("Cancel")) { finishEditing() }.buttonStyle(InlineActionStyle())
                Button(lang.text("Save")) {
                    Task {
                        if await model.save(.save(note, replaces: note.kind == .decision ? old?.id : nil)) { finishEditing() }
                    }
                }.buttonStyle(InlineActionStyle(appearance: .primary, inset: 16))
                    .disabled(!note.canSave || model.busy || model.needsReload)
            }
        }
    }

    private func finishEditing() {
        if seeded { dismiss() }
        else { draft = nil; replaces = nil; recovered = false }
    }
}
