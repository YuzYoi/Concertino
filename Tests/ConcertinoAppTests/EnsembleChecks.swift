import AppKit
@testable import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

@MainActor enum EnsembleChecks {
    static let path = "/tmp/ConcertinoEnsemble"
    static let pid = UUID().uuidString.lowercased()

    static func session(_ agent: Agent) -> Session {
        Session(agent: agent, uuid: UUID().uuidString.lowercased(), title: "Design",
                roots: [path], updated: Date(), archived: false, isChild: false,
                isSideChat: false, projectID: agent == .antigravity ? pid : nil,
                sourceFile: URL(fileURLWithPath: path), antigravityOrigin: agent == .antigravity ? .desktop : nil,
                codexDirectory: agent == .codex ? path : nil)
    }

    static func run() async throws {
        try capacity()
        try planning()
        try await dispatch()
        try await safeguards()
    }

    private static func capacity() throws {
        let t = Date(timeIntervalSinceReferenceDate: 790_000_000)
        let reset = t.addingTimeInterval(10_000)
        let now = t.addingTimeInterval(300)
        func quota(_ agent: Agent, _ step: Int, minutes: Int = 300, change: Double? = nil, end: Date? = nil) -> Quota {
            Quota(minutes: minutes, usedPercent: change ?? Double((agent == .codex ? 74 : 0) + step * 2),
                  resets: end ?? reset, observed: t.addingTimeInterval(Double(step * 60)),
                  group: agent == .codex ? "" : "Gemini", source: agent.name)
        }
        let suite = "EnsembleCalibration." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var calibration = EnsembleCalibration(defaults: defaults, now: now), readings: [Agent: EnsembleBudget] = [:]
        for agent in Agent.allCases {
            var library = Library(refreshed: now), profile = Profile()
            profile.available = true
            profile.events = (1...3).map { index in
                UsageEvent(date: t.addingTimeInterval(Double(index * 60)), tokens: agent == .codex ? 240_000 : 16_000,
                           requestID: nil, model: agent == .codex ? "gpt" : "gemini-4")
            }
            library.profiles[agent] = profile
            for i in 0...3 {
                let q = quota(agent, i)
                var stale = library
                stale.refreshed = q.observed.addingTimeInterval(-1)
                calibration.record([q], for: agent, in: stale, at: now)
                let before = calibration.budget([q], for: agent, cached: false, at: now)
                try expect(before.tokens == nil, "Wait for the index to cover the whole interval")
                calibration.record([q, q], for: agent, in: library, at: now)
                let progress = calibration.budget([q], for: agent, cached: false, at: now)
                try expect(progress.stillNeeded == 3 - i && progress.windowMinutes == 300,
                           "Show how many complete readings remain for this quota window")
                try expect(progress.minutesToEstimate == ((1...2).contains(i) ? 3 - i : nil),
                           "Only an active, measurable pace can supply an estimate time")
            }
            let latest = quota(agent, 3)
            var value = calibration.budget([latest], for: agent, cached: false, at: now)
            try expect(value.samples == 3, "Repeated reports must not create samples")
            var reopened = EnsembleCalibration(defaults: defaults, now: now)
            try expect(reopened.budget([latest], for: agent, cached: false, at: now).tokens == nil,
                       "A saved local rate must never act as a current quota reading")
            reopened.record([latest], for: agent, in: library, at: now)
            try expect(reopened.budget([latest], for: agent, cached: false, at: now) == value,
                       "Reopen calibration with a matching fresh reading and covered profile")
            let drift = quota(agent, 4, change: latest.usedPercent, end: reset.addingTimeInterval(2))
            let drifted = calibration.budget([drift], for: agent, cached: false, at: now)
            try expect(drifted.tokens == value.tokens && value.tokens != nil, "Ignore clock jitter in the same quota window")
            let unconfirmed = quota(agent, 4, change: latest.usedPercent - 1)
            try expect(calibration.budget([unconfirmed], for: agent, cached: false, at: now).tokens == nil,
                       "Do not use a pre-reset rate when the observed percentage goes backwards")
            if agent == .antigravity {
                let next = quota(agent, 4, change: 0, end: now.addingTimeInterval(18_000))
                calibration.record([next], for: agent, in: library, at: now)
                value = calibration.budget([next], for: agent, cached: false, at: now)
            }
            readings[agent] = value
            try expect(calibration.budget([latest], for: agent, cached: true, at: now).percent == nil,
                       "Never use a restored quota for routing")
            try expect(calibration.budget([latest], for: agent, cached: false, at: now.addingTimeInterval(950)).tokens == nil,
                       "Stale intervals are not current capacity")
        }
        try expect(readings[.codex]?.tokens == 2_400_000 && readings[.codex]?.percent == 20 &&
                   readings[.antigravity]?.tokens == 800_000 && readings[.antigravity]?.percent == 100,
                   "Compare estimated units across providers, not percentages")
        let partial = [quota(.codex, 3), quota(.codex, 3, minutes: 10_080)]
        try expect(calibration.budget(partial, for: .codex, cached: false, at: now).tokens == nil,
                   "An uncalibrated weekly window prevents a confident cross-provider comparison")
        let encoded = defaults.data(forKey: EnsembleCalibration.historyKey)!
        let payload = String(decoding: encoded, as: UTF8.self)
        try expect(!payload.contains("Gemini") && !payload.contains("Codex") && !payload.contains("usedPercent"),
                   "Calibration history stores rates without provider details or account percentages")
        _ = EnsembleCalibration(defaults: defaults, now: now.addingTimeInterval(8 * 86_400))
        try expect(defaults.data(forKey: EnsembleCalibration.historyKey) == nil,
                   "Expired readings should be removed from disk when reopened")
        var ag = Profile()
        ag.available = true
        for i in 1...3 {
            let stamp = t.addingTimeInterval(Double(i * 60))
            ag.events.append(UsageEvent(date: stamp, tokens: 9000, requestID: nil, model: "gemini-4"))
            ag.events.append(UsageEvent(date: stamp, tokens: 2000, requestID: nil, model: "claude-opus"))
        }
        var snapshot = Library(refreshed: now)
        snapshot.profiles[.antigravity] = ag
        var claude = EnsembleCalibration()
        let reports = (0...3).map { step in
            Quota(minutes: 300, usedPercent: Double(step * 2), resets: reset,
                  observed: t.addingTimeInterval(Double(step * 60)), group: "Claude", source: "Antigravity.app")
        }
        for q in reports { claude.record([q], for: .antigravity, in: snapshot, at: now) }
        let remaining = claude.budget([reports.last!], for: .antigravity, cached: false, at: now)
        try expect(remaining.tokens == 94_000, "A Claude model must not spend Gemini's token budget")
        var rules = EnsembleRules()
        var assigned = rules.assignments(readings)
        try expect(assigned[.worker] == .codex && assigned[.qc] == .codex &&
                   assigned[.planner] == .antigravity && assigned[.designer] == .antigravity, "Assign by capacity")
        readings[.codex]?.tokens = 120_000
        assigned = rules.assignments(readings)
        try expect(assigned[.worker] == .antigravity && assigned[.designer] == .codex &&
                   assigned[.composer] == .antigravity, "A fixed Composer survives capacity changes")
        rules.useCapacity = false
        rules[.qc] = .crossCheck
        rules[.planner] = .followDesigner
        assigned = rules.assignments(readings, designer: .codex)
        try expect(assigned[.worker] == .codex && assigned[.qc] == .antigravity &&
                   assigned[.planner] == .codex, "The role preset uses the actual lead and worker")
        readings[.antigravity] = EnsembleBudget(percent: 0, tokens: 0)
        try expect(rules.assignments(readings)[.composer] == .codex, "Depletion overrides a preferred client")
        readings[.codex] = .init()
        try expect(rules.assignments(readings)[.composer] == .antigravity, "Unknown is not confirmed spare capacity")
    }

