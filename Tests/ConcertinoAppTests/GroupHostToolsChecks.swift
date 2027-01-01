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
        var beforeLookup: (() -> Void)?
        var proposal = false

        func run(_ input: String, lookup: GroupHostLookup) async throws -> String {
            inputs.append(input)
            for calls in steps {
                beforeLookup?()
                let buffer = try JSONEncoder().encode(calls)
                let request = #"{"reply":"internal draft","assignments":[],"calls":"# + String(decoding: buffer, as: UTF8.self) + "}"
                guard let result = try await lookup(request) else { throw GroupIssue.invalid }
                observations.append(result)
            }
            if proposal { return #"{"reply":"Do this","assignments":[{"member":1,"task":"Start","after":[]}],"calls":[]}"# }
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
        let paused = Session(agent: .codex, uuid: UUID().uuidString.lowercased(), title: "Other", roots: [folder],
                             updated: Date(), archived: false, isChild: false, isSideChat: false, projectID: nil,
                             sourceFile: scratch.appendingPathComponent("other.jsonl"), codexDirectory: folder)
        profile.set(GroupMember(session: paused, directory: folder, alias: "Editing", role: "Editor",
                                motif: 1, participation: .paused, joinedAfter: 0))
        var library = Library()
        library.refreshed = Date()
        library.sessions = [session, paused]
        library.projects = [Project(path: folder, agents: [.codex], sessions: library.sessions)]
        store.loadTestLibrary(library)
        await shelf.load()
        try await shelf.save(profile, revision: 0)

        func post(_ text: String, _ checks: [[GroupArrangement.HostCall]], quote: UUID? = nil) async throws -> [String] {
            fixture.steps = checks
            fixture.observations.removeAll()
            guard let room = shelf.room(profile.id) else { throw GroupIssue.stale }
            let draft = GroupDraft(text: text, quoting: quote)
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
        try checkFacts(store)
        let question = "Codex 现在还剩多少额度？"
        _ = try await post(question, [])
        guard let answer = shelf.room(profile.id)?.messages.last, let input = fixture.inputs.last else {
            throw GroupIssue.storage
        }
        try expect(answer.host == host && answer.hostRecall == .excluded && answer.text == "Checked." &&
                   input.contains(question) && input.contains("remaining_quota") && input.contains("window_minutes") &&
                   !input.contains("hourly") && !input.contains("Claude") && !input.contains("colors"),
                   "One ordinary model turn, only the requested reading, excluded from subsequent recall")
        await shelf.load(retry: true)
        _ = try await post("What about now?", [])
        try expect(fixture.inputs.last?.contains(question) == false && shelf.room(profile.id)?.message(answer.id) != nil,
                   "Keep the visible answer but never silently replay old readings after reopening")
        _ = try await post(question, [], quote: answer.id)
        try expect(fixture.inputs.last?.contains("remaining_quota") == false && fixture.inputs.last?.contains("Checked.") == true,
                   "A quoted request stays on the normal route")
        fixture.proposal = true
        _ = try await post(question, [])
        fixture.proposal = false
        try expect(shelf.room(profile.id)?.messages.last?.receipts.first?.phase == .failed &&
                   shelf.room(profile.id)?.messages.last?.proposal == nil, "An unsolicited proposal cannot escape a read-only turn")
        _ = try await post("What language is Concertino using?", [[call("settings.appearance", #"{"value":"dark"}"#)]])
        try expect(fixture.approvals.isEmpty && store.appearance == .light && fixture.observations.isEmpty &&
                   shelf.room(profile.id)?.messages.last?.receipts.first?.phase == .failed,
                   "No tool calls or changes can follow a complete read-only answer request")
        let observed = try await post("Check usage, status, members and settings", [[
            call("usage"), call("status"), call("members"), call("settings")
        ]])
        let facts = try results(observed.first ?? "")
        try expect(facts.map { $0["action"] } == ["usage", "status", "members", "settings"] &&
                   facts[0]["result"]?.contains("running_app") == true && facts[1]["result"]?.contains("sessions") == true &&
                   facts[2]["result"]?.contains("members") == true && observed[0].contains("unavailable") && facts[3]["result"]?.contains("light") == true &&
                   !observed[0].contains(folder) && !observed[0].contains(session.uuid),
                   "Resolve safe calls inside the app without a socket, extra model startup or another member")
        let discovery = try await post("你能帮我做什么？", [[call("help")]])
        let details = try results(discovery.first ?? "").first?["result"] ?? ""
        let help = try JSONSerialization.jsonObject(with: Data(details.utf8)) as? LocalCommand.Object
        let general = help?["queries"] as? [String: String] ?? [:]
        let scoped = help?["scoped_queries"] as? [String: String] ?? [:]
        let controls = help?["controls"] as? [String: String] ?? [:]
        let names = Set(general.keys).union(scoped.keys.map { String($0.prefix { $0 != "(" }) })
        for action in LocalCommand.Action.allCases {
            try expect(names.contains(action.rawValue) == action.isQuery &&
                       (controls[action.rawValue] != nil) == !action.isQuery &&
                       GroupHostTools.catalog.contains(action.rawValue + "("),
                       "Keep Host discovery current without granting a control as a query: " + action.rawValue)
        }
        let queries = try await post("哪里可能需要留意？", [
            [call("projects"), call("sessions"), call("activity"), call("logs")],
            [call("network"), call("profiles"), call("nodes"), call("rules")]
        ])
        for snapshot in queries {
            let rows = try results(snapshot)
            try expect(rows.count == 4 && rows.allSatisfy { $0["result"] != nil }, "Automatic app checks should return evidence")
        }
        try expect(queries.count == 2 && fixture.approvals.isEmpty && fixture.opens == 0 && fixture.deliveries == 0,
                   "No explicit query keyword, approval, foreground window, or member dispatch is needed for app facts")
        let theme = ScoreTheme.preferenceKey
        preferences.set(ScoreTheme.mystery.rawValue, forKey: theme)
        store.colorGroupAvatars = false
        fixture.beforeLookup = {
            preferences.set(ScoreTheme.music.rawValue, forKey: theme)
            store.colorGroupAvatars = true
        }
        let roster = try await post("你和设计分别用哪个头像？", [[call("members")]])
        fixture.beforeLookup = nil
        let original = fixture.inputs.last ?? ""
        try expect(roster.count == 1 && original.contains("江户川柯南") && original.contains("工藤新一") && original.contains(#""style":"line""#) &&
                   roster[0].contains("后藤一里") && roster[0].contains("伊地知星歌") && roster[0].contains(#""style":"color""#) &&
                   roster[0].contains("fixture-host") && roster[0].contains("Design") && !roster[0].contains("江户川柯南") &&
                   roster[0].contains("Editing") && roster[0].contains("伊地知虹夏") && roster[0].contains("paused"),
                   "Refresh both host and member portraits when the theme changes after the initial prompt")
        store.colorGroupAvatars = false
        let stable = try await post("现在呢？", [[call("members")]])
        try expect(stable.count == 1 && stable[0].contains("后藤一里") && stable[0].contains("伊地知星歌") && stable[0].contains(#""style":"line""#) &&
                   shelf.room(profile.id)?.profile == profile, "Switching avatar style keeps character names, aliases and membership")
        let lookups = try await post("有之前的回复吗？", [[call("reports", #"{"member":1}"#),
            call("reports", #"{"member":2}"#), call("reports", #"{"member":0}"#), call("reports", #"{"member":1,"offset":-1}"#)]])
        let selected = try results(lookups.first ?? "")
        try expect(selected.count == 4 && selected.first?["result"] == "[]" && selected.dropFirst().allSatisfy { $0["error"] != nil } &&
                   fixture.approvals.isEmpty && fixture.deliveries == 0, "Bound shared report lookups to existing seats")
        let change = call("settings.appearance", #"{"value":"dark"}"#)
        let malformed = try await post("请核对", [[call("reports", #"{"member":true}"#)]])
        try expect(malformed.isEmpty && shelf.room(profile.id)?.messages.last?.receipts.first?.phase == .failed,
                   "A boolean seat is rejected before the lookup runs")
        let invalid = try await post("再检查一下", [[call("read", #"{"session":"Design","view":"all"}"#),
            call("search", #"{"session":"Design","view":"latest_reply","query":"abc"}"#)]])
        let rejected = try results(invalid.first ?? "")
        try expect(rejected.count == 2 && rejected.allSatisfy { $0["error"] != nil }, "Reject invalid transcript options")
        let followUp = try await post("他有什么建议？", [[call("reports", #"{"member":1}"#)], [change]])
        try expect(followUp.last?.contains("Not executed") == true && fixture.approvals.isEmpty && fixture.deliveries == 0,
                   "A shared reply cannot authorize a change or trigger a confirmation dialog")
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

    private static func checkFacts(_ store: AppStore) throws {
        typealias Question = GroupHostFacts.Question
        for (post, expected): (String, Question) in [
            ("Codex 现在还剩多少额度？", .quota(.codex)),
            ("請幫我查一下 Antigravity 的額度還剩多少？", .quota(.antigravity)),
            ("Gemini の残り枠はどれくらいですか？", .quota(.gemini)),
            ("  How much CLAUDE quota is left? ", .quota(.claude)),
            ("What's my remaining Codex quota?", .quota(.codex)),
            ("Concertino 现在用的是什么语言？", .language),
            ("Concertino の外観モードは？", .appearance)
        ] {
            try expect(Question(post) == expected, "An exact snapshot request: " + post)
        }
        for other in ["", "还剩多少额度？", "那它还剩多少？", "流量还剩多少？", "Codex 今日用了多少 token？",
                      "Codex 还剩多少额度，顺便安排一下", "Gemini 额度还剩多少？\n算了", "请刷新 Codex 再答",
                      "告诉我昨天 Codex 还剩多少额度", "翻译：Codex 还剩多少额度？", "> Codex 还剩多少额度？",
                      "‘How much Codex quota is left?’", "Don't check how much Codex quota is left",
                      "@All Codex 还剩多少额度", "Codex 还剩多少额度？\u{200B}", "What language is my app using?",
                      "Change Concertino's appearance mode", "Claude の残り枠は？答えないで"] {
            try expect(Question(other) == nil, "Never infer a snapshot from " + other)
        }
        let now = Date()
        func sample(_ minutes: Int, _ used: Double, _ age: Double = 0, _ until: Double = 2400, _ group: String = "") -> Quota {
            Quota(minutes: minutes, usedPercent: used, resets: now.addingTimeInterval(until),
                  observed: now.addingTimeInterval(-age), group: group)
        }
        var usage = Profile()
        usage.available = true
        usage.quotas = [sample(300, 33), sample(10080, 79, 3601), sample(1440, 50, 1), sample(1440, 62, 0, 0)]
        store.library.profiles[.codex] = usage
        func balances(_ pool: GroupHostFacts.Pool) throws -> [String: [LocalCommand.Object]] {
            guard let encoded = GroupHostFacts.observation(.quota(pool), store: store, now: now),
                  let value = try JSONSerialization.jsonObject(with: Data(encoded.utf8)) as? LocalCommand.Object,
                  let pools = value["remaining_quota"] as? [String: [LocalCommand.Object]] else { throw GroupIssue.invalid }
            return pools
        }
        let codex = try balances(.codex)
        let rows = codex["Codex"] ?? []
        try expect(codex.count == 1 && rows.count == 2 && rows[0]["remaining_percent"] as? Double == 67 &&
                   rows[1]["remaining_percent"] as? Double == 21 && rows[1]["last_known"] as? Bool == true &&
                   rows[1]["observed"] != nil, "Never restore an older reset window or misstate stale data as live")
        let live = AntigravityCLI.QuotaReport(gemini: [sample(300, 99.5, 0, 600, "Gemini")],
                                                 claude: [sample(300, 4, 0, 300, "Claude + GPT")])
        store.acceptAntigravityReport(live, manual: false) { nil }
        let gemini = try balances(.gemini), claude = try balances(.claude)
        try expect(gemini.count == 1 && gemini["Gemini"]?.first?["remaining_percent"] as? Double == 0.5 &&
                   claude.count == 1 && claude["Claude"]?.first?["remaining_percent"] as? Double == 96 &&
                   claude["Claude"]?.first?["last_known"] as? Bool == false, "Keep live pools and partial balances distinct")
        store.acceptAntigravityReport(nil, manual: true) { nil }
        let fallback = try balances(.antigravity)
        try expect(fallback.count == 2 && fallback.values.allSatisfy { $0.first?["last_known"] as? Bool == true },
                   "A failed refresh changes freshness, never the last observed balance")
        let boundary = GroupHostTurn.Prepared(instructions: "", payload: String(repeating: "x", count: 63_999))
        try expect(boundary.text.utf8.count == 64_000 && boundary.answering(with: "{}", language: "en") == nil,
                   "Discard optional evidence instead of rejecting an otherwise valid question")
    }
}
