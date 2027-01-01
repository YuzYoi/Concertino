import Foundation
@testable import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

@MainActor enum GroupHostBatchChecks {
    private static func until(_ reason: String, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !condition() {
            guard ContinuousClock.now < deadline else { throw AppCheckFailure(reason) }
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    private struct Input: Decodable {
        struct Exchange: Decodable {
            let user: String
            let host: String?
        }
        let recent: [Exchange]
        let quote: String?
        let preceding: [String]?
        let message: String
    }

    @MainActor private final class Call {
        var ready = false
        var requestingInput = false
        var followUp: CodexGroupFollowUp?
        var lookup: GroupHostLookup?
        var input: Input?
        var payload = ""
        var response: CheckedContinuation<String, Never>?

        @discardableResult func prepare(_ posts: [GroupMessage], quote: String? = nil) async throws -> Input {
            ready = true
            try await until("The client did not receive its input") { self.response != nil }
            guard let input else { throw AppCheckFailure("Missing host input") }
            try expect((input.preceding ?? []) + [input.message] == posts.map(\.text) && input.quote == quote,
                       "Only the expected messages, in submission order, may reach this host call")
            return input
        }

        func answer(_ result: String = #"{"reply":"收到。","assignments":[]}"#) {
            response?.resume(returning: result)
            response = nil
        }

        func supplement() async throws -> String? {
            guard let followUp else { throw AppCheckFailure("Missing live-turn input") }
            try await until("The active client did not hear about the next message") { followUp.takeNotification() }
            return try await followUp.prepare()
        }
    }

    @MainActor private final class Client {
        var calls: [Call] = []
        var inspected = 0
        var active = 0
        var peak = 0
        var deliveries: [(String, String)] = []
        var fixtureReplies: [String: String] = [:]
        private var closed = false

        func invoke(_ prepare: GroupShelf.PrepareHostInput, followUp: CodexGroupFollowUp?,
                    lookup: @escaping GroupHostLookup) async throws -> String {
            active += 1
            peak = max(peak, active)
            defer { active -= 1 }
            let call = Call()
            call.followUp = followUp
            call.lookup = lookup
            defer { call.lookup = nil }
            calls.append(call)
            try await until("Client initialization was never released") { call.ready || self.closed }
            guard !closed else { throw CancellationError() }
            call.requestingInput = true
            let prompt = try await prepare()
            guard !closed, let payload = prompt.split(separator: "\n").last else { throw CancellationError() }
            call.input = try JSONDecoder().decode(Input.self, from: Data(payload.utf8))
            call.payload = String(payload)
            // A native client may finish even after cancellation. Let the test
            // explicitly return a valid answer and check that it is discarded.
            return await withCheckedContinuation { call.response = $0 }
        }

        func next() async throws -> Call {
            try await until("A host call never started") { self.calls.count > self.inspected }
            defer { inspected += 1 }
            return calls[inspected]
        }

        func close() {
            closed = true
            for call in calls { call.answer() }
        }
    }

    @MainActor private final class Admissions {
        var attempts = 0
        var closed = 0
        var inputs = 0
        func input() -> String {
            inputs += 1
            return "approved"
        }
    }

    private static func expiryCheck() async throws {
        let admission = Admissions()
        let opening = GroupHostOpening(prepare: { await admission.input() }) { input in
            admission.attempts += 1
            return Task {
                defer { admission.closed += 1 }
                return try await input()
            }
        }
        opening.begin(limit: .zero)
        try await until("An unneeded client remained open") { admission.closed == 1 }
        try expect(admission.inputs == 0 && !opening.begin(), "An expired client has never received the message")
        let answer = try await opening.start().value
        try expect(answer == "approved" && admission.attempts == 2 && admission.inputs == 1,
                   "Only the new client receives input after the previous one expired")
    }

    @MainActor private final class EmptyClients {
        var launched = 0
        var admitted = 0
        var closed = 0
        var cold = 0
        var sent = [String]()
        var failBefore = false
        var failAfter = false
        var holdLogin = false
        var overlapping = false

        func answer(_ prepare: GroupShelf.PrepareHostInput) async throws -> String {
            guard let payload = try await prepare().split(separator: "\n").last else { throw GroupIssue.invalid }
            sent.append(try JSONDecoder().decode(Input.self, from: Data(payload.utf8)).message)
            if failAfter { throw GroupIssue.unavailable }
            return #"{"reply":"收到。","assignments":[],"calls":[]}"#
        }

        func open(_ wait: GroupHostPreparation.WaitForPost, _ prepare: GroupShelf.PrepareHostInput) async throws -> String {
            if launched != closed { overlapping = true }
            launched += 1
            defer { closed += 1 }
            do {
                try await until("Login did not finish") { !self.holdLogin || Task.isCancelled }
                try Task.checkCancellation()
                if failBefore { throw AntigravityGroupHost.LoginCheckFailed() }
                try await wait()
                admitted += 1
                return try await answer(prepare)
            } catch is CancellationError {
                // The process can outlive the cancellation signal.
                await Task.detached { try? await Task.sleep(for: .milliseconds(12)) }.value
                throw CancellationError()
            }
        }

        func fresh(_ prepare: GroupShelf.PrepareHostInput) async throws -> String {
            if launched != closed { overlapping = true }
            cold += 1
            return try await answer(prepare)
        }
    }

    private static func typingCheck(_ profile: GroupProfile, library: Library, defaults: UserDefaults,
                                    home: URL, host: GroupHost, side: UUID) async throws {
        let clients = EmptyClients()
        let shelf = GroupShelf(file: nil, hostClient: { _, prepare, _, _ in
            try await clients.fresh(prepare)
        }, prepareClient: { _, wait, prepare, _ in
            try await clients.open(wait, prepare)
        }, deliver: { _, _, _, _, _, _ in throw AppCheckFailure("Unexpected member delivery") })
        let store = AppStore(defaults: defaults, localIndex: LocalIndex(home: home), groupShelf: shelf,
                             fetchAntigravityQuota: { nil }, fetchCodexQuota: { nil })
        store.library = library
        let key = GroupDraftKey(group: profile.id, topic: nil)
        await shelf.load()
        try await shelf.save(profile, revision: 0)
        func edit(_ text: String) {
            var draft = GroupDraft()
            draft.replaceText(text, members: profile.members)
            shelf.edit(draft, at: key)
            shelf.prepareHostWhileTyping(at: key, store: store, language: "zh-Hans")
        }
        func submit(authorized: Bool = true) async throws -> UUID {
            let draft = shelf.draft(key)
            guard let room = shelf.room(key.group), let id = shelf.draftID(key),
                  shelf.takeDraft(key, id: id, enqueue: true) == draft,
                  await shelf.waitForDraftTurn(key, id: id) else { throw GroupIssue.stale }
            var unsaved: GroupDraft? = draft
            defer { shelf.finishDraft(key, id: id, failed: unsaved) }
            shelf.stopPreparing(at: key) // Composer disappeared during persistence.
            let choice = GroupChoice.choose(draft, in: room, available: [], discussion: true)
            let plan = try await GroupPlan.prepare(room: room, draft: draft, choice: choice,
                                                   topic: nil, language: "zh-Hans", store: store)
            try await shelf.submit(plan, store: store, draftID: id, authorized: { authorized })
            unsaved = nil
            return plan.id
        }
        func finish(_ id: UUID, _ expected: GroupReceipt.Phase = .replied) async throws {
            try await until("The claimed turn never completed") { shelf.running.isEmpty }
            try expect(shelf.room(key.group)?.message(id)?.receipts.first?.phase == expected, "Wrong final receipt")
        }
        for text in [" ", "@", "@All 请确认", "＠校对 你好", "只记录，明天开会"] { edit(text) }
        edit("")
        shelf.edit(GroupDraft(text: "恢复的草稿"), at: key)
        try expect(clients.launched == 0 && shelf.running.isEmpty, "No login on restore, mention, empty draft or note")
        edit("早点")
        try await until("No blank client") { clients.launched == 1 }
        edit("早点开会")
        try expect(clients.admitted == 0 && clients.sent.isEmpty && shelf.running.isEmpty &&
                   shelf.room(key.group)?.messages.isEmpty == true, "No model input or journal entry while typing")
        edit("早点开会 @")
        edit("早点开会")
        try await finish(submit())
        try expect(clients.launched == 1 && clients.cold == 1 && clients.sent == ["早点开会"] && !clients.overlapping,
                   "Removing @ cannot reopen a draft login or race the exiting process")
        edit("未发送")
        try await until("Second composition did not open") { clients.launched == 2 }
        shelf.lastTopic[key.group] = side
        try await until("Switching topics did not cancel the empty client") { clients.closed == 2 }
        shelf.lastTopic[key.group] = nil
        try expect(shelf.draft(key).text == "未发送" && clients.admitted == 0, "Changing topics stays local")
        edit("")
        edit("明天")
        try await until("Third composition did not open") { clients.launched == 3 }
        edit("明天下午三点。")
        try await finish(submit())
        try expect(clients.admitted == 1 && clients.sent.last == "明天下午三点。" && clients.cold == 1,
                   "Claiming survives clearing and losing focus; only the final submitted words are released")
        clients.holdLogin = true
        edit("很快发出")
        let quick = try await submit()
        try expect(shelf.room(key.group)?.message(quick) != nil && clients.admitted == 1, "Sending never waits for init")
        clients.holdLogin = false
        try await finish(quick)
        clients.failBefore = true
        edit("可重新连接")
        try await until("Failed startup not observed") { clients.closed == 5 }
        edit("可重新连接一次")
        try await finish(submit())
        try expect(clients.launched == 5 && clients.cold == 2, "An empty failure may recover on actual submit only")
        clients.failBefore = false
        clients.failAfter = true
        edit("不可重发")
        try await finish(submit(), .failed)
        try expect(clients.cold == 2 && clients.sent.filter { $0 == "不可重发" }.count == 1, "Never replay after input")
        clients.failAfter = false
        edit("保留我的草稿")
        try await until("Missing launch before revocation") { clients.launched == 7 }
        let count = shelf.room(key.group)?.messages.count
        do {
            _ = try await submit(authorized: false)
            throw AppCheckFailure("Revoked post accepted")
        } catch is CancellationError {}
        try await until("Failed save leaked the login") { clients.closed == 7 }
        try expect(shelf.room(key.group)?.messages.count == count && shelf.draft(key).text == "保留我的草稿" &&
                   clients.sent.count == 5 && !clients.overlapping, "Revoked send preserves the draft, never dispatches")

        edit("")
        let long = String(repeating: "文", count: GroupLongRequest.threshold / 3)
        edit(long)
        guard let room = shelf.room(key.group),
              let request = GroupLongRequest(shelf.draft(key), in: room, available: []),
              let choice = await request.resolve(in: room, discussion: true) else { throw GroupIssue.invalid }
        edit("@All 明天")
        shelf.prepareHostWhileTyping(at: key, store: store, language: "zh-Hans", resolved: (request, choice))
        try expect(clients.launched == 7, "Stale long-text preview cannot preconnect for a mention")
        edit(long)
        shelf.prepareHostWhileTyping(at: key, store: store, language: "zh-Hans", resolved: (request, choice))
        try await until("Valid long draft did not use its routing result") { clients.launched == 8 }
        shelf.cancelHostRequests()
        try await until("Source change leaked the login") { clients.closed == 8 }
        try expect(shelf.draft(key).text == long && clients.sent.count == 5, "Cancelling a source is local")
        let admission = Admissions()
        let expired = GroupHostPreparation(key: key, host: host, generation: 0, limit: .zero) { _, _, _, _ in
            await admission.input()
        }
        let answer = try await expired.use(prepare: { await admission.input() }, lookup: { _ in nil })
        try expect(answer == nil && admission.inputs == 0, "Use a fresh login after the empty process expires")

        edit("")
        clients.holdLogin = true
        edit("提交后停止")
        try await until("Missing protected launch") { clients.launched == 9 }
        let stop = try await submit()
        shelf.cancelHostRequests()
        clients.holdLogin = false
        try await finish(stop, .skipped)
        try await until("Revoked active turn leaked the client") { clients.closed == 9 }
        try expect(clients.sent.count == 5 && clients.cold == 2, "Stop after commit neither releases nor retries the input")

        edit("换管家")
        try await until("Missing launch before the host changes") { clients.launched == 10 }
        guard let live = shelf.room(key.group) else { throw GroupIssue.storage }
        var updated = live.profile
        updated.setHost(GroupHost(agent: .codex, model: "replacement", effort: "medium"))
        try await shelf.save(updated, revision: live.revision)
        try await until("Host change did not close the empty client") { clients.closed == 10 }
        edit("")
        edit("新管家")
        try await finish(submit())
        try expect(clients.launched == 10 && clients.cold == 3 && clients.sent.last == "新管家",
                   "Changing to a Codex host never reuses an Antigravity launch")
    }

    private static func loginCheck() async throws {
        for mode in ["recover", "still-out", "after-input", "cold", "cancel"] {
            let admission = Admissions()
            let opening = GroupHostOpening(prepare: { await admission.input() }) { input in
                admission.attempts += 1
                let first = admission.attempts == 1
                return Task {
                    defer { admission.closed += 1 }
                    if first || mode == "still-out" {
                        if mode == "after-input" { _ = try await input() }
                        throw AntigravityGroupHost.LoginCheckFailed()
                    }
                    return try await input()
                }
            }
            if mode != "cold" {
                opening.begin()
                if mode != "after-input" {
                    try await until("Speculative login did not finish") { admission.closed == 1 }
                    try expect(admission.attempts == 1 && admission.inputs == 0, "Never recover ahead of the turn")
                }
            }
            let result = opening.start()
            if mode == "cancel" { result.cancel() }
            do {
                let answer = try await result.value
                try expect(mode == "recover" && answer == "approved", "A real login is still required")
            } catch is AntigravityGroupHost.LoginCheckFailed where ["cold", "still-out", "after-input"].contains(mode) {
            } catch is CancellationError where mode == "cancel" {}
            try expect(admission.attempts == (["recover", "still-out"].contains(mode) ? 2 : 1) &&
                       admission.inputs == (["recover", "after-input"].contains(mode) ? 1 : 0),
                       "Check a speculative failure once at admission, never replay data: \(mode)")
        }
    }

    private static func checkHostBudget(quoting quote: UUID?, manager: GroupHost, room: GroupRoom,
                                        shelf: GroupShelf, store: AppStore) async throws {
        let language = "zh-Hans"
        let source = GroupMessage(topic: nil, text: "?", replyTo: quote)
        let turn = GroupHostTurn(host: manager, post: source, room: room, store: store, shelf: shelf)
        // This synthetic post is outside the journal, so its prompt has no optional history.
        let prompt = try await turn.prompt(in: room, language: language)
        let seats = try await turn.checkedSeats()
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let portraits = try encoder.encode(GroupHostTurn.Portraits.reserve).count - encoder.encode(turn.portraits).count
        let reserve = seats.reduce(portraits) { total, seat in
            let status = "no_known_turn".utf8.count - seat.status.utf8.count
            let activity = "waitingForApproval".utf8.count - seat.activity.rawValue.utf8.count
            let portrait = ScoreTheme.longestPortrait.utf8.count - (seat.avatar?.utf8.count ?? 0)
            return total + status + activity + portrait
        }
        let budget = 64_000 - prompt.utf8.count + source.text.utf8.count - reserve
        try expect(budget > 50_000 && !seats.isEmpty, "Host quotes use the host envelope, not a member's quote limit")
        let available = shelf.available(in: room, store: store)
        func choice(_ draft: GroupDraft) -> GroupChoice {
            GroupChoice.choose(draft, in: room, available: available, discussion: true, language: language)
        }
        for prefix in ["", "说明\n\"\\"] {
            let encoded = try JSONEncoder().encode(prefix).count - 2
            let text = prefix + String(repeating: "x", count: budget - encoded)
            let valid = GroupDraft(text: text, quoting: quote)
            let oversized = GroupDraft(text: text + "x", quoting: quote)
            let previous = choice(valid)
            try expect(previous.kind == .host && !choice(oversized).ready,
                       "One byte past the full encoded host input must block sending")
            if quote != nil {
                try expect(choice(GroupDraft(text: oversized.text)).kind == .host, "Removing the quote restores sending")
            }
            let allowed = GroupLongRequest(valid, in: room, available: available, language: language)
            let blocked = GroupLongRequest(oversized, in: room, available: available, language: language)
            try expect(allowed?.canSubmitWhilePending == (quote == nil) && blocked?.canSubmitWhilePending == false,
                       "Return immediately after paste cannot bypass the host input limit or discard a quotation")
            try expect(choice(GroupDraft(text: "只记录，" + oversized.text, quoting: quote)).kind == .note,
                       "A local note never needs room in a host prompt")
            let plan = try await GroupPlan.prepare(room: room, draft: valid, choice: previous, topic: nil,
                                                   language: language, store: store)
            try expect(plan.message.text == text && plan.message.replyTo == quote, "The last valid input stays intact")
            do {
                _ = try await GroupPlan.prepare(room: room, draft: oversized, choice: previous, topic: nil,
                                                language: language, store: store)
                throw AppCheckFailure("A stale host choice accepted an oversized message")
            } catch GroupIssue.context {}
        }
        try expect(shelf.room(room.id) == room, "Preflight never journals a post or changes an existing receipt")
    }

    private static func legacyBroadcast(_ profile: GroupProfile, file: URL) async throws {
        // A pre-upgrade post can look exactly like a new broadcast. Its journal
        // never recorded the host that the user agreed to include.
        let receipts = profile.members.map {
            GroupReceipt(id: UUID(), memberID: $0.id, alias: $0.alias, context: [], phase: .replied)
        }
        let post = GroupMessage(topic: nil, text: "@All 核对旧版本 OLD72。", receipts: receipts)
        let messages = [post] + profile.members.map {
            GroupMessage(topic: nil, text: "旧记录 LEGACY59。", author: $0, replyTo: post.id)
        }
        let archive = GroupArchive(file: file, exclusive: true), encoder = JSONEncoder()
        let rows = try messages.map { GroupArchive.Entry(id: $0.id, data: try encoder.encode($0)) }
        _ = try await archive.commit(id: profile.id, expectedRevision: 0, header: encoder.encode(profile), entries: rows)
        await archive.close()
    }

    // Replay through the journal, routing and the actual host input builder.
    // Only the two client boundaries are simulated. In particular, two named
    // recipients and @All have the same people but different audiences.
    private static func replayHistory(_ base: GroupProfile, first: Session, side: UUID,
                                      home: URL, defaults: UserDefaults) async throws {
        let client = Client()
        defer { client.close() }
        let file = home.appendingPathComponent("History/Groups.sqlite3")
        let shelf = GroupShelf(file: file, hostClient: { _, prepare, followUp, lookup in
            try await client.invoke(prepare, followUp: followUp, lookup: lookup)
        }, deliver: { session, _, prompt, _, _, _ in
            guard let reply = client.fixtureReplies[session.id] else { throw GroupIssue.invalid }
            client.deliveries.append((session.id, prompt))
            return reply
        })
        let store = AppStore(defaults: defaults, localIndex: LocalIndex(home: home), groupShelf: shelf,
                             fetchAntigravityQuota: { nil }, fetchCodexQuota: { nil })
        let uuid = UUID().uuidString.lowercased()
        let second = Session(agent: .codex, uuid: uuid, title: "开发", roots: [home.path], updated: .now,
                             archived: false, isChild: false, isSideChat: false, projectID: nil,
                             sourceFile: home.appendingPathComponent(".codex/sessions/\(uuid).jsonl"),
                             codexDirectory: home.path, codexProjectID: "project")
        var library = Library()
        library.sessions = [first, second]
        library.projects = [Project(path: home.path, agents: [.codex], sessions: library.sessions)]
        store.library = library
        var profile = base
        let unavailable = profile.unavailableMemberMotifs()
        guard let motif = (0..<ScoreTheme.count).first(where: { !unavailable.contains($0) }),
              profile.set(GroupMember(session: second, directory: home.path, alias: "开发", role: "",
                                      motif: motif, participation: .smart, joinedAfter: 0)) else {
            throw AppCheckFailure("Both fixture members need distinct available portraits")
        }
        try await legacyBroadcast(profile, file: file)
        await shelf.load()
        func room() throws -> GroupRoom {
            guard let room = shelf.room(base.id) else { throw GroupIssue.storage }
            return room
        }
        func drain() async throws {
            try await until("Memory replay did not settle") { !shelf.running.contains(base.id) }
            try expect(shelf.issue == nil && client.inspected == client.calls.count, "Unexpected host call in replay")
        }
        func post(_ text: String, topic: UUID?, quote: GroupMessage? = nil) async throws -> GroupMessage {
            let state = try room()
            var draft = GroupDraft(quoting: quote?.id)
            draft.replaceText(text, members: state.profile.members)
            let choice = GroupChoice.choose(draft, in: state, available: shelf.available(in: state, store: store),
                                            topic: topic, discussion: true)
            let plan = try await GroupPlan.prepare(room: state, draft: draft, choice: choice, topic: topic,
                                                   language: "zh-Hans", store: store)
            try await shelf.submit(plan, store: store)
            return plan.message
        }
        @discardableResult
        func ask(_ text: String, topic: UUID? = nil, quote: GroupMessage? = nil,
                 response: String = #"{"reply":"收到。","assignments":[]}"#, file: Bool = false) async throws -> String {
            let message = try await post(text, topic: topic, quote: quote)
            let call = try await client.next()
            try await call.prepare([message], quote: quote?.visibleText)
            if file {
                let request = #"{"reply":"","assignments":[],"calls":[{"action":"file.read","arguments":"{\"path\":\"sample.txt\"}"}]}"#
                let answer = try await call.lookup?(request)
                try expect(answer?.contains("BOOK71") == true, "The current post explicitly requests a fixture file")
            }
            call.answer(response)
            try await drain()
            try expect(try room().messages.contains { $0.replyTo == message.id && $0.host != nil },
                       "Expected a durable host answer")
            return call.payload
        }
        func replies(to message: GroupMessage) async throws -> [GroupMessage] {
            try await drain()
            let rows = try room().messages.filter { $0.replyTo == message.id && $0.author != nil }
            try expect(rows.count == client.fixtureReplies.count &&
                       Set(rows.map(\.text)) == Set(client.fixtureReplies.values),
                       "Missing answer to \(message.text), got \(rows.map(\.text)); \(try room().message(message.id)?.receipts.map(\.phase) ?? [])")
            return rows
        }
        var failures: [String] = []
        func check(_ label: String, _ payload: String, includes: [String] = [], excludes: [String] = []) {
            for marker in includes where !payload.contains(marker) { failures.append("\(label) missing \(marker)") }
            for marker in excludes where payload.contains(marker) { failures.append("\(label) leaked \(marker)") }
        }
        func reload() async throws {
            let snapshot = try room(), count = client.calls.count, deliveries = client.deliveries.count
            await shelf.load(retry: true)
            try expect(try room() == snapshot && client.calls.count == count && client.deliveries.count == deliveries,
                       "Reopen must preserve history without dispatch")
        }

        try expect(try room().messages.count == 3, "Missing legacy fixture")
        check("legacy broadcast", try await ask("决定：本轮只修导出，验收代号 MOON98。"), excludes: ["OLD72", "LEGACY59"])
        client.fixtureReplies = [first.id: "导出仍有错位，编号 FISH72。", second.id: "启动已达标，记录 BIRD15。"]
        let all = try await post("@All 报一下你们各自的进度。", topic: nil)
        _ = try await replies(to: all)
        let shared = ["FISH72", "BIRD15"]
        check("follow-up", try await ask("刚才两个人说的，哪一项还没过？"), includes: shared)
        try await reload()
        check("reopened broadcast", try await ask("现在还差哪一步？"), includes: shared)
        check("another topic", try await ask("排期定在周三，标记 RAIN60。", topic: side), excludes: shared + ["MOON98"])
        client.fixtureReplies = [first.id: "排期已定 SAIL83。", second.id: "收到排期 WIND24。"]
        _ = try await replies(to: post("@All 排期都看过了吗？", topic: side))
        check("side broadcast", try await ask("大家都确认了吗？", topic: side),
              includes: ["SAIL83", "WIND24"], excludes: shared + ["MOON98"])
        try await ask("决定：封面采用海蓝色，色号 AQUA06。")
        client.fixtureReplies = [first.id: "私下确认编号 MANGO09。"]
        let named = try await post("@校对 单独核对 LIME02。", topic: nil)
        let answers = try await replies(to: named)
        guard let reply = answers.first else { throw AppCheckFailure("Missing named answer") }
        client.fixtureReplies = [first.id: "内部校样 CORAL08。", second.id: "内部版本 PEAR17。"]
        _ = try await replies(to: post("@校对 @开发 分别说一下内部编号 PEACH66。", topic: nil))
        let directed = ["MANGO09", "LIME02", "PEACH66", "CORAL08", "PEAR17", "RAIN60", "SAIL83", "WIND24"]
        check("named recipients", try await ask("还有公开的消息吗？"), excludes: directed)
        check("explicit quote", try await ask("这条回复的编号是什么？", quote: reply,
              response: #"{"reply":"这一条是 MANGO09。","assignments":[]}"#),
              includes: ["MANGO09"], excludes: Array(directed.dropFirst()))
        try Data("BOOK71".utf8).write(to: home.appendingPathComponent("sample.txt"))
        let privateFacts = directed + ["sample.txt", "BOOK71"]
        check("after quote", try await ask("请读 sample.txt", response: #"{"reply":"文件里是 BOOK71。","assignments":[]}"#,
              file: true), excludes: directed)
        try await reload()
        check("after lookup", try await ask("最近进度如何？"), excludes: privateFacts)

        let count = client.deliveries.count
        try await ask("请安排两项只读检查，校对查术语，开发查启动时间。",
                      response: #"{"reply":"安排两项检查。","assignments":[{"member":1,"task":"独立只读核对术语"},{"member":2,"task":"独立只读检查启动时间"}]}"#)
        let pending = try room()
        guard let proposal = pending.lastReply(topic: nil) else { throw AppCheckFailure("No pending proposal") }
        let approved = try GroupPlan.execution(for: proposal, in: pending, language: "zh-Hans", store: store)
        try expect(approved.targets.count == 2 && client.deliveries.count == count, "No execution before approval")
        client.fixtureReplies = [first.id: "术语一致 JADE14。", second.id: "启动耗时合格 PLUM09。"]
        try await shelf.submit(approved, store: store)
        _ = try await replies(to: approved.message)
        try await reload()
        let results = ["JADE14", "PLUM09"]
        check("approved work", try await ask("两项检查各自的结果呢？"), includes: results, excludes: privateFacts)
        for turn in 1...7 { try await ask("再看一下第\(turn)页。") }
        try await ask("请看这段样文。" + String(repeating: "示例", count: 2020))
        try await reload()
        check("decision", try await ask("之前的验收代号是什么？"), includes: ["MOON98", "AQUA06"], excludes: privateFacts)
        try await ask("更正：验收代号改为 SUN43，本轮仍不发布。")
        for turn in 1...7 { try await ask("再看第\(turn)幅图。") }
        try await reload()
        check("correction", try await ask("最后采用哪个代号？封面色号呢？"),
              includes: ["SUN43", "AQUA06"], excludes: privateFacts + ["MOON98"])
        let revision = try await post("更正：验收代号改为 LAND25。", topic: nil)
        let mixed = try await client.next()
        let lookup = try await post("请查一下成员名单。", topic: nil)
        try await mixed.prepare([revision, lookup])
        let members = #"{"reply":"","assignments":[],"calls":[{"action":"members","arguments":"{}"}]}"#
        let snapshot = try await mixed.lookup?(members)
        try expect(snapshot?.contains("members") == true, "Check the roster in the same turn as the correction")
        mixed.answer(#"{"reply":"LAND25，当前名单 TOOL27。","assignments":[],"calls":[]}"#)
        try await drain()
        try await reload()
        check("decision next to lookup", try await ask("验收代号是什么？"), includes: ["LAND25", "AQUA06"],
              excludes: privateFacts + ["SUN43", "MOON98", "TOOL27", lookup.text])
        client.fixtureReplies = [first.id: "复检通过 OAK84。", second.id: "没有新增异常 ASH37。"]
        _ = try await replies(to: post("@All 最后一次复检完成了吗？", topic: nil))
        check("current host", try await ask("复检结论呢？"), includes: ["OAK84", "ASH37"], excludes: privateFacts)
        // Both kinds of public reports can otherwise reintroduce an old
        // decision when it or its replacement leaves the recent exchanges.
        for approval in [false, true] {
            let old = approval ? "PINE93" : "TREE82", new = approval ? "GOLD25" : "PEACH57"
            let independent = approval ? "LAYOUT62" : "LAYOUT14"
            try await ask("决定：交付口令为 \(old)。")
            let short = "仍是 \(old)。"
            let long = String(repeating: "检查结束。", count: 110) + "交付口令为 \(old)。"
            client.fixtureReplies = [first.id: approval ? long : short, second.id: "版面无误 \(independent)。"]
            if approval {
                try await ask("请按交付口令 \(old) 安排校对和开发分别核对口令和版面。",
                              response: #"{"reply":"按 PINE93 核验。","assignments":[{"member":1,"task":"核对交付口令 PINE93","after":[]},{"member":2,"task":"核对版面","after":[]}]}"#)
                let state = try room()
                guard let suggestion = state.lastReply(topic: nil) else { throw GroupIssue.stale }
                let work = try GroupPlan.execution(for: suggestion, in: state, language: "zh-Hans", store: store)
                try await shelf.submit(work, store: store)
                _ = try await replies(to: work.message)
            } else {
                _ = try await replies(to: post("@All 核对好了吗？", topic: nil))
            }
            try await reload()
            check("report before revision", try await ask("两项检查结果呢？"), includes: [old, independent])
            check("report at revision", try await ask("更正：交付口令改为 \(new)。"), includes: [new, independent], excludes: [old])
            for item in ["决定：周五开会。", "决定：封面采用蓝色。", "决定：本周不发布。", "决定：预算五千元。"] {
                try await ask(item)
            }
            for _ in 0..<8 { try await ask("再看一页。") }
            try await reload()
            check("report after revision", try await ask("现在用的代称是什么？"),
                  includes: [new, independent], excludes: [old] + privateFacts)
        }
        let previous = try room()
        var changed = previous.profile
        guard let host = changed.host(in: nil) else { throw AppCheckFailure("Missing original host") }
        changed.setHost(GroupHost(agent: host.agent, model: host.model, effort: host.effort))
        try await shelf.save(changed, revision: previous.revision)
        try await reload()
        check("replacement host", try await ask("还有之前的决定吗？"),
              excludes: shared + results + privateFacts + ["MOON98", "SUN43", "LAND25", "TOOL27", "AQUA06", "OAK84", "ASH37"])
        try expect(failures.isEmpty, failures.joined(separator: ", "))
    }

    static func run() async throws {
        try await expiryCheck()
        try await loginCheck()
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let suite = "GroupHostBatchChecks." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let client = Client()
        defer { client.close() }
        let shelf = GroupShelf(file: home.appendingPathComponent("Archive/Groups.sqlite3"), hostClient: { _, prepare, followUp, lookup in
            try await client.invoke(prepare, followUp: followUp, lookup: lookup)
        }, deliver: { session, _, prompt, _, _, _ in
            client.deliveries.append((session.id, prompt))
            return "已完成校对。"
        })
        let store = AppStore(defaults: defaults, localIndex: LocalIndex(home: home), groupShelf: shelf,
                             fetchAntigravityQuota: { nil }, fetchCodexQuota: { nil })
        let uuid = UUID().uuidString.lowercased()
        let session = Session(agent: .codex, uuid: uuid, title: "校对", roots: [home.path], updated: .now,
                              archived: false, isChild: false, isSideChat: false, projectID: nil,
                              sourceFile: home.appendingPathComponent(".codex/sessions/\(uuid).jsonl"),
                              codexDirectory: home.path, codexProjectID: "project")
        var library = Library()
        library.sessions = [session]
        library.projects = [Project(path: home.path, agents: [.codex], sessions: [session])]
        store.library = library
        var profile = GroupProfile(title: "编辑部", motif: 0)
        let side = GroupTopic("排期")
        profile.topics = [side]
        profile.set(GroupMember(session: session, directory: home.path, alias: "校对", role: "",
                                motif: 0, participation: .smart, joinedAfter: 0))
        let host = GroupHost(agent: .antigravity, model: "batch-test", effort: "medium")
        profile.setHost(host)
        try await replayHistory(profile, first: session, side: side.id, home: home, defaults: defaults)
        let id = profile.id
        try await typingCheck(profile, library: library, defaults: defaults, home: home, host: host, side: side.id)
        await shelf.load()
        try await shelf.save(profile, revision: 0)

        func room() throws -> GroupRoom {
            guard let room = shelf.room(id) else { throw GroupIssue.storage }
            return room
        }
        func post(_ text: String, topic: UUID? = nil, quote: UUID? = nil,
                  authorized: @escaping @MainActor () -> Bool = { true }) async throws -> GroupMessage {
            let snapshot = try room()
            var draft = GroupDraft(quoting: quote)
            draft.replaceText(text, members: snapshot.profile.members)
            let choice = GroupChoice.choose(draft, in: snapshot, available: shelf.available(in: snapshot, store: store),
                                            topic: topic, discussion: true)
            try expect(choice.ready, "Unroutable batch fixture: " + text)
            let plan = try await GroupPlan.prepare(room: snapshot, draft: draft, choice: choice, topic: topic,
                                                   language: "zh-Hans", store: store)
            try await shelf.submit(plan, store: store, authorized: authorized)
            try expect(try room().message(plan.id)?.text == text, "Every post is durable before the host answers")
            return plan.message
        }
        func drain() async throws {
            try await until("Unexpected extra client call or blocked delivery") { !shelf.running.contains(id) }
            try expect(shelf.issue == nil && client.inspected == client.calls.count, "No duplicate host calls")
        }

        let a = try await post("周五的编辑会几点？")
        let first = try await client.next()
        let b = try await post("会在哪里开？")
        let outside = try await post("下期周刊的截稿日？", topic: side.id)
        let parallel = try await client.next()
        let c = try await post("需要带什么资料？")
        let pending = try room()
        try expect(pending.messages.map(\.id) == [a.id, b.id, outside.id, c.id] &&
                   pending.messages.allSatisfy { $0.receipts.first?.phase == .queued },
                   "Distinct queued posts survive while both clients initialize")
        let otherInput = try await parallel.prepare([outside])
        try expect(otherInput.recent.isEmpty, "The other conversation must not inherit this conversation's posts")
        parallel.answer()
        try await until("Independent conversation blocked during initialization") {
            shelf.room(id)?.lastReply(topic: side.id)?.replyTo == outside.id
        }
        let combined = try await first.prepare([a, b, c])
        try expect(combined.recent.isEmpty, "The other conversation's answer is private")
        let follow = try await post("那就照这个时间。")
        let subsequent = try await client.next()
        subsequent.ready = true
        try await until("Client never requested its follow-up") { subsequent.requestingInput }
        try expect(subsequent.input == nil && client.calls.count == 3,
                   "A follow-up may sign in, but cannot read the conversation before the first answer commits")
        first.answer(#"{"reply":"周五三点，二楼，带样稿。","assignments":[]}"#)
        let later = try await subsequent.prepare([follow])
        let originals = [a, b, c].map(\.text).joined(separator: "\n")
        try expect(later.recent.map(\.user) == [originals] && later.recent.map(\.host) == ["周五三点，二楼，带样稿。"],
                   "The next turn sees the complete exchange exactly once")
        subsequent.answer()
        try await drain()
        let saved = try room()
        let answers = saved.timeline(topic: nil).filter { $0.host == host }
        try expect(answers.map(\.replyTo) == [c.id, follow.id] && answers.first?.precedingPosts == [a.id, b.id] &&
                   [a, b, c, follow].allSatisfy { saved.message($0.id)?.receipts.first?.phase == .replied },
                   "One shared answer and one later answer settle all four individual receipts")

        let active = try await post("请确认下一次会议。")
        let busy = try await client.next()
        try await busy.prepare([active])
        let correction = try await post("改到下周。")
        let early = try await client.next()
        early.ready = true
        try await until("Early login did not reach the input gate") { early.requestingInput }
        let separate = try await post("这一期印多少本？", topic: side.id)
        let urgent = try await client.next()
        let sideInput = try await urgent.prepare([separate])
        try expect(early.input == nil && sideInput.recent.map(\.user) == [outside.text] && client.peak == 2,
                   "Another conversation gets the spare client without taking any private follow-up")
        urgent.answer()
        busy.answer()
        let resumed = try await client.next()
        let resumedInput = try await resumed.prepare([correction])
        try expect(resumedInput.recent.last?.user == active.text && !resumedInput.recent.contains { $0.user == separate.text },
                   "Resuming a preempted follow-up retains only its own history")
        resumed.answer()
        try await drain()
        try expect(client.active == 0 && client.peak == 2, "Preparing a following turn never creates a third client")

        let proposal = #"{"reply":"我建议请校对处理。","assignments":[{"member":1,"task":"检查页码"}]}"#
        func approve(excluding privatePosts: [GroupMessage], previousCalls: Int) async throws {
            try await drain()
            let snapshot = try room()
            guard let answer = snapshot.lastReply(topic: nil), let summary = answer.proposal?.summary else {
                throw AppCheckFailure("Missing reviewable host proposal")
            }
            let approved = try GroupPlan.execution(for: answer, in: snapshot, language: "zh-Hans", store: store)
            let review = try GroupPlan(room: snapshot, draft: .init(text: "@校对 看看这份安排", quoting: answer.id),
                                       topic: nil, recipientIDs: [profile.members[0].id], language: "zh-Hans", store: store)
            try expect(review.targets.first?.prompt.contains("检查页码") == true && review.sequence == nil &&
                       review.targets.first?.receipt.context == [answer.id], "Quoting a proposal includes visible tasks but never approves them")
            guard let manager = answer.host else { throw AppCheckFailure("Missing group host") }
            let question = GroupMessage(topic: nil, text: "说说这份安排。", replyTo: answer.id)
            let conversation = GroupHostTurn(host: manager, post: question, room: snapshot, store: store, shelf: shelf)
            let prompt = try await conversation.prompt(in: snapshot, language: "zh-Hans")
            let input = try JSONDecoder().decode(Input.self, from: Data((prompt.split(separator: "\n").last ?? "").utf8))
            try expect(input.quote == answer.visibleText && conversation.posts == [question.text],
                       "Quoted assignments are conversation context, never a new access grant")
            if previousCalls == 0 {
                for quote: UUID? in [nil, answer.id] {
                    try await checkHostBudget(quoting: quote, manager: manager, room: snapshot, shelf: shelf, store: store)
                }
            }
            try expect(client.deliveries.count == previousCalls && approved.targets.count == 1,
                       "Neither the proposal nor its preview authorizes delivery")
            let target = approved.targets[0]
            try expect(approved.goal == summary && target.prompt.contains("检查页码") &&
                       (privatePosts + [answer]).allSatisfy { !target.prompt.contains($0.text) } &&
                       target.receipt.context.isEmpty, "The member receives only the reviewed work, never the host's chat")
            try await shelf.submit(approved, store: store)
            try await drain()
            try expect(client.deliveries.count == previousCalls + 1 && client.deliveries.last?.0 == session.id &&
                       client.deliveries.last?.1 == target.prompt, "Approval delivers exactly the reviewed request once")
        }
        let primary = try await post("可以核对一下内审编号 731 的原稿吗？")
        let planning = try await client.next()
        let supplement = try await post("备注编号 948 的那份呢？")
        try await planning.prepare([primary, supplement])
        planning.answer(proposal)
        try await approve(excluding: [primary, supplement], previousCalls: 0)

        let before = try await post("还有一件事。")
        let opening = try await client.next()
        let named = try await post("@校对 只查第 628 页。")
        let after = try await post("另外，封面谁负责？")
        let quoted = try await post("按照这个编号检查。", quote: primary.id)
        let beforeInput = try await opening.prepare([before])
        try expect(beforeInput.recent.last?.user == primary.text + "\n" + supplement.text,
                   "The host retains the original questions after approval")
        opening.answer()
        let intervening = try await client.next()
        let afterInput = try await intervening.prepare([after])
        try expect(!afterInput.recent.contains { $0.user.contains("628") }, "Directed posts stay outside host history")
        intervening.answer()
        let quoting = try await client.next()
        try await quoting.prepare([quoted], quote: primary.text)
        quoting.answer(proposal)
        try await approve(excluding: [quoted, primary, supplement, named], previousCalls: 2)
        try expect(client.deliveries[1].1.contains("628") && named.addressedHost == nil,
                   "A direct mention reaches the selected member outside the host batch")

        let pendingA = try await post("先检查附录。")
        let cancelled = try await client.next()
        let pendingB = try await post("也看一下目录。")
        try await cancelled.prepare([pendingA, pendingB])
        let queued = try await post("稍后处理封底。")
        let queuedClient = try await client.next()
        try expect(shelf.sharesHostReply(pendingA.id) && shelf.sharesHostReply(pendingB.id) &&
                   !shelf.sharesHostReply(queued.id), "Only the two posts already sent share a stop action")
        shelf.stopAfterCurrent(id, plan: queued.id)
        shelf.stopAfterCurrent(id, plan: pendingB.id)
        cancelled.answer(proposal)
        try await drain()
        let final = try room()
        let stopped = [pendingA, pendingB, queued].map(\.id)
        try expect([pendingA, pendingB].allSatisfy { final.message($0.id)?.receipts.first?.phase == .ended } &&
                   queuedClient.input == nil && final.message(queued.id)?.receipts.first?.phase == .skipped &&
                   !final.messages.contains { $0.replyTo.map(stopped.contains) == true } && client.deliveries.count == 3,
                   "Stopping a shared request or a queued post discards late answers without launching work")
        let calls = client.calls.count
        await shelf.load(retry: true)
        try expect(try room() == final && shelf.running.isEmpty && client.calls.count == calls &&
                   client.deliveries.count == 3, "Reopening preserves batch links and never replays requests")

        let waitingOn = try await post("上一期的校样呢？")
        let earlierClient = try await client.next()
        try await earlierClient.prepare([waitingOn])
        let permission = Progress(totalUnitCount: 1)
        let revoked = try await post("再查一下下一期。", authorized: { !permission.isCancelled })
        let unused = try await client.next()
        unused.ready = true
        try await until("Follow-up never reached its input gate") { unused.requestingInput }
        permission.cancel()
        earlierClient.answer()
        try await drain()
        try await until("A revoked client did not close") { client.active == 0 }
        let revokedRoom = try room()
        try expect(unused.input == nil && revokedRoom.message(revoked.id)?.receipts.first?.phase == .skipped &&
                   revokedRoom.message(waitingOn.id)?.receipts.first?.phase == .replied &&
                   !revokedRoom.messages.contains { $0.replyTo == revoked.id },
                   "Revoking a waiting follow-up keeps its post local without a replacement client or reply")

        let neverSent = try await post("暂时不发给管家。")
        let openingClient = try await client.next()
        shelf.cancelHostRequests()
        try await drain()
        let cancelledRoom = try room()
        try expect(openingClient.input == nil && cancelledRoom.message(neverSent.id)?.receipts.first?.phase == .skipped,
                   "Stopping before client initialization must keep the message local")

        var codex = cancelledRoom.profile
        codex.setHost(GroupHost(agent: .codex, model: "amendments", effort: "medium"))
        try await shelf.save(codex, revision: cancelledRoom.revision)
        let meeting = try await post("编辑会下午三点开始。")
        let activeTurn = try await client.next()
        try await activeTurn.prepare([meeting])
        let time = try await post("往后推半小时。")
        let location = try await post("地点改在三楼。")
        guard let extra = try await activeTurn.supplement() else { throw AppCheckFailure("Missing correction") }
        try expect(extra.contains(time.text) && extra.contains(location.text) && !extra.contains(meeting.text) &&
                   !extra.contains(outside.text) && shelf.sharesHostReply(time.id),
                   "An amendment contains only newly posted text, in the same conversation")
        let timeCorrection = try await post("再提前十分钟。")
        guard let latest = try await activeTurn.supplement() else { throw AppCheckFailure("Missing second correction") }
        try expect(latest.contains(timeCorrection.text) && !latest.contains(time.text) && !latest.contains(location.text) &&
                   !latest.contains(meeting.text), "An acknowledged correction must not be repeated in the next one")
        activeTurn.answer(#"{"reply":"三点二十，三楼。","assignments":[]}"#)
        try await drain()
        let corrected = try room()
        let correctedAnswer = corrected.lastReply(topic: nil)
        try expect(correctedAnswer?.replyTo == timeCorrection.id && correctedAnswer?.precedingPosts == [meeting.id, time.id, location.id] &&
                   [meeting, time, location, timeCorrection].allSatisfy { corrected.message($0.id)?.receipts.first?.phase == .replied },
                   "On acceptance, one answer covers the complete corrected turn")

        let earlier = try await post("请确认排期。")
        let rejecting = try await client.next()
        try await rejecting.prepare([earlier])
        let following = try await post("确认好了吗？")
        try expect(try await rejecting.supplement()?.contains(following.text) == true, "The follow-up should be offered")
        try await rejecting.followUp?.rejected()
        try expect(try room().message(following.id)?.receipts.first?.phase == .queued && !shelf.sharesHostReply(earlier.id),
                   "An explicit refusal restores only the follow-up")
        rejecting.answer()
        let resumedTurn = try await client.next()
        let restored = try await resumedTurn.prepare([following])
        try expect(restored.recent.last?.user == earlier.text, "The earlier answer survives a rejected follow-up")
        resumedTurn.answer()
        try await drain()

        let originalTime = try await post("下午二点。")
        let partiallyAccepted = try await client.next()
        try await partiallyAccepted.prepare([originalTime])
        let accepted = try await post("改到三点。")
        try expect(try await partiallyAccepted.supplement()?.contains(accepted.text) == true, "First correction is eligible")
        let refused = try await post("再延后十分钟。")
        try expect(try await partiallyAccepted.supplement()?.contains(refused.text) == true, "Second correction is eligible")
        try await partiallyAccepted.followUp?.rejected()
        let partial = try room()
        try expect(partial.message(accepted.id)?.receipts.first?.phase == .sending &&
                   partial.message(refused.id)?.receipts.first?.phase == .queued,
                   "Refusing a later amendment must keep the already accepted posts together")
        partiallyAccepted.answer()
        let nextTurn = try await client.next()
        let nextInput = try await nextTurn.prepare([refused])
        try expect(nextInput.recent.last?.user == originalTime.text + "\n" + accepted.text,
                   "The accepted amendment is context, never a second user dispatch")
        nextTurn.answer()
        try await drain()

        let uncertainPost = try await post("讨论一下装帧。")
        let unconfirmed = try await client.next()
        try await unconfirmed.prepare([uncertainPost])
        let amendment = try await post("还有纸张。")
        _ = try await unconfirmed.supplement()
        let lastCorrection = try await post("封面先不印。")
        _ = try await unconfirmed.supplement()
        unconfirmed.answer("malformed")
        try await drain()
        let ambiguous = try room()
        try expect([uncertainPost, amendment, lastCorrection].allSatisfy { ambiguous.message($0.id)?.receipts.first?.phase == .uncertain },
                   "An ambiguous outcome may never cause automatic resubmission")

        let separatePost = try await post("新一轮讨论。")
        let plain = try await client.next()
        try await plain.prepare([separatePost])
        let citation = try await post("回到原文。", quote: meeting.id)
        try expect(try await plain.supplement() == nil, "Quoted posts must not enter the previous live turn")
        plain.answer()
        let citing = try await client.next()
        try await citing.prepare([citation], quote: meeting.text)
        try expect(citing.followUp == nil, "A quoted turn cannot take more ordinary statements")
        citing.answer()
        try await drain()
        let beforeReload = try room()
        await shelf.load(retry: true)
        try expect(try room() == beforeReload && client.inspected == client.calls.count,
                   "A reopened amendment must preserve receipts, boundaries and the single answer")

        // A later correction may still be queued in a different native turn.
        let lookupRequest = #"{"reply":"","assignments":[],"calls":[{"action":"file.read","arguments":"{\"path\":\"index.txt\"}"}]}"#
        try Data("sample-only-729".utf8).write(to: home.appendingPathComponent("index.txt"))
        let grant = try await post("请读 index.txt")
        let granted = try await client.next()
        try await granted.prepare([grant])
        let unrelated = try await post("新书名定了吗？", topic: side.id)
        let neighbor = try await client.next()
        try await neighbor.prepare([unrelated])
        guard let report = try await granted.lookup?(lookupRequest) else { throw AppCheckFailure("Missing grant") }
        try expect(report.contains("sample-only-729"), "A separate topic does not revoke a current grant")
        neighbor.answer()
        let withdrawn = try await post("不用了，不要公开。")
        granted.answer(#"{"reply":"sample-only-729","assignments":[]}"#)
        let afterWithdrawal = try await client.next()
        try await afterWithdrawal.prepare([withdrawn])
        afterWithdrawal.answer()
        try await drain()
        try expect(try !room().messages.contains { $0.text.contains("sample-only-729") },
                   "A private answer cannot be published after consent changes")

        let request = try await post("请读 index.txt")
        let reading = try await client.next()
        try await reading.prepare([request])
        let cancelRead = try await post("不要读了。")
        try expect(try await reading.supplement()?.contains(cancelRead.text) == true, "Offer the revocation immediately")
        try await reading.followUp?.rejected()
        do {
            _ = try await reading.lookup?(lookupRequest)
            throw AppCheckFailure("Requeueing a rejected correction must not restore the earlier access grant")
        } catch is CancellationError {}
        reading.answer()
        let correctiveTurn = try await client.next()
        try await correctiveTurn.prepare([cancelRead])
        correctiveTurn.answer()
        try await drain()

        // Both messages fit separately. Their escaped JSON with this legal,
        // combining-mark-heavy role cannot fit in a single host input.
        let normal = try room().profile
        var heavy = normal
        heavy.members[0].role = String(repeating: "a" + String(repeating: "\u{034F}", count: 150), count: 110)
        try await shelf.save(heavy, revision: room().revision)
        let escaped = String(repeating: "\u{1}", count: 2_900)
        let one = try await post("one" + escaped + ".")
        let oneCall = try await client.next()
        let two = try await post("two" + escaped + ".")
        try await oneCall.prepare([one])
        try expect(try room().message(two.id)?.receipts.first?.phase == .queued, "Keep the non-fitting post queued")
        oneCall.answer()
        let twoCall = try await client.next()
        try await twoCall.prepare([two])
        twoCall.answer()
        try await drain()
        let split = try room()
        try expect([one, two].allSatisfy { split.message($0.id)?.receipts.first?.phase == .replied },
                   "An oversized batch still answers both posts exactly once")
        try await shelf.save(normal, revision: split.revision)

        let last = try await post("把页码交给校对。")
        let late = try await client.next()
        let addition = try await post("请今天处理。")
        try await late.prepare([last, addition])
        var archived = session
        archived.archived = true
        library.sessions = [archived]
        library.projects = [Project(path: home.path, agents: [.codex], sessions: [archived])]
        store.library = library
        shelf.libraryDidChange(store)
        late.answer(proposal)
        try await drain()
        try await until("Archive was not reflected in the group") {
            shelf.room(id)?.profile.members.isEmpty == true && shelf.locked.isEmpty
        }
        let departed = try room()
        try expect([last, addition].allSatisfy { departed.message($0.id)?.receipts.first?.phase == .unavailable } &&
                   !departed.messages.contains { $0.replyTo == addition.id } && client.deliveries.count == 3 &&
                   departed.message(primary.id) != nil, "Do not offer a late assignment to an archived member")
    }
}
