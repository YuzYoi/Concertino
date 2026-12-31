import Foundation
import ConcertinoCore

/// A group references an original desktop conversation. Rejoining always makes
/// a new membership; a transcript from a previous membership never grants access.
struct GroupMember: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let sessionID: String
    let directory: String
    let projectID: String?
    let codexProjectID: String?
    // Older memberships were always attached to an original project.
    let standalone: Bool?
    let agent: Agent
    var joinedAfter: Int
    var alias: String
    var role: String
    var motif: Int
    var participation: Participation

    enum Participation: String, Codable, CaseIterable {
        case smart, named, paused
        var title: String {
            switch self {
            case .smart: "Smart"
            case .named: "Mentions only"
            case .paused: "Paused"
            }
        }
    }

    init(session: Session, directory: String, alias: String, role: String, motif: Int,
         participation: Participation, joinedAfter: Int) {
        self.id = UUID()
        self.sessionID = session.id
        self.directory = directory
        self.agent = session.agent
        self.projectID = session.projectID
        self.codexProjectID = session.codexProjectID
        self.standalone = session.isProjectless ? true : nil
        self.alias = alias
        self.role = role
        self.motif = motif
        self.participation = participation
        self.joinedAfter = joinedAfter
    }

    func matches(_ session: Session) -> Bool {
        session.id == sessionID && session.agent == agent && projectID == session.projectID &&
        codexProjectID == session.codexProjectID && (standalone == true) == session.isProjectless &&
        session.supportsGroupReply(in: directory)
    }

    func sameAssignment(as other: GroupMember) -> Bool {
        var copy = self
        copy.motif = other.motif
        return copy == other
    }

    var projectKey: String? { agent == .codex ? codexProjectID : projectID }

    static func key(_ name: String) -> String {
        name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .folding(options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive],
                     locale: Locale(identifier: "en_US_POSIX"))
    }

    // Some clients convert word separators to spaces when deriving an alias.
    // This is presentation-only. It must never participate in routing or IDs.
    static func repeatsTitle(_ alias: String, _ title: String) -> Bool {
        if alias == title { return true }
        func words(_ value: String) -> [Substring] {
            value.lowercased().split {
                $0.isWhitespace || $0 == "_" || $0.unicodeScalars.first?.properties.generalCategory == .dashPunctuation
            }
        }
        let name = words(alias)
        return !name.isEmpty && name == words(title)
    }

    static func valid(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 32 && name.utf8.count <= 200 &&
        !["all", "所有人", "全员", "全員", "みんな", "everyone"].contains(key(name)) &&
        name.trimmingCharacters(in: .whitespacesAndNewlines) == name &&
        name.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || "_- ".unicodeScalars.contains($0) }
    }

    static func suggested(_ title: String, agent: Agent, excluding aliases: [String]) -> String {
        let allowed = title.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? String($0) : " " }.joined()
        let name = allowed.split(separator: " ").joined(separator: " ")
        // Leave room for a two-digit suffix when members share a name.
        var clipped = name.prefix(29)
        if let next = name.dropFirst(29).first, next.isASCII, next.isLetter,
           clipped.last?.isLetter == true, let split = clipped.lastIndex(of: " ") {
            clipped = clipped[..<split]
        }
        let stem = String(clipped).trimmingCharacters(in: .whitespaces)
        let base = valid(stem) ? stem : agent.name
        let taken = Set(aliases.map(key))
        if !taken.contains(key(base)) { return base }
        var i = 2
        while taken.contains(key(base + "-\(i)")) { i += 1 }
        return base + "-\(i)"
    }
}

struct GroupTopic: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var title: String
    // Read once when migrating an archive with per-conversation portraits.
    fileprivate var motif: Int?
    init(_ title: String) {
        id = UUID()
        self.title = title
    }
}