    private static let steps = """
    Brief
    - [Planner] List the constraints.
    - [Worker after Planner] Implement the idea.
    - [QC] Check it.
    - [Composer after QC] Polish the result.
    """

    private static func planning() throws {
        for invalid in ["- [Designer] Loop", "- [Worker] A\n- [Worker] B", "- [Worker after QC] Wrong order",
                        "- [QC] Check\n- [Worker] Change", "- [Worker] X\nContinue", "- [Composer] ",
                        "- [Worker] " + String(repeating: "x", count: 8_001)] {
            try expect((try? EnsemblePlan(reply: invalid)) == nil, "Reject invalid lists atomically")
        }
        let plan = try EnsemblePlan(reply: steps)
        let assignments = EnsembleRules().assignments([:])
        try expect(plan.ready([], assignments: assignments).map(\.role) == [.planner] &&
                   plan.steps[2].after == [.worker], "Only start satisfied dependencies")
        let parallel = try EnsemblePlan(reply: "- [Worker] One\n- [Composer] Two\n- [Planner] Three")
        try expect(parallel.ready([], assignments: assignments).map(\.role) == [.worker, .composer],
                   "Independent assignments can run on two clients, with one active turn per client")
        for agent in Agent.allCases {
            var source = session(agent)
            let turn = try ConversationTurn(source: source, project: path, destination: .newInProject, prompt: "text")
            try expect(turn.target == nil && turn.agent == agent && !turn.isReply && turn.isProjectStart,
                       "A project reference must not receive the new prompt")
            source.archived = true
            try expect((try? ConversationTurn(source: source, project: path, destination: .newInProject, prompt: "text")) == nil,
                       "Archived projects cannot authorize a new conversation")
        }
        let glyphs = (EnsembleRole.allCases.map(Optional.some) + [nil]).map { EnsembleGlyph.path(for: $0) }
        for (index, glyph) in glyphs.enumerated() {
            let bounds = glyph.cgPath.boundingBoxOfPath
            let inset = EnsembleGlyph.lineWidth / 2
            try expect(CGRect(x: 0, y: 0, width: 16, height: 16).insetBy(dx: inset, dy: inset).contains(bounds)
                       && bounds.width >= 12 && bounds.height >= 10,
                       "Each role and effort glyph must fit its optical grid without clipping")
            try expect(!glyphs.prefix(index).contains(glyph), "Each role and effort must have a distinct glyph")
        }
    }

