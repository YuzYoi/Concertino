import SwiftUI
import ConcertinoCore

struct SessionRow: View {
    @Environment(\.appLanguage) private var lang
    let session: Session
    var showAgent = true
    var body: some View {
        HStack(spacing: 10) {
            if showAgent { AgentIcon(agent: session.agent, size: 25) }
            VStack(alignment: .leading, spacing: 3) {
                Text(session.title == "Untitled session" ? lang.text("Untitled session") : session.title).lineLimit(1)
                if showAgent {
                    Text([session.agent.name, session.isChild ? lang.text("Subagent") : nil, session.archived ? lang.text("Archived") : nil]
                        .compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Text(lang.timestamp(session.updated))
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Image(systemName: "chevron.forward").font(.caption2).foregroundStyle(.tertiary)
        }.padding(.vertical, 5).contentShape(Rectangle())
    }
}

struct SessionListView: View {
    @Environment(\.appLanguage) private var lang
    let project: Project?
    @EnvironmentObject private var store: AppStore
    @FocusState private var searchFocused: Bool
    @ViewState private var git: GitTree?
    @ViewState private var showingGit = false
    private var route: Route { project.map { .project($0.path) } ?? .chats }
    private var agents: [Agent] { Agent.allCases.filter { project?.agents.contains($0) ?? true } }
    private var search: Binding<String> {
        Binding(get: { store.sessionSearches[route] ?? "" }, set: { store.sessionSearches[route] = $0 })
    }
    private var filter: Binding<SessionFilter> {
        Binding(get: {
            var current = store.sessionFilters[route] ?? SessionFilter()
            if let agent = current.agent, !agents.contains(agent) { current.agent = nil }
            return current
        }, set: { store.sessionFilters[route] = $0 })
    }
    private var visible: [Session] {
        let criteria = filter.wrappedValue
        let query = search.wrappedValue
        return (project?.sessions ?? store.library.sessions).filter { s in
            (project != nil || s.isProjectless) && criteria.matches(s)
                && (query.isEmpty || s.title.localizedCaseInsensitiveContains(query) || s.uuid.localizedCaseInsensitiveContains(query))
        }
    }
    private var filterMenu: some View {
        Menu {
            Section(lang.text("Agent")) {
                Picker(lang.text("Agent"), selection: filter.agent) {
                    Text(lang.text("All agents")).tag(nil as Agent?)
                    ForEach(agents, id: \.self) { agent in
                        Text(agent.name).tag(Optional(agent))
                    }
                }.pickerStyle(.inline).labelsHidden()
            }
            Section(lang.text("Status")) {
                Picker(lang.text("Status"), selection: filter.status) {
                    ForEach(SessionFilter.Status.allCases, id: \.self) { status in
                        Text(lang.text(status.rawValue)).tag(status)
                    }
                }.pickerStyle(.inline).labelsHidden()
            }
            Toggle(lang.text("Include subagents"), isOn: filter.includesSubagents)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: filter.wrappedValue == SessionFilter() ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                Text(lang.text("Filter"))
            }.font(.system(size: 12))
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .libraryControlSurface()
        .accessibilityLabel(lang.text("Filter"))
        .accessibilityValue([filter.wrappedValue.agent?.name ?? lang.text("All agents"), lang.text(filter.wrappedValue.status.rawValue),
                             lang.text(filter.wrappedValue.includesSubagents ? "Including subagents" : "Main sessions")].joined(separator: ", "))
    }

    var body: some View {
        let rows = visible
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    Image(systemName: project.map { $0.agents.count > 1 ? "link" : "folder" } ?? "bubble.left.and.bubble.right").foregroundStyle(.secondary)
                    Text(project?.name ?? lang.text("Chats")).font(.system(size: 27, weight: .semibold))
                    Spacer()
                    if let git {
                        Button(lang.text("Git tree")) { showingGit = true }.controlSize(.small)
                            .popover(isPresented: $showingGit) { GitBrowser(tree: git) }
                    }
                }
                if let project, !project.path.isEmpty {
                    Text(displayPath(project.path)).font(.callout).foregroundStyle(.secondary)
                        .lineLimit(2).textSelection(.enabled)
                }
            }
            if project != nil {
                HStack(spacing: 9) {
                    ForEach(agents, id: \.self) { agent in
                        HStack(spacing: 4) { AgentIcon(agent: agent, size: 13); Text(agent.name) }
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            HStack(spacing: 7) {
                LibrarySearchField(label: project == nil ? "Search Chats by title or ID" : "Search this project by session title or ID",
                                   symbol: "text.magnifyingglass", text: search, focused: $searchFocused)
                filterMenu
            }
            Divider()
            if rows.isEmpty {
                ContentUnavailableView(lang.text("No matching sessions"), systemImage: "bubble.left.and.bubble.right")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                DetailScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(rows) { session in
                            Button { store.show(session) } label: { SessionRow(session: session) }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button(lang.text("Copy session link")) { store.copy(session.link.absoluteString, feedback: "Session link copied") }
                                }
                            Divider()
                        }
                    }
                }
            }
        }.frame(maxWidth: 690).padding(.horizontal, 34).padding(.top, 18).padding(.bottom, 18)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .task(id: project?.path) {
                guard let project else { return }
                let result = await Task.detached { GitTree.read(at: project.path) }.value
                if !Task.isCancelled { git = result }
            }
    }
}

