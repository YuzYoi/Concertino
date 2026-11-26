import SwiftUI
import ConcertinoCore

struct SessionRow: View {
    let session: Session
    var showAgent = true
    var body: some View {
        HStack(spacing: 10) {
            if showAgent { AgentIcon(agent: session.agent, size: 25) }
            VStack(alignment: .leading, spacing: 3) {
                Text(session.title).lineLimit(1)
                if showAgent {
                    Text([session.agent.shortName, session.isChild ? "Subagent" : nil, session.archived ? "Archived" : nil]
                        .compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Text(Interface.timestamp(session.updated))
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Image(systemName: "chevron.forward").font(.caption2).foregroundStyle(.tertiary)
        }.padding(.vertical, 5).contentShape(Rectangle())
    }
}

struct ProjectView: View {
    let project: Project
    @EnvironmentObject private var store: AppStore
    @State private var search = ""
    @State private var filter: Agent?
    @State private var children = false
    @State private var git: GitTree?
    @State private var showingGit = false
    private var visible: [Session] {
        project.sessions.filter { s in
            (children || !s.isChild) && (filter == nil || s.agent == filter)
                && (search.isEmpty || s.title.localizedCaseInsensitiveContains(search) || s.uuid.localizedCaseInsensitiveContains(search))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    Image(systemName: project.agents.count > 1 ? "link" : "folder").foregroundStyle(.secondary)
                    Text(project.name).font(.system(size: 27, weight: .semibold))
                    Spacer()
                    if let git {
                        Button("Git tree") { showingGit = true }.controlSize(.small)
                            .popover(isPresented: $showingGit) { GitBrowser(tree: git) }
                    }
                }
                if !project.path.isEmpty {
                    Text(displayPath(project.path)).font(.callout).foregroundStyle(.secondary)
                        .lineLimit(2).textSelection(.enabled)
                }
            }
            HStack(spacing: 9) {
                ForEach(Agent.allCases.filter(project.agents.contains), id: \.self) { agent in
                    HStack(spacing: 4) { Circle().fill(agent.tint).frame(width: 6, height: 6); Text(agent.shortName) }
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("Show subagents", isOn: $children).toggleStyle(.checkbox).font(.caption)
            }
            HStack {
                TextField("Search by session title or ID", text: $search).textFieldStyle(.roundedBorder)
                Picker("Agent", selection: $filter) {
                    Text("All agents").tag(nil as Agent?)
                    ForEach(Agent.allCases, id: \.self) { Text($0.shortName).tag(Optional($0)) }
                }.labelsHidden().fixedSize()
            }
            Divider()
            if visible.isEmpty {
                ContentUnavailableView("No matching sessions", systemImage: "bubble.left.and.bubble.right")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(visible) { session in
                            Button { store.show(session) } label: { SessionRow(session: session) }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button("Copy session link") { store.copy(session.link.absoluteString, feedback: "Session link copied") }
                                }
                            Divider()
                        }
                    }
                }
            }
        }.frame(maxWidth: 690).padding(.horizontal, 34).padding(.top, 18).padding(.bottom, 18)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .task(id: project.path) {
                let result = await Task.detached { GitTree.read(at: project.path) }.value
                if !Task.isCancelled { git = result }
            }
    }
}

