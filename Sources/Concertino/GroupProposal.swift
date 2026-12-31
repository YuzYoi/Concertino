import ConcertinoCore
import Foundation

/// A planner can name only a slot in the roster shown at confirmation.
/// Store the resolved identities with this answer, never execute model JSON.
struct GroupProposal: Codable, Equatable, Sendable {
    struct Part: Codable, Equatable, Sendable {
        let memberID: UUID
        let alias: String
        let role: String
        let task: String
        /// One-based positions in this proposal. Omitted in older serial plans.
        var after: [Int]? = nil
    }

    let parts: [Part]

    init(parts: [Part]) { self.parts = parts }

    init?(answer: String, roster: [GroupMember]) {
        guard let steps = GroupArrangement.steps(in: answer, memberCount: roster.count) else { return nil }
        parts = steps.map { step in
            let member = roster[step.member]
            return Part(memberID: member.id, alias: member.alias, role: member.role, task: step.task)
        }
    }

    var summary: String {
        // Copies, quotes and approvals share this language-independent text.
        // Refer to the numbered lines once instead of repeating long names.
        let explicit = hasExplicitOrder
        return parts.enumerated().map { index, part in
            let row = "\(index + 1). @\(part.alias)　\(part.task)"
            let sources = explicit ? prerequisites(for: index) : []
            guard !sources.isEmpty else { return row }
            return row + "  ← " + sources.map { "#\($0 + 1)" }.joined(separator: ", ")
        }.joined(separator: "\n")
    }

    private var validOrder: Bool {
        GroupArrangement.validOrder(parts.map(\.after)) && Set(parts.map(\.memberID)).count == parts.count
    }

    var hasExplicitOrder: Bool { validOrder && parts.first?.after != nil }

    var startsTogether: Bool {
        hasExplicitOrder && parts.count > 1 && parts.allSatisfy { $0.after?.isEmpty == true }
    }

    func taskText(_ part: Part, in language: AppLanguage) -> String {
        guard hasExplicitOrder, let index = parts.firstIndex(of: part) else { return part.task }
        let sources = prerequisites(for: index)
        guard !sources.isEmpty else { return part.task }
        let names = sources.map { "@" + parts[$0].alias }.formatted(.list(type: .and).locale(language.locale))
        return language.text("GroupPlan.after", names, part.task)
    }

    /// The scheduler and its result dictionary use zero-based indices.
    func prerequisites(for index: Int) -> [Int] {
        guard validOrder, parts.indices.contains(index) else { return [] }
        if let sources = parts[index].after { return sources.sorted().map { $0 - 1 } }
        return index == 0 ? [] : [index - 1]
    }

    func matches(_ profile: GroupProfile) -> Bool {
        validOrder && parts.allSatisfy { part in
            guard let member = profile.member(part.memberID) else { return false }
            return member.participation == .smart && !profile.usesAnotherProject(member)
                && member.alias == part.alias && member.role == part.role
        }
    }

    private func step(at index: Int) throws -> GroupArrangement.Step {
        guard validOrder, parts.indices.contains(index) else { throw GroupRouter.PromptError.invalidMessage }
        return .init(member: index, task: parts[index].task, after: parts[index].after)
    }

    func prompt(_ goal: String, at index: Int, previous: String?, language: String) throws -> String {
        try GroupArrangement.workPrompt(goal, step: step(at: index),
                                       number: index + 1, total: parts.count, previous: previous, language: language)
    }

    func prompt(_ goal: String, at index: Int, inputs: [Int: String], language: String) throws -> String {
        try GroupArrangement.workPrompt(goal, step: step(at: index),
                                       number: index + 1, total: parts.count, inputs: inputs, language: language)
    }
}

extension GroupPlan {
    // This only consults the current in-memory state. submit rechecks the
    // same plan at the write boundary after any asynchronous quota checks.
    @MainActor func canStart(in shelf: GroupShelf, store: AppStore) -> Bool {
        guard let sequence, let proposal = shelf.room(groupID)?.latestProposal(in: message.topic),
              proposal.id == message.replyTo, proposal.proposal == sequence else { return false }
        return (try? shelf.validate(self, store: store)) != nil
    }

    // Read only on explicit per-turn directives. A catalog is never needed
    // for plain text. Do not reuse a catalog across accounts or sessions.
    @MainActor static func prepare(room: GroupRoom, draft: GroupDraft, choice: GroupChoice,
                                   topic: UUID?, language: String, store: AppStore,
                                   suggestQuote: Bool = true) async throws -> GroupPlan {
        // A conversational acknowledgement only locates the visible proposal.
        // Only its explicit action can prepare work for dispatch.
        guard choice.kind != .review else { throw GroupIssue.invalid }
        if choice.kind == .arrange && choice.roster.count < 2 { throw GroupIssue.roster }
        let generation = store.sourceGeneration
        var settings: [UUID: Settings] = [:]
        if !choice.ids.isEmpty, let direction = await GroupDirection.read(draft.text) {
            for id in choice.ids {
                guard let member = room.profile.member(id),
                      let session = store.groupCandidate(member.sessionID), member.matches(session) else { throw GroupIssue.stale }
                settings[id] = try await Task.detached(priority: .userInitiated) {
                    let catalog = try ReplyCatalog.read(for: session, project: member.directory)
                    let hint = session.isAntigravityDesktop && catalog.currentModel == nil
                        ? session.lastAntigravityReplySettings()?.model : nil
                    let options = try direction.resolve(in: catalog, agent: session.agent, currentModel: hint)
                    let model = options.model ?? catalog.currentModel
                    let title = catalog.models.first(where: { $0.id == model })?.title
                    return Settings(options: options, modelTitle: title)
                }.value
                try Task.checkCancellation()
                guard generation == store.sourceGeneration, store.groupCandidate(member.sessionID)?.sourceFile == session.sourceFile
                else { throw GroupIssue.stale }
            }
        }
        var payload = draft
        if suggestQuote, choice.discussion == nil, choice.kind != .arrange, choice.ids.count == 1, let id = choice.ids.first,
           let suggestion = room.suggestedQuote(for: id, topic: topic, draft: draft, language: language) {
            payload.quoting = suggestion.id
        }
        let host = choice.kind == .host ? room.profile.host(in: topic) : nil
        guard choice.kind != .host || host != nil else { throw GroupIssue.stale }
        return try GroupPlan(room: room, draft: payload, topic: topic, recipientIDs: choice.ids, language: language,
                             store: store, settings: settings, planning: choice.roster, discussion: choice.discussion, host: host)
    }

    @MainActor static func execution(for response: GroupMessage, in room: GroupRoom, language: String,
                                     store: AppStore) throws -> GroupPlan {
        guard let proposal = response.proposal, let question = response.replyTo.flatMap(room.message) else {
            throw GroupIssue.stale
        }
        return try GroupPlan(room: room, draft: GroupDraft(text: question.text), topic: response.topic,
                             recipientIDs: proposal.parts.map(\.memberID), language: language, store: store,
                             executing: response)
    }

    func response(_ text: String, from member: GroupMember) -> GroupMessage {
        if planning.isEmpty { return GroupMessage(topic: message.topic, text: text, author: member, replyTo: id) }
        let proposal = GroupProposal(answer: text, roster: planning)
        let lang = AppLanguage(rawValue: language) ?? .english
        var reply = GroupMessage(topic: message.topic, text: proposal?.summary ?? lang.text("No valid plan was returned. No work was assigned."),
                                 author: member, replyTo: id)
        reply.proposal = proposal
        return reply
    }
}
