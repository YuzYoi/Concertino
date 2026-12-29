import ConcertinoCore
import SwiftUI

// Large pastes can take a few frames to tokenize. Keep their recommendation
// off the main actor and discard it on any edit or change in availability.
struct GroupLongRequest: Equatable, Sendable {
    let group: UUID
    let revision: Int
    let draft: GroupDraft
    let available: Set<UUID>
    let topic: UUID?

    init?(_ draft: GroupDraft, in room: GroupRoom, available: Set<UUID>, topic: UUID? = nil) {
        guard draft.address != .note, (4096...64_000).contains(draft.text.utf8.count) else { return nil }
        group = room.id
        revision = room.workRevision
        self.draft = draft
        self.available = available
        self.topic = topic
    }

    nonisolated func resolve(in room: GroupRoom) async -> GroupChoice? {
        guard group == room.id, revision == room.workRevision, !Task.isCancelled else { return nil }
        return GroupChoice.choose(draft, in: room, available: available, topic: topic)
    }

    fileprivate nonisolated func mentions(in profile: GroupProfile) async -> GroupMentionPreview? {
        GroupMentionPreview(draft, in: profile)
    }
}

private struct GroupMentionPreview: Sendable {
    let ranges: [NSRange]
    let completion: String?

    init?(_ draft: GroupDraft, in profile: GroupProfile) {
        let text = draft.text
        guard draft.address != .note, text.utf8.count <= 64_000, text.contains("@") || text.contains("＠"),
              !draft.namesChanged(in: profile) else { return nil }
        ranges = GroupMentions.matches(in: text, aliases: profile.members.map(\.alias))
            .map { NSRange($0.range, in: text) }
        completion = GroupMentions.completion(in: text)
    }
}

struct GroupChoice: Equatable, Sendable {
    enum Kind: Equatable, Sendable { case ask, invalid, note, named, smart, manual, arrange, review }
    var kind: Kind
    var ids: [UUID] = []
    var roster: [GroupMember] = []
    var ready: Bool { kind == .note || !ids.isEmpty }

    static func choose(_ draft: GroupDraft, in room: GroupRoom, available: Set<UUID>, topic: UUID? = nil) -> Self {
        if draft.address == .note { return .init(kind: .note) }
        let members = room.profile.members
        if draft.namesChanged(in: room.profile) { return .init(kind: .invalid) }
        if case .member(let id) = draft.address {
            guard available.contains(id), let member = room.profile.member(id),
                  member.participation != .paused else { return .init(kind: .invalid) }
            // Don't silently resolve conflicting button and text mentions.
            let named = GroupRouter.route(draft.text, candidates: candidates(room, available))
            if named == .record && !GroupRouter.isPersonalAcknowledgment(draft.text) { return .init(kind: .note) }
            if case .explicit(let list) = named, list != [id.uuidString] { return .init(kind: .invalid) }
            if named == .invalid || (named == .ask && (draft.text.contains("@") || draft.text.contains("＠"))) {
                return .init(kind: .invalid)
            }
            return .init(kind: .manual, ids: [id])
        }
        if members.isEmpty {
            return .init(kind: draft.text.contains("@") || draft.text.contains("＠") ? .invalid : .note)
        }
        if draft.reviewsPlan, let proposal = room.latestProposal(in: topic)?.proposal {
            return .init(kind: .review, ids: proposal.parts.map(\.memberID))
        }
        let previous = draft.quoting.map { room.message($0) } ?? room.lastReply(topic: topic)
        let original = previous?.topic == topic ? previous?.author : nil
        let people = candidates(room, available)
        let route = GroupRouter.route(draft.text, candidates: people, topicOwner: original?.id.uuidString)
        let manual = draft.address == .arrange
        if (manual || room.profile.smart), route != .record, route != .invalid,
           let audience = GroupArrangement.audience(for: draft.text, candidates: people, manual: manual) {
            var roster = members.filter {
                $0.participation == .smart && available.contains($0.id) && !room.profile.usesAnotherProject($0)
            }
            switch audience {
            case .single(let id):
                // One mention is addressed to that member only. Never add
                // hidden participants to a request for an individual.
                guard route == .explicit([id]), let uuid = UUID(uuidString: id) else { return .init(kind: .invalid) }
                return manual ? .init(kind: .arrange) : .init(kind: .named, ids: [uuid])
            case .members(let ids):
                guard case .explicit(let resolved) = route, resolved == ids else { return .init(kind: .invalid) }
                let selected = ids.compactMap { id in roster.first { $0.id.uuidString == id } }
                guard selected.count == ids.count else { return .init(kind: .invalid) }
                roster = selected
            case .group, .all:
                if let i = roster.firstIndex(where: { $0.id == original?.id }), i > 0 {
                    roster.insert(roster.remove(at: i), at: 0)
                }
            }
            return .init(kind: .arrange, ids: roster.prefix(1).map(\.id), roster: roster)
        }
        if manual && route != .record { return .init(kind: .invalid) }
        switch route {
        case .record: return .init(kind: .note)
        case .invalid: return .init(kind: .invalid)
        case .ask: return .init(kind: .ask)
        case .nominated(let id):
            guard let uuid = UUID(uuidString: id) else { return .init(kind: .ask) }
            return .init(kind: .smart, ids: [uuid])
        case .explicit(let ids):
            let resolved = ids.compactMap(UUID.init(uuidString:))
            guard resolved.count == ids.count else { return .init(kind: .invalid) }
            return .init(kind: .named, ids: resolved)
        }
    }

