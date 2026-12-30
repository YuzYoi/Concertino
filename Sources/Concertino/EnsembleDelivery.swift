import ConcertinoCore
import Foundation

struct EnsembleIssue: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

/// One turn has one immutable request ID, including during receipt sync.
/// Stopping cancels polling and future steps, not a client's running turn.
struct EnsembleDelivery: Sendable {
    struct Reply: Sendable {
        let session: Session
        let text: String
    }

    var catalog: @Sendable (Session, String, Bool) async throws -> ReplyCatalog = { source, path, newConversation in
        try await Task.detached(priority: .userInitiated) {
            try ReplyCatalog.read(for: source, project: path, newConversation: newConversation)
        }.value
    }

    private static func automaticModels(_ catalog: ReplyCatalog, agent: Agent, resuming session: Session?) -> [ReplyCatalog.Model] {
        switch agent {
        case .codex:
            // thread/read can omit the model. Only the resumed conversation's
            // own recorded ID can fill this gap, never the project's reference.
            let active = catalog.currentModel ?? session?.recordedReply.model
            return catalog.models.filter { $0.id == active }
        case .antigravity:
            // The automatic quota estimate covers Gemini only.
            return catalog.models.filter { AntigravityModelFamily.resolve($0.id, title: $0.title) == .gemini }
        }
    }

    static func automaticEfforts(from catalog: ReplyCatalog, agent: Agent, resuming session: Session? = nil) -> [String] {
        var seen = Set<String>()
        return automaticModels(catalog, agent: agent, resuming: session).flatMap(\.efforts).filter { seen.insert($0).inserted }
    }

    static func select(from catalog: ReplyCatalog, agent: Agent, effort: EnsembleRules.Effort,
                       resuming session: Session? = nil) throws -> ReplyOptions {
        guard effort != .inherited else { return .init() }
        let models = automaticModels(catalog, agent: agent, resuming: session)
        guard let level = effort.resolve(in: models.flatMap(\.efforts)),
              let model = models.first(where: { $0.efforts.contains(level) }) else {
            throw EnsembleIssue("This model doesn’t support that effort. Choose the client default.")
        }
        // Codex inherits its model. Antigravity requires a concrete pair.
        return ReplyOptions(model: agent == .antigravity ? model.id : nil, effort: level)
    }

    var deliver: @Sendable (ConversationTurn, EnsembleCodexSession) async throws -> Reply = { turn, session in
        let start = ContinuousClock.now
        while start.duration(to: .now) < .seconds(1800) {
            try Task.checkCancellation()
            let receipt = try await Task.detached(priority: .userInitiated) {
                try turn.poll(waitSeconds: 3, codexSession: session)
            }.value
            try Task.checkCancellation()
            switch receipt.status {
            case "running", "syncing":
                try await Task.sleep(for: .seconds(1))
            case "completed":
                let answer = try await Task.detached(priority: .userInitiated) {
                    try turn.confirmedReply(receipt)
                }.value
                return Reply(session: answer.session, text: answer.text)
            case "ended_without_reply":
                throw EnsembleIssue("Ended without a reply")
            default:
                throw EnsembleIssue("Delivery unconfirmed")
            }
        }
        throw EnsembleIssue("Delivery unconfirmed")
    }
}

/// Capture the chosen directory and conversations for this run. Only a
/// confirmed lack of quota can move an unsent step to the other client.
struct EnsembleRequest: Sendable {
    let project: EnsembleProject
    let designer: Session?
    let assignments: [EnsembleRole: Agent]
    let relayed: Set<EnsembleRole>
    let efforts: [Agent: EnsembleRules.Effort]
    let models: [Agent: EnsembleRules.ModelSetting]
    let goal: String
    let confirm: Bool

    init(project: EnsembleProject, designer: Session?, rules: EnsembleRules,
         budgets: [Agent: EnsembleBudget], goal: String, confirm: Bool) throws {
        let prompt = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, prompt.utf8.count <= 48_000, !prompt.utf8.contains(0) else {
            throw EnsembleIssue("Enter a request of up to 48 KB.")
        }
        guard project.ready, designer.map({ project.conversations(for: $0.agent).contains($0) }) != false else {
            throw EnsembleIssue("The calling project or session link has changed.")
        }
        self.project = project
        self.designer = designer
        let preferred = rules.assignments(budgets, designer: designer?.agent, transferIfEmpty: false)
        let actual = rules.assignments(budgets, designer: designer?.agent)
        assignments = actual
        relayed = Set(EnsembleRole.allCases.filter { preferred[$0] != actual[$0] })
        efforts = Dictionary(uniqueKeysWithValues: Agent.allCases.map { ($0, rules.defaultEffort(for: $0)) })
        models = rules.models ?? [:]
        self.goal = prompt
        self.confirm = confirm
    }

    func turn(_ role: EnsembleRole, agent: Agent, prompt: String, resume: Session? = nil,
              via delivery: EnsembleDelivery) async throws -> ConversationTurn {
        guard let source = resume ?? project.reference(for: agent), source.agent == agent,
              source.canLink, source.roots.contains(project.path), source.replyDirectory(in: project.path) == project.path else {
            throw EnsembleIssue("The calling project or session link has changed.")
        }
        let options: ReplyOptions
        if let model = models[agent] {
            // Recheck the actual client, even if the picker was opened earlier.
            let catalog = try await delivery.catalog(source, project.path, resume == nil)
            options = try model.options(in: catalog)
        } else if role.usesDesignEffort, resume?.isAntigravityDesktop != true,
                  let effort = efforts[agent], effort != .inherited {
            let catalog = try await delivery.catalog(source, project.path, resume == nil)
            options = try EnsembleDelivery.select(from: catalog, agent: agent, effort: effort, resuming: resume)
        } else {
            // Without an explicit override, retain a resumed Desktop variant.
            options = .init()
        }
        return try ConversationTurn(source: source, project: project.path,
                                    destination: resume == nil ? .newInProject : .original,
                                    prompt: prompt, options: options)
    }
}
