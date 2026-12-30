import Combine
import ConcertinoCore
import Foundation

/// The app owns the current run. Switching pages doesn't restart a send. Only
/// terminal results become history. Drafts and approvals are never replayed.
@MainActor final class EnsembleStore: ObservableObject {
    enum Phase: Equatable {
        case idle, designing, confirming, working, summarizing, done, stopped, failed(String)
        case notSent(CodexWorkflow.ReplyBlock)
        var running: Bool { self == .designing || self == .working || self == .summarizing }
        var locked: Bool { running || self == .confirming }
    }

    struct Run {
        let id = UUID()
        let started = Date()
        let request: EnsembleRequest
        let codexSession = EnsembleCodexSession()
        var assignments: [EnsembleRole: Agent]
        var sessions: [Agent: Session] = [:]
        var planningAgent: Agent?
        var plan: EnsemblePlan?
        var active: Set<EnsembleRole> = []
        var results: [EnsembleRole: String] = [:]
        var final = ""
        var relayed: Set<EnsembleRole> = []

        init(_ request: EnsembleRequest) {
            self.request = request
            assignments = request.assignments
            relayed = request.relayed
            if let original = request.designer { sessions[original.agent] = original }
        }
    }

    typealias Budgets = [Agent: EnsembleBudget]
    struct Access {
        var refresh: @MainActor () async throws -> Void
        var validate: @MainActor (_ project: EnsembleProject, _ session: Session?) throws -> Budgets
        var received: @MainActor () -> Void
    }

    nonisolated static let rulesKey = "ensemble.rules.v1"
    private let defaults: UserDefaults
    private let delivery: EnsembleDelivery
    private var job: Task<Void, Never>?
    private var access: Access?
    var recheckConfirmation: (() -> Bool)?
    @Published var rules: EnsembleRules {
        didSet {
            if let data = try? JSONEncoder().encode(rules) { defaults.set(data, forKey: Self.rulesKey) }
        }
    }
    let historyRoot: URL?
    @Published private(set) var historyRevision = 0
    @Published private(set) var historyIssue = false
    @Published private(set) var phase = Phase.idle {
        didSet {
            if oldValue.locked && !phase.locked { run?.codexSession.finish() }
            if phase != oldValue { saveRecord() }
        }
    }
    @Published private(set) var run: Run?
    @Published private(set) var quitting = false
    private struct DesignerSession {
        let source: Session
        let needsReview: Bool
    }
    private struct ProjectDraft {
        let text: String
        let designer: Agent?
        let session: DesignerSession?
        let needsReview: Bool
    }
    private var drafts: [String: ProjectDraft] = [:]
    private(set) var draftNeedsReview = false
    @Published var draft = "" {
        didSet {
            // Edits and failed sends retain a handoff's provenance until the draft is cleared.
            if draft.isEmpty { draftNeedsReview = false }
        }
    }
    @Published var path: String?
    @Published var chosenDesigner: Agent?
    @Published private var designerSession: DesignerSession?
    var selectedSession: String? { designerSession?.source.id }
    var resumedAntigravity: Session? {
        if phase.locked, let active = run?.sessions[.antigravity] { return active }
        guard let source = designerSession?.source, source.agent == .antigravity else { return nil }
        return source
    }

    init(defaults: UserDefaults, delivery: EnsembleDelivery = EnsembleDelivery(),
         historyRoot: URL? = nil) {
        self.historyRoot = historyRoot ?? (defaults === UserDefaults.standard ? EnsembleHistory.root : nil)
        self.defaults = defaults
        self.delivery = delivery
        rules = defaults.data(forKey: Self.rulesKey).flatMap {
            try? JSONDecoder().decode(EnsembleRules.self, from: $0)
        } ?? EnsembleRules()
    }

    func refreshHistory() { historyRevision += 1 }