/// The header and the affected entries are one SQLite transaction. No raw
/// client histories, credentials, inferred identities or model state are copied.
struct GroupProfile: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var title: String
    var motif: Int
    var directory: String?
    // Keep the native binding even after the founding member leaves.
    private(set) var projectKeys: [String: String] = [:]
    var smart = true
    var members: [GroupMember] = []
    var topics: [GroupTopic] = []
    // Older journals use nil as the ID of the original conversation.
    var mainHidden: Bool?
    private var mainConversationMotif: Int?
    private(set) var groupHost: GroupHost?
    private var hostRequired: Bool?
    var hostMotif: Int?
    var awaitsHost: Bool { hostRequired == true }
    var hasMainConversation: Bool { mainHidden != true || topics.isEmpty }

    func host(in topic: UUID?) -> GroupHost? {
        contains(topic: topic) ? groupHost : nil
    }

    // Do not silently turn an offline setup into permission to broadcast.
    // Pre-host archives keep their existing group discussion preference.
    func needsHost(in topic: UUID?) -> Bool {
        awaitsHost && contains(topic: topic)
    }

    mutating func setHost(_ host: GroupHost?) {
        guard host == nil || canAssignHost else { return }
        repairHostMotif()
        groupHost = host
        hostRequired = host == nil ? true : nil
    }

    // Existing members keep their portraits. A legacy roster using every
    // portrait stays intact until a member leaves and one slot becomes free.
    mutating func repairHostMotif() {
        let occupied = occupiedMotifs()
        let slots = 0..<ScoreTheme.count
        func available(_ index: Int) -> Bool { slots.contains(index) && !occupied.contains(index) }
        if canAssignHost {
            hostMotif = [hostMotif, mainConversationMotif].compactMap { $0 }.first(where: available)
                ?? topics.lazy.compactMap(\.motif).first(where: available) ?? slots.first(where: available)
        } else {
            hostMotif = nil
        }
        mainConversationMotif = nil
        for index in topics.indices where topics[index].motif != nil { topics[index].motif = nil }
    }

    func mainConversationTitle(in language: AppLanguage) -> String {
        let title = language.text("Main conversation")
        guard !topics.isEmpty else { return title }
        let used = Set(topics.map { GroupMember.key($0.title) })
        var name = title
        var suffix = 1
        while used.contains(GroupMember.key(name)) {
            name = "\(title) (\(suffix))"
            suffix += 1
        }
        return name
    }
    init(title: String, motif: Int) {
        self.id = UUID()
        self.title = title
        self.motif = motif
    }
    func member(_ id: UUID) -> GroupMember? { members.first { $0.id == id } }
    func contains(topic: UUID?) -> Bool {
        guard let topic else { return hasMainConversation }
        return topics.contains { $0.id == topic }
    }
    static let memberLimit = ScoreTheme.count - 1
    var isFull: Bool { members.count >= Self.memberLimit }
    var canAssignHost: Bool { members.count <= Self.memberLimit }

    func occupiedMotifs(excluding id: UUID? = nil) -> Set<Int> {
        Set(members.compactMap { $0.id == id ? nil : ScoreTheme.slot($0.motif) })
    }

    func unavailableMemberMotifs(excluding id: UUID? = nil) -> Set<Int> {
        var occupied = occupiedMotifs(excluding: id)
        if let hostMotif { occupied.insert(hostMotif) }
        return occupied
    }

    // Reject conflicting edits before migration/fill can mask the conflict.
    func acceptsMotifChanges(from previous: GroupProfile?) -> Bool {
        if !canAssignHost { return groupHost == nil && hostMotif == nil && previous?.canAssignHost == false }
        guard let hostMotif else { return previous?.hostMotif == nil }
        return (0..<ScoreTheme.count).contains(hostMotif) && !occupiedMotifs().contains(hostMotif)
    }

    // Reserve every first choice before filling gaps. Older groups can have
    // more people than portraits. Keep those memberships intact on load.
    mutating func repairMemberMotifs() {
        var used = Set<Int>()
        let repeats = members.indices.filter { !used.insert(ScoreTheme.slot(members[$0].motif)).inserted }
        let free = (0..<ScoreTheme.count).filter { !used.contains($0) }
        for (index, slot) in zip(repeats, free) { members[index].motif = slot }
    }

    func sameWork(as other: GroupProfile) -> Bool {
        var copy = self
        copy.motif = other.motif
        copy.members = other.members
        copy.hostMotif = other.hostMotif
        return copy == other && members.elementsEqual(other.members) { $0.sameAssignment(as: $1) }
    }

    @discardableResult
    mutating func set(_ member: GroupMember) -> Bool {
        guard self.member(member.id)?.motif == member.motif ||
              !unavailableMemberMotifs(excluding: member.id).contains(ScoreTheme.slot(member.motif)) else { return false }
        if let index = members.firstIndex(where: { $0.id == member.id }) {
            members[index] = member
        } else {
            guard !isFull else { return false }
            if directory == nil { directory = member.directory }
            if directory == member.directory, let key = member.projectKey, projectKeys[member.agent.rawValue] == nil {
                projectKeys[member.agent.rawValue] = key
            }
            members.append(member)
        }
        return true
    }

    func usesAnotherProject(_ member: GroupMember) -> Bool {
        guard let directory else { return false }
        guard directory == member.directory else { return true }
        guard let key = projectKeys[member.agent.rawValue] else { return false }
        return key != member.projectKey
    }

    var discussionMembers: [GroupMember] {
        members.filter { $0.participation == .smart && !usesAnotherProject($0) }
    }
}

