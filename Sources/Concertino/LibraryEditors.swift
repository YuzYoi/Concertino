import ConcertinoCore
import SwiftUI

struct LibraryEditorView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @Environment(\.dismiss) private var dismiss
    let editor: LibraryEditor

    var body: some View {
        switch editor {
        case .project(let path):
            if store.tree.byPath[path] != nil { ProjectManager(path: path) } else { missing }
        case .access(let path):
            if store.tree.byPath[path] != nil { ProjectManager(path: path, showAccess: true) } else { missing }
        case .move(let id):
            if let session = store.sessionsByID[id] { SessionMover(session: session) } else { missing }
        case .link(let id):
            if let session = store.sessionsByID[id] { PairPicker(session: session) } else { missing }
        }
    }

    private var missing: some View {
        VStack(spacing: 16) {
            Text(lang.text("This item is no longer available."))
            Button(lang.text("Close")) { dismiss() }.keyboardShortcut(.cancelAction)
        }.padding(24)
    }
}

private struct ProjectManager: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @Environment(\.dismiss) private var dismiss
    @ViewState private var name = ""
    @ViewState private var mergePath: String?
    @ViewState private var permissions = false
    let path: String

    init(path: String, showAccess: Bool = false) {
        self.path = path
        _permissions = ViewState(initialValue: showAccess)
    }

    private var sources: [String] { store.tree.sources[path] ?? [path] }
    private var others: [Project] { store.tree.projects.filter { $0.path != path } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(lang.text("Manage project")).font(AppTypography.dialogTitle)
                Spacer()
                GitHistoryButton(paths: sources, labeled: true)
            }
            TextField(lang.text("Project name"), text: $name)
                .textFieldStyle(.plain).font(.body).padding(.horizontal, 10).frame(height: 32)
                .background(Surface.rule, in: RoundedRectangle(cornerRadius: 8))
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(lang.text("Original projects")).font(.headline)
                    ForEach(sources, id: \.self) { source in
                        sourceRow(source)
                    }
                    Divider()
                    if !others.isEmpty {
                        Menu {
                            ForEach(others) { other in
                                Button(store.treeLabel(other.path)) { mergePath = other.path }
                            }
                        } label: {
                            Label(lang.text("Merge another project…"), systemImage: "arrow.triangle.merge")
                        }
                        .fixedSize()
                    }
                    if store.canCollaborate {
                        DisclosureGroup(lang.text("Collaboration access"), isExpanded: $permissions) {
                            ForEach(sources, id: \.self) { source in
                                let agents = store.projectsByPath[source]?.agents ?? []
                                HStack {
                                    Text(displayPath(source)).lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    DesktopConnectionButton(path: source, agents: Agent.allCases.filter(agents.contains))
                                }
                            }
                        }
                    }
                    Text(lang.text("Names and groups are local to Concertino. Folders and permissions stay unchanged."))
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 4)
            }
            HStack {
                Button(lang.text("Reset name")) {
                    store.renameProject(path, name: "")
                    dismiss()
                }.disabled(store.organization.aliases[store.organization.mergedInto[path] ?? path] == nil)
                Spacer()
                Button(lang.text("Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(lang.text("Save")) {
                    if name != store.tree.label(path) { store.renameProject(path, name: name) }
                    dismiss()
                }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 466, height: 376)
        .onAppear { name = store.tree.label(path) }
        .confirmationDialog(lang.text("Merge projects"), isPresented: Binding(
            get: { mergePath != nil }, set: { if !$0 { mergePath = nil } }
        ), presenting: mergePath) { other in
            Button(lang.text("Merge projects")) {
                if name != store.tree.label(path) { store.renameProject(path, name: name) }
                store.mergeProject(other, into: path)
                dismiss()
            }
            Button(lang.text("Cancel"), role: .cancel) {}
        } message: { other in
            Text(lang.text("Show sessions from %@ in %@? The original folders will stay in place.",
                           store.treeLabel(other), name.isEmpty ? store.treeLabel(path) : name))
        }
    }

    private func sourceRow(_ source: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(displayPath(source)).font(.callout).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).help(source).textSelection(.enabled)
                Spacer()
                if store.organization.mergedInto[source] != nil {
                    Button(lang.text("Separate")) { store.separateProject(source); dismiss() }
                }
            }
            ForEach(Agent.allCases, id: \.self) { agent in
                if store.projectsByPath[source]?.agents.contains(agent) == true || (agent == .codex && store.library.codexProjectIDs[source] != nil) {
                    let names = store.library.originalNames[agent]?[source]?.sorted() ?? []
                    HStack(spacing: 8) {
                        AgentIcon(agent: agent).frame(width: 17)
                        Text(agent.name)
                        Spacer()
                        Text(verbatim: names.isEmpty ? (source as NSString).lastPathComponent : names.joined(separator: " · "))
                            .multilineTextAlignment(.trailing).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

private struct SessionMover: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @Environment(\.dismiss) private var dismiss
    @ViewState private var selection: String?
    @ViewState private var syncCodex = false
    @ViewState private var working = false
    @ViewState private var failed = false
    let session: Session

    private var change: CodexProjectMove? { selection.flatMap { store.codexMove(session, to: $0) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(lang.text("Move session")).font(AppTypography.dialogTitle)
            HStack(spacing: 8) {
                AgentIcon(agent: session.agent)
                Text(verbatim: session.displayTitle(in: lang)).lineLimit(1)
            }
            List(selection: $selection) {
                ForEach(store.tree.projects) { project in
                    Label(store.treeLabel(project.path), systemImage: "folder")
                        .lineLimit(1).truncationMode(.middle).tag(project.path).help(displayPath(project.path))
                }
                Label(lang.text("Standalone"), systemImage: "bubble.left.and.bubble.right").tag("")
            }
            .listStyle(.inset)
            if session.agent == .codex, !session.isCodexCLI, session.replyDirectory() != nil {
                Toggle(lang.text("Also update the project in Codex"), isOn: $syncCodex)
                    .disabled(change == nil || failed)
            }
            Text(lang.text(failed ? "Could not verify the Codex move. Refresh and check the original session before retrying."
                           : syncCodex ? "Codex will update this session’s project. Its ID and working folder stay the same."
                           : "Only the location in Concertino changes. The original session and its working folder stay in place."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                if store.organization.placement[session.id] != nil {
                    Button(lang.text("Restore original location")) { store.moveSession(session.id, to: nil); dismiss() }
                }
                Spacer()
                Button(lang.text("Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                if working { ProgressView().controlSize(.small) }
                Button(lang.text(syncCodex ? "Move in both apps" : "Move")) {
                    guard let selection else { return }
                    if syncCodex {
                        guard let change else { return }
                        working = true
                        Task {
                            let succeeded = await store.moveInCodex(session, using: change)
                            working = false
                            if succeeded { dismiss() } else { failed = true; syncCodex = false }
                        }
                    } else {
                        store.moveSession(session.id, to: selection)
                        dismiss()
                    }
                }.keyboardShortcut(.defaultAction)
                    .disabled(selection == nil || store.movingCodexID == session.id || (syncCodex && change == nil))
            }
        }
        .padding(20).frame(width: 472, height: 380)
        .onChange(of: selection) { _, _ in syncCodex = false }
        .disabled(working)
        .interactiveDismissDisabled(working)
    }
}
