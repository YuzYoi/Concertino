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
    let agent: Agent
    let joinedAfter: Int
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
        self.alias = alias
        self.role = role
        self.motif = motif
        self.participation = participation
        self.joinedAfter = joinedAfter
    }

    func matches(_ session: Session) -> Bool {
        session.id == sessionID && session.agent == agent && projectID == session.projectID &&
        codexProjectID == session.codexProjectID && session.supportsOriginalDesktop(in: directory)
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

    static func valid(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 32 && name.utf8.count <= 200 &&
        !["all", "所有人", "全员", "全員", "みんな", "everyone"].contains(key(name)) &&
        name.trimmingCharacters(in: .whitespacesAndNewlines) == name &&
        name.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || "_- ".unicodeScalars.contains($0) }
    }

    static func suggested(_ title: String, agent: Agent, excluding aliases: [String]) -> String {
        let allowed = title.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? String($0) : " " }.joined()
        let name = allowed.split(separator: " ").joined(separator: " ")
        // Leave room for "-24" when every member suggested the same name.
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
    init(_ title: String) { id = UUID(); self.title = title }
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
    init(title: String, motif: Int) {
        self.id = UUID()
        self.title = title
        self.motif = motif
    }
    func member(_ id: UUID) -> GroupMember? { members.first { $0.id == id } }
    func contains(topic: UUID?) -> Bool { topic == nil || topics.contains { $0.id == topic } }

    func sameWork(as other: GroupProfile) -> Bool {
        var copy = self
        copy.motif = other.motif
        copy.members = other.members
        return copy == other && members.elementsEqual(other.members) { $0.sameAssignment(as: $1) }
    }

    mutating func set(_ member: GroupMember) {
        if let index = members.firstIndex(where: { $0.id == member.id }) {
            members[index] = member
        } else {
            if directory == nil { directory = member.directory }
            if directory == member.directory, let key = member.projectKey, projectKeys[member.agent.rawValue] == nil {
                projectKeys[member.agent.rawValue] = key
            }
            members.append(member)
        }
    }

    func usesAnotherProject(_ member: GroupMember) -> Bool {
        guard let directory else { return false }
        guard directory == member.directory else { return true }
        guard let key = projectKeys[member.agent.rawValue] else { return false }
        return key != member.projectKey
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
    let context: [UUID]
    var phase: Phase
}

struct GroupMessage: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let topic: UUID?
    let date: Date
    let text: String
    let author: GroupMember?
    let replyTo: UUID?
    var receipts: [GroupReceipt]
    var proposal: GroupProposal?
    var isNote: Bool { author == nil && receipts.isEmpty }

    // Summaries are for display only. Keep user text literal, strip inline
    // markup from agent replies, never follow a link or change the payload.
    var preview: String { excerpt(lines: 1) }

    func excerpt(lines: Int) -> String {
        let count = min(5, max(1, lines))
        let prefix = text.prefix(192 * count)
        let plain = prefix.split(whereSeparator: \.isNewline).prefix(count).joined(separator: "\n")
        guard author != nil, let formatted = try? AttributedString(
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
    }
}

struct GroupRoom: Identifiable, Equatable, Sendable {
    var profile: GroupProfile
    private(set) var messages: [GroupMessage] = []
    private var index: [UUID: Int] = [:]
    private var latest: [UUID?: Int] = [:]
    var revision = 0
    // Editors use the full journal revision. Reviews survive artwork-only writes.
    var workRevision = 0
    var id: UUID { profile.id }
    init(_ profile: GroupProfile) { self.profile = profile }
    func message(_ id: UUID) -> GroupMessage? { index[id].map { messages[$0] } }
    func position(_ id: UUID) -> Int? { index[id] }
    func latestProposal(in topic: UUID?) -> GroupMessage? {
        guard let offset = latest[topic], messages[offset].proposal != nil else { return nil }
        return messages[offset]
    }

