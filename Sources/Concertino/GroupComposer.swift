import ConcertinoCore
import SwiftUI

// Large pastes can take a few frames to tokenize. Keep their recommendation
// off the main actor and discard it on any edit or change in availability.
struct GroupLongRequest: Equatable, Sendable {
    static let threshold = 768
    let group: UUID
    let revision: Int
    let draft: GroupDraft
    let available: Set<UUID>
    let topic: UUID?
    private let audience: GroupProfile
    private let lastReply: UUID?
    private let latestProposal: UUID?
    private let quoteExists: Bool
    private let language: String

    init?(_ draft: GroupDraft, in room: GroupRoom, available: Set<UUID>, topic: UUID? = nil, language: String = "en") {
        guard (Self.threshold...64_000).contains(draft.text.utf8.count) else { return nil }
        group = room.id
        revision = room.workRevision
        audience = room.profile
        lastReply = room.lastReply(topic: topic)?.id
        latestProposal = room.latestProposal(in: topic)?.id
        quoteExists = draft.quoting.flatMap(room.message).map { $0.topic == topic && $0.departure == nil } == true
        self.draft = draft
        self.available = available
        self.topic = topic
        self.language = language
    }

    // Receipt-only changes and replies in another topic don't affect these
    // routing inputs. A fresh submit still validates the actual plan.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.group == rhs.group && lhs.topic == rhs.topic && lhs.language == rhs.language && lhs.draft == rhs.draft &&
            lhs.available == rhs.available && lhs.lastReply == rhs.lastReply &&
            lhs.latestProposal == rhs.latestProposal && lhs.quoteExists == rhs.quoteExists &&
            lhs.audience.sameWork(as: rhs.audience)
    }

    nonisolated func resolve(in room: GroupRoom, discussion: Bool = false) async -> GroupChoice? {
        guard group == room.id, revision == room.workRevision, !Task.isCancelled else { return nil }
        return GroupChoice.choose(draft, in: room, available: available, topic: topic, discussion: discussion, language: language)
    }

    // A paste can be followed by Return before routing finishes. Keep that
    // fast path only when a host turn could safely take the complete draft.
    var canSubmitWhilePending: Bool {
        guard draft.quoting == nil else { return false }
        return audience.host(in: topic) == nil ||
            GroupHostTurn.accepts(draft.trimmed, quoting: nil, in: audience, language: language)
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
    enum Kind: Equatable, Sendable { case ask, invalid, note, named, smart, arrange, review, host }
    var kind: Kind
    var ids: [UUID] = []
    var roster: [GroupMember] = []
    var discussion: GroupRouter.Discussion?
    var ready: Bool { kind == .host || kind == .note || (!ids.isEmpty && (kind != .arrange || roster.count >= 2)) }

    // The address tokens belong to the editor. Selecting a person (or All)
    // alone must not start a turn, even if a shortcut predates the last edit.
    private static func hasBody(_ text: String, members: [GroupMember]) -> Bool {
        guard text.first == "@" || text.first == "＠" else { return !text.isEmpty }
        func separator(_ character: Character) -> Bool {
            character.isWhitespace || character == "," || character == "，" || character == "、"
        }
        var start = text.startIndex
        for match in GroupMentions.matches(in: text, aliases: members.map(\.alias)) {
            guard text[start..<match.range.lowerBound].allSatisfy(separator) else { return true }
            start = match.range.upperBound
        }
        return !text[start...].allSatisfy(separator)
    }

    static func choose(_ draft: GroupDraft, in room: GroupRoom, available: Set<UUID>, topic: UUID? = nil,
                       discussion: Bool = false, language: String = "en") -> Self {
        let choice = route(draft, in: room, available: available, topic: topic, discussion: discussion)
        guard choice.ready, choice.kind != .review else { return choice }
        let quote = draft.quoting.flatMap(room.message)
        if choice.kind == .host {
            return GroupHostTurn.accepts(draft.trimmed, quoting: quote, in: room.profile, language: language)
                ? choice : .init(kind: .invalid)
        }
        guard let quote else { return choice }
        for (index, id) in choice.ids.enumerated() {
            guard let member = room.profile.member(id),
                  (try? GroupPlan.memberPrompt(draft.trimmed, for: member, index: index, count: choice.ids.count,
                                              planning: choice.roster, discussion: choice.discussion,
                                              quote: quote, language: language)) != nil else { return .init(kind: .invalid) }
        }
        return choice
    }

    private static func route(_ draft: GroupDraft, in room: GroupRoom, available: Set<UUID>, topic: UUID?,
                              discussion: Bool) -> Self {
        let members = room.profile.members
        guard draft.text.utf8.count <= 64_000, !draft.namesChanged(in: room.profile) else { return .init(kind: .invalid) }
        let host = room.profile.host(in: topic)
        let hosted = host != nil || room.profile.needsHost(in: topic)
        guard !members.isEmpty || host != nil else { return .init(kind: .invalid) }
        if discussion, !hasBody(draft.trimmed, members: members) { return .init(kind: .ask) }
        if !hosted, draft.reviewsPlan, let reply = room.latestProposal(in: topic), let proposal = reply.proposal {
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
        if hosted {
            switch GroupRouter.hostRoute(draft.text, candidates: people) {
            case .ask:
                return .init(kind: discussion && host != nil ? .host : .ask)
            case .record: return .init(kind: .note)
            case .explicit(let ids):
                let resolved = ids.compactMap(UUID.init(uuidString:))
                guard resolved.count == ids.count, resolved.allSatisfy(available.contains) else { return .init(kind: .invalid) }
                if draft.addressesAll(in: room.profile) {
                    guard discussion, Set(resolved) == Set(room.profile.discussionMembers.map(\.id)) else {
                        return .init(kind: .invalid)
                    }
                    return .init(kind: .named, ids: resolved, discussion: .round)
                }
                return .init(kind: .named, ids: resolved)
            case .nominated, .invalid: return .init(kind: .invalid)
            }
        }
        let route = GroupRouter.route(draft.text, candidates: people, topicOwner: original?.id.uuidString)
        if case .explicit(let ids) = route {
            guard ids.allSatisfy({ UUID(uuidString: $0).map(available.contains) == true }) else {
                return .init(kind: .invalid)
            }
        } else if draft.quoting != nil, let original, !available.contains(original.id), route != .record {
            return .init(kind: .invalid)
        }
        if discussion, route != .record, route != .invalid, GroupRouter.isRestricted(draft.text) {
            if !draft.addressesAll(in: room.profile), case .explicit(let ids) = route, ids.count == 1,
               let id = UUID(uuidString: ids[0]) {
                return .init(kind: .named, ids: [id])
            }
            return .init(kind: .ask)
        }
        if room.profile.smart, route != .record, route != .invalid,
           let audience = GroupArrangement.audience(for: draft.text, candidates: people) {
            var roster = room.profile.discussionMembers.filter { available.contains($0.id) }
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
            var ids = room.profile.discussionMembers.map(\.id).filter(available.contains)
            let first: UUID?
            if case .nominated(let id) = route { first = UUID(uuidString: id) }
            else { first = original?.id }
            if let first, let i = ids.firstIndex(of: first), i > 0 { ids.insert(ids.remove(at: i), at: 0) }
            guard !ids.isEmpty else { return .init(kind: .ask) }
            // A roll call stays read-only even if only one member is available.
            // Only an ordinary question can fall through to a single lead.
            let group = ids.count > 1 || mode != .open || (original != nil && original?.id != ids.first)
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
            // In group chat @All asks for individual answers in the same
            // thread. Do not issue independent execution orders to each client.
            if discussion, draft.addressesAll(in: room.profile) {
                guard Set(resolved) == Set(room.profile.discussionMembers.map(\.id)) else { return .init(kind: .invalid) }
                return .init(kind: .named, ids: resolved, discussion: .round)
            }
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

// All is a reserved address, never a synthetic member or an extra session.
enum GroupAddress: Identifiable, Equatable {
    case member(GroupMember)
    case all

    var id: String {
        switch self {
        case .member(let member): member.id.uuidString
        case .all: "all"
        }
    }

    var alias: String {
        switch self {
        case .member(let member): member.alias
        case .all: "all"
        }
    }

    static func suggestions(matching term: String, in profile: GroupProfile, available: Set<UUID>,
                            titles: [UUID: String]) -> [Self] {
        var matches = GroupChoice.completions(matching: term, members: profile.members,
                                               available: available, titles: titles).map(Self.member)
        let key = term.lowercased()
        if let exact = profile.members.first(where: { GroupMember.key($0.alias) == GroupMember.key(term) }),
           !available.contains(exact.id) || exact.participation == .paused { return [] }
        guard "all".hasPrefix(key) else { return matches }
        let participants = profile.discussionMembers
        guard !participants.isEmpty, participants.allSatisfy({ available.contains($0.id) }) else {
            // A complete, unavailable @All must never turn into e.g. @Allen.
            return key == "all" ? [] : matches
        }
        matches.insert(.all, at: 0)
        return matches
    }

    static func selection(in matches: [Self], query: String?, highlighted: ID?) -> Int? {
        if let index = matches.firstIndex(where: { $0.id == highlighted }) { return index }
        if query?.lowercased() == "all", matches.first == .all { return 0 }
        return matches.firstIndex { $0 != .all }
    }
}

struct GroupComposer: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var shelf: GroupShelf
    @ObservedObject var outbox: ConversationOutbox
    let room: GroupRoom
    let topic: UUID?
    @Binding var quoteBlocked: Bool
    @Binding var quote: UUID?
    @Binding var jump: UUID?
    @ViewState private var draft = GroupDraft()
    @ViewState private var handoff: (plan: GroupPlan, draft: GroupDraft, id: UUID)?
    @ViewState private var resolved: (request: GroupLongRequest, choice: GroupChoice, preview: GroupMentionPreview?, model: String?)?
    @ViewState private var showingMembers = false
    @ViewState private var field = GroupMentionField.Handle()
    @ViewState private var cursor: Int?
    @ViewState private var reviewing: UUID?
    @ViewState private var errorKey: String?
    @ViewState private var cancelledHint: String?
    @ViewState private var highlighted: GroupAddress.ID?
    @ViewState private var hoveredAddress: GroupAddress.ID?
    @ViewState private var focused = false
    private struct TypedPaste {
        let id: UUID
        let generation: Int
        let host: GroupHost
        let deadline = ContinuousClock.now.advanced(by: .seconds(AntigravityGroupHost.startupTimeout))
    }
    @ViewState private var typedLongDraft: TypedPaste?

    private var key: GroupDraftKey { GroupDraftKey(group: room.id, topic: topic) }
    private var editingCurrentDraft: Bool {
        guard isCurrentConversation, store.contentVisible, let editor = field.view else { return false }
        return editor.window?.isKeyWindow == true && editor.window?.firstResponder === editor &&
            !editor.hasMarkedText() && editor.string == draft.text
    }

    private func stopPreparing() {
        typedLongDraft = nil
        shelf.stopPreparing(at: key)
    }

    private var message: Binding<String> {
        Binding(get: { draft.text }, set: {
            errorKey = nil
            draft.replaceText($0, members: room.profile.members)
            // AppKit can deliver Return before SwiftUI publishes onChange.
            shelf.edit(draft, at: key)
            if editingCurrentDraft {
                if (GroupLongRequest.threshold...64_000).contains(draft.text.utf8.count),
                   !shelf.running.contains(key.group), let id = shelf.draftID(key),
                   let host = room.profile.host(in: topic), host.agent == .antigravity {
                    typedLongDraft = TypedPaste(id: id, generation: store.sourceGeneration, host: host)
                } else if typedLongDraft != nil { typedLongDraft = nil }
                shelf.prepareHostWhileTyping(at: key, store: store, language: lang.rawValue)
            }
        })
    }
    private var overLimit: Bool { draft.text.utf8.count > 64_000 }

    private func available(in room: GroupRoom, submitting: Bool = false) -> Set<UUID> {
        // While typing, long directives are parsed with the preview. A send
        // before that preview must snapshot availability for the chosen pool.
        var model: String?
        if room.profile.members.contains(where: { $0.agent == .antigravity }) {
            if resolved?.request.draft == draft { model = resolved?.model }
            else if submitting || draft.text.utf8.count < GroupLongRequest.threshold {
                model = GroupDirection.parse(draft.text)?.requestedModel
            }
        }
        return shelf.available(in: room, store: store, model: model)
    }

    private func title(_ member: GroupMember) -> String {
        store.sessionsByID[member.sessionID]?.displayTitle(in: lang) ?? member.alias
    }

    private func completions(_ eligible: Set<UUID>, term: String?) -> [GroupAddress] {
        guard showingMembers || focused, cancelledHint != draft.text,
              let term = term ?? (showingMembers ? "" : nil) else { return [] }
        let members = room.profile.members
        let titles = Dictionary(uniqueKeysWithValues: members.map { ($0.id, title($0)) })
        return GroupAddress.suggestions(matching: term, in: room.profile, available: eligible, titles: titles)
    }

    private func suggestions(_ matches: [GroupAddress], query: String?) -> some View {
        let keyboard = GroupAddress.selection(in: matches, query: query, highlighted: highlighted).map { matches[$0].id }
        let selected = hoveredAddress.flatMap { id in matches.contains { $0.id == id } ? id : nil } ?? keyboard
        return ScrollViewReader { scroll in
            ScrollView(.horizontal) {
                HStack(spacing: 4) {
                    ForEach(matches) { option in
                        Button { address(option, query: query) } label: {
                            HStack(spacing: 6) {
                                switch option {
                                case .member(let member):
                                    PlayerFace(member.motif, size: 24)
                                    let session = title(member)
                                    Text(verbatim: session).lineLimit(1).frame(maxWidth: 200)
                                    if !GroupMember.repeatsTitle(member.alias, session) {
                                        Text(verbatim: "@" + member.alias).foregroundStyle(.secondary)
                                    }
                                    Text(member.agent.name).foregroundStyle(.secondary)
                                case .all:
                                    Text(verbatim: "@All")
                                }
                            }
                            .padding(.horizontal, 9).frame(minHeight: 29).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                            .background(option.id == selected ? Surface.selection : .clear,
                                        in: RoundedRectangle(cornerRadius: 9))
                            .onHover { inside in
                                if inside { hoveredAddress = option.id }
                                else if hoveredAddress == option.id { hoveredAddress = nil }
                            }
                            .accessibilityAddTraits(option.id == selected ? .isSelected : [])
                            .id(option.id)
                    }
                }
            }.scrollIndicators(.hidden).frame(height: 32)
                .help(lang.text("Use ↑↓ to choose and Tab to complete a name."))
                .onDisappear { hoveredAddress = nil }
                .onChange(of: keyboard) { _, id in
                    if let id { scroll.scrollTo(id) }
                }
        }
    }

    private func address(_ option: GroupAddress, query: String?) {
        guard let editor = field.view, let current = shelf.room(room.id),
              current.profile.sameWork(as: room.profile) else { return }
        if case .member(let member) = option, current.profile.member(member.id)?.alias != member.alias { return }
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
        guard let edit = GroupMentionEdit(alias: option.alias, text: draft.text, caret: caret, query: query,
                                          aliases: room.profile.members.map(\.alias)) else { return }
        editor.complete(edit, markedLength: editor.hasMarkedText() ? marked.length : 0)
        showingMembers = false
        focused = true
    }

    var body: some View {
        let eligible = available(in: room)
        let request = GroupLongRequest(draft, in: room, available: eligible, topic: topic, language: lang.rawValue)
        let pending = request != nil && request != resolved?.request
        let choice = request == nil ? GroupChoice.choose(draft, in: room, available: eligible, topic: topic, discussion: true, language: lang.rawValue)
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
        let enabled = (choice.ready || (pending && request?.canSubmitWhilePending == true)) &&
            !overLimit && !draft.trimmed.isEmpty && shelf.ready && shelf.issue == nil
        let suggestion = choice.discussion == nil && choice.kind != .arrange && choice.ids.count == 1 ? choice.ids.first.flatMap {
            room.suggestedQuote(for: $0, topic: topic, draft: draft, language: lang.rawValue)
        } : nil
        let rendered = draft
        let send = { submit(suggestedQuote: rendered == draft ? suggestion?.id : nil) }
        return VStack(alignment: .leading, spacing: 7) {
            if let problem = overLimit ? "Enter a message of up to 64 KB." : errorKey {
                Text(lang.text(problem)).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            if handoff == nil && !matches.isEmpty { suggestions(matches, query: query?.term) }
            VStack(alignment: .leading, spacing: 8) {
                if let parent = draft.quoting.flatMap(room.message) ?? suggestion {
                    HStack {
                        Image(systemName: "arrowshape.turn.up.left")
                        Text(verbatim: parent.preview).lineLimit(1)
                        Spacer()
                        Button { draft.quoting = nil; draft.declinedQuote = parent.id } label: { Image(systemName: "xmark") }
                            .buttonStyle(.plain).accessibilityLabel(lang.text("Remove quote")).disabled(handoff != nil)
                    }.font(.callout).foregroundStyle(.secondary).padding(7)
                        .background(Surface.rule, in: RoundedRectangle(cornerRadius: 8))
                }
                input(matches: matches, query: query, ranges: preview?.ranges ?? [], send: send).disabled(handoff != nil)
                if let handoff {
                    confirmHandoff(handoff.plan)
                } else {
                    actions(enabled: enabled, hasMembers: !eligible.isEmpty, matchesEmpty: matches.isEmpty, send: send)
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
        .onAppear {
            shelf.recoverDraft(key)
            draft = shelf.draft(key)
        }
        .onReceive(shelf.draftChanged) { destination in
            guard destination == key, field.view?.hasMarkedText() != true else { return }
            draft = shelf.draft(key)
        }
        .onReceive(shelf.recoveryRequested) { destination in
            guard destination == key, isCurrentConversation, draft.isVacant, let editor = field.view else { return }
            if editor.hasMarkedText() {
                editor.recoverAfterComposition = { [weak owner = shelf] in owner?.recoveryRequested.send(destination) }
            } else if !field.defersRecovery && editor.string.isEmpty {
                shelf.recoverDraft(key)
            }
        }
        .onReceive(shelf.draftCleared) { destination in
            guard destination == key else { return }
            handoff = nil
            errorKey = nil
            draft = shelf.draft(key)
            focused = true
        }
        .task(id: request) {
            guard let request else { resolved = nil; return }
            guard request != resolved?.request else { return }
            await Task.yield()
            let model = await GroupDirection.read(request.draft.text)?.requestedModel
            guard !Task.isCancelled else { return }
            let eligible = shelf.available(in: room, store: store, model: model)
            guard let current = GroupLongRequest(request.draft, in: room, available: eligible, topic: topic, language: lang.rawValue),
                  let result = await current.resolve(in: room, discussion: true), !Task.isCancelled else { return }
            let preview = await current.mentions(in: room.profile)
            guard !Task.isCancelled else { return }
            resolved = (current, result, preview, model)
            // A later reply can refresh the preview without another edit.
            // Only the first resolution for the original keystroke can start a client.
            guard let paste = typedLongDraft, paste.id == shelf.draftID(key),
                  current.draft == shelf.draft(key) else { return }
            typedLongDraft = nil
            guard editingCurrentDraft, .now < paste.deadline, store.sourceGeneration == paste.generation,
                  shelf.room(key.group)?.profile.host(in: topic) == paste.host else { return }
            shelf.prepareHostWhileTyping(at: key, store: store, language: lang.rawValue, resolved: (current, result))
        }
        .onChange(of: draft) { _, value in
            guard value == draft else { return }
            shelf.edit(value, at: key)
            if handoff?.id != shelf.draftID(key) { handoff = nil }
            if value.isVacant { shelf.recoverDraft(key, composing: field.defersRecovery) }
        }
        .onChange(of: draft.text) { _, _ in
            highlighted = nil; hoveredAddress = nil; cancelledHint = nil; showingMembers = false
        }
        .onChange(of: focused) { _, active in
            if !active {
                showingMembers = false
                stopPreparing()
            }
        }
        .onDisappear { stopPreparing() }
        .onChange(of: isCurrentConversation && store.contentVisible) { _, visible in
            if !visible { stopPreparing() }
        }
        .onChange(of: store.sourceGeneration) { _, _ in stopPreparing() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
            if let window = note.object as? NSWindow, window === field.view?.window { stopPreparing() }
        }
        .onChange(of: handoff != nil || reviewing != nil) { _, blocked in quoteBlocked = blocked }
        .onChange(of: quote) { _, value in
            guard let value else { return }
            defer { quote = nil }
            guard handoff == nil, reviewing == nil,
                  store.currentGroupMessage(value, at: key) != nil else { return }
            draft.declinedQuote = nil
            draft.quoting = value
            shelf.edit(draft, at: key)
            focused = true
        }
    }

    // Only explicitly addressed members outside this project need a handoff.
    // Keep the original draft visible and never expose a generated prompt.
    private func confirmHandoff(_ plan: GroupPlan) -> some View {
        let external = plan.targets.map(\.member).filter(room.profile.usesAnotherProject)
        return HStack(spacing: 8) {
            Text(lang.text("Different project")).foregroundStyle(.secondary)
            Text(verbatim: external.map(\.alias).joined(separator: " · ")).lineLimit(1)
            Spacer(minLength: 0)
            Button(lang.text("Cancel")) {
                handoff = nil
                focused = true
            }.buttonStyle(InlineActionStyle(inset: 10, minimumHeight: 30))
                .keyboardShortcut(.cancelAction)
            Button(lang.text("Send")) { launch(plan) }
                .buttonStyle(InlineActionStyle(appearance: .primary, inset: 14, minimumHeight: 30))
                .disabled(shelf.validationIssue(plan, store: store) != nil)
        }.font(.system(size: 13))
    }

    private func actions(enabled: Bool, hasMembers: Bool, matchesEmpty: Bool, send: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            Button {
                cancelledHint = matchesEmpty ? nil : draft.text
                showingMembers = matchesEmpty
                focused = true
            } label: {
                Image(systemName: "at").font(.system(size: 14))
            }
            .buttonStyle(InlineActionStyle(inset: 7, minimumHeight: 27))
            .disabled(!hasMembers)
            .help(lang.text("Choose a member")).accessibilityLabel(lang.text("Choose a member"))
            Spacer(minLength: 4)
            let action = lang.text("Send")
            Button(action: send) {
                SendGlyph(agent: nil)
            }
            .buttonStyle(.plain).disabled(!enabled).keyboardShortcut(.return, modifiers: .command)
            .help(action).accessibilityLabel(action)
        }
    }

    private func input(matches: [GroupAddress], query: GroupMentionQuery?, ranges: [GroupMentionSpan],
                       send: @escaping () -> Void) -> some View {
        let renderedText = draft.text
        let members = room.profile.members
        var seen = Set<String>()
        let badges = ranges.compactMap { span -> GroupMentionBadge? in
            guard seen.insert(span.alias).inserted else { return nil }
            if span.alias == "all" { return GroupMentionBadge(span: span, title: "@All", motif: nil) }
            guard let member = members.first(where: { $0.alias == span.alias }) else { return nil }
            return GroupMentionBadge(span: span, title: title(member), motif: member.motif)
        }
        return GroupMentionField(text: message, focused: $focused, cursor: $cursor, handle: field,
                                 label: lang.text("Group message"), placeholder: lang.text("Write a message or @mention a member"),
                                 badges: badges, aliases: members.map(\.alias), send: send) { code in
            let enter = code == 36 || code == 76
            guard renderedText == draft.text, !matches.isEmpty, field.view?.selectedRange().length == 0,
                  !(enter && query?.hasBody == true) else {
                if enter { send() }
                return enter
            }
            let index = GroupAddress.selection(in: matches, query: query?.term, highlighted: hoveredAddress ?? highlighted)
            hoveredAddress = nil
            if code == 53 { cancelledHint = draft.text; showingMembers = false }
            else if let index, enter || code == 48 { address(matches[index], query: query?.term) }
            else if code == 48 { address(matches[0], query: query?.term) }
            else if !enter {
                let next = index.map { ($0 + (code == 125 ? 1 : -1) + matches.count) % matches.count } ?? 0
                highlighted = matches[next].id
            }
            return true
        }
        .padding(.horizontal, 6).padding(.top, 5)
        .help(lang.text("Return to send, Shift-Return for a new line"))
    }

    private var isCurrentConversation: Bool {
        store.route == .groups(room.id) && store.trail.isEmpty && topic == shelf.lastTopic[room.id]
    }

    private func submit(suggestedQuote: UUID?) {
        // AppKit can retain the shortcut action from an earlier edit.
        // Resolve recipients against the live draft and roster on every send.
        guard handoff == nil, !overLimit, !draft.trimmed.isEmpty, isCurrentConversation,
              let editor = field.view, !editor.hasMarkedText(), editor.string == draft.text,
              let draftID = shelf.draftID(key), shelf.draft(key) == draft, reviewing != draftID,
              let room = shelf.room(self.room.id), room.profile.sameWork(as: self.room.profile),
              room.profile.contains(topic: topic),
              shelf.ready, shelf.issue == nil else { return }
        let eligible = available(in: room, submitting: true)
        let request = GroupLongRequest(draft, in: room, available: eligible, topic: topic, language: lang.rawValue)
        let choice: GroupChoice?
        if let request {
            choice = resolved?.request == request ? resolved?.choice : nil
        } else {
            choice = GroupChoice.choose(draft, in: room, available: eligible, topic: topic, discussion: true, language: lang.rawValue)
        }
        guard choice?.ready ?? (request?.canSubmitWhilePending == true) else { return }
        if choice?.kind == .review {
            guard let proposal = room.latestProposal(in: topic) else { return }
            jump = proposal.id
            editor.clearSubmittedText(draft.text)
            cursor = nil
            draft = .init()
            shelf.edit(draft, at: key)
            return
        }

        let original = draft
        let generation = store.sourceGeneration
        let language = lang.rawValue
        let sources = Dictionary(uniqueKeysWithValues: room.profile.members.compactMap { member in
            store.sessionsByID[member.sessionID].map { (member.id, $0.sourceFile) }
        })
        // An already identified handoff stays visible until it is approved.
        // If an earlier post is still saving, prepare this review in order.
        let review = !shelf.isPosting(key) && choice?.ids.compactMap(room.profile.member)
            .contains(where: room.profile.usesAnotherProject) == true
        if review {
            reviewing = draftID
        } else {
            guard take(draftID, editor: editor) != nil else { return }
        }
        errorKey = nil
        Task {
            if !review {
                guard await shelf.waitForDraftTurn(key, id: draftID) else { return }
            }
            var unsaved = review ? nil : original
            defer {
                if !review {
                    shelf.finishDraft(key, id: draftID, failed: unsaved, composing: field.defersRecovery)
                } else if reviewing == draftID { reviewing = nil }
            }
            var selection = choice
            do {
                try Task.checkCancellation()
                if review && (!isCurrentConversation || shelf.draftID(key) != draftID) { return }
                if selection == nil { selection = await request?.resolve(in: room, discussion: true) }
                guard let selection, selection.ready else { throw GroupIssue.invalid }

                // Earlier accepted turns may have advanced the journal. Use
                // its current revision, never a new audience or a new quote.
                guard let current = shelf.room(room.id), room.profile.sameWork(as: current.profile),
                      current.profile.contains(topic: topic), generation == store.sourceGeneration,
                      selection.ids.allSatisfy({ id in
                          guard let member = current.profile.member(id), let source = sources[id] else { return false }
                          return shelf.session(member, store: store)?.sourceFile == source
                      }) else { throw GroupIssue.stale }
                var payload = original
                if let suggestedQuote, selection.discussion == nil, selection.kind != .arrange, selection.ids.count == 1,
                   let id = selection.ids.first, room.suggestedQuote(for: id, topic: topic, draft: original, language: language)?.id == suggestedQuote {
                    payload.quoting = suggestedQuote
                }
                let plan = try await GroupPlan.prepare(room: current, draft: payload, choice: selection, topic: topic,
                                                       language: language, store: store, suggestQuote: false)
                try Task.checkCancellation()
                guard generation == plan.generation, plan.targets.allSatisfy({ sources[$0.member.id] == $0.source })
                else { throw GroupIssue.stale }
                if plan.targets.contains(where: { room.profile.usesAnotherProject($0.member) }) {
                    try shelf.validate(plan, store: store)
                    guard isCurrentConversation, !field.defersRecovery, let editor = field.view else { return }
                    if review {
                        guard draft == original, editor.string == original.text, shelf.draftID(key) == draftID else { return }
                    } else {
                        // A long paste can reveal an external recipient after
                        // Return. Never overwrite the next draft to show it.
                        guard draft.isVacant, editor.string.isEmpty, shelf.draftID(key) == nil else { return }
                        shelf.edit(original, at: key)
                        draft = original
                    }
                    guard let id = shelf.draftID(key) else { return }
                    handoff = (plan, original, id)
                } else {
                    guard !review else { throw GroupIssue.stale }
                    try await deliver(plan, draftID: draftID)
                }
                unsaved = nil
            } catch {
                guard isCurrentConversation else { return }
                if review && shelf.draftID(key) != draftID { return }
                if error is GroupRouter.PromptError {
                    errorKey = selection?.kind == .arrange ? GroupIssue.workSize.rawValue : GroupIssue.context.rawValue
                } else { errorKey = error.localizedDescription }
            }
        }
    }

    // Take ownership synchronously, including while a previous save or
    // large-paste preview is pending. The next edit gets its own identity.
    private func take(_ id: UUID, editor: GroupMentionField.Editor) -> GroupDraft? {
        guard let original = shelf.takeDraft(key, id: id, enqueue: true) else { return nil }
        draft = .init()
        editor.clearSubmittedText(original.text)
        cursor = nil
        return original
    }

    private func launch(_ plan: GroupPlan) {
        guard plan.sequence == nil, isCurrentConversation, let review = handoff,
              review.plan.id == plan.id, review.draft == draft, shelf.draft(key) == draft,
              shelf.draftID(key) == review.id, let editor = field.view, !editor.hasMarkedText(),
              editor.string == draft.text, let original = take(review.id, editor: editor) else { return }
        errorKey = nil
        handoff = nil
        Task {
            guard await shelf.waitForDraftTurn(key, id: review.id) else { return }
            var unsaved: GroupDraft? = original
            defer {
                shelf.finishDraft(key, id: review.id, failed: unsaved, composing: field.defersRecovery)
            }
            do {
                try await deliver(plan)
                unsaved = nil
            } catch {
                if isCurrentConversation { errorKey = error.localizedDescription }
            }
        }
    }

    private func deliver(_ plan: GroupPlan, draftID: UUID? = nil) async throws {
        try await shelf.submit(plan, store: store, draftID: draftID)
        if isCurrentConversation { jump = plan.id }
    }
}
