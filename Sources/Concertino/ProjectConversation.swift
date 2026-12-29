import ConcertinoCore
import SwiftUI

/// The reference identifies a native workspace only. Never use its draft,
/// reply settings, title, or transcript as the first message.
struct ProjectConversation {
    let path: String
    let reference: Session

    var agent: Agent { reference.agent }
    var key: String { key(for: reference.codexProjectID ?? reference.projectID ?? "") }

    private func key(for nativeID: String) -> String {
        "new/\(agent.rawValue)/\(nativeID.utf8.count):\(nativeID)/\(path)"
    }

    @MainActor func draftKey(in store: AppStore) -> String {
        guard agent == .codex, reference.codexProjectID == nil else { return key }
        // A legacy reference may have no ID even though the registry knows it.
        // Without either identity keep the draft local to this reference.
        if let ids = store.library.codexProjectIDs[path], ids.count == 1, let id = ids.first {
            return key(for: id)
        }
        return "unbound/\(reference.id)/\(path)"
    }

    private static func eligible(_ item: Session, in project: Project, enabled: Set<Agent>, codexIDs: Set<String>?) -> Bool {
        guard enabled.contains(item.agent), project.agents.contains(item.agent), item.roots.contains(project.path),
              item.supportsOriginalDesktop(in: project.path) else { return false }
        // Older indexes omit the registry. Core still checks project/list before dispatch.
        guard item.agent == .codex, let codexIDs else { return true }
        return codexIDs.count == 1 && (item.codexProjectID == nil || item.codexProjectID == codexIDs.first)
    }

    @MainActor static func supported(in group: String, store: AppStore) -> Bool {
        let enabled = store.workspace.enabledAgents
        return store.tree.sources[group]?.contains { root in
            guard let project = store.projectsByPath[root] else { return false }
            let ids = store.library.codexProjectIDs[root]
            return project.sessions.contains { eligible($0, in: project, enabled: enabled, codexIDs: ids) }
        } == true
    }

    static func references(in project: Project, enabled: Set<Agent>, codexIDs: Set<String>?,
                           connection: DesktopProjectConnection?) -> [Self] {
        let root = project.path
        return Agent.allCases.compactMap { agent in
            guard enabled.contains(agent), project.agents.contains(agent) else { return nil }
            let source = project.sessions.first { item in
                guard item.agent == agent, eligible(item, in: project, enabled: enabled, codexIDs: codexIDs) else { return false }
                return agent == .codex || item.projectID.map { connection == .connected($0) } == true
            }
            return source.map { Self(path: root, reference: $0) }
        }
    }

    @MainActor static func choices(in group: String, store: AppStore) -> [Self] {
        (store.tree.sources[group] ?? []).flatMap { path -> [Self] in
            guard let project = store.projectsByPath[path] else { return [] }
            return references(in: project, enabled: store.workspace.enabledAgents,
                              codexIDs: store.library.codexProjectIDs[path],
                              connection: store.pendingConnections[path] == nil ? store.desktopConnections[path] : nil)
        }
    }

    @MainActor func current(in store: AppStore) -> Bool {
        guard let project = store.projectsByPath[path], let live = store.sessionsByID[reference.id],
              live.sourceFile == reference.sourceFile, live.hasSameDesktopSource(as: reference, in: path),
              Self.eligible(live, in: project, enabled: store.workspace.enabledAgents,
                            codexIDs: store.library.codexProjectIDs[path]) else { return false }
        if agent == .codex { return true }
        return store.pendingConnections[path] == nil && live.projectID.map { store.desktopConnections[path] == .connected($0) } == true
    }

    func turn(_ message: String) throws -> ConversationTurn {
        try ConversationTurn(source: reference, project: path, destination: .newInProject, prompt: message)
    }
}

extension ConversationTurn {
    var projectStart: ProjectConversation? {
        target == nil && agent == source.agent ? ProjectConversation(path: directory, reference: source) : nil
    }
}

