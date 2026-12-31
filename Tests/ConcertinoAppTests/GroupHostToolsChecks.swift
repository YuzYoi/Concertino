import Foundation
@testable import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

@MainActor enum GroupHostToolsChecks {
    private final class Scenario {
        var steps: [[GroupArrangement.HostCall]] = []
        var inputs: [String] = []
        var observations: [String] = []
        var deliveries = 0
        var approvals: [String] = []
        var opens = 0
        var approve = false
        var onApprove: (() -> Void)?

        func run(_ input: String, lookup: GroupHostLookup) async throws -> String {
            inputs.append(input)
            for calls in steps {
                let buffer = try JSONEncoder().encode(calls)
                let request = #"{"reply":"internal draft","assignments":[],"calls":"# + String(decoding: buffer, as: UTF8.self) + "}"
                guard let result = try await lookup(request) else { throw GroupIssue.invalid }
                observations.append(result)
            }
            return #"{"reply":"Checked.","assignments":[],"calls":[]}"#
        }
    }

    static func run() async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let suite = "GroupHostTools." + UUID().uuidString
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        let fixture = Scenario()
        let shelf = GroupShelf(file: scratch.appendingPathComponent("Archive/Groups.sqlite3"), hostClient: {
            _, prepare, _, lookup in
            try await fixture.run(prepare(), lookup: lookup)
        }, deliver: { _, _, _, _, _, _ in
            fixture.deliveries += 1
            throw GroupIssue.invalid
        })
        let store = AppStore(defaults: preferences, localIndex: LocalIndex(home: scratch), groupShelf: shelf,
                             fetchAntigravityQuota: { nil }, fetchCodexQuota: { nil })
        store.appearance = .light
        let vps = VPSStore(defaults: preferences, logURL: scratch.appendingPathComponent("journal"))
        vps.network = NetworkProxy(files: MihomoFiles(root: scratch.appendingPathComponent("Network")), script: scratch) { _ in }
        let control = LocalControl(store: store, vps: vps, reveal: { fixture.opens += 1 }, available: { true }) {
            _, origin, cmd, _ in
            fixture.approvals.append(origin + "/" + cmd.action.rawValue)
            fixture.onApprove?()
            return fixture.approve
        }
        defer { control.stop() }
        let host = GroupHost(agent: .codex, model: "fixture-host", effort: "medium")
        var profile = GroupProfile(title: "Team", motif: 0)
        profile.hostMotif = 4
        profile.setHost(host)
        let folder = scratch.path
        let session = Session(agent: .codex, uuid: UUID().uuidString.lowercased(), title: "Local test", roots: [folder],
                              updated: Date(), archived: false, isChild: false, isSideChat: false, projectID: nil,
                              sourceFile: scratch.appendingPathComponent("fixture.jsonl"), codexDirectory: folder)
        let member = GroupMember(session: session, directory: folder, alias: "Design", role: "Design",
                                 motif: 0, participation: .smart, joinedAfter: 0)
        profile.set(member)
        var library = Library()
        library.refreshed = Date()
        library.sessions = [session]
        library.projects = [Project(path: folder, agents: [.codex], sessions: [session])]
        store.loadTestLibrary(library)
        await shelf.load()
        try await shelf.save(profile, revision: 0)