private struct GitBrowser: View {
    @Environment(\.appLanguage) private var lang
    let tree: GitTree
    @ViewState private var stack: [GitTree.Item] = []
    @ViewState private var items: [GitTree.Item] = []
    @ViewState private var isWorktrees = false
    private var object: String { stack.last?.object ?? "HEAD" }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker(lang.text("Git tree"), selection: $isWorktrees) {
                Text(lang.text("Files at HEAD")).tag(false)
                Text(lang.text("Worktrees")).tag(true)
            }.labelsHidden().pickerStyle(.segmented)
            if isWorktrees {
                List(tree.worktrees, id: \.self) { worktree in
                    VStack(alignment: .leading, spacing: 3) {
                        Label(worktree.branch, systemImage: "arrow.triangle.branch")
                        Text(displayPath(worktree.path)).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }.padding(.vertical, 3)
                }
            } else {
                HStack {
                    Button { stack.removeLast() } label: { Image(systemName: "chevron.backward") }.disabled(stack.isEmpty)
                    Text((["HEAD"] + stack.map(\.name)).joined(separator: " / ")).lineLimit(1).truncationMode(.head)
                }.font(.caption)
                if items.isEmpty {
                    ContentUnavailableView(lang.text("No committed files"), systemImage: "folder")
                } else {
                    List(items, id: \.self) { item in
                        if item.isFolder {
                            Button { stack.append(item) } label: { Label(item.name, systemImage: "folder") }.buttonStyle(.plain)
                        } else { Label(item.name, systemImage: "doc").foregroundStyle(.secondary) }
                    }
                }
            }
        }.padding(16).frame(width: 365, height: 325)
            .task(id: object) {
                let oid = object
                let result = await Task.detached { tree.items(in: oid) ?? [] }.value
                if !Task.isCancelled { items = result }
            }
    }
}

struct SessionDetail: View {
    @Environment(\.appLanguage) private var lang
    let session: Session
    @EnvironmentObject private var store: AppStore
    @ViewState private var messages: [Message]?
    @ViewState private var readError: String?
    @ViewState private var choosing = false
    @ViewState private var showingAll = false

