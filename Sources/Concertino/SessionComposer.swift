import Combine
import ConcertinoCore
import SwiftUI

/// A send belongs to its conversation, not the lifetime of the split view.
/// Only an explicit send creates a request. Polls and retries reuse that ID.
@MainActor final class ConversationOutbox: ObservableObject {
    enum Phase: Equatable {
        case sending, syncing, received, unanswered, uncertain, error(String)
        case notSent(CodexWorkflow.ReplyBlock)

        var active: Bool { self == .sending || self == .syncing }
        var title: String {
            switch self {
            case .sending: "Waiting for a reply"
            case .syncing: "Syncing reply"
            case .received: "Reply received"
            case .unanswered: "Ended without a reply"
            case .uncertain: "Delivery unconfirmed"
            case .error: "Check delivery"
            case .notSent: "Message not sent"
            }
        }
        var retryable: Bool {
            switch self {
            case .uncertain, .error: true
            default: false
            }
        }
    }

    struct Delivery {
        let turn: ConversationTurn
        var phase = Phase.sending
        var targetID: String?
        var projectID: String?
        var keptNewDraft = false
    }

    @Published private(set) var deliveries: [String: Delivery] = [:]
    @Published private var selections = [String: ReplySelection]()
    @Published private var groupRequests = [String: UUID]()
    private var tasks: [String: Task<Void, Never>] = [:]
    private var drafts = [String: String]()
    let inserted = PassthroughSubject<String, Never>()
    private var finished = [String]()
    typealias Transport = @Sendable (ConversationTurn) throws -> AgentTurnStatus
    typealias ProjectObserver = @Sendable (ConversationTurn) throws -> ProjectReceipt?
    private let transport: Transport
    private let observeProject: ProjectObserver

    init(observeProject: @escaping ProjectObserver = { _ in nil }, transport: @escaping Transport) {
        self.observeProject = observeProject
        self.transport = transport
    }

    convenience init() {
        self.init(observeProject: { turn in
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent(Bundle.main.bundleIdentifier ?? "io.github.idealstarry.concertino")
            return try ProjectReceipt.read(turn, support: support, home: FileManager.default.homeDirectoryForCurrentUser,
                                           codexHome: LocalIndex.codexDirectory())
        }, transport: { turn in
            if let project = turn.projectStart, let id = project.reference.projectID,
               project.agent == .antigravity, DesktopProjectConnection.status(path: project.path, revision: nil) != .connected(id) {
                throw EnsembleIssue("Check this project’s desktop connection before sending.")
            }
            return try turn.poll()
        })
    }

