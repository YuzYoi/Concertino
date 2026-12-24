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
        var keptNewDraft = false
    }

    @Published private(set) var deliveries: [String: Delivery] = [:]
    @Published private var selections = [String: ReplySelection]()
    private var tasks: [String: Task<Void, Never>] = [:]
    private var drafts = [String: String]()
    private var finished = [String]()
    typealias Transport = @Sendable (ConversationTurn) throws -> AgentTurnStatus
    private let transport: Transport

    init(transport: @escaping Transport = { try $0.poll() }) { self.transport = transport }

    func draft(_ id: String) -> String { drafts[id] ?? "" }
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
    }

    func busy(_ id: String) -> Bool {
        deliveries.contains { key, value in value.phase.active && (key == id || value.targetID == id) }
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
        let source = turn.source.id
        guard !busy(source), turn.target.map({ !busy($0.id) }) != false,
              store.workspace.enabledAgents.isSuperset(of: [turn.source.agent, turn.agent]),
              store.sessionsByID[source]?.sourceFile == turn.source.sourceFile else { return false }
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
        tasks[source] = Task { [weak self, weak store, transport] in
            let started = ContinuousClock.now
            while !Task.isCancelled {
                var phase: Phase
                var targetID: String?
                do {
                    let result = try await Task.detached(priority: .userInitiated) { try transport(turn) }.value
                    targetID = result.uri.flatMap(URL.init(string:)).flatMap(Session.id(from:))
                    switch result.status {
                    case "running": phase = .sending
                    case "syncing": phase = .syncing
                    case "completed" where result.replyRef != nil: phase = .received
                    case "ended_without_reply": phase = .unanswered
                    default: phase = .uncertain
                    }
                    if phase.active && started.duration(to: .now) >= .seconds(3600) { phase = .uncertain }
                } catch let reason as CodexWorkflow.ReplyBlock where turn.isReply && turn.agent == .codex {
                    phase = .notSent(reason)
                } catch {
                    phase = .error(String(error.localizedDescription.prefix(600)))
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
                if phase != current.phase || (targetID != nil && current.targetID != targetID) {
                    current.phase = phase
                    current.targetID = targetID ?? current.targetID
                    self.deliveries[source] = current
                }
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
    let agent: Agent

    var body: some View {
        let fill = store.profileMark(for: .agent(agent), in: environment.colorScheme)
        Circle().fill(enabled ? fill : Color.secondary.opacity(0.52))
            .frame(width: 28, height: 28)
            .overlay {
                Path { path in
                    path.move(to: CGPoint(x: 14, y: 19.3))
                    path.addLine(to: CGPoint(x: 14, y: 8.9))
                    path.move(to: CGPoint(x: 9.4, y: 13))
                    path.addLine(to: CGPoint(x: 14, y: 8.4))
                    path.addLine(to: CGPoint(x: 18.6, y: 13))
                }
                .stroke(enabled ? fill.glyphInk(in: environment) : .white,
                        style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .miter))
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

struct SessionComposer: View {
    @Environment(\.detailLayout) private var layout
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
        readable && !busy && delivery?.phase.retryable != true && message.utf8.count <= 64_000 &&
            !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        if session.replyDirectory(in: project) != nil {
            VStack(alignment: .leading, spacing: 6) {
                if let delivery, !delivery.turn.isReply || delivery.phase != .received {
                    status(delivery)
                }
                if message.utf8.count > 64_000 {
                    Text(lang.text("Enter a message of up to 64 KB.")).font(.caption).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 4) {
                    TextField("", text: Binding(get: { message }, set: { value in
                        message = value
                        outbox.edit(value, for: session.id)
                    }), prompt: Text(lang.text("Reply in %@", session.clientName)).foregroundColor(.secondary), axis: .vertical)
                    .font(layout.readerTypography.body)
                    .textFieldStyle(.plain).lineLimit(1...4)
                    .composerReturn(enabled: canSend, action: submit)
                    .help(lang.text("Return to send, Shift-Return for a new line"))
                    .accessibilityLabel(lang.text("Reply in %@", session.clientName))
                    .padding(.horizontal, 7).padding(.top, 6)
                    HStack(spacing: 4) {
                        Spacer(minLength: 0)
                        ReplyControls(session: session, recorded: recorded,
                                      project: project, issue: desktopIssue, showing: $showingReplySettings, selection: Binding(
                            get: { outbox.selection(session.id) },
                            set: { outbox.select($0, for: session.id) }
                        ))
                        .id(session.id)
                        .disabled(busy || delivery?.phase.retryable == true)
                        Button(action: submit) {
                            SendGlyph(agent: session.agent)
                        }
                        .buttonStyle(.plain)
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(!canSend)
                        .help(lang.text(desktopIssue?.errorDescription ?? "Send to this session"))
                        .accessibilityLabel(lang.text(desktopIssue?.action ?? "Send to this session"))
                    }
                }
                .padding(.horizontal, 6).padding(.vertical, 5)
                .overlay {
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .strokeBorder(Surface.rule, lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
            .onAppear { message = outbox.draft(session.id) }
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