extension ConversationOutbox.Delivery {
    /// A desktop ID can arrive before indexing. Never infer it from recency.
    @MainActor func projectSession(in store: AppStore) -> Session? {
        guard turn.projectStart != nil, !phase.retryable, let targetID, let session = store.sessionsByID[targetID],
              session.agent == turn.agent, session.id != turn.source.id, session.roots.contains(turn.directory),
              session.supportsOriginalDesktop(in: turn.directory),
              store.workspace.enabledAgents.contains(turn.agent) else { return nil }
        if session.agent == .antigravity {
            guard session.projectID == turn.source.projectID else { return nil }
        } else {
            guard let projectID, session.codexProjectID == nil || session.codexProjectID == projectID,
                  store.library.codexProjectIDs[turn.directory].map({ $0 == [projectID] }) != false else { return nil }
        }
        return session
    }
}

/// After the initial poll, observe only this request's terminal journal.
/// Calling poll again can start another worker if the previous one exited.
struct ProjectReceipt: Decodable, Sendable {
    let requestID: String
    let callerURI: String
    let projectPath: String
    let projectID: String?
    let uri: String?
    private let surface: String?
    private let status: String?
    private let replyRef: String?

    init(_ result: AgentTurnStatus) {
        requestID = result.requestID
        callerURI = result.callerURI
        projectPath = result.projectPath
        projectID = result.projectID
        uri = result.uri
        surface = result.surface
        status = result.status
        replyRef = result.replyRef
    }

    func check(_ turn: ConversationTurn) throws -> (ConversationOutbox.Phase, String?) {
        let id = uri.flatMap(URL.init(string:)).flatMap(Session.id(from:))
        let pending = status == "running" || status == "syncing"
        let expected = turn.agent == .codex ? turn.source.codexProjectID : turn.source.projectID
        guard turn.projectStart != nil, requestID == turn.id.uuidString.lowercased(),
              callerURI == turn.source.link.absoluteString, projectPath == turn.directory,
              surface == "desktop" || (surface == nil && turn.agent == .antigravity),
              (pending && projectID == nil) || (projectID?.isEmpty == false && (expected == nil || projectID == expected)),
              id.map({ $0 != turn.source.id && $0.hasPrefix(turn.agent.rawValue + "/") &&
                  uri == "concertino://session/" + $0 }) ?? (pending && uri == nil)
        else { throw EnsembleIssue("Could not verify the destination of this message.") }
        switch status {
        case "running": return (.sending, id)
        case "syncing": return (.syncing, id)
        case "ended_without_reply" where replyRef == nil: return (.unanswered, id)
        case "completed", nil:
            // Desktop's native journal omits status on a successful turn.
            guard (status != nil || turn.agent == .antigravity), let id,
                  replyRef?.hasPrefix("v1/" + id + "/") == true else { return (.uncertain, nil) }
            return (.received, id)
        default: return (.uncertain, nil)
        }
    }

    static func read(_ turn: ConversationTurn, support: URL, home: URL, codexHome: URL) throws -> Self? {
        guard turn.projectStart != nil else { throw EnsembleIssue("Check delivery") }
        let root = turn.agent == .codex ? "CodexTurns" : "AgentTurns"
        let job = support.appendingPathComponent("\(root)/Replies/\(turn.source.uuid)/\(turn.id.uuidString.lowercased())")
        let receipt = job.appendingPathComponent("receipt.json")
        guard FileManager.default.fileExists(atPath: receipt.path) else {
            for marker in ["failed", "error"] where FileManager.default.fileExists(atPath: job.appendingPathComponent(marker).path) {
                throw EnsembleIssue("Delivery unconfirmed")
            }
            return nil
        }
        let result = try JSONDecoder().decode(Self.self, from: Data(contentsOf: receipt))
        let (phase, targetID) = try result.check(turn)
        if turn.agent == .antigravity {
            let uuid = try String(contentsOf: job.appendingPathComponent("desktop-id"), encoding: .utf8)
            guard try String(contentsOf: job.appendingPathComponent("surface"), encoding: .utf8) == "desktop",
                  try String(contentsOf: job.appendingPathComponent("desktop-project"), encoding: .utf8) == turn.source.projectID,
                  targetID == "antigravity/" + uuid
            else { throw EnsembleIssue("Could not verify the destination of this message.") }
        }
        if phase == .received, let uri = result.uri, let ref = result.replyRef {
            // The reader checks the exact native message and digest before pagination.
            guard (try? SessionLinkReader.read(uri, limit: 1, replyRef: ref, home: home, codexHome: codexHome)) != nil else { return nil }
        }
        return result
    }
}