private struct GitBrowser: View {
    let tree: GitTree
    @State private var stack: [GitTree.Item] = []
    @State private var items: [GitTree.Item] = []
    @State private var isWorktrees = false
    private var object: String { stack.last?.object ?? "HEAD" }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Git tree", selection: $isWorktrees) {
                Text("Files at HEAD").tag(false)
                Text("Worktrees").tag(true)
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
                    ContentUnavailableView("No committed files", systemImage: "folder")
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
    let session: Session
    @EnvironmentObject private var store: AppStore
    @State private var messages: [Message]?
    @State private var readError: String?
    @State private var choosing = false
    @State private var showingAll = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 7) {
                    AgentIcon(agent: session.agent, size: 23)
                    Text(session.agent.name)
                    if session.isChild { Text("· Subagent") }
                    if session.archived { Text("· Archived") }
                    Spacer()
                    Text(Interface.timestamp(session.updated))
                }.font(.callout).foregroundStyle(.secondary)
                Text(session.title).font(.system(size: 24, weight: .semibold)).textSelection(.enabled)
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
                ViewThatFits(in: .horizontal) {
                    HStack { actions }
                    VStack(alignment: .leading) { actions }
                }
                if !session.roots.isEmpty || !store.linked(to: session).isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Linked sessions").font(.headline)
                            Spacer()
                            Button("Link a session…") { choosing = true }.controlSize(.small)
                        }
                        let linked = store.linked(to: session)
                        if linked.isEmpty {
                            Text("Link a session from the other agent in this project.").font(.callout).foregroundStyle(.secondary)
                        } else {
                            ForEach(linked) { other in
                                Button { store.show(other) } label: { SessionRow(session: other) }.buttonStyle(.plain)
                            }
                        }
                    }
                }
                Divider()
                Text("Conversation").font(.headline)
                if let readError {
                    Label(readError, systemImage: "exclamationmark.circle").foregroundStyle(.secondary)
                } else if let messages {
                    if messages.isEmpty { Text("No local messages to display.").foregroundStyle(.secondary) }
                    if !showingAll && messages.count > 20 {
                        Button("Show \(messages.count - 20) earlier messages") { showingAll = true }.controlSize(.small)
                    }
                    LazyVStack(alignment: .leading, spacing: 16) {
                        ForEach(showingAll ? messages[...] : messages.suffix(20)) { message in
                            VStack(alignment: .leading, spacing: 5) {
                                if !message.isUser {
                                    Text(session.agent.shortName).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                }
                                Text(verbatim: message.text).textSelection(.enabled).lineSpacing(2)
                            }.padding(.horizontal, message.isUser ? 14 : 0).padding(.vertical, message.isUser ? 10 : 3)
                                .background(message.isUser ? Surface.selection : .clear, in: RoundedRectangle(cornerRadius: 15))
                                .frame(maxWidth: .infinity, alignment: message.isUser ? .trailing : .leading)
                        }
                    }
                } else { ProgressView().controlSize(.small) }
            }.frame(maxWidth: 650, alignment: .leading).padding(.horizontal, 34).padding(.vertical, 22)
                .frame(maxWidth: .infinity)
        }
        .sheet(isPresented: $choosing) { PairPicker(session: session) }
        .task(id: session.id) {
            do {
                let result = try await Task.detached(priority: .userInitiated) { try LocalIndex.messages(for: session) }.value
                if !Task.isCancelled { messages = result }
            } catch { if !Task.isCancelled { readError = error.localizedDescription } }
        }
    }

    @ViewBuilder private var actions: some View {
        if session.originalLink != nil {
            Button { store.openOriginal(session) } label: {
                Label(session.agent == .codex ? "Open in ChatGPT" : "Open project in Antigravity", systemImage: "arrow.up.forward.app")
            }
        }
        Button { store.copy(session.link.absoluteString, feedback: "Session link copied") } label: {
            Label("Copy session link", systemImage: "link")
        }
        if session.agent == .antigravity {
            Menu {
                Button("Copy CLI resume command") {
                    store.copy("agy --conversation \(session.uuid)", feedback: "Resume command copied")
                }
            } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton).fixedSize().help("More actions")
        } else if let url = session.originalLink {
            Menu {
                Button("Copy Codex link") { store.copy(url.absoluteString, feedback: "Codex link copied") }
            } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton).fixedSize().help("More actions")
        }
    }
}

private struct PairPicker: View {
    let session: Session
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    private var options: [Session] {
        let roots = Set(session.roots)
        return store.library.sessions.filter {
            $0.agent != session.agent && !roots.isDisjoint(with: $0.roots)
                && (search.isEmpty || $0.title.localizedCaseInsensitiveContains(search))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Link sessions in this project").font(.title2.weight(.semibold))
            TextField("Search the other agent’s sessions", text: $search).textFieldStyle(.roundedBorder)
            if options.isEmpty {
                ContentUnavailableView("No matching sessions", systemImage: "link")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(options) { other in
                    Button { store.toggle(session, other) } label: {
                        HStack {
                            AgentIcon(agent: other.agent, size: 22)
                            Text(other.title).lineLimit(2)
                            Spacer()
                            Image(systemName: store.pairs.contains(SessionPair(session.id, other.id)) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(other.agent.tint)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }.listStyle(.inset)
            }
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
        }.padding(20).frame(width: 460, height: 356)
    }
}