struct GroupReceipt: Codable, Equatable, Identifiable, Sendable {
    // Delivery is a one-way state machine. On restart an interrupted send
    // cannot be distinguished from one completed just before the app quit.
    enum Phase: String, Codable {
        case queued, sending, replied, skipped, busy, unavailable, uncertain, ended, failed, oversized, exhausted, settings, handoff
        var title: String {
            switch self {
            case .queued: "Queued"
            case .sending: "Waiting for a reply"
            case .replied: "Replied"
            case .skipped: "Not sent"
            case .busy: "Session busy"
            case .unavailable: "Session unavailable"
            case .uncertain: "Delivery unconfirmed"
            case .ended: "Ended without a reply"
            case .failed: "Turn failed"
            case .oversized: GroupTurnFailure.oversized.rawValue
            case .exhausted: GroupIssue.quota.rawValue
            case .settings: GroupTurnFailure.settings.rawValue
            case .handoff: GroupIssue.workSize.rawValue
            }
        }
        var inProgress: Bool { self == .queued || self == .sending }
    }
    let id: UUID
    let memberID: UUID
    let alias: String
    var context: [UUID]
    var phase: Phase
    // A quiet reader returned a verified native result. Preserve the transport
    // state for older journals without claiming they spoke in the group.
    var quiet: Bool?
    var title: String { quiet == true && phase == .replied ? "Read without replying" : phase.title }
}

struct GroupMessage: Identifiable, Codable, Equatable, Sendable {
    // Provenance is recorded once, at delivery. Never infer it from the
    // answer's wording. Legacy answers have no such provenance.
    enum HostRecall: String, Codable, Sendable {
        case exchange, decisions, excluded
    }

    struct Departure: Codable, Equatable, Sendable {
        let memberID: UUID
        let alias: String
        let motif: Int
    }

    let id: UUID
    let topic: UUID?
    let date: Date
    let text: String
    let author: GroupMember?
    let replyTo: UUID?
    var receipts: [GroupReceipt]
    var proposal: GroupProposal?
    let departure: Departure?
    // The group host has a reserved portrait, not a native session.
    var host: GroupHost?
    var addressedHost: UUID?
    // Only an explicit, unquoted broadcast or a confirmed host plan can
    // share results. Enumerating the same people is still a directed post.
    // Never infer an audience from the text or receipt count of old entries.
    var sharedWithHost: UUID?
    var hostRecall: HostRecall?
    // A single reply may address consecutive posts typed during sign-in.
    // Preserve the exact preceding IDs so context never crosses a mention.
    var precedingPosts: [UUID]?
    var isAnswer: Bool { author != nil || host != nil }
    var isNote: Bool { departure == nil && !isAnswer && receipts.isEmpty }
    var isExchange: Bool { isAnswer || !receipts.isEmpty }
    var isGroupCheckIn: Bool {
        receipts.count > 1 && replyTo == nil && GroupRouter.isAvailabilityQuestion(text)
    }

    // Member plans already store the summary as their body. The host
    // keeps the visible answer and the proposed assignments separately.
    var visibleText: String {
        guard host != nil, let proposal else { return text }
        return text.isEmpty ? proposal.summary : text + "\n\n" + proposal.summary
    }

    // Summaries are for display only. Keep user text literal, strip inline
    // markup from agent replies, never follow a link or change the payload.
    var preview: String { excerpt(lines: 1) }

    func excerpt(lines: Int) -> String {
        let count = min(5, max(1, lines))
        let prefix = text.prefix(192 * count)
        let plain = prefix.split(whereSeparator: \.isNewline).prefix(count).joined(separator: "\n")
        guard isAnswer, let formatted = try? AttributedString(
            markdown: plain, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) else { return plain }
        return String(formatted.characters)
    }