/// Pin the destination when editing begins. A re-index can replace the
/// reference session, but only the same native project may reuse its text.
@MainActor struct ProjectConversationDraft {
    let project: ProjectConversation
    let key: String
    private let generation: Int

    init(_ project: ProjectConversation, store: AppStore) {
        self.project = project
        key = project.draftKey(in: store)
        generation = store.sourceGeneration
    }

    static func initial(in group: String, choices: [ProjectConversation], store: AppStore,
                        outbox: ConversationOutbox) -> ProjectConversation? {
        let destinations = choices.map { Self($0, store: store) }
        let editing = destinations.first { outbox.deliveries[$0.key] == nil && !outbox.draft($0.key).isEmpty }
        let pending = destinations.first { outbox.deliveries[$0.key]?.phase.active == true }
        let receipt = destinations.first { outbox.deliveries[$0.key] != nil }
        let current = choices.first { $0.path == store.route?.ensemblePath } ?? choices.first { $0.path == group }
        return (editing ?? pending ?? receipt)?.project ?? current ?? choices.first
    }

    func current(in group: String, store: AppStore) -> Bool {
        generation == store.sourceGeneration && store.tree.group[project.path] == group &&
            key == project.draftKey(in: store) && project.current(in: store)
    }

    func edit(_ message: String, store: AppStore, outbox: ConversationOutbox) {
        guard generation == store.sourceGeneration else { return }
        outbox.edit(message, for: key)
    }

    func submit(_ message: String, in group: String, store: AppStore, outbox: ConversationOutbox) -> Bool {
        guard current(in: group, store: store), ConversationOutbox.validMessage(message),
              outbox.draft(key).utf8.elementsEqual(message.utf8),
              let turn = try? project.turn(message), outbox.send(turn, store: store) else { return false }
        // Publishing the receipt can synchronously change the draft. Compare
        // the original bytes, before the transport trimmed its prompt.
        if outbox.draft(key).utf8.elementsEqual(message.utf8) {
            edit("", store: store, outbox: outbox)
        }
        return true
    }
}

