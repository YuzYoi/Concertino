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
            if let group = store.tree.group[path] { ProjectManager(path: group, focusPath: path) } else { missing }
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
    let path: String
    var focusPath: String? = nil

    private var sources: [String] { store.tree.sources[path] ?? [path] }
    private var others: [Project] { store.tree.projects.filter { $0.path != path } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(lang.text("Manage project")).font(AppTypography.dialogTitle)
                Spacer()
                GitHistoryButton(paths: sources, labeled: true)
            }.frame(minHeight: DesignTokens.sessionMetadataHeight)
            TextField(lang.text("Project name"), text: $name)
                .textFieldStyle(.plain).font(.body).padding(.horizontal, 10).frame(height: 32)
                .background(Surface.rule, in: RoundedRectangle(cornerRadius: 8))
                .accessibilityLabel(lang.text("Project name"))
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    Text(lang.text("Original projects")).font(AppTypography.sectionTitle)
                    Spacer(minLength: 0)
                    if !others.isEmpty { mergeMenu }
                }.frame(minHeight: 28)
                if sources.count <= 2 {
                    sourceList
                } else {
                    ScrollViewReader { reader in
                        ScrollView {
                            sourceList.padding(.trailing, 8)
                        }
                        .frame(height: 270)
                        .onAppear {
                            if let focusPath { reader.scrollTo(focusPath, anchor: .top) }
                        }
                    }
                }
            }
            Text(lang.text("Names and groups are local to Concertino. Folders and permissions stay unchanged."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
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
        .padding(.horizontal, 22).padding(.vertical, 20).frame(width: 506)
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

    private var sourceList: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(sources, id: \.self) { source in
                if source != sources.first { Divider() }
                sourceRow(source).id(source)
            }
        }
    }

    private var mergeMenu: some View {
        let label = lang.text("Merge another project…")
        return HeaderIconMenu(style: InlineActionStyle(inset: 6)) {
            ForEach(others) { other in
                Button(store.treeLabel(other.path)) { mergePath = other.path }
            }
        } label: {
            HStack(spacing: 7) {
                MergeFoldersIcon().foregroundStyle(.secondary)
                Text(label).font(.callout)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary)
            }
        }
        .fixedSize()
        .accessibilityLabel(label)
    }

    private func sourceRow(_ source: String) -> some View {
        let agents = Agent.allCases.filter { agent in
            store.projectsByPath[source]?.agents.contains(agent) == true ||
                (agent == .codex && store.library.codexProjectIDs[source] != nil)
        }
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                RailGlyph(icon: .symbol("folder"))
                Text(displayPath(source)).lineLimit(1).truncationMode(.middle).help(source).textSelection(.enabled)
                Spacer(minLength: 0)
                if store.organization.mergedInto[source] != nil {
                    Button(lang.text("Separate")) { store.separateProject(source); dismiss() }
                        .buttonStyle(InlineActionStyle(inset: 8))
                }
            }
            .font(.callout).foregroundStyle(.secondary).frame(minHeight: 26)
            ForEach(agents, id: \.self) { agent in
                let names = store.library.originalNames[agent]?[source]?.sorted() ?? []
                let original = names.isEmpty ? (source as NSString).lastPathComponent : names.joined(separator: " · ")
                HStack(spacing: 8) {
                    RailGlyph(icon: .agent(agent))
                    Text(agent.name).fixedSize()
                    Spacer(minLength: 4)
                    Text(verbatim: original).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(.secondary).help(original)
                }
                .frame(minHeight: 26)
            }
            if store.canCollaborate, let connection = store.desktopConnections[source],
               connection != .missing || agents.contains(.antigravity) {
                Divider().padding(.vertical, 6)
                HStack(spacing: 8) {
                    OpticalIcon(source: .symbol("key"), symbolSize: 15, weight: .regular, boxSize: RailGlyph.side)
                        .rotationEffect(.degrees(45))
                        .foregroundStyle(.secondary)
                    Text(lang.text("Collaboration access"))
                    Spacer(minLength: 4)
                    DesktopConnectionButton(path: source, agents: agents)
                }.frame(minHeight: 28)
            }
        }
    }
}

/// Keep the rear folder open where the front folder overlaps it.
private struct MergeFoldersIcon: View {
    var body: some View {
        Path { path in
            path.move(to: CGPoint(x: 4.5, y: 3))
            path.addQuadCurve(to: CGPoint(x: 6, y: 2), control: CGPoint(x: 5, y: 2))
            path.addLine(to: CGPoint(x: 8, y: 2))
            path.addCurve(to: CGPoint(x: 11, y: 3.5), control1: CGPoint(x: 9.5, y: 2),
                          control2: CGPoint(x: 9.5, y: 3.5))
            path.addLine(to: CGPoint(x: 15, y: 3.5))
            path.addQuadCurve(to: CGPoint(x: 17, y: 5.5), control: CGPoint(x: 17, y: 3.5))
            path.addLine(to: CGPoint(x: 17, y: 11))
            path.addQuadCurve(to: CGPoint(x: 16, y: 12.5), control: CGPoint(x: 17, y: 12))
            path.addPath(ProjectFolderOutline(opening: 0).path(in: CGRect(x: 0, y: 3.5, width: 15, height: 15)))
        }
        .stroke(style: ProjectFolderOutline.stroke)
        .frame(width: 18, height: 18).accessibilityHidden(true)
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
                    ProjectItemLabel(title: store.treeLabel(project.path), open: selection == project.path)
                        .tag(project.path).help(displayPath(project.path))
                }
                HStack(spacing: 7) {
                    RailGlyph(icon: .symbol("bubble.left.and.bubble.right"))
                    Text(lang.text("Standalone"))
                }.tag("")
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
