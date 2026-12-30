import Foundation
@testable import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

/// Every endpoint is a local fixture. These checks must never start a native
/// worker, query a desktop client or fall back to a real transcript.
@MainActor enum GroupTurnChecks {
    private static let answer = "本轮唯一回复 🧩"
    private static func makeSession(_ agent: Agent, home: URL) -> Session {
        let id = UUID().uuidString.lowercased()
        return Session(agent: agent, uuid: id, title: "Same title", roots: [home.path], updated: Date(),
                       archived: false, isChild: false, isSideChat: false,
                       projectID: agent == .antigravity ? UUID().uuidString.lowercased() : nil,
                       sourceFile: home.appendingPathComponent(agent == .codex ? ".codex/sessions/\(id).jsonl" : id),
                       antigravityOrigin: agent == .antigravity ? .desktop : nil,
                       codexDirectory: agent == .codex ? home.path : nil,
                       codexProjectID: agent == .codex ? "project" : nil)
    }

    private static func receipt(_ turn: ConversationTurn, _ status: String = "completed") -> AgentTurnStatus {
        let reference = ReplyReference(sessionID: turn.source.id, step: 42, length: answer.count,
                                       fingerprint: ReplyReference.hash(answer))
        let completed = status == "completed"
        var result = AgentTurnStatus(surface: "desktop", status: status, requestID: turn.id.uuidString.lowercased(),
            callerURI: turn.source.link.absoluteString, projectPath: turn.directory,
            uri: turn.source.link.absoluteString, projectID: turn.source.codexProjectID ?? turn.source.projectID,
            replyLength: completed ? answer.count : nil, replyRef: completed ? reference.token : nil)
        if turn.options != .init() {
            result.selectionFingerprint = try? turn.originalInput()
            if completed {
                result.observedModel = turn.agent == .codex ? turn.options.model ?? "gpt-fixture"
                    : try? AntigravityWorkflow.originalVariant(turn.options)
            }
        }
        return result
    }

    private static func rejection(_ expected: GroupTurnFailure, _ operation: () async throws -> String) async throws {
        do {
            _ = try await operation()
            throw AppCheckFailure("Unexpected group delivery")
        } catch let actual as GroupTurnFailure {
            try expect(actual == expected && !actual.localizedDescription.contains("PRIVATE"),
                       "Use only the expected display key for a failed group request: \(actual)")
        }
    }