    static func completions(matching term: String, members: [GroupMember], available: Set<UUID>) -> [GroupMember] {
        var results = members.filter {
            available.contains($0.id) && $0.participation != .paused &&
            (term.isEmpty || $0.alias.localizedCaseInsensitiveContains(term))
        }
        if !term.isEmpty, let exact = results.firstIndex(where: { GroupMember.key($0.alias) == GroupMember.key(term) }),
           exact > 0 { results.insert(results.remove(at: exact), at: 0) }
        return results
    }

    private static func candidates(_ room: GroupRoom, _ available: Set<UUID>) -> [GroupCandidate] {
        room.profile.members.map { member in
            GroupCandidate(id: member.id.uuidString, alias: member.alias, role: member.role,
                           automatic: room.profile.smart && member.participation == .smart &&
                               !room.profile.usesAnotherProject(member),
                           available: member.participation != .paused && available.contains(member.id),
                           receivesBroadcasts: member.participation == .smart && !room.profile.usesAnotherProject(member))
        }
    }
}

struct GroupComposer: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var shelf: GroupShelf
    let room: GroupRoom
    let topic: UUID?
    @Binding var mention: UUID?
    @Binding var quote: UUID?
    @Binding var jump: UUID?
    @ViewState private var draft = GroupDraft()
    @ViewState private var reviewing: GroupPlan?
    @ViewState private var returningDraft: String?
    @ViewState private var resolved: (GroupLongRequest, GroupChoice, GroupMentionPreview?)?
    @ViewState private var showingMembers = false
    @ViewState private var sending = false
    @ViewState private var errorKey: String?
    @ViewState private var cancelledHint: String?
    @ViewState private var highlighted: UUID?
    @FocusState private var focused: Bool

    private var key: GroupDraftKey { GroupDraftKey(group: room.id, topic: topic) }
    private var message: Binding<String> {
        Binding(get: { draft.text }, set: { draft.replaceText($0, members: room.profile.members) })
    }
    private var overLimit: Bool { draft.text.utf8.count > 64_000 }
    private var available: Set<UUID> {
        Set(room.profile.members.compactMap { member in
            shelf.session(member, store: store) == nil ? nil : member.id
        })
    }

    private func completions(_ eligible: Set<UUID>, term: String?) -> [GroupMember] {
        guard focused, cancelledHint != draft.text, let term else { return [] }
        return GroupChoice.completions(matching: term, members: room.profile.members, available: eligible)
    }

    private func suggestions(_ matches: [GroupMember]) -> some View {
        let selected = matches.first { $0.id == highlighted }?.id ?? matches.first?.id
        return ScrollViewReader { scroll in
            ScrollView(.horizontal) {
                HStack(spacing: 4) {
                    ForEach(matches) { member in
                        Button { address(member, replacingHint: true) } label: {
                            HStack(spacing: 6) {
                                PlayerFace(member.motif, size: 24)
                                Text(verbatim: member.alias)
                                Text(member.agent.name).foregroundStyle(.secondary)
                            }
                        }.buttonStyle(InlineActionStyle(inset: 9, minimumHeight: 29))
                            .background(member.id == selected ? Surface.selection : .clear,
                                        in: RoundedRectangle(cornerRadius: 9))
                            .accessibilityAddTraits(member.id == selected ? .isSelected : [])
                            .id(member.id)
                    }
                }
            }.scrollIndicators(.hidden).frame(height: 32)
                .help(lang.text("Use ↑↓ to choose and Tab to complete a name."))
                .onChange(of: selected) { _, id in
                    if let id { scroll.scrollTo(id) }
                }
        }
    }

    // Let the text system own the caret, marked text and selection. The
    // completions above only ever replace a suffix at the end of the input.
    private var canComplete: Bool {
        let window = NSApp.keyWindow ?? NSApp.currentEvent?.window
        guard let editor = window?.firstResponder as? NSTextView, !editor.hasMarkedText(),
              editor.string == draft.text else { return false }
        return editor.selectedRange() == NSRange(location: draft.text.utf16.count, length: 0)
    }

    private func address(_ member: GroupMember, replacingHint: Bool) {
        if focused, let editor = (NSApp.keyWindow ?? NSApp.currentEvent?.window)?.firstResponder as? NSTextView,
           editor.hasMarkedText() { return }
        draft.mention(member, in: room.profile, completing: replacingHint)
        returningDraft = draft.text
        showingMembers = false
        focused = true
    }

    private func label(_ choice: GroupChoice) -> String {
        let names = choice.ids.compactMap { room.profile.member($0)?.alias }.joined(separator: " · ")
        switch choice.kind {
        case .ask: return draft.trimmed.isEmpty ? lang.text(room.profile.smart ? "Smart" : "Mentions only") : lang.text("Choose a member")
        case .invalid: return lang.text("Check recipients")
        case .smart: return lang.text("Smart · %@", names)
        case .arrange: return names.isEmpty ? lang.text("Plan together") : lang.text("Plan with %@", names)
        case .review: return lang.text("Review tasks")
        case .named, .manual: return names
        case .note: return lang.text("Note only")
        }
    }

    var body: some View {
        let eligible = available
        let request = GroupLongRequest(draft, in: room, available: eligible, topic: topic)
        let pending = request != nil && request != resolved?.0
        let choice = request == nil ? GroupChoice.choose(draft, in: room, available: eligible, topic: topic)
            : (!pending ? resolved?.1 : nil) ?? GroupChoice(kind: .ask)
        let preview = request == nil ? GroupMentionPreview(draft, in: room.profile) : (pending ? nil : resolved?.2)
        let matches = completions(eligible, term: preview?.completion)
        let enabled = !pending && !overLimit && !draft.trimmed.isEmpty && !sending && shelf.ready &&
            shelf.issue == nil && !shelf.workLocked(room.id) && !shelf.running.contains(room.id)
        let suggestion = choice.kind != .arrange && choice.ids.count == 1 ? choice.ids.first.flatMap {
            room.suggestedQuote(for: $0, topic: topic, draft: draft)
        } : nil
        return VStack(alignment: .leading, spacing: 7) {
            if let problem = overLimit ? "Enter a message of up to 64 KB." : errorKey {
                Text(lang.text(problem)).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            if reviewing == nil && !matches.isEmpty { suggestions(matches) }
            VStack(alignment: .leading, spacing: 8) {
                if let parent = draft.quoting.flatMap(room.message) ?? suggestion {
                    HStack {
                        Image(systemName: "arrowshape.turn.up.left")
                        Text(verbatim: parent.preview).lineLimit(1)
                        Spacer()
                        Button { draft.quoting = nil; draft.declinedQuote = parent.id } label: { Image(systemName: "xmark") }
                            .buttonStyle(.plain).accessibilityLabel(lang.text("Remove quote")).disabled(reviewing != nil)
                    }.font(.callout).foregroundStyle(.secondary).padding(7)
                        .background(Surface.rule, in: RoundedRectangle(cornerRadius: 8))
                }
                if let plan = reviewing {
                    let message = Text(verbatim: draft.text).font(.system(size: 14))
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    ViewThatFits(in: .vertical) {
                        message.fixedSize(horizontal: false, vertical: true)
                        ScrollView { message }
                    }
                    .frame(maxHeight: 85, alignment: .topLeading) // Five full lines at 14 pt.
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 6).padding(.top, 5)
                    GroupSendReview(plan: plan, room: room, shelf: shelf, cancel: {
                        returningDraft = draft.text
                        reviewing = nil
                        focused = true
                    }, send: { launch(plan) })
                } else {
                    input(enabled: enabled, choice: choice, matches: matches, ranges: preview?.ranges ?? []).disabled(sending)
                    HStack(spacing: 6) {
                        Button { showingMembers.toggle() } label: {
                            HStack(spacing: 5) {
                                if choice.kind == .note { Image(systemName: "note.text") }
                                else if choice.kind == .review { Image(systemName: "arrow.up.to.line") }
                                else if choice.ids.count == 1, let member = choice.ids.first.flatMap(room.profile.member) {
                                    PlayerFace(member.motif, size: 23)
                                } else if !draft.trimmed.isEmpty {
                                    Image(systemName: "at").font(.system(size: 14, weight: .medium))
                                }
                                Text(verbatim: pending ? lang.text("Checking…") : label(choice)).lineLimit(1)
                                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                            }.font(.system(size: 12.5))
                        }
                        .buttonStyle(InlineActionStyle(inset: 7, minimumHeight: 27))
                        .popover(isPresented: $showingMembers, arrowEdge: .top) { memberMenu(eligible) }
                        Spacer(minLength: 4)
                        Button { submit(choice) } label: {
                            if choice.kind == .note {
                                Image(systemName: "checkmark").font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(.white).frame(width: 28, height: 28)
                                    .background(enabled ? Color.accentColor : Color.secondary.opacity(0.45), in: Circle())
                            } else {
                                let agent = choice.ids.count == 1 ? choice.ids.first.flatMap(room.profile.member)?.agent : nil
                                SendGlyph(agent: agent)
                            }
                        }.buttonStyle(.plain).disabled(!enabled).keyboardShortcut(.return, modifiers: .command)
                            .help(lang.text(choice.kind == .note ? "Save note" : choice.ready ? "Review and send" : "Choose a member"))
                            .accessibilityLabel(lang.text(choice.kind == .note ? "Save note" : choice.ready ? "Review and send" : "Choose a member"))
                    }
                }
            }
            .padding(9)
            .background(Surface.card, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 17, style: .continuous)
                    .strokeBorder(Color.primary.opacity(focused ? 0.16 : 0.10), lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
        .onAppear { draft = shelf.draft(key) }
        .onReceive(shelf.inserted) { destination in
            guard destination == key else { return }
            draft = shelf.draft(key)
            focused = true
        }
        .task(id: request) {
            guard let request else { resolved = nil; return }
            guard request != resolved?.0 else { return }
            do { try await Task.sleep(for: .milliseconds(35)) } catch { return }
            guard let result = await request.resolve(in: room), !Task.isCancelled else { return }
            let preview = await request.mentions(in: room.profile)
            guard !Task.isCancelled else { return }
            resolved = (request, result, preview)
        }
        .onChange(of: draft) { _, value in shelf.edit(value, at: key); errorKey = nil; reviewing = nil }
        .onChange(of: draft.text) { _, _ in highlighted = nil; cancelledHint = nil }
        .onChange(of: quote) { _, value in
            guard let value else { return }
            draft.declinedQuote = nil
            draft.quoting = value
            focused = true
            quote = nil
        }
        .onChange(of: mention) { _, value in
            if let value, let member = room.profile.member(value) { address(member, replacingHint: false) }
            mention = nil
        }
    }

    private func input(enabled: Bool, choice: GroupChoice, matches: [GroupMember], ranges: [NSRange]) -> some View {
        TextField("", text: message,
            prompt: Text(lang.text(choice.kind == .note
            ? "Write a note for this group" : "Write a message or @mention a member")).foregroundColor(.secondary),
            axis: .vertical)
            .font(.system(size: 14)).textFieldStyle(.plain).lineLimit(1...5)
            .focused($focused)
            .composerReturn(enabled: enabled) {
                if !matches.isEmpty && canComplete {
                    address(matches.first(where: { $0.id == highlighted }) ?? matches[0], replacingHint: true)
                } else { submit(choice) }
            }
            .onKeyPress(keys: [.escape, .tab, .upArrow, .downArrow], phases: [.down, .repeat]) { press in
                guard !matches.isEmpty, canComplete,
                      press.modifiers.intersection([.control, .command, .option, .shift]).isEmpty else { return .ignored }
                let index = matches.firstIndex(where: { $0.id == highlighted }) ?? 0
                if press.key == .escape { cancelledHint = draft.text }
                else if press.key == .tab {
                    if press.phase == .down { address(matches[index], replacingHint: true) }
                } else {
                    let direction = press.key == .downArrow ? 1 : -1
                    highlighted = matches[(index + direction + matches.count) % matches.count].id
                }
                return .handled
            }
            .background {
                MentionBackground(text: message, ranges: ranges, focused: focused)
                    .allowsHitTesting(false).accessibilityHidden(true)
                if returningDraft != nil && focused {
                    ReviewCaret(returningDraft: $returningDraft).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 6).padding(.top, 5)
            .help(lang.text("Return to send, Shift-Return for a new line"))
            .accessibilityLabel(lang.text("Group message"))
    }

    private func memberMenu(_ eligible: Set<UUID>) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Button {
                draft.address = .smart
                showingMembers = false
            } label: {
                Label(lang.text(room.profile.smart ? "Smart" : "Mentions only"), systemImage: "at")
                    .frame(maxWidth: .infinity, alignment: .leading).padding(7)
            }.buttonStyle(DetailRowStyle())
            if room.profile.members.count > 1 {
                Button { draft.address = .arrange; showingMembers = false } label: {
                    Label(lang.text("Plan together"), systemImage: "person.2")
                        .frame(maxWidth: .infinity, alignment: .leading).padding(7)
                }.buttonStyle(DetailRowStyle())
            }
            Button {
                draft.address = .note
                showingMembers = false
            } label: {
                Label(lang.text("Note only"), systemImage: "note.text")
                    .frame(maxWidth: .infinity, alignment: .leading).padding(7)
            }.buttonStyle(DetailRowStyle())
            if !room.profile.members.isEmpty {
                Hairline()
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(room.profile.members) { member in
                            let active = eligible.contains(member.id) && member.participation != .paused
                            Button { draft.address = .member(member.id); showingMembers = false } label: {
                                HStack(spacing: 9) {
                                    PlayerFace(member.motif, size: 34)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(verbatim: member.alias)
                                        let sub = shelf.session(member, store: store)?.displayTitle(in: lang)
                                        Text(verbatim: member.agent.name + " · " + (sub ?? lang.text("Session unavailable")))
                                            .font(.caption).foregroundStyle(.secondary)
                                    }.lineLimit(1)
                                    Spacer()
                                    if draft.address == .member(member.id) { Image(systemName: "checkmark") }
                                }.padding(7).frame(height: 44).contentShape(Rectangle())
                            }.buttonStyle(DetailRowStyle()).disabled(!active)
                        }
                    }
                }.frame(height: min(CGFloat(room.profile.members.count * 46), 230))
            }
            Button {
                showingMembers = false
                store.groupEditor = .join(room.id, nil)
            } label: {
                Label(lang.text("Add member"), systemImage: "plus")
                    .frame(maxWidth: .infinity, alignment: .leading).padding(7)
            }.buttonStyle(DetailRowStyle())
        }.padding(9).frame(width: 288)
    }

    private func submit(_ choice: GroupChoice) {
        guard !sending, reviewing == nil, !draft.trimmed.isEmpty else { return }
        if choice.kind == .review {
            guard let proposal = room.latestProposal(in: topic) else { errorKey = GroupIssue.stale.rawValue; return }
            jump = proposal.id
            if room.lastReply(topic: topic)?.id == proposal.id, proposal.proposal?.matches(room.profile) == true {
                draft = .init()
            } else { errorKey = GroupIssue.stale.rawValue }
            return
        }
        if choice.kind == .arrange && choice.roster.count < 2 { errorKey = GroupIssue.roster.rawValue; return }
        guard choice.ready else {
            if choice.kind == .invalid {
                errorKey = draft.namesChanged(in: room.profile)
                    ? "Names changed. Remove the old mentions and select members again."
                    : "Check the @names or choose Note only."
            }
            showingMembers = true
            return
        }
        let original = draft
        sending = true
        Task {
            defer { sending = false }
            do {
                let plan = try await GroupPlan.prepare(room: room, draft: original, choice: choice, topic: topic,
                                                       language: lang.rawValue, store: store)
                guard draft == original, topic == shelf.lastTopic[room.id] else { return }
                try shelf.validate(plan, store: store)
                if plan.targets.isEmpty {
                    sending = false
                    launch(plan)
                } else {
                    reviewing = plan
                }
            } catch is GroupRouter.PromptError {
                errorKey = choice.kind == .arrange ? GroupIssue.workSize.rawValue : GroupIssue.context.rawValue
            }
            catch { errorKey = error.localizedDescription }
        }
    }

    private func launch(_ plan: GroupPlan) {
        guard !sending, plan.sequence == nil else { return }
        let original = draft
        sending = true
        reviewing = nil
        Task {
            defer { sending = false }
            do {
                try await shelf.submit(plan, store: store)
                if shelf.draft(key) == original { shelf.edit(.init(), at: key) }
                if draft == original { draft = .init() }
                jump = plan.id
            } catch { errorKey = error.localizedDescription }
        }
    }
}