    static func validMessage(_ text: String) -> Bool {
        text.utf8.count <= 64_000 && !text.utf8.contains(0) && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func draft(_ id: String) -> String { drafts[id] ?? "" }

    func insert(_ text: String, into id: String) {
        let original = draft(id)
        edit(original.isEmpty ? text : original + "\n\n" + text, for: id)
        inserted.send(id)
    }
    func edit(_ text: String, for id: String) { drafts[id] = text.isEmpty ? nil : text }
    func selection(_ id: String) -> ReplySelection { selections[id] ?? ReplySelection() }
    func select(_ value: ReplySelection, for id: String) {
        selections[id] = value == ReplySelection() ? nil : value
    }
    func reset() {
        tasks.values.forEach { $0.cancel() }
        tasks.removeAll()
        drafts.removeAll()
        selections.removeAll()
        finished.removeAll()
        deliveries.removeAll()
        groupRequests.removeAll()
    }

    func busy(_ id: String) -> Bool {
        groupRequests[id] != nil || deliveries.contains { key, value in
            value.phase.active && (key == id || value.targetID == id)
        }
    }

    // SessionComposer, Ensemble and project moves all consult busy(). Keep the
    // group's prompt and recovery state out of the single-session retry UI.
    func reserveGroupTurn(_ id: String, request: UUID) -> Bool {
        guard !busy(id), !deliveries.contains(where: { key, value in
            value.phase.retryable && (key == id || value.targetID == id)
        }) else { return false }
        groupRequests[id] = request
        return true
    }

    func ownsGroupTurn(_ id: String, request: UUID) -> Bool {
        groupRequests[id] == request
    }

    func releaseGroupTurn(_ id: String, request: UUID) {
        if ownsGroupTurn(id, request: request) { groupRequests[id] = nil }
    }

    func dismiss(_ id: String) {
        guard deliveries[id]?.phase.active == false else { return }
        deliveries[id] = nil
        finished.removeAll { $0 == id }
    }

    @discardableResult
    func send(_ turn: ConversationTurn, store: AppStore) -> Bool {
        guard store.movingCodexID != turn.source.id,
              turn.target.map({ store.movingCodexID != $0.id }) != false,
              !store.ensemble.owns(turn.source.id),
              turn.target.map({ !store.ensemble.owns($0.id) }) != false else { return false }
        let project = turn.projectStart
        let source = project?.draftKey(in: store) ?? turn.source.id
        guard !busy(source), turn.target.map({ !busy($0.id) }) != false,
              store.workspace.enabledAgents.isSuperset(of: [turn.source.agent, turn.agent]),
              store.sessionsByID[turn.source.id]?.sourceFile == turn.source.sourceFile else { return false }
        if let project {
            guard project.current(in: store), deliveries[source] == nil else { return false }
        }
        if let previous = deliveries[source], previous.phase.retryable && previous.turn.id != turn.id {
            return false
        }
        finished.removeAll { $0 == source }
        deliveries[source] = Delivery(turn: turn, targetID: turn.target?.id)
        if turn.options.speed != nil {
            var next = selection(source)
            next.speed = nil
            select(next, for: source)
        }
        let generation = store.sourceGeneration
        let existing = project == nil ? Set<String>() : Set(store.sessionsByID.keys)
        tasks[source] = Task { [weak self, weak store, transport, observeProject] in
            let started = ContinuousClock.now
            var observing = false
            while !Task.isCancelled {
                var phase: Phase
                var targetID: String?
                var projectID: String?
                do {
                    if project != nil {
                        let receipt = try await Task.detached(priority: .userInitiated) { [observing] in
                            try observing ? observeProject(turn) : ProjectReceipt(transport(turn))
                        }.value
                        observing = true
                        if let receipt {
                            (phase, targetID) = try receipt.check(turn)
                            projectID = receipt.projectID
                            if let id = targetID, existing.contains(id) { throw EnsembleIssue("Could not verify the destination of this message.") }
                        } else {
                            phase = self?.deliveries[source]?.phase ?? .uncertain
                        }
                    } else {
                        let result = try await Task.detached(priority: .userInitiated) { try transport(turn) }.value
                        targetID = result.uri.flatMap(URL.init(string:)).flatMap(Session.id(from:))
                        switch result.status {
                        case "running": phase = .sending
                        case "syncing": phase = .syncing
                        case "completed" where result.replyRef != nil: phase = .received
                        case "ended_without_reply": phase = .unanswered
                        default: phase = .uncertain
                        }
                    }
                    if phase.active && started.duration(to: .now) >= .seconds(3600) { phase = .uncertain }
                } catch let reason as CodexWorkflow.ReplyBlock where turn.isReply && turn.agent == .codex {
                    phase = .notSent(reason)
                } catch {
                    phase = .error(String(error.localizedDescription.prefix(600)))
                    targetID = nil
                }
                guard !Task.isCancelled, let self, let store, store.sourceGeneration == generation,
                      var current = self.deliveries[source], current.turn.id == turn.id else { return }
                if case .notSent = phase, !self.draft(source).isEmpty {
                    current.keptNewDraft = self.draft(source) != turn.prompt
                } else if case .notSent = phase {
                    self.edit(turn.prompt, for: source)
                    if let speed = turn.options.speed {
                        var restored = self.selection(source)
                        restored.speed = speed
                        self.select(restored, for: source)
                    }
                }
                if project != nil {
                    let changedTarget = targetID != nil && current.targetID != nil && current.targetID != targetID
                    let changedProject = projectID != nil && current.projectID != nil && current.projectID != projectID
                    if changedTarget || changedProject { phase = .uncertain }
                    if phase.retryable {
                        targetID = nil
                        current.targetID = nil
                    }
                }
                let discovered = project != nil && targetID != nil && current.targetID == nil
                if phase != current.phase || (targetID != nil && current.targetID != targetID) {
                    current.phase = phase
                    current.targetID = targetID ?? current.targetID
                    current.projectID = projectID ?? current.projectID
                    self.deliveries[source] = current
                }
                if discovered && phase.active { store.refreshLocalRecords() }
                if !phase.active {
                    self.tasks[source] = nil
                    if !phase.retryable {
                        self.finished.append(source)
                        while self.finished.count > 12 { self.deliveries[self.finished.removeFirst()] = nil }
                    }
                    // A refused resume cannot have written a message. Re-indexing
                    // here would displace the very draft the user is editing.
                    if case .notSent = phase { return }
                    store.refreshLocalRecords()
                    return
                }
                // No tight retry loop for receipts whose transcript is still syncing.
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
        return true
    }
}

/// The arrow and disc share one coordinate space so SF Symbols metrics and
/// the selected font weight cannot change the optical inset.
struct SendGlyph: View {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.self) private var environment
    @EnvironmentObject private var store: AppStore
    let agent: Agent?

    var body: some View {
        let fill = store.profileMark(for: agent.map { .agent($0) } ?? .combinedActivity, in: environment.colorScheme)
        Circle().fill(enabled ? fill : Color.secondary.opacity(0.52))
            .frame(width: 28, height: 28)
            .overlay {
                SendArrow().stroke(enabled ? fill.glyphInk(in: environment) : .white,
                                   style: SendArrow.stroke(for: 28))
            }
            .contentShape(Circle())
    }
}

/// Leave candidate confirmation and system shortcuts with the text system.
/// Consume a held Return even when another draft becomes ready to send.
@MainActor enum ComposerReturn {
    static func handle(in editor: NSTextView?, modifiers: EventModifiers, repeating: Bool,
                       enabled: Bool, send: () -> Void) -> KeyPress.Result {
        guard let editor, !editor.hasMarkedText() else { return .ignored }
        let keys = modifiers.intersection([.command, .option, .control, .shift])
        if keys == .shift {
            editor.insertText("\n", replacementRange: editor.selectedRange())
            return .handled
        }
        guard keys.isEmpty else { return .ignored }
        if enabled && !repeating { send() }
        return .handled
    }
}

extension View {
    func composerReturn(enabled: Bool, action: @escaping () -> Void) -> some View {
        onKeyPress(.return, phases: [.down, .repeat]) { press in
            let window = NSApp.keyWindow ?? NSApp.currentEvent?.window
            return ComposerReturn.handle(in: window?.firstResponder as? NSTextView, modifiers: press.modifiers,
                                         repeating: press.phase == .repeat, enabled: enabled, send: action)
        }
    }
}

struct ConversationField<Controls: View>: View {
    @Environment(\.detailLayout) private var layout
    @Environment(\.appLanguage) private var lang
    @Binding var message: String
    let agent: Agent
    let prompt: String
    let sendLabel: String
    var sendHelp: String?
    var focusOnOpen = false
    let canSend: Bool
    let submit: () -> Void
    @ViewBuilder let controls: () -> Controls
    @FocusState private var focused: Bool

    var body: some View {
        if message.utf8.count > 64_000 || message.utf8.contains(0) {
            Text(lang.text("Enter a message of up to 64 KB.")).font(.caption).foregroundStyle(.secondary)
        }
        VStack(alignment: .leading, spacing: 4) {
            TextField("", text: $message, prompt: Text(prompt).foregroundColor(.secondary), axis: .vertical)
                .font(layout.readerTypography.body)
                .textFieldStyle(.plain).lineLimit(1...4)
                .focused($focused)
                .onAppear { if focusOnOpen { focused = true } }
                .composerReturn(enabled: canSend, action: submit)
                .help(lang.text("Return to send, Shift-Return for a new line"))
                .accessibilityLabel(prompt)
                .padding(.horizontal, 7).padding(.top, 6)
            HStack(spacing: 4) {
                Spacer(minLength: 0)
                controls()
                Button(action: submit) { SendGlyph(agent: agent) }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!canSend)
                    .help(sendHelp ?? sendLabel)
                    .accessibilityLabel(sendLabel)
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 5)
        .overlay {
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(Surface.rule, lineWidth: 1)
                .allowsHitTesting(false)
        }
    }
}

struct SessionComposer: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @ObservedObject var outbox: ConversationOutbox
    @ObservedObject var ensemble: EnsembleStore
    let session: Session
    let recorded: RecordedReplySettings?
    let project: String?
    let readable: Bool
    let followLatest: () -> Void
    @ViewState private var message = ""
    @ViewState private var showingReplySettings = false

    private var delivery: ConversationOutbox.Delivery? { outbox.deliveries[session.id] }
    private var desktopIssue: ReplyCatalog.DesktopIssue? {
        guard session.isAntigravityDesktop, let path = session.replyDirectory(in: project) else { return nil }
        return .status(for: session, connection: store.desktopConnections[path])
    }
    private var busy: Bool {
        ensemble.owns(session.id) || outbox.busy(session.id) || store.agentLoops.contains {
            $0.phase.isActive && $0.targetURI == session.link.absoluteString
        }
    }

    private var canSend: Bool {
        readable && !busy && delivery?.phase.retryable != true && ConversationOutbox.validMessage(message)
    }

    var body: some View {
        if session.replyDirectory(in: project) != nil {
            VStack(alignment: .leading, spacing: 6) {
                if let delivery, !delivery.turn.isReply || delivery.phase != .received {
                    status(delivery)
                }
                ConversationField(message: Binding(get: { message }, set: { value in
                    message = value
                    outbox.edit(value, for: session.id)
                }), agent: session.agent, prompt: lang.text("Reply in %@", session.clientName),
                   sendLabel: lang.text(desktopIssue?.action ?? "Send to this session"),
                   sendHelp: lang.text(desktopIssue?.errorDescription ?? "Send to this session"),
                   canSend: canSend, submit: submit) {
                    ReplyControls(session: session, recorded: recorded,
                                  project: project, issue: desktopIssue, showing: $showingReplySettings, selection: Binding(
                        get: { outbox.selection(session.id) },
                        set: { outbox.select($0, for: session.id) }
                    ))
                    .id(session.id)
                    .disabled(busy || delivery?.phase.retryable == true)
                }
            }
            .onAppear { message = outbox.draft(session.id) }
            .onReceive(outbox.inserted) { if $0 == session.id { message = outbox.draft($0) } }
            .onChange(of: delivery?.phase) { _, phase in
                if case .notSent = phase, message.isEmpty { message = outbox.draft(session.id) }
            }
            .onChange(of: session.id) { _, id in
                showingReplySettings = false
                message = outbox.draft(id)
            }
        }
    }

    private func submit() {
        guard canSend else { return }
        if desktopIssue != nil {
            showingReplySettings = true
            return
        }
        do {
            let turn = try ConversationTurn(source: session, project: project, destination: .original, prompt: message,
                                            options: outbox.selection(session.id).options)
            guard outbox.send(turn, store: store) else { store.alert = "Check the previous delivery first."; return }
            message = ""
            outbox.edit("", for: session.id)
            followLatest()
        } catch { store.alert = error.localizedDescription }
    }

    @ViewBuilder private func status(_ delivery: ConversationOutbox.Delivery) -> some View {
        let phase = delivery.phase
        HStack(spacing: 8) {
            if phase.active { ProgressView().controlSize(.mini) }
            Text(verbatim: delivery.turn.agent.name + " · " + lang.text(phase.title))
                .foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 0)
            if let id = delivery.targetID, id != session.id, let target = store.sessionsByID[id] {
                Button(lang.text("View session")) { store.showLinked(target, from: session) }
            }
            if case .notSent = phase {
                if delivery.keptNewDraft {
                    Button(lang.text("Copy unsent message")) { store.copy(delivery.turn.prompt, feedback: "Copied") }
                }
                if let destination = session.desktopDestination(in: lang) {
                    Button(destination.title) { NSWorkspace.shared.open(destination.url) }
                }
            }
            if phase.retryable {
                Button(lang.text("Retry")) {
                    if !outbox.send(delivery.turn, store: store) { store.alert = "Check the previous delivery first." }
                }.help(lang.text("Retry the same request"))
            }
            if !phase.active {
                Button {
                    if delivery.turn.isReply && phase.retryable && message.isEmpty {
                        message = delivery.turn.prompt
                        outbox.edit(message, for: session.id)
                    }
                    outbox.dismiss(session.id)
                } label: { Image(systemName: "xmark") }
                .accessibilityLabel(lang.text("Dismiss"))
            }
        }.font(.caption).buttonStyle(.plain)
        if case .notSent(let reason) = phase {
            Text(lang.text(reason.rawValue)).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if delivery.keptNewDraft {
                Text(verbatim: delivery.turn.prompt).lineLimit(1).truncationMode(.tail)
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled).help(delivery.turn.prompt)
            }
        }
        if case .error(let reason) = phase {
            let detail = lang.diagnostic(reason)
            Text(verbatim: detail).lineLimit(2).help(detail).textSelection(.enabled).font(.caption).foregroundStyle(.secondary)
        }
        if phase.retryable || phase.active {
            Text(verbatim: delivery.turn.prompt).lineLimit(1).truncationMode(.tail)
                .font(.caption).foregroundStyle(.secondary).textSelection(.enabled).help(delivery.turn.prompt)
        }
    }
}
