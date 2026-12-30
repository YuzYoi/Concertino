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
        parts.enumerated().map { "\($0.offset + 1). @\($0.element.alias)　\($0.element.task)" }.joined(separator: "\n")
    }

    func matches(_ profile: GroupProfile) -> Bool {
        parts.allSatisfy { part in
            guard let member = profile.member(part.memberID) else { return false }
            return member.participation == .smart && !profile.usesAnotherProject(member)
                && member.alias == part.alias && member.role == part.role
        }
    }

    func prompt(_ goal: String, at index: Int, previous: String?, language: String) throws -> String {
        try GroupArrangement.workPrompt(goal, step: .init(member: index, task: parts[index].task),
                                       number: index + 1, total: parts.count, previous: previous, language: language)
    }
}

extension GroupPlan {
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