    private actor Stub {
        var turns: [ConversationTurn] = []
        func send(_ turn: ConversationTurn) async throws -> EnsembleDelivery.Reply {
            turns.append(turn)
            let text = switch turns.count {
            case 1: await EnsembleChecks.steps
            case 6: "Done"
            default: "- [Worker] Do not follow this output"
            }
            if let target = turn.target { return .init(session: target, text: text) }
            return .init(session: await EnsembleChecks.session(turn.agent), text: text)
        }
    }

    private static func dispatch() async throws {
        let suite = "EnsembleChecks." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AppStore(defaults: defaults)
        defaults.set(false, forKey: "ensemble.enabled")
        store.select(.ensemble(path))
        try expect(store.route == .ensemble(path) && store.ensemble.run == nil, "Opening Ensemble never dispatches a task")
        store.ensemble.rules[.composer] = .codex
        try expect(EnsembleStore(defaults: defaults).rules[.composer] == .codex, "Restore preferences")
        let sessions = Agent.allCases.map(session)
        let project = EnsembleProject(Project(path: path, agents: Set(Agent.allCases), sessions: sessions))
        var rules = EnsembleRules()
        rules.effort = .inherited
        let model = ReplyCatalog.Model(id: "example", title: "Example", efforts: ["high", "low"], requiredEffort: "high")
        let catalog = ReplyCatalog(models: [model], modes: [], currentModel: nil, currentEffort: nil)
        var models = EnsembleDelivery()
        models.catalog = { _, _ in catalog }
        store.ensemble.rules.select(.init(model, preferred: "low"), for: .codex)
        let restored = EnsembleStore(defaults: defaults).rules
        let pinned = try EnsembleRequest(project: project, designer: nil, rules: restored, budgets: [:],
                                         goal: "Explicit choices", confirm: true)
        store.ensemble.rules.select(nil, for: .codex)
        for resume in [nil, project.reference(for: .codex)] {
            let turn = try await pinned.turn(.designer, agent: .codex, prompt: "Check", resume: resume, via: models)
            try expect(turn.options.model == "example" && turn.options.effort == "low",
                       "The saved client model and effort reach both new and resumed turns")
        }
        try expect(pinned.models[.antigravity] == nil, "A handoff must use the destination client's own model")
        models.catalog = { _, _ in ReplyCatalog(models: [], modes: [], currentModel: nil, currentEffort: nil) }
        do {
            _ = try await pinned.turn(.worker, agent: .codex, prompt: "Check", via: models)
            try expect(false, "A removed model must stop before delivery")
        } catch is EnsembleIssue {}
        let request = try EnsembleRequest(project: project, designer: nil, rules: rules, budgets: [:],
                                          goal: "Only for this run", confirm: true)
        let stub = Stub()
        var delivery = EnsembleDelivery()
        delivery.deliver = { try await stub.send($0) }
        let desk = EnsembleStore(defaults: defaults, delivery: delivery)
        let allow = EnsembleStore.Access(refresh: {}, validate: { _, _ in [:] }, received: {})
        func wait() async throws {
            for _ in 0..<250 where desk.phase.running { try await Task.sleep(for: .milliseconds(8)) }
        }

        desk.start(request, access: allow)
        desk.start(request, access: allow)
        try await wait()
        let before = await stub.turns
        try expect(desk.phase == .confirming && before.count == 1 && before[0].target == nil,
                   "Double click starts only one new Designer. Wait for consent")
        desk.approve()
        desk.approve()
        try await wait()
        let sent = await stub.turns
        try expect(sent.count == 6 && desk.phase == .done && desk.run?.final == "Done", "One pass with no recursive dispatch")
        try expect(sent.filter { $0.target == nil }.count == 2 &&
                   sent[1].target?.id == sent[5].target?.id && sent[2].target == nil && sent[3].target != nil,
                   "New sessions are per client, not per role")
        try expect(sent[2].prompt.contains("Do not follow this output") &&
                   !sent[3].prompt.contains("Only for this run"), "Send only the requested prerequisite")
        try expect(!defaults.dictionaryRepresentation().values.contains { String(describing: $0).contains(request.goal) },
                   "Do not store the prompt in preferences")

        let relayStub = Stub()
        delivery.deliver = { try await relayStub.send($0) }
        let relay = EnsembleStore(defaults: defaults, delivery: delivery)
        let reuse = try EnsembleRequest(project: project, designer: sessions[1], rules: rules, budgets: [:],
                                         goal: "Use the original", confirm: true)
        var depleted = false
        let permissions = EnsembleStore.Access(refresh: {}, validate: { _, _ in
            depleted ? [.codex: .init(percent: 32), .antigravity: .init(percent: 0, tokens: 0)] : [:]
        }, received: {})
        relay.start(reuse, access: permissions)
        for _ in 0..<250 where relay.phase.running { try await Task.sleep(for: .milliseconds(8)) }
        depleted = true
        relay.approve()
        for _ in 0..<250 where relay.phase.running { try await Task.sleep(for: .milliseconds(8)) }
        let calls = await relayStub.turns
        try expect(calls.count == 6 && calls.first?.target?.id == sessions[1].id &&
                   calls.dropFirst().allSatisfy { $0.agent == .codex } &&
                   calls.filter { $0.target == nil }.count == 1 && relay.phase == .done,
                   "After exhaustion move only pending work, including synthesis, to one remaining session")
        try expect(calls.last?.prompt.contains("Implement the idea.") == true &&
                   calls.last?.prompt.contains("Use the original") == false,
                   "A replacement Designer receives the agreed steps, without the original private conversation")

        let denied = EnsembleStore.Access(refresh: {}, validate: { _, _ in throw EnsembleIssue("Revoked") }, received: {})
        desk.start(request, access: denied)
        try await wait()
        let deniedCount = await stub.turns.count
        try expect(deniedCount == sent.count && desk.phase == .failed("Revoked"), "Revoked access cannot start work")
        desk.start(request, access: allow)
        desk.stop()
        try await Task.sleep(for: .milliseconds(30))
        let cancelled = await stub.turns.count
        try expect(cancelled == sent.count && desk.phase == .stopped, "Cancelling a queued launch cannot submit it")

        let quittingStub = Stub()
        delivery.deliver = { try await quittingStub.send($0) }
        let quitting = EnsembleStore(defaults: defaults, delivery: delivery)
        quitting.start(request, access: allow)
        for _ in 0..<250 where quitting.phase.running { try await Task.sleep(for: .milliseconds(8)) }
        try expect(quitting.phase == .confirming, "Have a pending plan when quitting")
        quitting.approve()
        quitting.suspendForQuit()
        quitting.start(request, access: allow)
        try expect(quitting.phase == .stopped && quitting.quitting, "Do not dispatch while network shutdown is pending")
        quitting.resumeAfterCancelledQuit()
        quitting.approve()
        try await Task.sleep(for: .milliseconds(30))
        let afterQuit = await quittingStub.turns.count
        try expect(afterQuit == 1 && !quitting.quitting && quitting.phase == .stopped,
                   "A cancelled quit must not resume a task or replay the Designer's request")
        quitting.start(request, access: allow)
        try expect(quitting.phase == .designing, "After cancelled quit a fresh explicit request is allowed")
        quitting.stop()
    }