    init(topic: UUID?, text: String, author: GroupMember? = nil, replyTo: UUID? = nil,
         receipts: [GroupReceipt] = [], date: Date = Date()) {
        self.id = UUID()
        self.topic = topic
        self.date = date
        self.text = text
        self.author = author
        self.replyTo = replyTo
        self.receipts = receipts
        self.departure = nil
    }

    // One group-wide event, rendered in the current language. Never send
    // it as a message or retain a second copy of the session or its path.
    init(archived member: GroupMember, date: Date = Date()) {
        self.id = UUID()
        self.topic = nil
        self.date = date
        self.text = ""
        self.author = nil
        self.replyTo = nil
        self.receipts = []
        self.departure = Departure(memberID: member.id, alias: member.alias, motif: member.motif)
    }
}

struct GroupRoom: Identifiable, Equatable, Sendable {
    // Synthesized equality checks stored properties in declaration order.
    // A saved receipt changes the revision, so a row update can stop before
    // comparing the entire journal. Equal revisions still compare content.
    var revision = 0
    // Editors use the full journal revision. Reviews survive artwork-only writes.
    var workRevision = 0
    var profile: GroupProfile
    private(set) var messages: [GroupMessage] = []
    private var index: [UUID: Int] = [:]
    private var latest: [UUID?: Int] = [:]
    private var lastPlan: [UUID?: Int] = [:]
    private(set) var recall = GroupRecall()
    private var departedMotifs: [UUID: Int] = [:]
    var id: UUID { profile.id }
    init(_ profile: GroupProfile) { self.profile = profile }
    func message(_ id: UUID) -> GroupMessage? { index[id].map { messages[$0] } }
    func position(_ id: UUID) -> Int? { index[id] }

    func hostRequest(for answer: GroupMessage) -> String? {
        hostPosts(for: answer)?.map(\.text).joined(separator: "\n")
    }
    func hostPosts(for answer: GroupMessage) -> [GroupMessage]? {
        guard let host = answer.host, let last = answer.replyTo else { return nil }
        let previous = answer.precedingPosts ?? []
        guard previous.count < GroupHostTurn.batchLimit else { return nil }
        var boundary = -1
        var posts = [GroupMessage]()
        for id in previous + [last] {
            guard let offset = position(id), offset > boundary else { return nil }
            let post = messages[offset]
            guard post.topic == answer.topic, post.addressedHost == host.id, !post.isAnswer,
                  post.receipts.count == 1, post.receipts[0].memberID == host.id,
                  post.receipts[0].phase == .replied, previous.isEmpty || post.replyTo == nil else { return nil }
            posts.append(post)
            boundary = offset
        }
        return posts
    }
    func motif(for member: GroupMember) -> Int {
        profile.member(member.id)?.motif ?? departedMotifs[member.id] ?? member.motif
    }

    func timeline(topic: UUID?) -> [GroupMessage] {
        guard profile.contains(topic: topic) else { return [] }
        return profile.topics.isEmpty ? messages : messages.filter { $0.topic == topic || $0.departure != nil }
    }

    func deletingConversation(_ topic: UUID?) -> (room: GroupRoom, removed: [UUID]) {
        var next = GroupRoom(profile)
        next.revision = revision
        next.workRevision = workRevision
        next.profile.topics.removeAll { $0.id == topic }
        if topic == nil, !next.profile.topics.isEmpty {
            next.profile.mainHidden = true
        }
        if next.profile.topics.isEmpty { next.profile.mainHidden = nil }
        // joinedAfter is an offset into the shared journal, not a per-topic
        // count. Map each original boundary to the same surviving history.
        let boundaries = Dictionary(grouping: profile.members.indices, by: { profile.members[$0].joinedAfter })
        var removed: [UUID] = []
        for (offset, message) in messages.enumerated() {
            for member in boundaries[offset] ?? [] { next.profile.members[member].joinedAfter = next.messages.count }
            if message.topic == topic, message.departure == nil { removed.append(message.id) }
            else { next.append(message) }
        }
        for member in boundaries[messages.count] ?? [] { next.profile.members[member].joinedAfter = next.messages.count }
        return (next, removed)
    }
    /// For reading only. An earlier plan isn't a live proposal to act on.
    func lastPlanMessage(in topic: UUID?) -> GroupMessage? {
        lastPlan[topic].map { messages[$0] }
    }

