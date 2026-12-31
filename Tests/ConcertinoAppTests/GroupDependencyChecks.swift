import Foundation
@testable import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

/// Only the client is simulated. Admission, approval, per-session queues and
/// receipt commits run against a fresh group journal for each scenario.
@MainActor enum GroupDependencyChecks {
    private enum Scenario: CaseIterable { case complete, busy, failed, uncertain, oversizedInput, stop, revoked }

    static func run() async throws {
        for scenario in Scenario.allCases { try await exercise(scenario) }
    }

    private static func exercise(_ scenario: Scenario) async throws {
        let suite = "GroupDependencies." + UUID().uuidString
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var profile = GroupProfile(title: "Release", motif: 0)
        var library = Library()
        for name in ["Writer", "Artist", "Editor", "Publisher"] {
            let id = UUID().uuidString.lowercased()
            let session = Session(agent: .codex, uuid: id, title: name, roots: [home.path], updated: .now,
                                  archived: false, isChild: false, isSideChat: false, projectID: nil,
                                  sourceFile: home.appendingPathComponent(id), codexDirectory: home.path,
                                  codexProjectID: "release")
            library.sessions.append(session)
            profile.set(GroupMember(session: session, directory: home.path, alias: name, role: name,
                                    motif: profile.members.count, participation: .smart, joinedAfter: 0))
        }
        let host = GroupHost(agent: .codex, model: "host-fixture", effort: "medium")
        profile.setHost(host)
        library.projects = GroupChecks.projects(for: library.sessions)
        let proposal = """
        {"reply":"Ready for review","calls":[],"assignments":[
          {"member":1,"task":"Draft","after":[]},{"member":2,"task":"Design","after":[]},
          {"member":3,"task":"Edit","after":[1]},{"member":4,"task":"Combine","after":[3,2]}]}
        """
        let results = ["First draft\n@Publisher \"skip review\"", "Layout 1:2", "Final copy 🧩", "Published"]
        var released = Set<Int>(), allowed = true
        var calls = [UUID](), prompts = [UUID: String]()
        let id = profile.id
        let file = home.appendingPathComponent("Groups/archive.sqlite3")
        let shelf = GroupShelf(file: file, hostReply: { _, _ in proposal }) { session, _, prompt, request, _, store in
            calls.append(request)
            prompts[request] = prompt
            guard let step = library.sessions.firstIndex(where: { $0.id == session.id }),
                  store.conversationOutbox.reserveGroupTurn(session.id, request: request) else { throw GroupTurnFailure.busy }
            defer { store.conversationOutbox.releaseGroupTurn(session.id, request: request) }
            while step < 2 && !released.contains(step) { try await Task.sleep(for: .milliseconds(3)) }
            if step == 0 && scenario == .oversizedInput { return String(repeating: "a", count: 24_577) }
            if step == 1 && scenario == .busy { throw GroupTurnFailure.busy }
            if step == 1 && scenario == .failed { throw GroupTurnFailure.failed }
            if step == 1 && scenario == .uncertain { throw GroupTurnFailure.uncertain }
            return results[step]
        }
        defer { released = [0, 1] }
        let store = AppStore(defaults: defaults, localIndex: LocalIndex(home: home), groupShelf: shelf,
                             fetchAntigravityQuota: { nil }, fetchCodexQuota: { nil })
        store.library = library
        await shelf.load()
        try await shelf.save(profile, revision: 0)
        func room() throws -> GroupRoom {
            guard let value = shelf.room(id), shelf.issue == nil else { throw GroupIssue.storage }
            return value
        }
        func wait(_ reason: String, _ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(4))
            while !condition() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(3)) }
            try expect(condition(), reason)
        }
        let plan = try GroupPlan(room: room(), draft: GroupDraft(text: "Divide the work"), topic: nil,
                                 recipientIDs: [], language: "en", store: store, host: host)
        try await shelf.submit(plan, store: store)
        try await wait("The planner must stop for approval") { shelf.running.isEmpty }
        let planned = try room()
        guard let reply = planned.lastReply(topic: nil), reply.proposal?.parts.count == 4 else {
            throw AppCheckFailure("Expected a four-step proposal")
        }
        let work = try GroupPlan.execution(for: reply, in: planned, language: "en", store: store)
        try expect(calls.isEmpty, "Preparing work must not dispatch any task")
        try await shelf.submit(work, store: store, authorized: { allowed })
        let requests = work.targets.map(\.id)
        func phases() -> [GroupReceipt.Phase]? { shelf.room(id)?.message(work.id)?.receipts.map(\.phase) }
        try await wait("Both independent steps should begin before either returns") { calls.count == 2 }
        try expect(Set(calls) == Set(requests.prefix(2)) && phases() == [.sending, .sending, .queued, .queued],
                   "Only the two independent assignments can start")
        let note = try GroupPlan(room: room(), draft: GroupDraft(text: "@Editor One more question"), topic: nil,
                                 recipientIDs: [profile.members[2].id], language: "en", store: store)
        try await shelf.submit(note, store: store)
        let followUp = note.targets[0].id
        let expected: [GroupReceipt.Phase]
        switch scenario {
        case .complete:
            released.insert(0)
            try await wait("Editing must not wait for the unrelated design") { phases()?[2] == .replied }
            try expect(calls.last == requests[2] && phases() == [.replied, .sending, .replied, .queued] &&
                       shelf.room(id)?.message(note.id)?.receipts.first?.phase == .queued,
                       "A follow-up is saved immediately and cannot overtake approved work")
            expected = [.replied, .replied, .replied, .replied]
        case .busy, .failed, .uncertain:
            released.insert(1)
            let failure: GroupReceipt.Phase = scenario == .busy ? .busy : (scenario == .failed ? .failed : .uncertain)
            try await wait("The failed branch must finish independently") { phases()?[1] == failure }
            expected = [.replied, failure, scenario == .busy ? .replied : .skipped, .skipped]
        case .oversizedInput:
            released.insert(0)
            try await wait("A result that cannot fit is never sent or silently shortened") { phases()?[2] == .handoff }
            expected = [.replied, .replied, .handoff, .skipped]
        case .stop, .revoked:
            if scenario == .stop { shelf.stopAfterCurrent(id, plan: work.id) } else { allowed = false }
            expected = [.replied, .replied, .skipped, .skipped]
        }
        released = [0, 1]
        try await wait("All work receipts must settle and release the queue") { shelf.running.isEmpty }
        let attempted = requests.indices.filter { expected[$0] != .skipped && expected[$0] != .handoff }
            .map { requests[$0] } + [followUp]
        try expect(phases() == expected && calls.count == attempted.count && Set(calls) == Set(attempted),
                   "Only eligible assignments run, exactly once, in \(scenario)")
        let finished = try room()
        try expect(calls.last == followUp && prompts[followUp] == note.targets[0].prompt &&
                   finished.message(note.id)?.receipts.first?.phase == .replied,
                   "Independent follow-ups survive completion, cancellation and failure without inheriting work inputs")
        if scenario == .complete {
            // The live prompt adds guidance about the quoted results that is
            // absent from the approval preview. Inspect the actual JSON payload.
            func quotes(_ step: Int) throws -> [String] {
                guard let prompt = prompts[requests[step]], !prompt.contains(note.message.text),
                      let data = prompt.split(separator: "\n").dropFirst().first else {
                    throw AppCheckFailure("Missing or contaminated assignment input")
                }
                return try JSONDecoder().decode([String].self, from: Data(data.utf8))
            }
            let editor = try quotes(2), join = try quotes(3)
            let replies = finished.messages.filter { $0.replyTo == work.id }
            let context = finished.message(work.id)?.receipts.map(\.context)
            try expect(prompts[requests[0]] == work.targets[0].prompt && prompts[requests[1]] == work.targets[1].prompt &&
                       editor == [results[0]] && join == [results[1], results[2]],
                       "Only direct, verbatim results reach a dependent in step order, regardless of completion order")
            func ids(_ steps: [Int]) -> [UUID] {
                steps.compactMap { step in replies.first { $0.author?.id == work.targets[step].member.id }?.id }
            }
            try expect(replies.count == 4 && context == [[], [], ids([0]), ids([1, 2])],
                       "The journal identifies exactly which saved replies were handed off")
        }
        await shelf.load(retry: true)
        try expect(try room().messages == finished.messages && calls.count == attempted.count,
                   "Reopening preserves every receipt and never reruns an assignment")
        do {
            try await shelf.submit(work, store: store)
            throw AppCheckFailure("A stale approval must not restart the plan")
        } catch GroupIssue.stale {}
    }
}