    private func saveRecord() {
        guard phase != .idle, let run else { return }
        let flow = EnsembleFlow(run, phase: phase)
        guard flow.stage.terminal, flow.stage != .notSent, let historyRoot,
              let archive = EnsembleHistory(project: run.request.project, root: historyRoot) else { return }
        let record = EnsembleRecord(run, phase: phase)
        EnsembleHistory.io.async { [weak self] in
            let saved = (try? archive.save(record)) != nil
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.historyRevision += 1
                if self.path == run.request.project.path { self.historyIssue = !saved }
            }
        }
    }

    func chooseProject(_ path: String?) {
        guard !phase.locked, path != self.path else { return }
        if let current = self.path {
            drafts[current] = ProjectDraft(text: draft, designer: chosenDesigner,
                                           session: designerSession, needsReview: draftNeedsReview)
        }
        let saved = path.flatMap { drafts.removeValue(forKey: $0) }
        self.path = path
        historyIssue = false
        chosenDesigner = saved?.designer
        designerSession = saved?.session
        draftNeedsReview = saved?.needsReview ?? false
        draft = saved?.text ?? ""
        run = nil
        phase = .idle
    }

    /// A handoff cannot inherit a private conversation or claim an identical local draft.
    func prepareHandoff(_ text: String, at project: String) -> Bool {
        guard path == project, !phase.locked, !quitting, StudioDraft.isValid(text) else { return false }
        guard draft.isEmpty else { return draftNeedsReview && selectedSession == nil && draft == text }
        designerSession = nil
        draftNeedsReview = true
        draft = text
        return true
    }

    func chooseDesigner(_ agent: Agent?, session: Session? = nil) {
        guard !phase.locked else { return }
        chosenDesigner = agent
        designerSession = session.map { DesignerSession(source: $0, needsReview: true) }
    }

    func prefer(_ choice: EnsembleRules.Choice, for role: EnsembleRole) {
        guard !phase.locked, role.choices.contains(choice) else { return }
        rules[role] = choice
        guard role == .designer, let chosenDesigner else { return }
        // A conversation can only be resumed by its own client. Retain it
        // when pinning that same client, clear it on an explicit switch.
        if selectedSession != nil,
           choice == (chosenDesigner == .codex ? .codex : .antigravity) { return }
        chooseDesigner(nil)
    }

    func owns(_ id: String) -> Bool {
        phase.locked && run?.sessions.values.contains(where: { $0.id == id }) == true
    }

    func reset() {
        stop()
        drafts.removeAll()
        run = nil
        path = nil
        draft = ""
        chosenDesigner = nil
        designerSession = nil
        phase = .idle
    }

    func stop() {
        guard phase.locked else { return }
        job?.cancel()
        job = nil
        access = nil
        run?.active.removeAll()
        phase = .stopped
    }

    func suspendForQuit() {
        quitting = true
        stop()
    }

    func resumeAfterCancelledQuit() {
        // Allow an explicit new request, never replay a turn already sent.
        quitting = false
    }

    func start(_ request: EnsembleRequest, access: Access) {
        guard !quitting, !phase.locked else { return }
        let newRun = Run(request)
        run = newRun
        path = request.project.path
        self.access = access
        phase = .designing
        schedule(newRun.id, planning: true)
    }

    func approve() {
        guard phase == .confirming, let run, run.plan != nil, recheckConfirmation?() != false else { return }
        phase = .working
        schedule(run.id, planning: false)
    }

    private func schedule(_ id: UUID, planning: Bool) {
        job = Task { [weak self] in
            guard let self, let access else { return }
            do {
                if planning {
                    try await design(id, access: access)
                    guard phase == .working else { return }
                }
                try await execute(id, access: access)
            } catch {
                guard run?.id == id, !Task.isCancelled else { return }
                run?.active.removeAll()
                // Only a definite refusal of the opening turn leaves the whole
                // request unsent. A later step may already have run on its peer.
                if phase == .designing, run?.assignments[.designer] == .codex,
                   let reason = error as? CodexWorkflow.ReplyBlock {
                    phase = .notSent(reason)
                } else {
                    phase = .failed(error.localizedDescription)
                }
                self.access = nil
                access.received()
            }
        }
    }

    private func checked(_ id: UUID) throws -> Run {
        try Task.checkCancellation()
        guard let run, run.id == id, phase.running else { throw CancellationError() }
        return run
    }

    /// Recheck immediately before each wave. An exhausted client may hand off
    /// only unsent steps to a client with a known positive balance.
    private func prepare(_ id: UUID, roles: [EnsembleRole], access: Access) async throws -> Run {
        try Task.checkCancellation()
        try await access.refresh()
        var current = try checked(id)
        let readings = try access.validate(current.request.project, nil)
        for role in roles {
            guard let agent = current.assignments[role] else { throw EnsembleIssue("Check delivery") }
            let budgets = EnsembleRules.balances(readings, selectingGemini: role.usesDesignEffort)
            let assigned = EnsembleRules.available(agent, in: budgets)
            guard budgets[assigned]?.depleted != true else {
                throw EnsembleIssue("No confirmed quota is available. Check both clients before continuing.")
            }
            if assigned != agent {
                current.assignments[role] = assigned
                current.relayed.insert(role)
            }
        }
        run = current
        return current
    }

    private func authorize(_ turn: ConversationTurn, id: UUID, access: Access) throws {
        let current = try checked(id)
        let readings = try access.validate(current.request.project, turn.target)
        let budgets = EnsembleRules.balances(readings, selectingGemini: turn.options.model != nil)
        guard budgets[turn.agent]?.depleted != true else {
            throw EnsembleIssue("Quota changed. Check both clients before continuing.")
        }
    }

    private func receive(_ answer: EnsembleDelivery.Reply, turn: ConversationTurn, id: UUID) throws {
        let current = try checked(id)
        guard answer.session.agent == turn.agent, answer.session.canLink,
              answer.session.replyDirectory(in: turn.directory) == turn.directory,
              answer.session.roots.contains(turn.directory),
              current.sessions[turn.agent].map({ $0.id == answer.session.id }) ?? (answer.session.id != turn.source.id)
        else { throw EnsembleIssue("Could not verify the destination of this message.") }
        run?.sessions[turn.agent] = answer.session
    }

    private func designer(_ id: UUID, access: Access) async throws -> String {
        let current = try await prepare(id, roles: [.designer], access: access)
        guard let agent = current.assignments[.designer] else { throw EnsembleIssue("Check delivery") }
        // A replacement Designer needs the agreed tasks to interpret the
        // results. The original private conversation stays in its own client.
        let prompt: String
        if let plan = current.plan {
            prompt = try plan.finish(current.results, takingOver: current.planningAgent != agent)
        } else {
            prompt = EnsemblePlan.request(current.request.goal)
        }
        let turn = try await current.request.turn(.designer, agent: agent, prompt: prompt,
                                                  resume: current.sessions[agent], via: delivery)
        try authorize(turn, id: id, access: access)
        let reply = try await delivery.deliver(turn, current.codexSession)
        try receive(reply, turn: turn, id: id)
        if current.plan == nil { run?.planningAgent = agent }
        chosenDesigner = agent
        // A verified continuation inherits its origin. Selecting an existing thread is always explicit.
        designerSession = DesignerSession(source: reply.session, needsReview: current.request.confirm)
        access.received()
        return reply.text
    }

    private func design(_ id: UUID, access: Access) async throws {
        let reply = try await designer(id, access: access)
        // A receipt callback can cancel this run or open another project.
        let request = try checked(id).request
        if draft.trimmingCharacters(in: .whitespacesAndNewlines) == request.goal { draft = "" }
        run?.final = reply
        let plan = try EnsemblePlan(reply: reply)
        run?.plan = plan
        if plan.steps.isEmpty {
            phase = .done
            self.access = nil
        } else {
            run?.final = ""
            phase = request.confirm ? .confirming : .working
            // The original project may have lost a desktop conversation
            // while the Designer was answering, even on another page.
            if request.confirm { _ = recheckConfirmation?() }
        }
    }

    private func execute(_ id: UUID, access: Access) async throws {
        guard let plan = try checked(id).plan else { throw EnsembleIssue("Check delivery") }
        while let job = run, job.results.count < plan.steps.count {
            let pending = plan.steps.map(\.role).filter { job.results[$0] == nil }
            let current = try await prepare(id, roles: pending, access: access)
            let batch = plan.ready(Set(current.results.keys), assignments: current.assignments)
            guard !batch.isEmpty else { throw EnsembleIssue("Check delivery") }
            var messages: [(EnsembleRole, ConversationTurn)] = []
            for step in batch {
                guard let agent = current.assignments[step.role] else { throw EnsembleIssue("Check delivery") }
                let prompt = try plan.request(step, results: current.results)
                let turn = try await current.request.turn(step.role, agent: agent, prompt: prompt,
                                                           resume: current.sessions[agent], via: delivery)
                messages.append((step.role, turn))
            }
            for (_, turn) in messages { try authorize(turn, id: id, access: access) }
            run?.active = Set(batch.map(\.role))
            try await withThrowingTaskGroup(of: (EnsembleRole, ConversationTurn, EnsembleDelivery.Reply).self) { group in
                for (role, turn) in messages {
                    group.addTask { [delivery, session = current.codexSession] in
                        try Task.checkCancellation()
                        return (role, turn, try await delivery.deliver(turn, session))
                    }
                }
                for try await (role, turn, reply) in group {
                    try receive(reply, turn: turn, id: id)
                    run?.results[role] = reply.text
                    run?.active.remove(role)
                }
            }
            access.received()
        }
        _ = try checked(id)
        phase = .summarizing
        let summary = try await designer(id, access: access)
        run?.final = summary
        phase = .done
        self.access = nil
    }
}

extension EnsembleStore {
    func request(project: EnsembleProject, preferred: Agent, agent: Agent, selected: Session?,
                 budgets: Budgets) throws -> EnsembleRequest {
        let matchesSource = switch (designerSession, selected) {
        case (nil, nil): true
        case (nil, _): false
        case (_, nil): agent != preferred
        case (let saved?, let current?):
            current.agent == agent && current.hasSameDesktopSource(as: saved.source, in: project.path)
        }
        guard path == project.path, matchesSource else {
            throw EnsembleIssue("The calling project or session link has changed.")
        }
        guard EnsembleRules.available(preferred, in: budgets) == agent else {
            throw EnsembleIssue("Quota changed. Check both clients before continuing.")
        }
        var settings = rules
        settings[.designer] = preferred == .codex ? .codex : .antigravity
        return try EnsembleRequest(project: project, designer: selected, rules: settings,
                                   budgets: budgets, goal: draft,
                                   confirm: draftNeedsReview || designerSession?.needsReview == true)
    }
}