    mutating func append(_ message: GroupMessage) {
        latest[message.topic] = messages.count
        index[message.id] = messages.count
        messages.append(message)
    }

    mutating func setPhase(_ phase: GroupReceipt.Phase, request: UUID, messageID: UUID) -> GroupMessage? {
        guard let i = index[messageID],
              let j = messages[i].receipts.firstIndex(where: { $0.id == request }),
              messages[i].receipts[j].phase.inProgress else { return nil }
        messages[i].receipts[j].phase = phase
        return messages[i]
    }

    func valid(in others: [GroupRoom]) -> Bool {
        let members = profile.members
        guard !profile.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              profile.title.count <= 80, members.count <= 24,
              Set(members.map(\.id)).count == members.count,
              Set(members.map(\.sessionID)).count == members.count,
              Set(members.map { GroupMember.key($0.alias) }).count == members.count,
              Set(profile.topics.map(\.id)).count == profile.topics.count,
              profile.topics.allSatisfy({ !$0.title.isEmpty && $0.title.count <= 80 }) else { return false }
        let excluded = Set(others.filter { $0.id != id }.flatMap { $0.profile.members.map(\.sessionID) })
        return members.allSatisfy { member in
            GroupMember.valid(member.alias) && member.role.count <= 120 &&
            member.joinedAfter >= 0 && member.joinedAfter <= messages.count &&
            !excluded.contains(member.sessionID) &&
            member.directory.hasPrefix("/") && !member.directory.utf8.contains(0) &&
            (!profile.usesAnotherProject(member) || member.participation != .smart)
        }
    }

    // Only the latest public exchange can carry a conversation forward.
    // A local note, a failed next turn or a change of membership breaks continuity.
    func lastReply(topic: UUID?) -> GroupMessage? {
        guard let offset = latest[topic], let author = messages[offset].author,
              let member = profile.member(author.id), member.sessionID == author.sessionID,
              member.participation != .paused, offset >= member.joinedAfter, !profile.usesAnotherProject(member),
              let parent = messages[offset].replyTo.flatMap(message), parent.topic == topic,
              parent.receipts.allSatisfy({ $0.phase == .replied }),
              parent.receipts.contains(where: { $0.memberID == member.id })
        else { return nil }
        return messages[offset]
    }