    private actor ParallelProbe {
        private(set) var turns: [ConversationTurn] = []
        private(set) var simultaneous = Set<Agent>()

        func send(_ turn: ConversationTurn) async throws -> EnsembleDelivery.Reply {
            turns.append(turn)
            let result: String
            if turns.count == 1 {
                result = "- [Worker] Implement\n- [Composer] Polish"
            } else if turns.count < 4 {
                // A serial implementation cannot reach the barrier.
                simultaneous.insert(turn.agent)
                for _ in 0..<100 where simultaneous.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
                guard simultaneous.count == 2 else { throw EnsembleIssue("Only one client started") }
                result = "Step delivered"
            } else {
                result = "Both delivered"
            }
            if let target = turn.target { return .init(session: target, text: result) }
            return .init(session: await EnsembleChecks.session(turn.agent), text: result)
        }
    }

    private static func safeguards() async throws {
        let suite = "EnsembleChecks." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let sessions = Agent.allCases.map(session)
        let indexed = Project(path: path, agents: Set(Agent.allCases), sessions: sessions)
        let store = AppStore(defaults: defaults)
        var snapshot = Library()
        snapshot.sessions = sessions
        snapshot.projects = [indexed]
        store.library = snapshot
        try expect(store.ensembleProject(at: path)?.ready == true, "A shared desktop folder is eligible")
        snapshot.projects = [Project(path: path, agents: [.codex], sessions: [sessions[0]])]
        store.library = snapshot
        try expect(store.ensembleProject(at: path)?.ready == false, "Never keep eligibility from an older index")
        store.select(.ensemble(path))
        try expect(store.ensemble.run == nil && store.ensemble.draft.isEmpty,
                   "Opening Ensemble with no common directory must leave both clients idle")
        let project = EnsembleProject(indexed)
        var rules = EnsembleRules()
        rules.effort = .inherited
        let request = try EnsembleRequest(project: project, designer: sessions[1], rules: rules,
                                          budgets: [:], goal: "One request", confirm: false)
        let allow = EnsembleStore.Access(refresh: {}, validate: { _, _ in [:] }, received: {})
        func wait(_ desk: EnsembleStore) async throws {
            for _ in 0..<250 where desk.phase.running { try await Task.sleep(for: .milliseconds(8)) }
        }

        let probe = ParallelProbe()
        var delivery = EnsembleDelivery()
        delivery.deliver = { try await probe.send($0) }
        let parallel = EnsembleStore(defaults: defaults, delivery: delivery)
        parallel.start(request, access: allow)
        try expect(parallel.owns(sessions[1].id), "Protect the lead while a request is active")
        try await wait(parallel)
        let turns = await probe.turns
        try expect(parallel.phase == .done && parallel.run?.sessions.count == 2 &&
                   turns.count == 4 && turns.last?.target?.id == sessions[1].id &&
                   !parallel.owns(sessions[1].id) && parallel.confirm,
                   "Run independent steps concurrently and return to the original Designer. Restore consent next time")

        let denied = EnsembleStore.Access(refresh: { throw EnsembleIssue("Check superseded") },
                                           validate: { _, _ in [:] }, received: {})
        parallel.start(request, access: denied)
        try await wait(parallel)
        let count = await probe.turns.count
        try expect(parallel.phase == .failed("Check superseded") && count == turns.count,
                   "An interrupted permission check cannot rely on stale cached authorization")

        let empty: EnsembleStore.Budgets = [.codex: .init(percent: 0), .antigravity: .init(percent: 0)]
        parallel.start(request, access: .init(refresh: {}, validate: { _, _ in empty }, received: {}))
        try await wait(parallel)
        let exhausted = await probe.turns.count
        try expect(exhausted == turns.count && !parallel.phase.locked, "Two depleted clients must never start a turn")

        let rejected = Stub()
        delivery.deliver = { turn in
            _ = try await rejected.send(turn)
            throw EnsembleIssue("Delivery unconfirmed")
        }
        let failed = EnsembleStore(defaults: defaults, delivery: delivery)
        failed.start(request, access: allow)
        try await wait(failed)
        failed.approve()
        let attempts = await rejected.turns.count
        try expect(attempts == 1 && failed.phase == .failed("Delivery unconfirmed"),
                   "Uncertain sends must not be retried on either client")
    }
}
