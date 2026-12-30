import Combine
import ConcertinoCore
import SwiftUI

struct ConversationIssue: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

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
                throw ConversationIssue("Check this project’s desktop connection before sending.")
            }
            return try turn.poll()
        })
    }

    static func validMessage(_ text: String) -> Bool {
        text.utf8.count <= 64_000 && !text.utf8.contains(0) && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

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
        groupRequests.removeAll()
    }

    func busy(_ id: String) -> Bool {
        groupRequests[id] != nil || deliveries.contains { key, value in
            value.phase.active && (key == id || value.targetID == id)
        }
    }

    // SessionComposer and project moves all consult busy(). Keep the
    // group's prompt and recovery state out of the single-session retry UI.
    func canReserveGroupTurn(_ id: String) -> Bool {
        !busy(id) && !deliveries.contains { key, value in
            value.phase.retryable && (key == id || value.targetID == id)
        }
    }

    func reserveGroupTurn(_ id: String, request: UUID) -> Bool {
        guard canReserveGroupTurn(id) else { return false }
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
              !store.isQuitting else { return false }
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
                            if let id = targetID, existing.contains(id) { throw ConversationIssue("Could not verify the destination of this message.") }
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

/// One target per reader. Only its mounted reply field can accept a quotation.
@MainActor final class SessionQuote {
    struct Target: Equatable {
        let id: String
        let source: URL
        let available: Int

        func allows(_ session: Session, bytes: Int?) -> Bool {
            guard let bytes else { return false }
            return session.id == id && session.sourceFile == source && bytes <= available
        }
    }

    struct Placement {
        let target: Target
        let text: String
        let ranges: [NSRange]
        weak var window: NSWindow?

        @MainActor func restore(in editor: NSTextView, for session: Session, draft: String) {
            guard editor.window === window, session.id == target.id, session.sourceFile == target.source, text == draft,
                  !editor.hasMarkedText(), editor.string.utf16.elementsEqual(text.utf16) else { return }
            editor.selectedRanges = ranges.map(NSValue.init(range:))
        }
    }
    fileprivate let target = CurrentValueSubject<Target?, Never>(nil)
    fileprivate let requests = PassthroughSubject<(Target, String), Never>()

    static func destination(_ session: Session, current: Session?, project: String?, outbox: ConversationOutbox,
                            draft: String, ready: Bool, marked: Bool) -> Target? {
        guard ready, !marked, let current, current.id == session.id, current.sourceFile == session.sourceFile,
              let directory = session.replyDirectory(in: project), current.replyDirectory(in: project) == directory,
              !outbox.busy(session.id), outbox.deliveries[session.id]?.phase.retryable != true,
              outbox.draft(session.id) == draft, !draft.utf8.contains(0), draft.utf8.count < 64_000 else { return nil }
        return Target(id: session.id, source: session.sourceFile, available: 64_000 - draft.utf8.count)
    }

    static func cost(_ text: String) -> Int? {
        guard ConversationOutbox.validMessage(text) else { return nil }
        // Normalize all line separators (including CRLF) to one LF before prefixing.
        var bytes = 4 + text.utf8.count
        guard bytes <= 64_000 else { return nil }
        for character in text where character.isNewline {
            bytes += 3 - character.utf8.count
            if bytes > 64_000 { return nil }
        }
        return bytes
    }

    static func inserting(_ text: String, into draft: String) -> String? {
        guard let bytes = cost(text), bytes + draft.utf8.count <= 64_000, !draft.utf8.contains(0) else { return nil }
        let block = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .map { "> " + $0 }.joined(separator: "\n") + "\n\n"
        return block + draft
    }

    static func selection(_ ranges: [NSRange]?, from draft: String, to value: String) -> [NSRange]? {
        let count = draft.utf16.count
        let offset = value.utf16.count - count
        guard offset >= 0 else { return nil }
        guard let ranges, !ranges.isEmpty else { return [NSRange(location: value.utf16.count, length: 0)] }
        guard ranges.allSatisfy({ $0.location >= 0 && $0.location <= count &&
                                  $0.length >= 0 && $0.length <= count - $0.location }) else { return nil }
        return ranges.map { NSRange(location: $0.location + offset, length: $0.length) }
    }

    func availability(for session: Session, bytes: Int?) -> some Publisher<Bool, Never> {
        target.map { $0?.allows(session, bytes: bytes) == true }.removeDuplicates()
    }

    func request(_ text: String, for session: Session) {
        guard let current = target.value, current.allows(session, bytes: Self.cost(text)) else { return }
        requests.send((current, text))
    }
}

private struct ConversationField<Controls: View>: View {
    @Environment(\.detailLayout) private var layout
    @Environment(\.appLanguage) private var lang
    @Binding var message: String
    let quote: SessionQuote
    let session: Session
    let quoteTarget: (Bool) -> SessionQuote.Target?
    @FocusState private var focused: Bool
    @ViewState private var composing = false
    @ViewState private var placement: SessionQuote.Placement?
    let agent: Agent
    let prompt: String
    let sendLabel: String
    let sendHelp: String
    let canSend: Bool
    let submit: () -> Void
    @ViewBuilder let controls: () -> Controls

    var body: some View {
        if message.utf8.count > 64_000 || message.utf8.contains(0) {
            Text(lang.text("Enter a message of up to 64 KB.")).font(.caption).foregroundStyle(.secondary)
        }
        VStack(alignment: .leading, spacing: 4) {
            TextField("", text: $message, prompt: Text(prompt).foregroundColor(.secondary), axis: .vertical)
                .focused($focused)
                .font(layout.readerTypography.body)
                .textFieldStyle(.plain).lineLimit(1...4)
                .composerReturn(enabled: canSend, action: submit)
                .help(lang.text("Return to send, Shift-Return for a new line"))
                .accessibilityLabel(prompt)
                .padding(.horizontal, 7).padding(.top, 6)
                .onReceive(NotificationCenter.default.publisher(for: NSTextView.didChangeSelectionNotification)
                    .merge(with: NotificationCenter.default.publisher(for: NSText.didChangeNotification))) { note in
                    guard focused, let editor = note.object as? NSTextView, editor.window?.firstResponder === editor else { return }
                    let marked = editor.hasMarkedText()
                    if marked != composing { composing = marked }
                    if marked { placement = nil }
                }
                .onChange(of: focused) { _, active in
                    if active { restoreSelection() }
                    else { composing = false; placement = nil }
                }
                // A field that is already focused won't get another focus event.
                // Let SwiftUI apply the binding to its field editor before moving the selection.
                .onChange(of: placement?.text) { _, value in
                    if value != nil { restoreSelection() }
                }
                .onChange(of: quoteTarget(composing), initial: true) { _, target in quote.target.send(target) }
                .onDisappear {
                    placement = nil
                    if quote.target.value?.id == session.id { quote.target.send(nil) }
                }
                .onReceive(quote.requests) { target, text in insertQuote(text, target: target) }
            HStack(spacing: 4) {
                Spacer(minLength: 0)
                controls()
                Button(action: submit) { SendGlyph(agent: agent) }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!canSend)
                    .help(sendHelp)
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

    private func insertQuote(_ text: String, target: SessionQuote.Target) {
        let window = NSApp.keyWindow
        let editor = focused ? window?.firstResponder as? NSTextView : nil
        guard quoteTarget(composing || editor?.hasMarkedText() == true) == target,
              editor == nil || editor?.string.utf16.elementsEqual(message.utf16) == true,
              let value = SessionQuote.inserting(text, into: message) else { return }
        // A newly focused field may select all. Put its caret after the untouched draft.
        let ranges = editor?.selectedRanges.map(\.rangeValue)
        guard let selection = SessionQuote.selection(ranges, from: message, to: value) else { return }
        placement = SessionQuote.Placement(target: target, text: value, ranges: selection, window: window)
        message = value
        focused = true
    }

    private func restoreSelection() {
        guard let placement, focused else { return }
        self.placement = nil
        guard !composing, let editor = NSApp.keyWindow?.firstResponder as? NSTextView else { return }
        placement.restore(in: editor, for: session, draft: message)
    }
}

struct SessionComposer: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @ObservedObject var outbox: ConversationOutbox
    let session: Session
    let quote: SessionQuote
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
        store.isQuitting || outbox.busy(session.id) || store.agentLoops.contains {
            $0.phase.isActive && $0.targetURI == session.link.absoluteString
        }
    }

    private var canSend: Bool {
        readable && !busy && delivery?.phase.retryable != true && ConversationOutbox.validMessage(message)
    }

    private func quoteTarget(marked: Bool) -> SessionQuote.Target? {
        let ready = readable && !busy && desktopIssue == nil && store.movingCodexID != session.id &&
            store.workspace.enabledAgents.contains(session.agent)
        return SessionQuote.destination(session, current: store.sessionsByID[session.id], project: project,
                                        outbox: outbox, draft: message, ready: ready, marked: marked)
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
                }), quote: quote, session: session, quoteTarget: quoteTarget,
                   agent: session.agent, prompt: lang.text("Reply in %@", session.clientName),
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
