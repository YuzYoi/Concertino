import ConcertinoCore
import SwiftUI

/// The panel uses the reader's existing snapshot. A source label locates
/// the message that supplied it. It never grants access to a file.
struct SessionInspector: View {
    let session: Session
    let target: InspectorTarget
    let project: String?
    let entry: SessionTranscriptState.Entry?
    let validate: (Message) -> Bool
    let reveal: (Message) -> Void
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @Environment(\.colorScheme) private var scheme
    @ViewState private var links: (date: Date, rows: ConversationReferences)?
    @ViewState private var repository: (path: String, working: ProjectGit.WorkingChanges)?

    @Environment(\.conversationInspector) private var layout
    @ViewState private var revision = 0
    private struct GitRequest: Equatable {
        let project: String?
        let revision: Int
        let refreshID: Int
    }

    private var references: ConversationReferences? {
        guard let links, links.date == entry?.readAt else { return nil }
        return links.rows
    }

    private var context: [Message] {
        guard let entry else { return [] }
        // Use the prompt index, not the mounted rows or another history read.
        if entry.prompts.isEmpty { return Array(entry.messages.suffix(1)) }
        return entry.prompts.suffix(8).map { entry.messages[$0] }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let project, let repository, repository.path == project {
                changes(project, repository.working)
            }
            if let rows = references?.requests, !rows.isEmpty {
                InspectorSection(section: .requests) {
                    ForEach(rows) { row in
                        if let url = row.url {
                            Button {
                                guard validate(row.message) else { return }
                                NSWorkspace.shared.open(url)
                            } label: {
                                InspectorRow {
                                    RepositoryGlyph(kind: .request)
                                    Text(verbatim: row.title).truncationMode(.tail)
                                    Spacer(minLength: 0)
                                    InspectorSymbol(name: "arrow.up.right", size: 10.5)
                                }
                            }.buttonStyle(DetailRowStyle()).help(url.absoluteString)
                        }
                    }
                }
            }
            if store.childrenBySession[session.id]?.isEmpty == false {
                InspectorSection(section: .children) {
                    SessionChildrenButton(session: session, target: target)
                }
            }
            if let rows = references?.sources, !rows.isEmpty {
                InspectorSection(section: .sources) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        let fallback = row.isImage ? lang.text("Image %@", lang.number(index + 1)) : lang.text("Attachment")
                        locate(row.message, title: row.title.isEmpty ? fallback : row.title,
                               icon: row.isImage ? "photo" : "doc.text")
                    }
                }
            }
            let context = context
            if !context.isEmpty {
                InspectorSection(section: .messages) {
                    ForEach(context) { message in
                        let title = CodexQuestionReply(message, agent: session.agent)?.pairs.first?.answer
                            ?? ReadingOutline.excerpt(message, terms: [])
                        locate(message, title: title.isEmpty ? lang.text("Attachment") : title,
                               icon: "bubble.left", date: message.timestamp, prompt: true)
                    }
                }
            }
        }
        .task(id: entry?.readAt) {
            guard let entry else { links = nil; return }
            let messages = entry.messages
            let collect = Task.detached(priority: .utility) { ConversationReferences.collect(messages) }
            let rows = await withTaskCancellationHandler { await collect.value } onCancel: { collect.cancel() }
            guard !Task.isCancelled else { return }
            links = (entry.readAt, rows)
        }
        // Update after an explicit reload or a return to the app. Streaming
        // transcript changes and background quota scans never run git.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if store.contentVisible && target.isCurrent(in: store) { revision &+= 1 }
        }
        .task(id: GitRequest(project: project, revision: revision, refreshID: layout.refreshID)) {
            guard let project else { repository = nil; return }
            let result = await ProjectGit(path: project).workingChanges()
            guard !Task.isCancelled else { return }
            repository = result.map { (project, $0) }
        }
    }

    private func changes(_ path: String, _ working: ProjectGit.WorkingChanges) -> some View {
        let label = store.treeLabel(path) + " · " + working.branch
        return InspectorSection(section: .changes) {
            InspectorRow {
                RepositoryGlyph(kind: .branch)
                Text(verbatim: label).truncationMode(.middle).help(label)
                Spacer(minLength: 0)
                if let added = working.additions, let removed = working.deletions {
                    HStack(spacing: 6) {
                        Text("+" + lang.number(added))
                            .foregroundStyle(scheme == .dark ? Color.green : Color(red: 0.025, green: 0.48, blue: 0.23))
                        Text("−" + lang.number(removed))
                            .foregroundStyle(scheme == .dark ? Color.red : Color(red: 0.77, green: 0.13, blue: 0.17))
                    }
                    .font(.system(size: 12)).monospacedDigit().minimumScaleFactor(0.85)
                }
            }
        }
    }

    private func locate(_ message: Message, title: String, icon: String, date: Date? = nil,
                        prompt: Bool = false) -> some View {
        Button {
            if validate(message) { reveal(message) }
        } label: {
            InspectorRow {
                InspectorSymbol(name: icon)
                Text(verbatim: title).truncationMode(prompt ? .tail : .middle)
                if let date {
                    Spacer(minLength: 0)
                    Text(lang.compactDateOrTime(date, relativeTo: .now))
                        .font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize()
                }
            }
        }.buttonStyle(DetailRowStyle()).help(title)
    }
}

private struct SessionChildrenButton: View {
    let session: Session
    let target: InspectorTarget
    @Environment(\.appLanguage) private var lang
    @EnvironmentObject private var store: AppStore
    @ViewState private var showingChildren = false

    private var children: [Session] { store.childrenBySession[session.id] ?? [] }
    private var current: Bool {
        !children.isEmpty && target.isCurrent(in: store)
    }

    var body: some View {
        let title = lang.text("Subagents") + " · " + lang.number(children.count)
        Button {
            guard current else { return }
            showingChildren.toggle()
        } label: {
            InspectorRow {
                RailGlyph(icon: .agent(session.agent))
                Text(lang.sessionCount(children.count))
                InspectorSymbol(name: "chevron.right", size: 10)
            }
        }
        .buttonStyle(DetailRowStyle())
        .help(title).accessibilityLabel(title)
        .popover(isPresented: $showingChildren) { childList }
        .onDisappear { showingChildren = false }
    }

    private var childList: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(lang.text("Subagents")).font(AppTypography.sectionTitle)
            DetailScrollView {
                LazyVStack(spacing: 3) {
                    ForEach(children) { child in
                        let name = child.displayTitle(in: lang)
                        let role = child.childRole(in: lang)
                        Button {
                            showingChildren = false
                            guard current, let live = children.first(where: { $0.id == child.id }),
                                  live.sourceFile == child.sourceFile else { return }
                            store.showLinked(live, from: session)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(child.agent == .antigravity ? name : role)
                                        .font(.callout).lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    Text(lang.timestamp(child.updated)).foregroundStyle(.secondary).font(.caption)
                                }
                                if name != role && (child.agent != .antigravity || child.title != Session.untitledTitle) {
                                    Text(child.agent == .antigravity ? role : name)
                                        .lineLimit(1).foregroundStyle(.secondary)
                                }
                            }
                            .padding(8).contentShape(Rectangle())
                        }.buttonStyle(DetailRowStyle())
                    }
                }
            }
            .frame(height: min(306, CGFloat(children.count) * 56))
        }.padding(14).frame(width: 350)
    }
}