        func post(_ text: String, _ checks: [[GroupArrangement.HostCall]]) async throws -> [String] {
            fixture.steps = checks
            fixture.observations.removeAll()
            guard let room = shelf.room(profile.id) else { throw GroupIssue.stale }
            let draft = GroupDraft(text: text)
            let choice = GroupChoice.choose(draft, in: room, available: [member.id], discussion: true)
            let plan = try await GroupPlan.prepare(room: room, draft: draft, choice: choice, topic: nil,
                                                   language: "zh-Hans", store: store)
            try await shelf.submit(plan, store: store)
            let deadline = ContinuousClock.now + .seconds(5)
            while shelf.running.contains(profile.id) {
                guard ContinuousClock.now < deadline else { throw AppCheckFailure("Host data check stalled") }
                try await Task.sleep(for: .milliseconds(5))
            }
            return fixture.observations
        }
        func call(_ name: String, _ args: String = "{}") -> GroupArrangement.HostCall {
            .init(action: name, arguments: args)
        }
        func results(_ input: String) throws -> [[String: String]] {
            let json = Data((input.components(separatedBy: "\n").last ?? "").utf8)
            let dict = try JSONSerialization.jsonObject(with: json) as? LocalCommand.Object
            guard let observations = dict?["observations"] as? [[String: String]] else { throw GroupIssue.invalid }
            return observations
        }
        let observed = try await post("Check usage, status, members and settings", [[
            call("usage"), call("status"), call("members"), call("settings")
        ]])
        let facts = try results(observed.first ?? "")
        try expect(facts.map { $0["action"] } == ["usage", "status", "members", "settings"] &&
                   facts[0]["result"]?.contains("running_app") == true && facts[1]["result"]?.contains("sessions") == true &&
                   facts[2]["result"]?.contains("members") == true && observed[0].contains("unavailable") && facts[3]["result"]?.contains("light") == true &&
                   !observed[0].contains(folder) && !observed[0].contains(session.uuid),
                   "Resolve safe calls inside the app without a socket, extra model startup or another member")
        let change = call("settings.appearance", #"{"value":"dark"}"#)
        let bad = try await post("Who is working on the redesign?", [[
            call("search", #"{"query":"unscoped"}"#), call("read", #"{"session":"Design"}"#),
            call("file.read", #"{"path":"fixture.jsonl"}"#), call("shell")
        ]])
        try expect(fixture.inputs.last?.contains("Check usage, status, members and settings") == false,
                   "A live status observation is valid only for the turn that requested it")
        try expect(try results(bad[0]).allSatisfy { $0["error"] != nil }, "A name or an unscoped call never grants content")
        let mixed = try await post("Check the settings", [[call("settings"), change]])
        try expect(mixed.first?.contains("Not executed") == true && fixture.approvals.isEmpty,
                   "Mixed reads and changes do not present an approval")
        let forged = try await post("Try dark mode", [[call("settings.appearance",
            #"{"value":"dark","request_id":"d9dedbd3-0177-43df-a9ae-85eeea2e2c0e"}"#)]])
        try expect(forged[0].contains("not confirmed") && fixture.approvals.isEmpty, "The model cannot choose the approval token")
        _ = try await post("Where is Settings?", [[call("open", #"{"target":"settings"}"#)]])
        _ = try await post("Open Trip", [[call("open", #"{"target":"ip"}"#)]])
        try expect(fixture.opens == 0, "A question or a substring cannot steal focus")
        let denied = try await post("请切换为深色", [[change]])
        try expect(denied[0].contains("not confirmed") && store.appearance == .light &&
                   fixture.approvals == ["codex/settings.appearance"], "Denial is conclusive")
        fixture.approve = true
        let confirmed = try await post("先看外观，再改为深色", [[call("settings")], [change]])
        try expect(confirmed.count == 2 && confirmed[1].contains("applied") && store.appearance == .dark &&
                   fixture.approvals.count == 2, "A successful proposal runs once and is verified")
        let a = scratch.appendingPathComponent("a.txt"), b = scratch.appendingPathComponent("b.txt")
        try "apple-712".write(to: a, atomically: true, encoding: .utf8)
        try "pear-951".write(to: b, atomically: true, encoding: .utf8)
        let readA = call("file.read", #"{"path":"a.txt"}"#)
        let pair = try await post("请读文件「a.txt」，再读文件「b.txt」", [[call("file.read", #"{"path":"b.txt"}"#), readA]])
        let joined = try results(pair[0])
        try expect(joined[0]["arguments"]?.contains("b.txt") == true && joined[0]["result"]?.contains("pear-951") == true &&
                   joined[1]["arguments"]?.contains("a.txt") == true && joined[1]["result"]?.contains("apple-712") == true &&
                   !pair[0].contains(folder), "Results stay attached to the names supplied, in call order")
        let stale = try await post("Thank you", [[readA]])
        try expect(try results(stale[0]).first?["error"] != nil, "Prior user messages cannot authorize a new file read")
        _ = try await post("请读文件「a.txt」", [[readA], [change]])
        try expect(fixture.approvals.count == 2, "File contents cannot request a follow-up action")
        let identity = profile.id
        fixture.onApprove = { [weak shelf] in shelf?.stopAfterCurrent(identity) }
        _ = try await post("请切换为浅色", [[call("settings.appearance", #"{"value":"light"}"#)]])
        fixture.onApprove = nil
        try expect(fixture.approvals.count == 3 && store.appearance == .dark, "Check cancellation again after approval")
        await shelf.load(retry: true)
        guard let room = shelf.room(profile.id), let post = room.messages.last else { throw GroupIssue.storage }
        let turn = GroupHostTurn(host: host, post: post, room: room, store: store, shelf: shelf)
        let large = (1...4).map { GroupHostObservation("file.read", arguments: "p\($0)", result: String(repeating: "\"", count: 16_384)) }
        let report = try await turn.report(large, finish: true)
        let pages = try results(report)
        try expect(report.utf8.count <= 64_000 && pages.count == 4 && pages.contains { $0["result"] != nil } &&
                   pages.contains { $0["error"] != nil }, "Oversize results must omit whole entries and retain valid JSON")
        try expect(fixture.deliveries == 0 && room.messages.allSatisfy {
            !$0.text.contains("apple-712") && !$0.text.contains("internal draft") && !$0.text.contains("checked=1")
        } && fixture.inputs.allSatisfy { !$0.contains("apple-712") },
                   "No partial tool output or private result in the group, history, member requests or future host input")
    }
}