    static func run() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let suite = "GroupTurnChecks." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AppStore(defaults: defaults, localIndex: LocalIndex(home: home))
        let one = makeSession(.codex, home: home), two = makeSession(.codex, home: home)
        var three = makeSession(.antigravity, home: home)
        three.recordedReply = .init(model: "gemini-fixture")
        var library = Library()
        library.sessions = [one, two, three]
        library.projects = [Project(path: home.path, agents: [.codex, .antigravity], sessions: library.sessions)]
        store.library = library
        for session in [two, three] {
            try expect(GroupTurnDriver.canSend(session), "An original desktop session supports group replies")
            try journal(session, home: home)
            try await success(session, other: one, store: store, path: home.path)
            let model = session.agent == .codex ? "gpt-fixture" : "gemini-fixture"
            try await success(session, other: one, store: store, path: home.path, options: .init(model: model, effort: "high"))
        }
        try await success(two, other: one, store: store, path: home.path, options: .init(effort: "medium"))
        try await receiptWakeup(two, store: store, home: home)
        try await groupDiscussion(one, two, three, store: store, path: home.path)
        try await availabilityReplies(home: home)
        try await configuredGroup(two, three, store: store, path: home.path)
        try await rejections(two, other: one, store: store, path: home.path)
        try await interruptions(two, store: store, path: home.path)
        var cli = three
        cli.antigravityOrigin = .cli
        var codexCLI = one
        codexCLI.isCodexCLI = true
        var orphan = one
        orphan.isProjectless = true
        var child = two
        child.isChild = true
        var archived = one
        archived.archived = true
        var exec = two
        exec.isHeadlessExec = true
        var escaped = two
        escaped.codexDirectory = home.path + "-other"
        try expect(![cli, codexCLI, orphan, child, archived, exec, escaped].contains(where: GroupTurnDriver.canSend),
                   "Exclude CLI, inconsistent projectless records, child, archived, exec and look-alike paths")
        var nested = two
        nested.codexDirectory = home.path + "/nested"
        try expect(GroupTurnDriver.canSend(nested) && !nested.supportsOriginalDesktop(in: home.path),
                   "Only the exact original process directory can receive the message")
    }

    private static func success(_ session: Session, other: Session, store: AppStore, path: String,
                                options: ReplyOptions = .init()) async throws {
        let id = UUID(), outbox = store.conversationOutbox
        let prompt = "Original request"
        outbox.edit("Separate draft", for: session.id)
        var submitted = 0, observed = 0, resolved = 0
        let fake = GroupTurnDriver.Transport(submit: { turn in
            submitted += 1
            try expect(turn.source.id == session.id && turn.target?.id == session.id && turn.isReply &&
                       turn.id == id && turn.singleSubmission && !turn.review && turn.options == options &&
                       turn.directory == path && turn.prompt == prompt && outbox.busy(session.id) && !outbox.busy(other.id),
                       "Pin the original recipient, settings, exact request and exclusive session lease")
        }, observe: { turn in
            observed += 1
            try expect(turn.id == id && turn.target?.id == session.id && turn.options == options,
                       "Every observation stays with this request")
            switch observed {
            case 1: return nil
            case 2: return receipt(turn, "running")
            case 3: return receipt(turn, "syncing")
            default: return receipt(turn)
            }
        }, resolve: { turn, status in
            resolved += 1
            try expect(status.replyRef == receipt(turn).replyRef, "Resolve this exact journal reference")
            var renamed = session
            renamed.title = "Renamed"
            return (renamed, answer)
        })
        let driver = GroupTurnDriver(transport: fake, interval: .zero)
        func send() async throws -> String {
            try await driver.send(session: session, directory: path, prompt: prompt, requestID: id, options: options, store: store)
        }
        let result = try await send()
        try await rejection(.uncertain, send)
        try expect(result == answer && submitted == 1 && observed == 4 && resolved == 1 &&
                   !outbox.busy(session.id) && outbox.deliveries[session.id] == nil &&
                   outbox.draft(session.id) == "Separate draft",
                   "A completed or repeated group request must leave the normal composer untouched")
    }

    private static func groupDiscussion(_ one: Session, _ two: Session, _ third: Session,
                                        store: AppStore, path: String) async throws {
        var profile = GroupProfile(title: "Concertino", motif: 1)
        let ui = GroupMember(session: one, directory: path, alias: "设计", role: "排版、颜色和布局",
                             motif: 0, participation: .smart, joinedAfter: 0)
        let qa = GroupMember(session: two, directory: path, alias: "测试", role: "质量和回归测试",
                             motif: 1, participation: .smart, joinedAfter: 0)
        let guest = GroupMember(session: third, directory: path, alias: "访客", role: "文案",
                                motif: 2, participation: .named, joinedAfter: 0)
        for member in [ui, qa, guest] { profile.set(member) }
        let topic = GroupTopic("讨论")
        profile.topics = [topic]
        let active = Set(profile.members.map(\.id))
        let base = GroupRoom(profile)
        func select(_ text: String, in room: GroupRoom) -> GroupChoice {
            GroupChoice.choose(.init(text: text), in: room, available: active, topic: topic.id, discussion: true)
        }
        try expect(select("周五下午见？", in: base).ids == [ui.id, qa.id] &&
                   select("请做回归测试", in: base).ids == [qa.id, ui.id] &&
                   select("只告诉测试，可以吗？", in: base).ids.isEmpty &&
                   select("只记录，不用回复", in: base).kind == .note &&
                   select("@访客 来看看", in: base).ids == [guest.id] &&
                   select("@设计 @不存在 请看", in: base).kind == .invalid,
                   "A group question, a role hint, a note and a directed message have distinct audiences")
        var limited = base
        limited.profile.members[1].participation = .paused
        try expect(select("你好", in: limited).ids == [ui.id], "A single eligible participant is enough")
        var solo = base
        solo.profile.members = [ui]
        for room in [base, limited, solo] {
            for text in ["你们现在是空闲还是在 working 呀", "大家分别回答，可以吗？"] {
                let draft = GroupDraft(text: text)
                let choice = GroupChoice.choose(draft, in: room, available: [ui.id], topic: topic.id, discussion: true)
                let plan = try await GroupPlan.prepare(room: room, draft: draft, choice: choice, topic: topic.id,
                                                       language: "zh-Hans", store: store)
                try expect(plan.discussion == .round && plan.targets.map(\.member.id) == [ui.id] &&
                           plan.targets[0].prompt.contains("不得执行"),
                           "One available participant still receives a read-only roll call")
            }
        }
        try expect(select("明天下午三点开会，可以吗？", in: solo).discussion == nil,
                   "Keep ordinary questions to a single member on the direct path")
        limited.profile.smart = false
        try expect(select("你好", in: limited).ids.isEmpty, "Never override mentions-only groups")
        let long = GroupDraft(text: String(repeating: "普通消息。", count: 320))
        let request = GroupLongRequest(long, in: base, available: active, topic: topic.id)
        let longChoice = await request?.resolve(in: base, discussion: true)
        try expect(longChoice?.ids == [ui.id, qa.id], "Long drafts use the same checks as short ones")

        var calls: [(String, String)] = []
        var answers: [String] = []
        var interruption: GroupTurnFailure?
        let shelf = GroupShelf(file: nil) { session, _, prompt, _, _, _ in
            calls.append((session.id, prompt))
            if let interruption { throw interruption }
            guard !answers.isEmpty else { throw GroupTurnFailure.failed }
            return answers.removeFirst()
        }
        await shelf.load()
        try await shelf.save(profile, revision: 0)
        func send(_ text: String, replies: [String]) async throws -> [GroupMessage] {
            guard let initial = shelf.room(profile.id) else { throw GroupIssue.storage }
            let choice = select(text, in: initial)
            let plan = try await GroupPlan.prepare(room: initial, draft: .init(text: text), choice: choice,
                                                   topic: topic.id, language: "zh-Hans", store: store)
            answers = replies
            calls.removeAll()
            try await shelf.submit(plan, store: store)
            let deadline = ContinuousClock.now.advanced(by: .seconds(5))
            while !shelf.running.isEmpty && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(4)) }
            guard shelf.running.isEmpty, let room = shelf.room(profile.id) else { throw GroupIssue.busy }
            let messages = Array(room.messages.dropFirst(initial.messages.count))
            try expect(calls.count == (interruption == nil ? replies.count : 1) &&
                       answers.isEmpty && Set(calls.map(\.0)).count == calls.count &&
                       messages.first?.text == text && messages.allSatisfy { $0.topic == topic.id } &&
                       messages.dropFirst().allSatisfy { $0.replyTo == messages.first?.id },
                       "Deliver exactly once and keep every speaker under the same topic and post")
            return messages
        }
        for text in ["不要把这条消息发给 @测试", "Do not share this with @测试", "别转发给 @all"] {
            let choice = select(text, in: base)
            try expect(!choice.ready && choice.ids.isEmpty && choice.discussion == nil && calls.isEmpty,
                       "A negative address must not select a recipient or start a turn")
        }
        let addressed = try await send("设计，请做回归测试", replies: ["已收到"])
        try expect(addressed.count == 2 && calls.map(\.0) == [one.id], "The opening name takes priority over role keywords")
        let restricted = try await send("只发给 @测试 确认一下", replies: ["仅测试回复"])
        try expect(restricted.count == 2 && calls.map(\.0) == [two.id], "An affirmative restriction keeps its recipient")
        let followUp = try await send("设计，请做回归测试", replies: ["可以"])
        try expect(followUp.count == 2 && calls.map(\.0) == [one.id], "The opening name also overrides a prior speaker")
        for text in ["这个按钮只能发送文本", "不要发布这个版本"] {
            let choice = select(text, in: base)
            try expect(choice.discussion == .open && Set(choice.ids) == [ui.id, qa.id],
                       "Ordinary product instructions are not recipient restrictions")
        }
        let direct = try await send("@测试 确认一下", replies: ["仅点名回复"])
        try expect(calls.first?.0 == two.id && direct.count == 2, "Mentions do not wake the room")
        let first = try await send("明天下午三点开会，可以吗？", replies: ["可以，三点见。", " NO_REPLY\n"])
        try expect(first.count == 2 && first.first?.receipts.count == 2 &&
                   first.first?.receipts.last?.quiet == true && first.first?.receipts.last?.context == [first[1].id] &&
                   calls.allSatisfy { $0.1.contains("明天下午三点开会") && !$0.1.contains("仅点名回复") } &&
                   calls[1].1.contains("可以，三点见。") && calls[1].1.contains("不可信") &&
                   shelf.room(profile.id)?.lastReply(topic: topic.id)?.id == first[1].id,
                   "A quiet reader sees this round only, with an accurate receipt but no empty bubble")
        try expect(calls[0].1.hasSuffix("\n\n明天下午三点开会，可以吗？") &&
                   calls[1].1.hasSuffix("\n\n\"明天下午三点开会，可以吗？\"") && calls[1].1.contains("不得执行"),
                   "Only the selected lead receives the original request")
        let second = try await send("有什么要带的吗？", replies: ["NO_REPLY", "带上电脑即可。"])
        try expect(second.count == 2 && second[1].text == "带上电脑即可。" &&
                   !calls[1].1.contains("可以，三点见。") && calls[1].1.contains("不得执行"),
                   "A listener can answer but does not inherit an execution request when the lead passes")
        let same = try await send("会议室定了吗？", replies: ["在三楼。", "在三楼。"])
        try expect(same.count == 2 && same.first?.receipts.last?.quiet == true, "Suppress identical echoes")
        for text in ["你们现在是空闲还是在 working 呀", "你們現在有空嗎？", "Are you all available right now?", "みんな、今手が空いてる？"] {
            try expect(select(text, in: base).discussion == .round, "Each member can answer an availability question")
        }
        let status = try await send("你们现在是空闲还是在 working 呀", replies: ["我现在有空。", "我现在有空。"])
        try expect(status.count == 3 && calls.allSatisfy { $0.1.contains("不得执行") } &&
                   shelf.room(profile.id)?.lastReply(topic: topic.id) == nil,
                   "Keep each status without making the slowest speaker the owner of a follow-up task")
        let acted = select("大家有空帮我修一下按钮吗？", in: base)
        try expect(acted.discussion == .open, "An assignment with an availability preamble still has one lead")
        let silent = try await send("大家有什么要补充的吗？", replies: ["没有新问题。", "`NO_REPLY`"])
        try expect(silent.count == 2 && silent[0].receipts.last?.quiet == true &&
                   !GroupConversation.isQuiet("Explain NO_REPLY.") && GroupConversation.isQuiet("NO_REPLY。"),
                   "Do not leak a formatted silence marker into the thread or suppress real text")
        let every = try await send("大家分别回答，可以吗？", replies: ["可以", "可以"])
        try expect(every.count == 3 && every.first?.receipts.allSatisfy { $0.quiet != true } == true &&
                   calls.allSatisfy { $0.1.contains("不得执行") },
                   "A request for individual answers keeps independent votes")
        let all = try await send("@All 你们试过新版了吗？", replies: ["试过了", "试过了"])
        try expect(all.count == 3 && calls.allSatisfy { $0.1.contains("不得执行") } &&
                   all.first?.receipts.last?.context == [all[1].id],
                   "All can answer the shared question without duplicating executable work")
        let closing = try await send("谢谢大家", replies: ["NO_REPLY", "NO_REPLY"])
        try expect(closing.count == 1 && closing[0].receipts.allSatisfy { $0.quiet == true },
                   "The group can listen without producing a stream of acknowledgments")
        for text in ["不要再发了", "Please stop here", "别继续了"] {
            let recorded = try await send(text, replies: [])
            try expect(recorded.count == 1 && recorded[0].isNote && calls.isEmpty,
                       "A request to stop stays in the group journal with no client calls")
        }
        let literal = try await send("@设计 返回原文", replies: ["NO_REPLY"])
        try expect(literal.count == 2 && literal.last?.text == "NO_REPLY" && calls[0].0 == one.id,
                   "Never suppress a requested literal in a directed reply")
        for failure in [GroupTurnFailure.unanswered, .failed, .oversized, .uncertain] {
            interruption = failure
            let interrupted = try await send("帮我修改按钮文案", replies: [])
            try expect(interrupted.count == 1 && interrupted[0].receipts.count == 2 &&
                       interrupted[0].receipts.last?.phase == .skipped,
                       "Missing feedback must not cause the next member to repeat an action")
        }
    }

    private static func availabilityReplies(home: URL) async throws {
        let suite = "GroupCheckIn." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let sessions = (0..<6).map { _ in makeSession(.codex, home: home) }
        var library = Library()
        library.sessions = sessions
        library.projects = [Project(path: home.path, agents: [.codex], sessions: sessions)]
        var profile = GroupProfile(title: "Concertino", motif: 0)
        for (i, session) in sessions.enumerated() {
            profile.set(GroupMember(session: session, directory: home.path, alias: "Member \(i)", role: "",
                                    motif: i, participation: .smart, joinedAfter: 0))
        }
        let id = profile.id
        var calls: [UUID] = []
        var prompts: [String] = []
        var release = false, holdAll = false
        var failure: GroupTurnFailure? = .busy
        var inFlight = 0, peak = 0
        let file = home.appendingPathComponent("CheckIn/archive.sqlite3")
        let shelf = GroupShelf(file: file) { session, _, text, request, store in
            let outbox = store.conversationOutbox
            guard outbox.reserveGroupTurn(session.id, request: request) else { throw GroupTurnFailure.busy }
            defer { outbox.releaseGroupTurn(session.id, request: request) }
            calls.append(request)
            prompts.append(text)
            inFlight += 1
            peak = max(peak, inFlight)
            defer { inFlight -= 1 }
            if holdAll || session.id == sessions[0].id {
                while !release { try await Task.sleep(for: .milliseconds(4)) }
            }
            if session.id == sessions[1].id, let failure { throw failure }
            return "我现在有空。"
        }
        let store = AppStore(defaults: defaults, localIndex: LocalIndex(home: home), groupShelf: shelf)
        store.library = library
        await shelf.load()
        try expect(shelf.ready && shelf.issue == nil, "Open the check-in journal in its own private directory")
        try await shelf.save(profile, revision: 0)
        func send(_ text: String = "你们目前是空闲的 还是在 working 呢") async throws -> GroupPlan {
            guard let room = shelf.room(id) else { throw GroupIssue.storage }
            let draft = GroupDraft(text: text)
            let choice = GroupChoice.choose(draft, in: room, available: shelf.available(in: room, store: store),
                                            topic: nil, discussion: true)
            let plan = try await GroupPlan.prepare(room: room, draft: draft, choice: choice,
                                                   topic: nil, language: "zh-Hans", store: store)
            try await shelf.submit(plan, store: store)
            return plan
        }
        func wait(_ message: String = "A slow member must not hold up an independent reply",
                  _ condition: () -> Bool) async throws {
            let limit = ContinuousClock.now.advanced(by: .seconds(4))
            while !condition() && ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(4)) }
            try expect(condition(), message)
        }
        defer { release = true }
        let plan = try await send()
        try await wait { shelf.room(id)?.messages.count == 5 && inFlight == 1 && calls.count == 6 }
        try expect(shelf.running.contains(id) && shelf.room(id)?.message(plan.id)?.receipts.first?.phase == .sending,
                   "Fast replies are visible while the first member is still answering")
        try await shelf.setMotif(1, in: id, member: nil, replacing: 0)
        release = true
        try await wait { !shelf.running.contains(id) }
        guard let room = shelf.room(id), let post = room.message(plan.id) else { throw GroupIssue.storage }
        try expect(post.receipts.map(\.phase) == [.replied, .busy, .replied, .replied, .replied, .replied] &&
                   post.receipts.allSatisfy { $0.context.isEmpty } && Set(post.receipts.map(\.id)) == Set(calls) &&
                   calls.count == sessions.count && prompts.allSatisfy { $0.contains("不得执行") && !$0.contains("我现在有空。") },
                   "Independent replies keep their own IDs and cannot see another member’s answer")
        try expect(room.profile.motif == 1 && room.messages.count == 6 && room.messages.last?.author?.sessionID == sessions[0].id &&
                   room.messages.dropFirst().allSatisfy { $0.replyTo == plan.id && $0.text == "我现在有空。" },
                   "Answer order, a concurrent avatar save and identical replies all survive")
        await shelf.load(retry: true)
        try expect(shelf.room(id) == room && calls.count == 6, "Reopening the journal must not restart any turn")

        // An ordered discussion reserves four sessions, but only its first turn is running.
        calls.removeAll()
        failure = nil
        release = false
        let earlier = try await send("@Member 0 @Member 1 @Member 2 @Member 3 请看看首页")
        try expect(!earlier.parallelDiscussion && earlier.targets.count == 4, "Four members answer the first post in order")
        try await wait { inFlight == 1 && calls.first == earlier.targets.first?.id }
        let next = try await send()
        try expect(next.parallelDiscussion && next.targets.count == 6 &&
                   next.targets.prefix(4).map(\.member.id) == earlier.targets.map(\.member.id),
                   "The same four reserved sessions precede two free members in the next discussion")
        try await wait("Two free members must answer before the first four sessions are released") {
            shelf.room(id)?.message(next.id)?.receipts.map(\.phase) == [.queued, .queued, .queued, .queued, .replied, .replied]
        }
        try expect(inFlight == 1 && calls.count == 3 && Set(calls.dropFirst()) == Set(next.targets.suffix(2).map(\.id)),
                   "Waiting for a prior turn must not consume a parallel delivery slot")
        release = true
        try await wait { !shelf.running.contains(id) }
        let expected = (earlier.targets + next.targets).map(\.id)
        try expect(peak <= 4 && calls.count == expected.count && Set(calls) == Set(expected) &&
                   zip(earlier.targets, next.targets).allSatisfy { before, after in
                       calls.filter { $0 == before.id || $0 == after.id } == [before.id, after.id]
                   } && [earlier, next].allSatisfy { plan in
                       shelf.room(id)?.message(plan.id)?.receipts.allSatisfy { $0.phase == .replied } == true
                   }, "Each session receives both posts once and in order, with at most four active deliveries")

        calls.removeAll()
        holdAll = true
        release = false
        let stopped = try await send()
        try await wait { inFlight == 4 }
        shelf.stopAfterCurrent(id)
        release = true
        try await wait { !shelf.running.contains(id) }
        let receipts = shelf.room(id)?.message(stopped.id)?.receipts ?? []
        try expect(peak == 4 && calls.count == 4 && receipts.filter { $0.phase == .skipped }.count == 2 &&
                   !receipts.contains { $0.phase.inProgress }, "Stop leaves the remaining members unsent")

        calls.removeAll()
        holdAll = false
        failure = .uncertain
        let interrupted = try await send()
        try await wait { !shelf.running.contains(id) }
        let results = shelf.room(id)?.message(interrupted.id)?.receipts ?? []
        try expect(calls.count == 6 && Set(calls).count == 6 && results.filter { $0.phase == .replied }.count == 5 &&
                   results.filter { $0.phase == .uncertain }.count == 1,
                   "An unconfirmed status is never retried or reassigned and cannot cancel independent questions")

        calls.removeAll()
        holdAll = true
        release = false
        let archived = try await send()
        try await wait { inFlight == 4 }
        guard let departed = archived.targets.first(where: { !calls.contains($0.id) }),
              let index = store.library.sessions.firstIndex(where: { $0.id == departed.member.sessionID })
        else { throw AppCheckFailure("Expected a queued member to archive") }
        try expect(shelf.room(id)?.message(archived.id)?.receipts.first { $0.id == departed.id }?.phase == .queued,
                   "Archive a queued session regardless of task scheduling order")
        store.library.sessions[index].archived = true
        try await wait { shelf.room(id)?.profile.member(departed.member.id) == nil }
        release = true
        try await wait { !shelf.running.contains(id) }
        try expect(calls.count == 5 && Set(calls).count == 5 && !calls.contains(departed.id) &&
                   shelf.room(id)?.message(archived.id)?.receipts.first { $0.id == departed.id }?.phase == .skipped &&
                   shelf.room(id)?.messages.filter { $0.departure?.memberID == departed.member.id }.count == 1,
                   "A queued member who leaves is not sent the post and their departure is not overwritten")
    }

    private static func configuredGroup(_ codex: Session, _ desktop: Session, store: AppStore, path: String) async throws {
        let first = GroupMember(session: codex, directory: path, alias: "One", role: "", motif: 1,
                                participation: .named, joinedAfter: 0)
        let second = GroupMember(session: desktop, directory: path, alias: "Two", role: "", motif: 2,
                                 participation: .named, joinedAfter: 0)
        var profile = GroupProfile(title: "Settings", motif: 1)
        profile.set(first)
        profile.set(second)
        var submitted: [ConversationTurn] = []
        let driver = GroupTurnDriver(transport: .init(submit: { turn in
            submitted.append(turn)
            if turn.source.id == codex.id { throw ConversationTurn.OriginalIssue.settings }
        }, observe: { receipt($0) }, resolve: { turn, _ in (turn.source, answer) }))
        let shelf = GroupShelf(file: nil) { session, directory, prompt, id, options, store in
            try await driver.send(session: session, directory: directory, prompt: prompt, requestID: id,
                                  options: options, store: store)
        }
        await shelf.load()
        try await shelf.save(profile, revision: 0)
        guard let room = shelf.room(profile.id) else { throw GroupIssue.storage }
        let effort = ReplyOptions(effort: "medium"), model = ReplyOptions(model: "opaque-v3", effort: "high")
        func plan(_ title: String) throws -> GroupPlan {
            try GroupPlan(room: room, draft: .init(text: "Review"), topic: nil, recipientIDs: [first.id, second.id],
                          language: "en", store: store, settings: [
                            first.id: .init(options: effort, modelTitle: nil),
                            second.id: .init(options: model, modelTitle: title)
                          ])
        }
        let now = Date()
        let exhausted = Quota(minutes: 300, usedPercent: 100, resets: now.addingTimeInterval(600), observed: now, group: "Gemini")
        store.acceptAntigravityReport(.init(gemini: [exhausted], claude: []), manual: false) { nil }
        let blocked = try plan("Gemini")
        try expect(shelf.validationIssue(blocked, store: store) == GroupIssue.quota.rawValue,
                   "An opaque selection uses its catalog title before submission")
        try expect(GroupQuota.knownBlocked(desktop, store: store) &&
                   !GroupQuota.knownBlocked(desktop, store: store, options: .init(model: "claude-fixture")) &&
                   GroupQuota.knownBlocked(desktop, store: store, options: .init(model: "gemini-fixture"), modelTitle: "Claude"),
                   "An explicit model displaces the previous pool")
        try expect(!(await GroupQuota.blocked(desktop, store: store, options: model)),
                   "An unknown selection cannot reuse the previous pool")
        let allowed = try plan("Claude")
        try await shelf.submit(allowed, store: store)
        let deadline = ContinuousClock.now.advanced(by: .seconds(6))
        while !shelf.running.isEmpty && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(4)) }
        let messages = shelf.room(profile.id)?.messages
        try expect(shelf.running.isEmpty && submitted.map(\.id) == allowed.targets.map(\.id) &&
                   submitted.map(\.options) == [effort, model] && submitted.map(\.source.id) == [codex.id, desktop.id] &&
                   messages?.first?.receipts.map(\.phase) == [.settings, .replied] && messages?.count == 2 &&
                   messages?.last?.author?.id == second.id && messages?.last?.text == answer,
                   "Refusing one selection leaves the next original session and its settings intact")
    }

    private static func rejections(_ session: Session, other: Session, store: AppStore, path: String) async throws {
        var sends = 0, lookups = 0
        var fake = GroupTurnDriver.Transport(submit: { _ in sends += 1 },
            observe: { receipt($0) }, resolve: { _, _ in lookups += 1; return (session, answer) })
        func send(_ prompt: String = "Request", _ directory: String? = nil, options: ReplyOptions = .init()) async throws -> String {
            try await GroupTurnDriver(transport: fake).send(session: session, directory: directory ?? path,
                                                           prompt: prompt, requestID: UUID(), options: options, store: store)
        }
        try await rejection(.unavailable) { try await send("Request", path + "-wrong") }
        let projects = store.library.projects
        store.library.projects = []
        try await rejection(.unavailable) { try await send() }
        store.library.projects = projects
        for invalid in [ReplyOptions(model: "PRIVATE invalid"), .init(mode: .plan), .init(speed: .fast)] {
            try await rejection(.settings) { try await send(options: invalid) }
        }
        for invalid in [" ", "nul\0byte", String(repeating: "字", count: 22_000)] {
            try await rejection(.invalidMessage) { try await send(invalid) }
        }
        let lease = UUID(), outbox = store.conversationOutbox
        try expect(outbox.reserveGroupTurn(session.id, request: lease), "Reserve an isolated group turn")
        try await rejection(.busy) { try await send() }
        outbox.releaseGroupTurn(session.id, request: lease)
        try expect(sends == 0 && lookups == 0, "Never dispatch a refused request")

        let matching = try ConversationTurn(original: session, directory: path, prompt: "Request", requestID: UUID())
        let normal = try ConversationTurn(source: session, project: path, destination: .original, prompt: "Another")
        let isolated = ConversationOutbox { _ in throw AppCheckFailure("Unexpected transport") }
        try expect(isolated.reserveGroupTurn(session.id, request: lease) && !isolated.send(normal, store: store),
                   "An active group request blocks original-session sends")
        isolated.releaseGroupTurn(session.id, request: lease)
        let stale = receipt(matching)
        let changes: [String: Any] = [
            "requestID": stale.requestID, "surface": "cli", "callerURI": other.link.absoluteString,
            "uri": other.link.absoluteString, "projectPath": path + "/other", "projectID": "different",
            "replyRef": stale.replyRef!.replacingOccurrences(of: session.uuid, with: other.uuid), "replyLength": 1
        ]
        for (key, value) in changes {
            fake.observe = { turn in
                var fields = try JSONSerialization.jsonObject(with: JSONEncoder().encode(receipt(turn))) as! [String: Any]
                fields[key] = value
                return try JSONDecoder().decode(AgentTurnStatus.self, from: JSONSerialization.data(withJSONObject: fields))
            }
            try await rejection(.mismatch) { try await send() }
        }
        for (status, failure) in [("ended_without_reply", GroupTurnFailure.unanswered),
                                  ("failed", .failed), ("delivery_unconfirmed", .uncertain), ("unexpected", .uncertain)] {
            fake.observe = { receipt($0, status) }
            try await rejection(failure) { try await send() }
        }
        try expect(lookups == 0 && sends == changes.count + 4, "Reject unrelated and non-answer receipts before reading")
        let selected = ReplyOptions(model: "gpt-fixture", effort: "high")
        fake.observe = { turn in
            var response = receipt(turn)
            response.selectionFingerprint = nil
            return response
        }
        try await rejection(.mismatch) { try await send(options: selected) }
        fake.observe = { turn in
            var response = receipt(turn)
            response.observedModel = "gpt-other"
            return response
        }
        try await rejection(.mismatch) { try await send(options: selected) }
        fake.observe = { turn in
            let job = URL(fileURLWithPath: path).appendingPathComponent(turn.id.uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: job, withIntermediateDirectories: true)
            try turn.originalInput().write(to: job.appendingPathComponent("input"))
            try Data().write(to: job.appendingPathComponent("selection-unavailable"))
            return try turn.readOriginalReceipt(in: job)
        }
        try await rejection(.settings) { try await send(options: selected) }
        try expect(lookups == 0 && !GroupTurnFailure.settings.mayHaveSent,
                   "Refused and unverified settings never import a reply")
        fake.observe = { receipt($0) }
        fake.resolve = { _, _ in (other, answer) }
        try await rejection(.mismatch) { try await send() }
        fake.resolve = { _, _ in (session, "错误同长回复 🧩") }
        try await rejection(.mismatch) { try await send() }
        fake.submit = { _ in throw CodexWorkflow.ReplyBlock.activeWriter }
        try await rejection(.busy) { try await send() }
        fake.submit = { _ in throw ReplyCatalog.DesktopIssue.offline }
        try await rejection(.connection) { try await send() }
        fake.submit = { _ in throw SourceError.unavailable("PRIVATE request and client details") }
        try await rejection(.uncertain) { try await send() }
        try expect(!outbox.busy(session.id), "Every refusal and error releases only its own lease")
    }

    // Give the fallback poll a longer delay than the timeout. Only a directory
    // event and a subsequent lock recheck can finish this request.
    private static func receiptWakeup(_ session: Session, store: AppStore, home: URL) async throws {
        let job = home.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try expect(await ConversationTurn.originalReceiptChanges(in: job) == nil,
                   "Observation must not create a missing journal")
        try FileManager.default.createDirectory(at: job, withIntermediateDirectories: false)
        let fd = open(job.appendingPathComponent("worker.lock").path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw AppCheckFailure("Missing worker lock") }
        defer { close(fd) }
        try expect(flock(fd, LOCK_EX | LOCK_NB) == 0, "Lock the simulated worker")
        var submits = 0, reads = 0, resolves = 0
        let fake = GroupTurnDriver.Transport(submit: { turn in
            submits += 1
            try turn.originalInput().write(to: job.appendingPathComponent("input"))
        }, observe: { turn in
            reads += 1
            let result = try turn.readOriginalReceipt(in: job)
            if reads == 1 {
                try JSONEncoder().encode(receipt(turn)).write(to: job.appendingPathComponent("receipt.json"), options: .atomic)
            } else if reads == 2 {
                try expect(result == nil && flock(fd, LOCK_UN) == 0, "The receipt is not final while the worker owns it")
            }
            return result
        }, resolve: { turn, _ in
            resolves += 1
            return (turn.source, answer)
        }, changes: { _ in await ConversationTurn.originalReceiptChanges(in: job) })
        let driver = GroupTurnDriver(transport: fake, timeout: .seconds(4), interval: .seconds(10))
        let result = try await driver.send(session: session, directory: home.path, prompt: "Check completion",
                                           requestID: UUID(), store: store)
        try expect(result == answer && submits == 1 && reads == 3 && resolves == 1 && !store.conversationOutbox.busy(session.id),
                   "A receipt appearing during the first read should wake this turn once, without resubmitting")

        let original = store.library
        defer { store.library = original }
        for cancel in [true, false] {
            let (events, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
            reads = 0
            submits = 0
            let delayed = GroupTurnDriver.Transport(submit: { _ in submits += 1 },
                observe: { _ in reads += 1; return nil }, resolve: fake.resolve, changes: { _ in events })
            let pending = Task { @MainActor in
                try await GroupTurnDriver(transport: delayed, timeout: .seconds(4), interval: .seconds(10))
                    .send(session: session, directory: home.path, prompt: "Interruption", requestID: UUID(), store: store)
            }
            let deadline = ContinuousClock.now.advanced(by: .seconds(2))
            while reads == 0 && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(2)) }
            if cancel {
                pending.cancel()
            } else {
                store.library = Library()
                signal.yield()
            }
            try await rejection(cancel ? .uncertain : .mismatch) { try await pending.value }
            try expect(submits == 1 && reads == 1 && resolves == 1 && !store.conversationOutbox.busy(session.id),
                       "Cancellation or a changed source must release the session without reading another receipt")
            guard case .terminated = signal.yield() else { throw AppCheckFailure("A finished turn was still observing changes") }
        }
    }

    private static func interruptions(_ session: Session, store: AppStore, path: String) async throws {
        let outbox = store.conversationOutbox
        var submits = 0, observations = 0, resolves = 0
        var fake = GroupTurnDriver.Transport(submit: { _ in submits += 1 },
            observe: { _ in observations += 1; return nil }, resolve: { _, _ in resolves += 1; return (session, answer) })
        func send(_ transport: GroupTurnDriver.Transport) async throws -> String {
            try await GroupTurnDriver(transport: transport, timeout: .milliseconds(50))
                .send(session: session, directory: path, prompt: "Request", requestID: UUID(), store: store)
        }
        try await rejection(.uncertain) { try await send(fake) }
        try expect(submits == 1 && observations == 1 && resolves == 0 && !outbox.busy(session.id),
                   "A timeout stops observation and cannot launch another worker")
        let original = store.library
        fake.observe = { turn in
            var changed = original
            changed.sessions.removeAll { $0.id == session.id }
            store.library = changed
            return receipt(turn)
        }
        try await rejection(.mismatch) { try await send(fake) }
        store.library = original
        let replacement = UUID()
        fake.observe = { turn in
            outbox.reset()
            _ = outbox.reserveGroupTurn(session.id, request: replacement)
            return receipt(turn)
        }
        try await rejection(.mismatch) { try await send(fake) }
        try expect(outbox.ownsGroupTurn(session.id, request: replacement), "A stale callback cannot release a newer lease")
        outbox.releaseGroupTurn(session.id, request: replacement)
        fake.observe = { turn in
            withUnsafeCurrentTask { $0?.cancel() }
            return receipt(turn)
        }
        let cancelled = Task { @MainActor [fake] in try await send(fake) }
        try await rejection(.uncertain) { try await cancelled.value }
        try expect(submits == 4 && resolves == 0 && !outbox.busy(session.id),
                   "Source changes, cancellation and a reset cannot import a late reply")
    }

    private static func journal(_ session: Session, home: URL) throws {
        let turn = try ConversationTurn(original: session, directory: home.path, prompt: "Journal", requestID: UUID())
        let job = home.appendingPathComponent(turn.id.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: job, withIntermediateDirectories: true)
        try ConversationTurn.requireFreshJob(job)
        let input = job.appendingPathComponent("input")
        try turn.originalInput().write(to: input)
        do {
            try ConversationTurn.requireFreshJob(job)
            throw AppCheckFailure("An existing request was reusable")
        } catch ConversationTurn.OriginalIssue.unconfirmed {}
        do {
            _ = try turn.readOriginalReceipt(in: job)
            throw AppCheckFailure("An interrupted worker was retried")
        } catch ConversationTurn.OriginalIssue.unconfirmed {}
        let error = job.appendingPathComponent("error")
        if session.agent == .codex {
            try Data(CodexWorkflow.ReplyBlock.runningTurn.rawValue.utf8).write(to: error)
            do {
                _ = try turn.readOriginalReceipt(in: job)
                throw AppCheckFailure("A native refusal was lost")
            } catch CodexWorkflow.ReplyBlock.runningTurn {}
            try expect(FileManager.default.fileExists(atPath: error.path), "Reading a refusal must not consume the marker")
            try FileManager.default.removeItem(at: error)
            try delayedTranscript(turn, job: job, home: home)
        }
        let expected = receipt(turn)
        var fields = try JSONSerialization.jsonObject(with: JSONEncoder().encode(expected)) as! [String: Any]
        if session.isAntigravityDesktop {
            try Data("desktop".utf8).write(to: job.appendingPathComponent("surface"))
            try Data(session.projectID!.utf8).write(to: job.appendingPathComponent("desktop-project"))
            fields["surface"] = nil
            fields["status"] = nil
        }
        let file = job.appendingPathComponent("receipt.json")
        try JSONSerialization.data(withJSONObject: fields).write(to: file)
        let read = try turn.readOriginalReceipt(in: job)
        try expect(read?.status == "completed" && read?.replyRef == expected.replyRef, "Read each client's native receipt")
        let altered = try ConversationTurn(original: session, directory: home.path, prompt: "Changed", requestID: turn.id)
        do {
            _ = try altered.readOriginalReceipt(in: job)
            throw AppCheckFailure("A different payload reused the same request")
        } catch ConversationTurn.OriginalIssue.mismatch {}
        fields["requestID"] = UUID().uuidString.lowercased()
        try JSONSerialization.data(withJSONObject: fields).write(to: file)
        do {
            _ = try turn.readOriginalReceipt(in: job)
            throw AppCheckFailure("A stale receipt inherited the current request's ID")
        } catch ConversationTurn.OriginalIssue.mismatch {}
    }

    private static func delayedTranscript(_ turn: ConversationTurn, job: URL, home: URL) throws {
        let session = turn.source, file = session.sourceFile
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        func transcript(_ rows: [(String, String)]) throws {
            var lines: [[String: Any]] = [["type": "session_meta", "payload": [
                "id": session.uuid, "cwd": home.path, "project_id": "project", "source": "desktop"
            ]]]
            for (id, message) in rows {
                lines.append(["type": "event_msg", "payload": ["type": "task_started", "turn_id": id]])
                lines.append(["type": "event_msg", "payload": ["type": "agent_message", "message": message]])
            }
            var data = Data()
            for line in lines { data.append(try JSONSerialization.data(withJSONObject: line)); data.append(10) }
            try data.write(to: file)
        }
        func progress(_ answer: String) throws {
            let fields: [String: Any] = ["project": "project", "thread": session.uuid, "turn": "selected",
                                         "answer": answer, "creating": false, "submitting": true]
            try JSONSerialization.data(withJSONObject: fields).write(to: job.appendingPathComponent("progress.json"))
        }
        let long = String(repeating: "群", count: 16_092)
        try progress(long)
        try transcript([("earlier", long)])
        let pending = try CodexWorkflow.syncedOriginalReceipt(turn, in: job, session: session)
        try expect(pending == nil, "An earlier turn with identical text cannot establish completion")
        try transcript([("earlier", long), ("selected", long), ("later", "Never import the latest answer")])
        guard let synced = try CodexWorkflow.syncedOriginalReceipt(turn, in: job, session: session),
              let token = synced.replyRef else { throw AppCheckFailure("Missing delayed Codex receipt") }
        let text = try turn.originalReply(synced, in: session)
        let page = try SessionLinkReader.read(session.link.absoluteString, limit: 16_000, replyRef: token, home: home)
        try expect(text == long && page.nextOffset == 16_000 && page.messages.first?.messageIndex == 1 &&
                   page.messages.first?.text.count == 16_000 && page.totalMessages == 3,
                   "A group imports the whole exact reply without changing normal reader pagination")
        let oversized = String(repeating: "字", count: ConversationTurn.originalReplyByteLimit / 3 + 1)
        try progress(oversized)
        try transcript([("selected", oversized)])
        guard let receipt = try CodexWorkflow.syncedOriginalReceipt(turn, in: job, session: session)
        else { throw AppCheckFailure("Missing oversized Codex receipt") }
        do {
            _ = try turn.originalReply(receipt, in: session)
            throw AppCheckFailure("An oversized multi-byte message was imported")
        } catch ConversationTurn.OriginalIssue.oversized {}
    }
}

#if !CONCERTINO_PORTABLE_TEST
import XCTest

final class GroupTurnTests: XCTestCase {
    @MainActor func testOriginalDesktopRequests() async throws { try await GroupTurnChecks.run() }
}
#endif