// Draw only the ink behind the native field. Text, selection, input methods
// and undo stay with the same plain SwiftUI TextField throughout the edit.
private struct MentionBackground: NSViewRepresentable {
    @Binding var text: String
    let ranges: [NSRange]
    let focused: Bool

    func makeNSView(context: Context) -> Ink { Ink() }

    func updateNSView(_ view: Ink, context: Context) {
        view.input = self
        view.schedule()
    }

    static func dismantleNSView(_ view: Ink, coordinator: ()) {
        view.input = nil
        view.observe(nil)
    }

    final class Ink: NSView {
        var input: MentionBackground?
        private weak var observed: NSTextView?
        private weak var clip: NSView?
        private var pending = false
        private var rects: [CGRect] = []
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func layout() { super.layout(); schedule() }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); schedule() }

        private var fieldEditor: NSTextView? {
            guard input?.focused == true, let editor = window?.firstResponder as? NSTextView, editor.isFieldEditor,
                  bounds.intersects(convert(editor.visibleRect, from: editor)) else { return nil }
            return editor
        }

        func observe(_ editor: NSTextView?) {
            guard observed !== editor || clip !== editor?.superview else { return }
            let center = NotificationCenter.default
            center.removeObserver(self, name: NSView.boundsDidChangeNotification, object: clip)
            center.removeObserver(self, name: .NSUndoManagerDidUndoChange, object: nil)
            center.removeObserver(self, name: .NSUndoManagerDidRedoChange, object: nil)
            observed = editor
            clip = editor?.superview
            if let clip {
                center.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: clip)
            }
            if let undo = editor?.undoManager {
                center.addObserver(self, selector: #selector(restored), name: .NSUndoManagerDidUndoChange, object: undo)
                center.addObserver(self, selector: #selector(restored), name: .NSUndoManagerDidRedoChange, object: undo)
            }
        }

        @objc private func scrolled(_ notification: Notification) {
            needsDisplay = true
            if let input, input.ranges.count > 64 { schedule() }
        }

        // An undo can restore the editor without notifying its field. Let
        // AppKit publish that change. Assigning the binding here clears redo.
        @objc private func restored(_ notification: Notification) {
            guard let input, let editor = fieldEditor, editor === observed,
                  !editor.hasMarkedText(), input.text != editor.string else { return }
            editor.didChangeText()
        }

        // The field editor updates its text and scroll position after SwiftUI's view update.
        func schedule() {
            guard !pending else { return }
            pending = true
            DispatchQueue.main.async { [weak self] in
                self?.pending = false
                self?.refresh()
            }
        }

        private func refresh() {
            rects.removeAll(keepingCapacity: true)
            needsDisplay = true
            let editor = fieldEditor
            observe(editor)
            guard let input, !input.ranges.isEmpty, window != nil, bounds.width > 0 else { return }
            if let editor {
                guard !editor.hasMarkedText(), editor.string == input.text, let layout = editor.textLayoutManager else { return }
                var ranges = input.ranges[...]
                // A large paste can contain thousands of names. Ask TextKit
                // for geometry only near the viewport, with one screen extra.
                if ranges.count > 64 {
                    let area = editor.visibleRect.insetBy(dx: 0, dy: -bounds.height)
                    if area.minY > 0 {
                        let top = editor.characterIndexForInsertion(at: CGPoint(x: area.midX, y: area.minY))
                        ranges = ranges.drop(while: { NSMaxRange($0) < top })
                    }
                    measure(ranges, in: layout, through: area.maxY)
                } else {
                    measure(ranges, in: layout)
                }
                return
            }

            // On blur AppKit removes the shared editor and shows the first
            // lines again, regardless of the previous scroll position.
            let storage = NSTextContentStorage()
            let layout = NSTextLayoutManager()
            let container = NSTextContainer(size: bounds.size)
            container.maximumNumberOfLines = 5
            container.lineFragmentPadding = 0
            storage.addTextLayoutManager(layout)
            layout.textContainer = container
            storage.attributedString = NSAttributedString(string: input.text, attributes: [.font: NSFont.systemFont(ofSize: 14)])
            withExtendedLifetime(storage) { measure(input.ranges[...], in: layout) }
        }

        private func measure(_ ranges: ArraySlice<NSRange>, in layout: NSTextLayoutManager,
                             through bottom: CGFloat = .greatestFiniteMagnitude) {
            guard let content = layout.textContentManager else { return }
            for range in ranges {
                guard let start = content.location(content.documentRange.location, offsetBy: range.location),
                      let end = content.location(start, offsetBy: range.length),
                      let span = NSTextRange(location: start, end: end) else { continue }
                let count = rects.count
                layout.enumerateTextSegments(in: span, type: .standard, options: .rangeNotRequired) { _, frame, _, _ in
                    self.rects.append(frame.insetBy(dx: -1.5, dy: 0.5))
                    return true
                }
                if observed == nil, rects.count == count { break } // Past the last visible line.
                if let last = rects.last, last.minY > bottom { break }
            }
        }

        override func draw(_ dirtyRect: NSRect) {
            // Scrolling moves the text container without changing the line breaks.
            let origin = fieldEditor.map { convert($0.textContainerOrigin, from: $0) } ?? .zero
            NSBezierPath(rect: bounds.insetBy(dx: -1.5, dy: 0)).addClip()
            NSColor.labelColor.withAlphaComponent(0.11).setFill()
            for frame in rects {
                let rect = frame.offsetBy(dx: origin.x, dy: origin.y)
                guard rect.intersects(dirtyRect) else { continue }
                NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
            }
        }
    }
}

