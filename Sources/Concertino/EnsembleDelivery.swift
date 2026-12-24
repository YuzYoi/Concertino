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

    var catalog: @Sendable (Session, String) async throws -> ReplyCatalog = { source, path in
        try await Task.detached(priority: .userInitiated) {
            try ReplyCatalog.read(for: source, project: path)
        }.value
    }

    var options: @Sendable (Session, String, EnsembleRules.Effort) async throws -> ReplyOptions = { source, path, effort in
        guard effort != .inherited else { return ReplyOptions() }
        if source.agent == .codex && effort == .high { return ReplyOptions(effort: "high") }
        let catalog = try await Task.detached(priority: .userInitiated) {
            try ReplyCatalog.read(for: source, project: path)
        }.value
        return try select(from: catalog, agent: source.agent, effort: effort)
    }

    static func select(from catalog: ReplyCatalog, agent: Agent, effort: EnsembleRules.Effort) throws -> ReplyOptions {
        guard effort != .inherited else { return .init() }
        // Antigravity requires a concrete model with an effort override. Never
        // select a Claude pool using an estimate derived from Gemini usage.
        let levels = effort == .high ? ["high"] : ["max", "xhigh", "high"]
        for level in levels {
            if agent == .codex {
                if let model = catalog.models.first(where: { $0.id == catalog.currentModel }),
                   model.efforts.contains(level) { return ReplyOptions(effort: level) }
            } else if let model = catalog.models.first(where: {
                $0.id.lowercased().contains("gemini") && $0.efforts.contains(level)
            }) {
                return ReplyOptions(model: model.id, effort: level)
            }
        }
        throw EnsembleIssue("This model doesn’t support that effort. Choose the client default.")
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
            let catalog = try await delivery.catalog(source, project.path)
            options = try model.options(in: catalog)
        } else {
            // Without an explicit override, retain a resumed Desktop variant.
            let preserveModel = resume?.isAntigravityDesktop == true
            options = try await delivery.options(source, project.path,
                                                role.usesDesignEffort && !preserveModel ? (efforts[agent] ?? .inherited) : .inherited)
        }
        return try ConversationTurn(source: source, project: project.path,
                                    destination: resume == nil ? .newInProject : .original,
                                    prompt: prompt, options: options)
    }
}
