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
        guard (4096...64_000).contains(draft.text.utf8.count) else { return nil }
        group = room.id
        revision = room.workRevision
        self.draft = draft
        self.available = available
        self.topic = topic
    }

    nonisolated func resolve(in room: GroupRoom, discussion: Bool = false) async -> GroupChoice? {
        guard group == room.id, revision == room.workRevision, !Task.isCancelled else { return nil }
        return GroupChoice.choose(draft, in: room, available: available, topic: topic, discussion: discussion)
    }

    fileprivate nonisolated func mentions(in profile: GroupProfile) async -> GroupMentionPreview? {
        GroupMentionPreview(draft, in: profile)
    }
}

private struct GroupMentionPreview: Sendable {
    let ranges: [GroupMentionSpan]
    let completion: String?

    init?(_ draft: GroupDraft, in profile: GroupProfile) {
        let text = draft.text
        guard text.utf8.count <= 64_000, text.contains("@") || text.contains("＠"),
              !draft.namesChanged(in: profile) else { return nil }
        ranges = GroupMentions.matches(in: text, aliases: profile.members.map(\.alias))
            .map { GroupMentionSpan(alias: $0.alias, range: NSRange($0.range, in: text)) }
        completion = GroupMentions.completion(in: text)
    }
}

struct GroupChoice: Equatable, Sendable {
    enum Kind: Equatable, Sendable { case ask, invalid, note, named, smart, arrange, review }
    var kind: Kind
    var ids: [UUID] = []
    var roster: [GroupMember] = []
    var discussion: GroupRouter.Discussion?
    var ready: Bool { kind == .note || (!ids.isEmpty && (kind != .arrange || roster.count >= 2)) }