    func latestProposal(in topic: UUID?) -> GroupMessage? {
        guard let offset = latest[topic], messages[offset].proposal != nil else { return nil }
        return messages[offset]
    }

    func latestPost(in topic: UUID?) -> UUID? {
        guard let offset = latest[topic] else { return nil }
        let previous = messages[offset]
        // A user may be quoting an older message. Their own ID starts the turn.
        return previous.isAnswer ? previous.replyTo : previous.id
    }

    // Replies arrive in completion order. Only the newest user turn in this
    // topic can supply a follow-up, even if it is still pending or failed.
    private func advancesTurn(_ message: GroupMessage) -> Bool {
        guard message.isAnswer, let parent = message.replyTo else { return true }
        return parent == latestPost(in: message.topic)
    }

    mutating func append(_ message: GroupMessage) {
        recall.record(message, at: messages.count, parent: message.replyTo.flatMap(self.message))
        if let departure = message.departure {
            departedMotifs[departure.memberID] = departure.motif
        } else if advancesTurn(message) {
            latest[message.topic] = messages.count
        }
        if message.departure == nil, message.proposal?.parts.isEmpty == false {
            lastPlan[message.topic] = messages.count
        }
        index[message.id] = messages.count
        messages.append(message)
    }

    mutating func setPhase(_ phase: GroupReceipt.Phase, request: UUID, messageID: UUID,
                           including context: [UUID] = [], quiet: Bool = false) -> GroupMessage? {
        guard let i = index[messageID],
              let j = messages[i].receipts.firstIndex(where: { $0.id == request }),
              messages[i].receipts[j].phase.inProgress else { return nil }
        messages[i].receipts[j].phase = phase
        messages[i].receipts[j].context.append(contentsOf: context)
        if quiet { messages[i].receipts[j].quiet = true }
        return messages[i]
    }

    func valid(in others: [GroupRoom], restoring: Bool = false) -> Bool {
        let members = profile.members
        if let host = profile.groupHost {
            guard profile.canAssignHost, host.valid, profile.member(host.id) == nil else { return false }
        }
        if profile.canAssignHost {
            guard let slot = profile.hostMotif, (0..<ScoreTheme.count).contains(slot),
                  !profile.occupiedMotifs().contains(slot) else { return false }
        } else if profile.hostMotif != nil { return false }
        if !restoring {
            // A pre-limit roster can shrink without replacing or losing people.
            if let previous = others.first(where: { $0.id == id })?.profile, previous.isFull {
                guard members.allSatisfy({ previous.member($0.id)?.sessionID == $0.sessionID }) else { return false }
            } else if members.count > GroupProfile.memberLimit { return false }
        }
        guard !profile.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              profile.title.count <= 80, members.count <= 24,
              profile.occupiedMotifs().count == min(ScoreTheme.count, members.count),
              Set(members.map(\.id)).count == members.count,
              Set(members.map(\.sessionID)).count == members.count,
              Set(members.map { GroupMember.key($0.alias) }).count == members.count,
              Set(profile.topics.map(\.id)).count == profile.topics.count,
              profile.topics.allSatisfy({ !$0.title.isEmpty && $0.title.count <= 80 }) else { return false }
        let excluded = Set(others.filter { $0.id != id }.flatMap { $0.profile.members.map(\.sessionID) })
        return members.allSatisfy { member in
            departedMotifs[member.id] == nil && GroupMember.valid(member.alias) && member.role.count <= 120 &&
            member.joinedAfter >= 0 && member.joinedAfter <= messages.count &&
            !excluded.contains(member.sessionID) &&
            member.directory.hasPrefix("/") && !member.directory.utf8.contains(0) &&
            (!profile.usesAnotherProject(member) || member.participation != .smart)
        }
    }