// A member click or a cancelled review can cause AppKit to select the whole
// draft on focus. Consume this one request before checking the selection so
// later user actions (including Select All) stay with the field editor.
private struct ReviewCaret: NSViewRepresentable {
    @Binding var returningDraft: String?

    func makeNSView(context: Context) -> NSView {
        let anchor = NSView()
        DispatchQueue.main.async { [weak anchor] in
            guard let text = returningDraft else { return }
            returningDraft = nil
            guard let anchor, let editor = anchor.window?.firstResponder as? NSTextView, editor.isFieldEditor,
                  !editor.hasMarkedText(), editor.string == text,
                  anchor.bounds.intersects(anchor.convert(editor.bounds.intersection(editor.visibleRect), from: editor))
            else { return }
            let selection = editor.selectedRange()
            let length = text.utf16.count
            // AppKit's initial field selection can stop at 32,000 UTF-16 units.
            guard selection.location == 0, selection.length == length || selection.length == min(32_000, length) else { return }
            let end = NSRange(location: length, length: 0)
            editor.setSelectedRange(end)
            editor.scrollRangeToVisible(end)
        }
        return anchor
    }

    func updateNSView(_ view: NSView, context: Context) {}
}

/// Keep the draft in place. The explicit send action is attached to the
/// actual recipient list; session identifiers and payloads are opt-in.
struct GroupSendReview: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    let plan: GroupPlan
    let room: GroupRoom
    @ObservedObject var shelf: GroupShelf
    var cancel: () -> Void = {}
    let send: () -> Void

    var body: some View {
        let issue = shelf.validationIssue(plan, store: store)
        VStack(alignment: .leading, spacing: 8) {
            if let issue {
                Text(lang.text(issue)).foregroundStyle(.red).font(.callout)
            }
            HStack(spacing: 5) {
                if plan.targets.count == 1, let target = plan.targets.first {
                    recipient(target)
                } else {
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            ForEach(plan.targets) { recipient($0) }
                        }
                    }.scrollIndicators(.hidden)
                }
                Spacer(minLength: 0)
                Button(lang.text("Cancel"), action: cancel)
                    .buttonStyle(InlineActionStyle(inset: 10, minimumHeight: 30))
                    .keyboardShortcut(.cancelAction)
                Button(lang.text(plan.planning.isEmpty ? "Send" : "Request plan"), action: send)
                    .buttonStyle(InlineActionStyle(appearance: .primary, inset: 14, minimumHeight: 30))
                    .disabled(issue != nil)
            }
            .font(.system(size: 13))
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func recipient(_ target: GroupPlan.Target) -> some View {
        let member = target.member
        let settings = [target.modelTitle ?? target.options.model, target.options.effort.map(lang.replyEffort)]
            .compactMap { $0 }.joined(separator: " · ")
        return DeliveryDetails(target: target, shelf: shelf) {
            HStack(spacing: 6) {
                PlayerFace(room.profile.member(member.id)?.motif ?? member.motif, size: 25)
                Text(verbatim: member.alias).lineLimit(1).truncationMode(.middle)
                AgentIcon(agent: member.agent, size: .inline).foregroundStyle(.secondary)
                if room.profile.usesAnotherProject(member) {
                    Text(lang.text("Different project")).foregroundStyle(.orange)
                }
                if !settings.isEmpty { Text(verbatim: settings).lineLimit(1).foregroundStyle(.secondary) }
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary)
            }
        }
    }
}

struct DeliveryDetails<Label: View>: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @ViewState private var showing = false
    let target: GroupPlan.Target
    @ObservedObject var shelf: GroupShelf
    @ViewBuilder let label: () -> Label

    var body: some View {
        Button { showing = true } label: { label() }
            .buttonStyle(InlineActionStyle(inset: 6, minimumHeight: 26, presented: showing))
            .help(lang.text("Message preview"))
            .accessibilityHint(lang.text("Message preview"))
            .popover(isPresented: $showing) {
                VStack(alignment: .leading, spacing: 10) {
                    let member = target.member
                    HStack(spacing: 7) {
                        AgentIcon(agent: member.agent, size: .inline)
                        Text(verbatim: shelf.session(member, store: store)?.displayTitle(in: lang)
                             ?? lang.text("Session unavailable"))
                    }
                    Text(verbatim: displayPath(member.directory)).font(.callout).foregroundStyle(.secondary)
                    ScrollView {
                        Text(verbatim: target.prompt).lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 254)
                }.textSelection(.enabled).padding(18).frame(width: 370).privacySensitive()
            }
    }
}