struct ProjectConversationPanel: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    let group: String
    @ObservedObject var outbox: ConversationOutbox
    let close: () -> Void
    @ViewState private var selection: ProjectConversationDraft?
    @ViewState private var message = ""
    @ViewState private var checking = true
    @ViewState private var issue: String?

    var body: some View {
        let choices = ProjectConversation.choices(in: group, store: store)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(verbatim: store.treeLabel(group)).font(.headline).lineLimit(1).truncationMode(.middle)
                    .help(displayPath(selection?.project.path ?? group))
                Spacer(minLength: 0)
                if let selected = selection?.project {
                    client(selected, choices: choices).fixedSize()
                }
            }
            if let draft = selection {
                let selected = draft.project
                if (store.tree.sources[group]?.count ?? 0) > 1 {
                    folder(selected, choices: choices)
                }
                if let delivery = outbox.deliveries[draft.key] {
                    status(delivery, key: draft.key)
                } else if draft.current(in: group, store: store) {
                    ConversationField(message: binding(for: draft), agent: selected.agent, prompt: lang.text("Write a message"),
                                      sendLabel: lang.text("Send to %@", selected.agent.name), focusOnOpen: true,
                                      canSend: ConversationOutbox.validMessage(message), submit: { submit(draft) }) { EmptyView() }
                        .id(draft.key)
                    if let issue { Text(lang.text(issue)).font(.callout).foregroundStyle(.secondary) }
                } else {
                    Text(lang.text("The calling project or session link has changed.")).foregroundStyle(.secondary)
                }
            } else if checking {
                ProgressView(lang.text("Checking…")).controlSize(.small)
            } else {
                Text(lang.text("Check this project’s desktop connection before sending."))
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14).frame(width: 356, alignment: .leading)
        .task {
            // The global connection monitor runs only in two-client workspaces.
            let needsConnection = store.tree.sources[group]?.contains { path in
                store.projectsByPath[path]?.agents.contains(.antigravity) == true &&
                    (!store.canCollaborate || store.desktopConnections[path] == nil)
            }
            if store.workspace.enabledAgents.contains(.antigravity), needsConnection == true {
                await store.refreshDesktopConnections()
            }
            guard !Task.isCancelled else { return }
            checking = false
            let options = ProjectConversation.choices(in: group, store: store)
            if let option = ProjectConversationDraft.initial(in: group, choices: options, store: store, outbox: outbox) {
                select(option)
            }
        }
    }

    @ViewBuilder private func client(_ selected: ProjectConversation, choices: [ProjectConversation]) -> some View {
        let agents = choices.filter { $0.path == selected.path }
        if agents.contains(where: { $0.agent != selected.agent }) {
            EnsembleClientPicker(title: lang.text("Agent"), agent: selected.agent, path: selected.path) { agent in
                if let item = agents.first(where: { $0.agent == agent }) { select(item) }
            }
        } else {
            HStack(spacing: 4) {
                AgentIcon(agent: selected.agent, size: .inline)
                Text(verbatim: selected.agent.name).font(.callout)
            }
        }
    }

    @ViewBuilder private func folder(_ selected: ProjectConversation, choices: [ProjectConversation]) -> some View {
        let paths = (store.tree.sources[group] ?? []).filter { path in choices.contains { $0.path == path } }
        let title = displayPath(selected.path)
        if paths.contains(where: { $0 != selected.path }) {
            Menu {
                ForEach(paths, id: \.self) { path in
                    Button(displayPath(path)) {
                        let options = choices.filter { $0.path == path }
                        if let choice = options.first(where: { $0.agent == selected.agent }) ?? options.first { select(choice) }
                    }
                }
            } label: { ProjectItemLabel(title: title, hasMenu: true).font(.callout).foregroundStyle(.secondary) }
            .ensembleMenu(lang.text("Working folder"), value: title).help(title)
        } else {
            ProjectItemLabel(title: title).font(.callout).foregroundStyle(.secondary).help(title)
        }
    }

    private func binding(for draft: ProjectConversationDraft) -> Binding<String> {
        Binding(get: { selection?.key == draft.key ? message : "" }, set: { value in
            guard selection?.key == draft.key, outbox.deliveries[draft.key] == nil else { return }
            draft.edit(value, store: store, outbox: outbox)
            message = value
            issue = nil
        })
    }

    private func select(_ option: ProjectConversation) {
        let draft = ProjectConversationDraft(option, store: store)
        selection = draft
        message = outbox.draft(draft.key)
        issue = nil
    }

    private func submit(_ draft: ProjectConversationDraft) {
        guard selection?.key == draft.key else { return }
        guard draft.submit(message, in: group, store: store, outbox: outbox) else {
            issue = "Check the previous delivery first."
            return
        }
        message = outbox.draft(draft.key)
    }

    @ViewBuilder private func status(_ delivery: ConversationOutbox.Delivery, key: String) -> some View {
        let phase = delivery.phase
        HStack(spacing: 4) {
            if phase.active { ProgressView().controlSize(.mini) }
            Text(lang.text(phase.title)).font(.callout).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            if delivery.projectSession(in: store) != nil {
                Button(lang.text("View session")) {
                    guard let live = outbox.deliveries[key], live.turn.id == delivery.turn.id,
                          let target = live.projectSession(in: store) else { return }
                    close()
                    store.openInLibrary(target.id, rememberRoute: true)
                }.buttonStyle(InlineActionStyle(inset: 5))
            } else if phase.retryable {
                Button { store.copy(delivery.turn.prompt, feedback: "Copied") } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(InlineActionStyle(inset: 4))
                .accessibilityLabel(lang.text("Copy message")).help(lang.text("Copy message"))
            }
            if !phase.active {
                Button {
                    guard outbox.deliveries[key]?.turn.id == delivery.turn.id else { return }
                    outbox.dismiss(key)
                } label: { Image(systemName: "xmark") }
                .buttonStyle(InlineActionStyle(inset: 4))
                .accessibilityLabel(lang.text("Dismiss")).help(lang.text("Dismiss"))
            }
        }
        if case .error(let reason) = phase {
            let detail = lang.diagnostic(reason)
            Text(verbatim: detail).font(.caption).foregroundStyle(.secondary).lineLimit(3).help(detail)
        }
        Text(verbatim: delivery.turn.prompt).font(.callout).lineLimit(2).textSelection(.enabled)
    }
}