    // Only the latest public exchange can carry a conversation forward.
    // A local note, a failed next turn or a change of membership breaks continuity.
    func lastReply(topic: UUID?) -> GroupMessage? {
        guard let offset = latest[topic] else { return nil }
        if let host = messages[offset].host {
            guard profile.host(in: topic) == host,
                  let parent = messages[offset].replyTo.flatMap(message), parent.topic == topic,
                  parent.addressedHost == host.id, parent.receipts.count == 1,
                  parent.receipts[0].memberID == host.id, parent.receipts[0].phase == .replied else { return nil }
            return messages[offset]
        }
        guard let author = messages[offset].author,
              let member = profile.member(author.id), member.sessionID == author.sessionID,
              member.participation != .paused, offset >= member.joinedAfter, !profile.usesAnotherProject(member),
              let parent = messages[offset].replyTo.flatMap(message), parent.topic == topic,
              // The slowest reply to a roll call does not pick the next task's owner.
              !parent.isGroupCheckIn,
              parent.receipts.allSatisfy({ $0.phase == .replied }),
              parent.receipts.contains(where: { $0.memberID == member.id })
        else { return nil }
        return messages[offset]
    }

    func suggestedQuote(for id: UUID, topic: UUID?, draft: GroupDraft, language: String = "en") -> GroupMessage? {
        guard draft.quoting == nil, let last = lastReply(topic: topic), last.host == nil, last.id != draft.declinedQuote,
              let member = profile.member(id), last.author?.id != id, !profile.usesAnotherProject(member),
              let position = index[last.id], position >= member.joinedAfter,
              !last.text.isEmpty, last.text.utf8.count <= 5_800,
              draft.text.utf8.count < 4096, GroupRouter.suggestsQuote(draft.text),
              (try? GroupRouter.prompt(draft.trimmed, context: [last.visibleText], language: language)) != nil
        else { return nil }
        if let host = profile.host(in: topic) {
            guard let parent = last.replyTo.flatMap(message), parent.sharedWithHost == host.id,
                  parent.receipts.contains(where: { $0.memberID == id }) else { return nil }
        }
        return last
    }
}

extension Route {
    var isGroup: Bool {
        if case .groups = self { return true }
        return false
    }
}

struct GroupDraft: Equatable, Sendable {
    var text = ""
    var quoting: UUID?
    var declinedQuote: UUID?
    // Bind a typed or completed name to the roster seen by its author.
    // A later join/rejoin must not redirect an unfinished draft.
    var namedMembers: [String: UUID]?
    var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    // A dismissed quote can leave an invisible suppression marker. Only
    // protect text (including mentions) and an active quote.
    var isVacant: Bool { text.isEmpty && quoting == nil }

    // A short affirmative can open the same review as the button. It is
    // never consent to run tasks, and never consumes a quote or a named turn.
    var reviewsPlan: Bool {
        quoting == nil && GroupRouter.reviewsPlan(text)
    }

    func namesChanged(in profile: GroupProfile) -> Bool {
        guard let namedMembers else { return false }
        return namedMembers != Dictionary(uniqueKeysWithValues: profile.members.map { (GroupMember.key($0.alias), $0.id) })
    }

    func addressesAll(in profile: GroupProfile) -> Bool {
        GroupMentions.matches(in: text, aliases: profile.members.map(\.alias)).contains { $0.alias == "all" }
    }

    mutating func replaceText(_ value: String, members: [GroupMember]) {
        text = value
        if !text.contains("@") && !text.contains("＠") { namedMembers = nil }
        else if namedMembers == nil {
            namedMembers = Dictionary(uniqueKeysWithValues: members.map { (GroupMember.key($0.alias), $0.id) })
        }
    }

    mutating func mention(_ member: GroupMember, in profile: GroupProfile, completing: Bool) {
        let updated = GroupMentions.inserting(member.alias, in: text, aliases: profile.members.map(\.alias),
                                              completing: completing)
        guard updated != text else { return }
        replaceText(updated, members: profile.members)
    }
}

struct GroupDraftKey: Hashable {
    let group: UUID
    let topic: UUID?
}

/// A preview holds both the exact recipient identities and the exact text
/// to deliver. Nothing is looked up by display name at dispatch time.
struct GroupPlan: Identifiable, Sendable {
    struct Settings: Sendable {
        let options: ReplyOptions
        let modelTitle: String?
    }
    struct Target: Identifiable, Sendable {
        let options: ReplyOptions
        let modelTitle: String?
        let member: GroupMember
        let source: URL
        let prompt: String
        let receipt: GroupReceipt
        var id: UUID { receipt.id }
    }
    let groupID: UUID
    let revision: Int
    private let audience: GroupProfile
    private let previousPost: UUID?
    let generation: Int
    let message: GroupMessage
    let targets: [Target]
    let language: String
    let planning: [GroupMember]
    let sequence: GroupProposal?
    let host: GroupHost?
    let discussion: GroupRouter.Discussion?
    let goal: String
    var id: UUID { message.id }
    var localActivity: Bool {
        host != nil && message.replyTo == nil && !audience.discussionMembers.isEmpty &&
            GroupQuickReply.supports(message.text)
    }
    var parallelDiscussion: Bool {
        discussion == .round && (message.isGroupCheckIn || audience.host(in: message.topic) != nil ||
                                  audience.needsHost(in: message.topic))
    }

