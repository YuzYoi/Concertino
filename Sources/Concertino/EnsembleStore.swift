import Combine
import ConcertinoCore
import Foundation

/// The app owns the current run. Switching pages doesn't restart a send. Only
/// role preferences persist, never the brief, task replies or pending approval.
@MainActor final class EnsembleStore: ObservableObject {
    enum Phase: Equatable {
        case idle, designing, confirming, working, summarizing, done, stopped, failed(String)
        var running: Bool { self == .designing || self == .working || self == .summarizing }
        var locked: Bool { running || self == .confirming }
    }

    struct Run {
        let id = UUID()
        let request: EnsembleRequest
        var assignments: [EnsembleRole: Agent]
        var sessions: [Agent: Session] = [:]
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

    static let rulesKey = "ensemble.rules.v1"
    private let defaults: UserDefaults
    private let delivery: EnsembleDelivery
    private var job: Task<Void, Never>?
    private var access: Access?
    @Published var rules: EnsembleRules {
        didSet {
            if let data = try? JSONEncoder().encode(rules) { defaults.set(data, forKey: Self.rulesKey) }
        }
    }
    @Published private(set) var phase = Phase.idle
    @Published private(set) var run: Run?
    @Published private(set) var quitting = false
    private struct ProjectDraft {
        let text: String
        let designer: Agent?
        let session: String?
        let confirm: Bool
    }
    private var drafts: [String: ProjectDraft] = [:]
    @Published var draft = ""
    @Published var path: String?
    @Published var chosenDesigner: Agent?
    @Published var selectedSession: String?
    @Published var confirm = true

    init(defaults: UserDefaults, delivery: EnsembleDelivery = EnsembleDelivery()) {
        self.defaults = defaults
        self.delivery = delivery
        rules = defaults.data(forKey: Self.rulesKey).flatMap {
            try? JSONDecoder().decode(EnsembleRules.self, from: $0)
        } ?? EnsembleRules()
    }

    func chooseProject(_ path: String?) {
        guard !phase.locked, path != self.path else { return }
        if let current = self.path {
            drafts[current] = ProjectDraft(text: draft, designer: chosenDesigner,
                                           session: selectedSession, confirm: confirm)
        }
        let saved = path.flatMap { drafts.removeValue(forKey: $0) }
        self.path = path
        chosenDesigner = saved?.designer
        selectedSession = saved?.session
        draft = saved?.text ?? ""
        confirm = saved?.confirm ?? true
        run = nil
        phase = .idle
    }

    func chooseDesigner(_ agent: Agent?, session: Session? = nil) {
        guard !phase.locked else { return }
        chosenDesigner = agent
        selectedSession = session?.id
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
        selectedSession = nil
        confirm = true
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

    /// Only a send from the Designer box can enter this path. Outbox replies,
    /// MCP traffic and ordinary Worker conversations are never observed here.
    func start(_ request: EnsembleRequest, access: Access) {
        guard !quitting, !phase.locked else { return }
        let newRun = Run(request)
        run = newRun
        path = request.project.path
        self.access = access
        confirm = true
        phase = .designing
        schedule(newRun.id, planning: true)
    }

    func approve() {
        guard phase == .confirming, let run, run.plan != nil else { return }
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
                phase = .failed(error.localizedDescription)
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
        let budgets = try access.validate(current.request.project, nil)
        for role in roles {
            guard let agent = current.assignments[role] else { throw EnsembleIssue("Check delivery") }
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
        let budgets = try access.validate(current.request.project, turn.target)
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
            prompt = try plan.finish(current.results, takingOver: chosenDesigner != agent)
        } else {
            prompt = EnsemblePlan.request(current.request.goal)
        }
        let turn = try await current.request.turn(.designer, agent: agent, prompt: prompt,
                                                  resume: current.sessions[agent], via: delivery)
        try authorize(turn, id: id, access: access)
        let reply = try await delivery.deliver(turn)
        try receive(reply, turn: turn, id: id)
        chosenDesigner = agent
        selectedSession = reply.session.id
        access.received()
        return reply.text
    }

    private func design(_ id: UUID, access: Access) async throws {
        let request = try checked(id).request
        let reply = try await designer(id, access: access)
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
                    group.addTask { [delivery] in
                        try Task.checkCancellation()
                        return (role, turn, try await delivery.deliver(turn))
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