    func suggestedQuote(for id: UUID, topic: UUID?, draft: GroupDraft) -> GroupMessage? {
        guard draft.quoting == nil, let last = lastReply(topic: topic), last.id != draft.declinedQuote,
              let member = profile.member(id), last.author?.id != id, !profile.usesAnotherProject(member),
              let position = index[last.id], position >= member.joinedAfter,
              !last.text.isEmpty, last.text.utf8.count <= 5_800,
              draft.text.utf8.count < 4096, GroupRouter.suggestsQuote(draft.text)
        else { return nil }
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
    enum Address: Equatable, Sendable { case smart, arrange, note, member(UUID) }
    var text = ""
    var address: Address = .smart
    var quoting: UUID?
    var declinedQuote: UUID?
    // Bind a typed or completed name to the roster seen by its author.
    // A later join/rejoin must not redirect an unfinished draft.
    var namedMembers: [String: UUID]?
    var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    // A dismissed quote can leave an invisible suppression marker. Only
    // protect text, an active quote or an explicit choice of recipient.
    var isVacant: Bool { text.isEmpty && quoting == nil && address == .smart }

    // A short affirmative can open the same review as the button. It is
    // never consent to run tasks, and never consumes a quote or a named turn.
    var reviewsPlan: Bool {
        address == .smart && quoting == nil && GroupRouter.reviewsPlan(text)
    }

    func namesChanged(in profile: GroupProfile) -> Bool {
        guard let namedMembers else { return false }
        return namedMembers != Dictionary(uniqueKeysWithValues: profile.members.map { (GroupMember.key($0.alias), $0.id) })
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
        address = .smart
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
    let generation: Int
    let message: GroupMessage
    let targets: [Target]
    let language: String
    let planning: [GroupMember]
    let sequence: GroupProposal?
    let goal: String
    var id: UUID { message.id }

    @MainActor init(room: GroupRoom, draft: GroupDraft, topic: UUID?, recipientIDs: [UUID],
                    language: String, store: AppStore, settings: [UUID: Settings] = [:],
                    planning: [GroupMember] = [], executing: GroupMessage? = nil) throws {
        guard room.profile.contains(topic: topic), !draft.trimmed.isEmpty, draft.text.utf8.count <= 64_000,
              !draft.text.utf8.contains(0), Set(recipientIDs).count == recipientIDs.count else { throw GroupIssue.invalid }
        let shared = draft.quoting.flatMap(room.message)
        guard draft.quoting == nil || (shared != nil && shared?.topic == topic) else { throw GroupIssue.invalid }
        let proposal = executing?.proposal
        var goal = draft.trimmed
        if let executing {
            guard let proposal, planning.isEmpty, shared == nil, room.lastReply(topic: topic)?.id == executing.id,
                  room.message(executing.id) == executing, proposal.parts.map(\.memberID) == recipientIDs,
                  (2...4).contains(recipientIDs.count), proposal.matches(room.profile),
                  let parent = executing.replyTo.flatMap(room.message), parent.text == draft.trimmed,
                  parent.topic == topic else { throw GroupIssue.stale }
            if let quote = parent.replyTo.flatMap(room.message) {
                guard quote.topic == topic else { throw GroupIssue.stale }
                goal = try GroupRouter.prompt(goal, context: [quote.text], language: language)
            }
        } else if !planning.isEmpty {
            guard recipientIDs == [planning[0].id], planning.count >= 2, Set(planning.map(\.id)).count == planning.count,
                  planning.allSatisfy({ room.profile.member($0.id)?.sameAssignment(as: $0) == true &&
                      !room.profile.usesAnotherProject($0) && $0.participation == .smart }) else { throw GroupIssue.invalid }
        }
        let targets = try recipientIDs.enumerated().map { index, id -> Target in
            guard let member = room.profile.member(id), member.participation != .paused,
                  let session = store.sessionsByID[member.sessionID], member.matches(session) else { throw GroupIssue.stale }
            let context = shared.map { [$0] } ?? []
            // A native conversation can't infer its name from the group UI.
            // Only disclose this recipient's alias, never the rest of the roster.
            var request = draft.trimmed
            if !planning.isEmpty {
                request = try GroupArrangement.planningPrompt(request, roster: planning.map {
                    GroupCandidate(id: $0.id.uuidString, alias: $0.alias, role: $0.role)
                }, language: language)
            } else if let proposal {
                request = try proposal.prompt(goal, at: index, previous: nil, language: language)
            } else if recipientIDs.count > 1 {
                let lang = AppLanguage(rawValue: language) ?? .english
                let role = lang.text("You are @%@ in this group. Answer your part of the request. Other recipients get their own copy.", member.alias)
                request = role + "\n\n" + request
            }
            let prompt = try GroupRouter.prompt(request, context: context.map(\.text), language: language)
            let receipt = GroupReceipt(id: UUID(), memberID: id, alias: member.alias,
                                       context: context.map(\.id), phase: .queued)
            return Target(options: settings[id]?.options ?? .init(), modelTitle: settings[id]?.modelTitle,
                          member: member, source: session.sourceFile, prompt: prompt, receipt: receipt)
        }
        self.revision = room.workRevision
        self.generation = store.sourceGeneration
        self.groupID = room.id
        self.targets = targets
        self.language = language
        self.planning = planning
        self.sequence = proposal
        self.goal = goal
        let text = proposal == nil ? draft.trimmed : (AppLanguage(rawValue: language) ?? .english).text("Start work")
        self.message = GroupMessage(topic: topic, text: text, replyTo: executing?.id ?? draft.quoting,
                                    receipts: targets.map(\.receipt))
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