    // Receipt and reply writes may race a local send. Never re-resolve a
    // recipient, quote or model against a different roster or user message.
    func stillApplies(to room: GroupRoom, posting: Bool) -> Bool {
        if room.workRevision == revision { return true }
        return posting && audience.sameWork(as: room.profile)
            && previousPost == room.latestPost(in: message.topic)
            && message.replyTo.map { room.message($0)?.topic == message.topic && room.message($0) != nil } != false
    }

    // Use the same serialized quote and per-recipient instructions when deciding
    // whether Send is valid and when freezing the actual request.
    static func memberPrompt(_ text: String, for member: GroupMember, index: Int, count: Int,
                             planning: [GroupMember], discussion: GroupRouter.Discussion?,
                             quote: GroupMessage?, language: String) throws -> String {
        var request = text
        if !planning.isEmpty {
            request = try GroupArrangement.planningPrompt(request, roster: planning.map {
                GroupCandidate(id: $0.id.uuidString, alias: $0.alias, role: $0.role)
            }, language: language)
        } else if let discussion {
            request = try GroupConversation.prompt(request, for: member, mode: discussion, first: index == 0,
                                                   last: index == count - 1, language: language)
        } else if count > 1 {
            let lang = AppLanguage(rawValue: language) ?? .english
            let role = lang.text("You are @%@ in this group. Answer your part of the request. Other recipients get their own copy.", member.alias)
            request = role + "\n\n" + request
        }
        return try GroupRouter.prompt(request, context: quote.map { [$0.visibleText] } ?? [], language: language)
    }