    static func choose(_ draft: GroupDraft, in room: GroupRoom, available: Set<UUID>, topic: UUID? = nil,
                       discussion: Bool = false) -> Self {
        let members = room.profile.members
        guard draft.text.utf8.count <= 64_000, !draft.namesChanged(in: room.profile) else { return .init(kind: .invalid) }
        guard !members.isEmpty else { return .init(kind: .invalid) }
        if draft.reviewsPlan, let reply = room.latestProposal(in: topic), let proposal = reply.proposal {
            guard room.lastReply(topic: topic)?.id == reply.id, proposal.matches(room.profile) else {
                return .init(kind: .review)
            }
            return .init(kind: .review, ids: proposal.parts.map(\.memberID))
        }
        let previous = draft.quoting.map { room.message($0) } ?? room.lastReply(topic: topic)
        if draft.quoting != nil, previous == nil || previous?.topic != topic || previous?.departure != nil {
            return .init(kind: .invalid)
        }
        let original = previous?.topic == topic ? previous?.author : nil
        // Resolve names and @all against the configured roster. A busy
        // member can be skipped in an open discussion, never in an address.
        let people = candidates(room, discussion ? nil : available)
        let route = GroupRouter.route(draft.text, candidates: people, topicOwner: original?.id.uuidString)
        if case .explicit(let ids) = route {
            guard ids.allSatisfy({ UUID(uuidString: $0).map(available.contains) == true }) else {
                return .init(kind: .invalid)
            }
        } else if draft.quoting != nil, let original, !available.contains(original.id), route != .record {
            return .init(kind: .invalid)
        }
        if discussion, route != .record, route != .invalid, GroupRouter.isRestricted(draft.text) {
            if case .explicit(let ids) = route, ids.count == 1, let id = UUID(uuidString: ids[0]) {
                return .init(kind: .named, ids: [id])
            }
            return .init(kind: .ask)
        }
        if room.profile.smart, route != .record, route != .invalid,
           let audience = GroupArrangement.audience(for: draft.text, candidates: people) {
            var roster = members.filter {
                $0.participation == .smart && available.contains($0.id) && !room.profile.usesAnotherProject($0)
            }
            switch audience {
            case .single(let id):
                // One mention is addressed to that member only. Never add
                // hidden participants to a request for an individual.
                guard route == .explicit([id]), let uuid = UUID(uuidString: id) else { return .init(kind: .invalid) }
                return .init(kind: .named, ids: [uuid])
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
        // Only the desktop group composer opts in. Remote previews, explicit
        // mentions, quotes, plans and notes keep their existing audiences.
        if discussion, room.profile.smart, draft.quoting == nil,
           let mode = GroupRouter.discussion(draft.text, candidates: people, route: route) {
            var ids = members.filter {
                $0.participation == .smart && available.contains($0.id) && !room.profile.usesAnotherProject($0)
            }.map(\.id)
            let first: UUID?
            if case .nominated(let id) = route { first = UUID(uuidString: id) }
            else { first = original?.id }
            if let first, let i = ids.firstIndex(of: first), i > 0 { ids.insert(ids.remove(at: i), at: 0) }
            guard !ids.isEmpty else { return .init(kind: .ask) }
            let group = ids.count > 1 || mode == .acknowledgment || (original != nil && original?.id != ids.first)
            return .init(kind: .smart, ids: ids, discussion: group ? mode : nil)
        }
        switch route {
        case .record: return .init(kind: .note)
        case .invalid: return .init(kind: .invalid)
        case .ask: return .init(kind: .ask)
        case .nominated(let id):
            guard let uuid = UUID(uuidString: id), available.contains(uuid) else { return .init(kind: .ask) }
            return .init(kind: .smart, ids: [uuid])
        case .explicit(let ids):
            let resolved = ids.compactMap(UUID.init(uuidString:))
            guard resolved.count == ids.count else { return .init(kind: .invalid) }
            return .init(kind: .named, ids: resolved)
        }
    }

    static func completions(matching term: String, members: [GroupMember], available: Set<UUID>,
                            titles: [UUID: String] = [:]) -> [GroupMember] {
        var results = members.filter {
            available.contains($0.id) && $0.participation != .paused &&
            (term.isEmpty || $0.alias.localizedCaseInsensitiveContains(term) ||
                titles[$0.id]?.localizedCaseInsensitiveContains(term) == true)
        }
        guard !term.isEmpty else { return results }
        let key = GroupMember.key(term)
        func rank(_ member: GroupMember) -> Int {
            let alias = GroupMember.key(member.alias)
            if alias == key { return 0 }
            if alias.hasPrefix(key) { return 1 }
            return 2
        }
        results.sort { rank($0) < rank($1) }
        return results
    }

    private static func candidates(_ room: GroupRoom, _ available: Set<UUID>?) -> [GroupCandidate] {
        room.profile.members.map { member in
            GroupCandidate(id: member.id.uuidString, alias: member.alias, role: member.role,
                           automatic: room.profile.smart && member.participation == .smart &&
                               !room.profile.usesAnotherProject(member),
                           available: member.participation != .paused && available?.contains(member.id) != false,
                           receivesBroadcasts: member.participation == .smart && !room.profile.usesAnotherProject(member))
        }
    }
}

struct GroupComposer: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var shelf: GroupShelf
    @ObservedObject var outbox: ConversationOutbox
    @ObservedObject var ensemble: EnsembleStore
    let room: GroupRoom
    let topic: UUID?
    @Binding var mention: UUID?
    @Binding var quote: UUID?
    @Binding var jump: UUID?
    @ViewState private var draft = GroupDraft()
    @ViewState private var reviewing: (plan: GroupPlan, draft: GroupDraft)?
    @ViewState private var resolved: (request: GroupLongRequest, choice: GroupChoice, preview: GroupMentionPreview?, model: String?)?
    @ViewState private var showingMembers = false
    @ViewState private var field = GroupMentionField.Handle()
    @ViewState private var cursor: Int?
    @ViewState private var sending = false
    @ViewState private var errorKey: String?
    @ViewState private var cancelledHint: String?
    @ViewState private var highlighted: UUID?
    @ViewState private var focused = false

    private var key: GroupDraftKey { GroupDraftKey(group: room.id, topic: topic) }
    private var message: Binding<String> {
        Binding(get: { draft.text }, set: { draft.replaceText($0, members: room.profile.members) })
    }
    private var overLimit: Bool { draft.text.utf8.count > 64_000 }

    private func available(in room: GroupRoom) -> Set<UUID> {
        // Antigravity can switch quota pools on this turn. Long directives
        // are parsed along with the rest of the paste off the main actor.
        var model: String?
        if room.profile.members.contains(where: { $0.agent == .antigravity }) {
            if draft.text.utf8.count < 4096 { model = GroupDirection.parse(draft.text)?.requestedModel }
            else if resolved?.request.draft == draft { model = resolved?.model }
        }
        return shelf.available(in: room, store: store, model: model)
    }

    private func title(_ member: GroupMember) -> String {
        store.sessionsByID[member.sessionID]?.displayTitle(in: lang) ?? member.alias
    }

    private func completions(_ eligible: Set<UUID>, term: String?) -> [GroupMember] {
        guard showingMembers || focused, cancelledHint != draft.text,
              let term = term ?? (showingMembers ? "" : nil) else { return [] }
        let members = room.profile.members
        let titles = Dictionary(uniqueKeysWithValues: members.map { ($0.id, title($0)) })
        return GroupChoice.completions(matching: term, members: members, available: eligible, titles: titles)
    }

    private func suggestions(_ matches: [GroupMember], query: String?) -> some View {
        let selected = matches.first { $0.id == highlighted }?.id ?? matches.first?.id
        return ScrollViewReader { scroll in
            ScrollView(.horizontal) {
                HStack(spacing: 4) {
                    ForEach(matches) { member in
                        Button { address(member, query: query) } label: {
                            HStack(spacing: 6) {
                                PlayerFace(member.motif, size: 24)
                                let session = title(member)
                                Text(verbatim: session).lineLimit(1).frame(maxWidth: 200)
                                if session != member.alias { Text(verbatim: "@" + member.alias).foregroundStyle(.secondary) }
                                Text(member.agent.name).foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 9).frame(minHeight: 29).contentShape(Rectangle())
                        }.buttonStyle(DetailRowStyle())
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

    private func address(_ member: GroupMember, query: String?) {
        guard let editor = field.view, !sending, room.profile.member(member.id) != nil else { return }
        let marked = editor.markedRange()
        let caret: Int
        if editor.hasMarkedText() {
            // A deliberate click may complete an active @ whose uncommitted
            // IME suffix is still visible only in the native editor.
            guard query != nil, marked.location != NSNotFound,
                  (editor.string as NSString).replacingCharacters(in: marked, with: "") == draft.text else { return }
            caret = marked.location
        } else {
            guard editor.string == draft.text else { return }
            caret = NSMaxRange(editor.selectedRange())
        }
        guard let edit = GroupMentionEdit(alias: member.alias, text: draft.text, caret: caret, query: query,
                                          aliases: room.profile.members.map(\.alias)) else { return }
        editor.complete(edit, markedLength: editor.hasMarkedText() ? marked.length : 0)
        showingMembers = false
        focused = true
    }

    private func label(_ choice: GroupChoice) -> String {
        if choice.discussion != nil { return lang.text("Smart") }
        let names = choice.ids.compactMap { room.profile.member($0)?.alias }.joined(separator: " · ")
        switch choice.kind {
        case .ask, .note: return lang.text(room.profile.smart ? "Smart" : "Mentions only")
        case .invalid: return lang.text("Check recipients")
        case .smart: return lang.text("Smart · %@", names)
        case .arrange: return names.isEmpty ? lang.text("Plan together") : lang.text("Plan with %@", names)
        case .review: return lang.text("Review tasks")
        case .named: return names
        }
    }

    var body: some View {
        let eligible = available(in: room)
        let request = GroupLongRequest(draft, in: room, available: eligible, topic: topic)
        let pending = request != nil && request != resolved?.request
        let choice = request == nil ? GroupChoice.choose(draft, in: room, available: eligible, topic: topic, discussion: true)
            : (!pending ? resolved?.choice : nil) ?? GroupChoice(kind: .ask)
        let preview = request == nil ? GroupMentionPreview(draft, in: room.profile) : (pending ? nil : resolved?.preview)
        let suffix: String?
        if let cursor, preview != nil, let split = Range(NSRange(location: cursor, length: 0), in: draft.text) {
            suffix = GroupMentions.completion(in: String(draft.text[..<split.lowerBound]))
        } else { suffix = preview?.completion }
        let length = draft.text.utf16.count
        let query = showingMembers ? nil : GroupMentionQuery(suffix, in: preview?.ranges ?? [],
            caret: cursor ?? length, length: length, editingAt: field.view?.editingAt)
        let matches = completions(eligible, term: query?.term)
        let enabled = choice.ready && !room.profile.members.isEmpty && !pending && !overLimit && !draft.trimmed.isEmpty && !sending && shelf.ready &&
            shelf.issue == nil && !shelf.workLocked(room.id) && !shelf.running.contains(room.id)
        let suggestion = choice.discussion == nil && choice.kind != .arrange && choice.ids.count == 1 ? choice.ids.first.flatMap {
            room.suggestedQuote(for: $0, topic: topic, draft: draft)
        } : nil
        return VStack(alignment: .leading, spacing: 7) {
            if let problem = overLimit ? "Enter a message of up to 64 KB." : errorKey {
                Text(lang.text(problem)).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            if reviewing == nil && !matches.isEmpty { suggestions(matches, query: query?.term) }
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
                if let (plan, original) = reviewing {
                    review(plan, original: original)
                } else {
                    input(enabled: enabled, matches: matches, query: query, ranges: preview?.ranges ?? []).disabled(sending)
                    actions(choice, pending: pending, enabled: enabled, hasMembers: !eligible.isEmpty, matchesEmpty: matches.isEmpty)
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
        .background { GroupMentionField.Bounds(handle: field).allowsHitTesting(false).accessibilityHidden(true) }
        .onAppear { draft = shelf.draft(key) }
        .onReceive(shelf.inserted) { destination in
            guard destination == key else { return }
            reviewing = nil
            draft = shelf.draft(key)
            focused = true
        }
        .task(id: request) {
            guard let request else { resolved = nil; return }
            guard request != resolved?.request else { return }
            do { try await Task.sleep(for: .milliseconds(35)) } catch { return }
            let model = await GroupDirection.read(request.draft.text)?.requestedModel
            guard !Task.isCancelled else { return }
            let eligible = shelf.available(in: room, store: store, model: model)
            guard let current = GroupLongRequest(request.draft, in: room, available: eligible, topic: topic),
                  let result = await current.resolve(in: room, discussion: true), !Task.isCancelled else { return }
            let preview = await current.mentions(in: room.profile)
            guard !Task.isCancelled else { return }
            resolved = (current, result, preview, model)
        }
        .onChange(of: draft) { _, value in shelf.edit(value, at: key); errorKey = nil; reviewing = nil }
        .onChange(of: draft.text) { _, _ in highlighted = nil; cancelledHint = nil; showingMembers = false }
        .onChange(of: focused) { _, active in
            if !active { showingMembers = false }
        }
        .onChange(of: quote) { _, value in
            guard let value else { return }
            draft.declinedQuote = nil
            draft.quoting = value
            focused = true
            quote = nil
        }
        .onChange(of: mention) { _, value in
            // Forwarding a message can also arrive while the review replaces
            // the editor. Append to the draft without consuming its last word.
            if let value, let member = room.profile.member(value) {
                draft.mention(member, in: room.profile, completing: false)
                showingMembers = false
                focused = true
            }
            mention = nil
        }
    }

    @ViewBuilder private func review(_ plan: GroupPlan, original: GroupDraft) -> some View {
        let message = Text(verbatim: original.text).font(.system(size: 14))
            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        ViewThatFits(in: .vertical) {
            message.fixedSize(horizontal: false, vertical: true)
            ScrollView { message }
        }
        .frame(maxHeight: 85, alignment: .topLeading) // Five full lines at 14 pt.
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 6).padding(.top, 5)
        GroupSendReview(plan: plan, room: room, shelf: shelf, issue: shelf.validationIssue(plan, store: store), cancel: {
            reviewing = nil
            focused = true
        }, send: { launch(plan) })
    }

    private func actions(_ choice: GroupChoice, pending: Bool, enabled: Bool, hasMembers: Bool, matchesEmpty: Bool) -> some View {
        HStack(spacing: 6) {
            Button {
                cancelledHint = matchesEmpty ? nil : draft.text
                showingMembers = matchesEmpty
                focused = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "at")
                    if choice.kind != .named {
                        Text(verbatim: pending ? lang.text("Checking…") : label(choice)).lineLimit(1)
                    }
                }.font(.callout)
            }
            .buttonStyle(InlineActionStyle(inset: 7, minimumHeight: 27))
            .disabled(!hasMembers)
            .help(lang.text("Choose a member"))
            Spacer(minLength: 4)
            let action = lang.text(choice.ready ? "Send" : "Choose a member")
            Button { submit() } label: {
                SendGlyph(agent: nil)
            }
            .buttonStyle(.plain).disabled(!enabled).keyboardShortcut(.return, modifiers: .command)
            .help(action).accessibilityLabel(action)
        }
    }

    private func input(enabled: Bool, matches: [GroupMember], query: GroupMentionQuery?, ranges: [GroupMentionSpan]) -> some View {
        let members = room.profile.members
        var seen = Set<String>()
        let badges = ranges.compactMap { span -> GroupMentionBadge? in
            guard seen.insert(span.alias).inserted, let member = members.first(where: { $0.alias == span.alias }) else { return nil }
            return GroupMentionBadge(span: span, title: title(member), motif: member.motif)
        }
        return GroupMentionField(text: message, focused: $focused, cursor: $cursor, handle: field,
                                 label: lang.text("Group message"), badges: badges, aliases: members.map(\.alias)) { code in
            let enter = code == 36 || code == 76
            guard !matches.isEmpty, field.view?.selectedRange().length == 0, !(enter && query?.hasBody == true) else {
                if enter && enabled { submit() }
                return enter
            }
            let index = matches.firstIndex(where: { $0.id == highlighted }) ?? 0
            if code == 53 { cancelledHint = draft.text; showingMembers = false }
            else if enter || code == 48 { address(matches[index], query: query?.term) }
            else { highlighted = matches[(index + (code == 125 ? 1 : -1) + matches.count) % matches.count].id }
            return true
        }
        .overlay(alignment: .topLeading) {
            if draft.text.isEmpty {
                Text(lang.text("Write a message or @mention a member")).font(.system(size: 14))
                    .foregroundStyle(.secondary).frame(height: 22).allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 6).padding(.top, 5)
        .help(lang.text("Return to send, Shift-Return for a new line"))
    }

    private func submit() {
        // AppKit can retain the shortcut action from an earlier edit.
        // Resolve recipients against the live draft and roster on every send.
        guard !sending, reviewing == nil, !overLimit, !draft.trimmed.isEmpty,
              let room = shelf.room(self.room.id), topic == shelf.lastTopic[room.id],
              !room.profile.members.isEmpty else { return }
        let eligible = available(in: room)
        let choice: GroupChoice
        if let request = GroupLongRequest(draft, in: room, available: eligible, topic: topic) {
            guard let resolved, resolved.request == request else { return }
            choice = resolved.choice
        } else {
            choice = GroupChoice.choose(draft, in: room, available: eligible, topic: topic, discussion: true)
        }
        guard choice.ready else { return }
        if choice.kind == .review {
            guard let proposal = room.latestProposal(in: topic) else { return }
            jump = proposal.id
            draft = .init()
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
                    reviewing = (plan, original)
                }
            } catch is GroupRouter.PromptError {
                errorKey = choice.kind == .arrange ? GroupIssue.workSize.rawValue : GroupIssue.context.rawValue
            }
            catch { errorKey = error.localizedDescription }
        }
    }

    private func launch(_ plan: GroupPlan) {
        guard !sending, plan.sequence == nil, topic == shelf.lastTopic[room.id] else { return }
        let original = draft
        if !plan.targets.isEmpty {
            guard let reviewing, reviewing.plan.id == plan.id, reviewing.draft == original,
                  shelf.draft(key) == original else { return }
        }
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

/// Keep the draft in place. The explicit send action is attached to the
/// actual recipient list; session identifiers and payloads are opt-in.
struct GroupSendReview: View {
    @Environment(\.appLanguage) private var lang
    let plan: GroupPlan
    let room: GroupRoom
    let shelf: GroupShelf
    let issue: String?
    var cancel: () -> Void = {}
    let send: () -> Void

    private var actionTitle: String {
        if !plan.planning.isEmpty { return lang.text("Request plan") }
        if plan.targets.count > 1 { return lang.text("Send to %@", String(plan.targets.count)) }
        return lang.text("Send")
    }

    var body: some View {
        let reason = issue.map { lang.text($0) } ?? ""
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
            Button(actionTitle, action: send)
                .buttonStyle(InlineActionStyle(appearance: .primary, inset: 14, minimumHeight: 30))
                .disabled(issue != nil)
                .help(reason).accessibilityHint(reason)
        }
        .font(.system(size: 13))
        .fixedSize(horizontal: false, vertical: true)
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