    var body: some View {
        DetailScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 7) {
                    AgentIcon(agent: session.agent, size: 23)
                    Text(session.agent.name)
                    if session.isChild { Text("· " + lang.text("Subagent")) }
                    if session.archived { Text("· " + lang.text("Archived")) }
                    Spacer()
                    Text(lang.timestamp(session.updated))
                }.font(.callout).foregroundStyle(.secondary)
                Text(session.title == "Untitled session" ? lang.text("Untitled session") : session.title).font(.system(size: 24, weight: .semibold)).textSelection(.enabled)
                if !session.roots.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(session.roots, id: \.self) { path in
                            if store.library.projects.contains(where: { $0.path == path && $0.agents.contains(session.agent) }) {
                                Button { store.select(.project(path)) } label: { Label(displayPath(path), systemImage: "folder") }
                                    .buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
                            } else { Text(displayPath(path)).font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                }
                Button { store.copy(session.link.absoluteString, feedback: "Session link copied") } label: {
                    Label(lang.text("Copy session link"), systemImage: "link")
                }.controlSize(.small)
                let linked = store.linked(to: session)
                if session.canLink || !linked.isEmpty {
                    let hasCandidates = !store.library.linkCandidates(for: session.id).isEmpty
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(lang.text("Linked sessions")).font(.headline)
                            Spacer()
                            if hasCandidates {
                                Button(lang.text("Link a session…")) { choosing = true }.controlSize(.small)
                            }
                        }
                        if linked.isEmpty {
                            Text(lang.text(hasCandidates ? "Link a conversation to share its title and link with the other agent." :
                                           "No active main sessions from the other agent in this project."))
                                .font(.callout).foregroundStyle(.secondary)
                        } else {
                            ForEach(linked) { other in
                                Button { store.show(other) } label: { SessionRow(session: other) }.buttonStyle(.plain)
                                    .contextMenu {
                                        Button(lang.text("Unlink session")) { store.setLinked(false, between: session, and: other) }
                                    }
                            }
                        }
                    }
                }
                Divider()
                Text(lang.text("Conversation")).font(.headline)
                if let readError {
                    Label(lang.diagnostic(readError), systemImage: "exclamationmark.circle").foregroundStyle(.secondary)
                } else if let messages {
                    if messages.isEmpty { Text(lang.text("No local messages to display.")).foregroundStyle(.secondary) }
                    if !showingAll && messages.count > 20 {
                        Button(lang.text("Show %@ earlier messages", lang.number(messages.count - 20))) { showingAll = true }.controlSize(.small)
                    }
                    LazyVStack(alignment: .leading, spacing: 16) {
                        ForEach(showingAll ? messages[...] : messages.suffix(20)) { message in
                            VStack(alignment: .leading, spacing: 5) {
                                if !message.isUser {
                                    Text(session.agent.name).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                }
                                Text(verbatim: message.text).textSelection(.enabled).lineSpacing(2)
                            }.padding(.horizontal, message.isUser ? 14 : 0).padding(.vertical, message.isUser ? 10 : 3)
                                .background(message.isUser ? Surface.selection : .clear, in: RoundedRectangle(cornerRadius: 15))
                                .frame(maxWidth: .infinity, alignment: message.isUser ? .trailing : .leading)
                        }
                    }
                } else { ProgressView().controlSize(.small) }
            }.frame(maxWidth: 650, alignment: .leading).padding(.horizontal, 22).padding(.vertical, 22)
                .frame(maxWidth: .infinity)
        }
        .sheet(isPresented: $choosing) { PairPicker(session: session) }
        // Navigation gives each session its own view. A completed scan also reloads
        // the visible transcript, including edits that keep the index timestamp.
        .task(id: store.library.refreshed) {
            do {
                let result = try await Task.detached(priority: .userInitiated) { try LocalIndex.messages(for: session) }.value
                guard !Task.isCancelled else { return }
                messages = result
                readError = nil
            } catch {
                guard !Task.isCancelled else { return }
                messages = nil
                readError = error.localizedDescription
            }
        }
    }

}

private struct PairPicker: View {
    @Environment(\.appLanguage) private var lang
    let session: Session
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @ViewState private var search = ""
    var body: some View {
        let options = store.library.linkCandidates(for: session.id).filter {
            search.isEmpty || $0.title.localizedCaseInsensitiveContains(search)
        }
        VStack(alignment: .leading, spacing: 12) {
            Text(lang.text("Link sessions in this project")).font(.title2.weight(.semibold))
            TextField(lang.text("Search the other agent’s sessions"), text: $search).textFieldStyle(.roundedBorder)
            if options.isEmpty {
                ContentUnavailableView(lang.text("No matching sessions"), systemImage: "link")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(options) { other in
                    let linked = store.pairs.contains(SessionPair(session.id, other.id))
                    Button { store.setLinked(!linked, between: session, and: other) } label: {
                        HStack {
                            AgentIcon(agent: other.agent, size: 22)
                            Text(other.title).lineLimit(2)
                            Spacer()
                            Image(systemName: linked ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(store.profileColor(for: other.agent))
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }.listStyle(.inset)
            }
            HStack { Spacer(); Button(lang.text("Done")) { dismiss() }.keyboardShortcut(.defaultAction) }
        }.padding(20).frame(width: 460, height: 356)
    }
}