    @MainActor init(room: GroupRoom, draft: GroupDraft, topic: UUID?, recipientIDs: [UUID],
                    language: String, store: AppStore, settings: [UUID: Settings] = [:],
                    planning: [GroupMember] = [], executing: GroupMessage? = nil,
                    discussion: GroupRouter.Discussion? = nil, host: GroupHost? = nil) throws {
        guard (!room.profile.members.isEmpty || host != nil), !draft.namesChanged(in: room.profile),
              room.profile.contains(topic: topic), !draft.trimmed.isEmpty, draft.text.utf8.count <= 64_000,
              !draft.text.utf8.contains(0), Set(recipientIDs).count == recipientIDs.count else { throw GroupIssue.invalid }
        let shared = draft.quoting.flatMap(room.message)
        guard draft.quoting == nil || (shared != nil && shared?.topic == topic && shared?.departure == nil)
        else { throw GroupIssue.invalid }
        let proposal = executing?.proposal
        if let host {
            guard host == room.profile.host(in: topic), host.valid, recipientIDs.isEmpty,
                  discussion == nil, planning.isEmpty, executing == nil, settings.isEmpty,
                  GroupRouter.hostRoute(draft.text, candidates: []) == .ask else { throw GroupIssue.invalid }
            guard GroupHostTurn.accepts(draft.trimmed, quoting: shared, in: room.profile, language: language) else {
                throw GroupIssue.context
            }
        }
        if let discussion {
            // @All is an explicit discussion, even with a quote or when
            // unaddressed messages are off. Its audience must be exact.
            let all = draft.addressesAll(in: room.profile)
            guard all ? (discussion == .round && Set(recipientIDs) == Set(room.profile.discussionMembers.map(\.id)))
                      : (room.profile.smart && draft.quoting == nil),
                  planning.isEmpty, executing == nil, !recipientIDs.isEmpty,
                  recipientIDs.allSatisfy({ id in
                      guard let member = room.profile.member(id) else { return false }
                      return member.participation == .smart && !room.profile.usesAnotherProject(member)
                  }) else { throw GroupIssue.invalid }
        }
        var goal = draft.trimmed
        if let executing {
            guard let proposal, planning.isEmpty, shared == nil, room.lastReply(topic: topic)?.id == executing.id,
                  !proposal.hasExplicitOrder || executing.host != nil,
                  room.message(executing.id) == executing, proposal.parts.map(\.memberID) == recipientIDs,
                  ((executing.host == nil ? 2 : 1)...4).contains(recipientIDs.count), proposal.matches(room.profile),
                  let parent = executing.replyTo.flatMap(room.message), parent.text == draft.trimmed,
                  parent.topic == topic else { throw GroupIssue.stale }
            if executing.host != nil {
                // Only the visible, approved brief goes to members. Neither
                // adjacent posts nor quoted conversation history are consent.
                guard room.hostRequest(for: executing) != nil else { throw GroupIssue.stale }
                goal = proposal.summary
            } else if let quote = parent.replyTo.flatMap(room.message) {
                guard quote.topic == topic else { throw GroupIssue.stale }
                goal = try GroupRouter.prompt(goal, context: [quote.visibleText], language: language)
            }
        } else if !planning.isEmpty {
            guard recipientIDs == [planning[0].id], planning.count >= 2, Set(planning.map(\.id)).count == planning.count,
                  planning.allSatisfy({ room.profile.member($0.id)?.sameAssignment(as: $0) == true &&
                      !room.profile.usesAnotherProject($0) && $0.participation == .smart }) else { throw GroupIssue.invalid }
        }
        let targets = try recipientIDs.enumerated().map { index, id -> Target in
            guard let member = room.profile.member(id), member.participation != .paused,
                  let session = store.groupCandidate(member.sessionID), member.matches(session) else { throw GroupIssue.stale }
            let context = shared.map { [$0] } ?? []
            let prompt: String
            if let proposal {
                let approved = try proposal.prompt(goal, at: index, previous: nil, language: language)
                prompt = try GroupRouter.prompt(approved, context: context.map(\.visibleText), language: language)
            } else {
                prompt = try Self.memberPrompt(draft.trimmed, for: member, index: index, count: recipientIDs.count,
                                               planning: planning, discussion: discussion, quote: shared, language: language)
            }
            let receipt = GroupReceipt(id: UUID(), memberID: id, alias: member.alias,
                                       context: context.map(\.id), phase: .queued)
            return Target(options: settings[id]?.options ?? .init(), modelTitle: settings[id]?.modelTitle,
                          member: member, source: session.sourceFile, prompt: prompt, receipt: receipt)
        }
        self.revision = room.workRevision
        self.audience = room.profile
        self.previousPost = room.latestPost(in: topic)
        self.generation = store.sourceGeneration
        self.groupID = room.id
        self.targets = targets
        self.language = language
        self.planning = planning
        self.sequence = proposal
        self.host = host
        self.discussion = discussion
        self.goal = goal
        let text = proposal == nil ? draft.trimmed : (AppLanguage(rawValue: language) ?? .english).text("Start work")
        var post = GroupMessage(topic: topic, text: text, replyTo: executing?.id ?? draft.quoting,
                                receipts: targets.map(\.receipt))
        if let host {
            let lang = AppLanguage(rawValue: language) ?? .english
            post.addressedHost = host.id
            post.receipts = [GroupReceipt(id: UUID(), memberID: host.id, alias: lang.text("Group host"),
                                          context: shared.map { [$0.id] } ?? [], phase: .queued)]
        } else if let reader = room.profile.host(in: topic), shared == nil,
                  (discussion == .round && draft.addressesAll(in: room.profile)) || executing?.host == reader {
            post.sharedWithHost = reader.id
        }
        self.message = post
    }
}

enum GroupIssue: String, LocalizedError {
    case invalid = "Check the group name, members and message."
    case roster = "Choose at least two available members from the same project."
    case stale = "The group changed. Check the recipients again."
    case storage = "Couldn’t save this group. Check storage and reload."
    case inUse = "Groups are open in another copy of Concertino. Close it and reload."
    case missing = "This session is no longer available in its original project."
    case occupied = "This session is already in a group."
    case busy = "Wait for the current group reply before sending."
    case unavailable = "A selected session is busy or unavailable."
    case quota = "The selected client has no quota left."
    case workSize = "The plan or handoff is too long. Use a shorter brief or split the work."
    case context = "The quote is too long. Shorten it and try again."
    var errorDescription: String? { rawValue }
}
