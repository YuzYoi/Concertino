import Foundation
@testable import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

@MainActor enum GroupQueueChecks {
    @MainActor private final class Host {
        var prepared = 0
        var inputs = [String]()
        var holding = false
        var holdStartup = false
        var closing: CheckedContinuation<Void, Never>?
        var closingCancelled = false
        var active = 0
        var peak = 0

        func reply(_ input: GroupShelf.PrepareHostInput, after wait: GroupHostPreparation.WaitForPost? = nil) async throws -> String {
            active += 1
            peak = max(active, peak)
            defer { active -= 1 }
            if holdStartup {
                holdStartup = false
                closingCancelled = false
                await withTaskCancellationHandler {
                    await withCheckedContinuation { closing = $0 }
                } onCancel: {
                    Task { @MainActor in self.closingCancelled = true }
                }
                try Task.checkCancellation()
            }
            if let wait {
                try await wait()
                prepared += 1
            }
            inputs.append(try await input())
            try await GroupQueueChecks.wait("Host reply did not resume") { !self.holding }
            return #"{"reply":"已选青色。","assignments":[],"calls":[]}"#
        }
    }

    // A deadline only bounds a broken test. Every transition waits for an
    // observed receipt or lease, never for a guessed response time.
    private static func wait(_ reason: String, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        while !condition() {
            guard ContinuousClock.now < deadline else { throw AppCheckFailure(reason) }
            try await Task.sleep(for: .milliseconds(3))
        }
    }

    static func run() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let suite = "GroupQueueChecks." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let file = home.appendingPathComponent("Groups/archive.sqlite3")
        var profile = GroupProfile(title: "发布讨论", motif: 0)
        let topic = GroupTopic("文案")
        profile.topics = [topic]
        var library = Library()
        for (index, alias) in ["设计", "测试"].enumerated() {
            let uuid = UUID().uuidString.lowercased()
            let session = Session(agent: .codex, uuid: uuid, title: alias, roots: [home.path], updated: Date(),
                                  archived: false, isChild: false, isSideChat: false, projectID: nil,
                                  sourceFile: home.appendingPathComponent(".codex/sessions/\(uuid).jsonl"),
                                  codexDirectory: home.path, codexProjectID: "project")
            library.sessions.append(session)
            profile.set(GroupMember(session: session, directory: home.path, alias: alias, role: "",
                                    motif: index, participation: .smart, joinedAfter: 0))
        }
        library.projects = [Project(path: home.path, agents: [.codex], sessions: library.sessions)]
        let group = profile.id, a = profile.members[0], b = profile.members[1]
        var held: String?
        defer { held = nil }
        var calls: [(session: String, request: UUID)] = []
        var collision = false
        let host = Host()
        let shelf = GroupShelf(file: file, hostClient: { _, input, _, _ in
            try await host.reply(input)
        }, prepareClient: { _, wait, input, _ in
            try await host.reply(input, after: wait)
        }) { session, path, _, request, _, store in
            let outbox = store.conversationOutbox
            calls.append((session.id, request))
            guard path == home.path, outbox.reserveGroupTurn(session.id, request: request) else {
                collision = true
                throw GroupTurnFailure.busy
            }
            defer { outbox.releaseGroupTurn(session.id, request: request) }
            try await wait("A held turn was not explicitly released") { held != session.id }
            return session.title + " " + request.uuidString
        }
        let store = AppStore(defaults: defaults, localIndex: LocalIndex(home: home), groupShelf: shelf,
                             fetchAntigravityQuota: { nil }, fetchCodexQuota: { nil })
        store.library = library
        await shelf.load()
        try await shelf.save(profile, revision: 0)

        func prepare(_ text: String, topic: UUID? = nil) async throws -> GroupPlan {
            guard let room = shelf.room(group) else { throw GroupIssue.storage }
            var draft = GroupDraft()
            draft.replaceText(text, members: room.profile.members)
            let choice = GroupChoice.choose(draft, in: room, available: shelf.available(in: room, store: store),
                                            topic: topic, discussion: true)
            try expect(choice.ready, "The composer blocked a valid message: \(text)")
            return try await GroupPlan.prepare(room: room, draft: draft, choice: choice,
                                               topic: topic, language: "zh-Hans", store: store)
        }
        func send(_ text: String, topic: UUID? = nil,
                  authorized: @escaping @MainActor () -> Bool = { true }) async throws -> GroupPlan {
            let plan = try await prepare(text, topic: topic)
            try await shelf.submit(plan, store: store, authorized: authorized)
            try expect(shelf.room(group)?.message(plan.id)?.text == text, "Persist the post before returning to the draft")
            return plan
        }
        func receipts(_ plan: GroupPlan) -> [GroupReceipt] {
            shelf.room(group)?.message(plan.id)?.receipts ?? []
        }
        func hold(_ member: GroupMember) async throws -> GroupPlan {
            held = member.sessionID
            let plan = try await send("@\(member.alias) 先看看首页")
            guard let target = plan.targets.first else { throw GroupIssue.invalid }
            try await wait("The addressed member never acquired its original session") {
                store.conversationOutbox.ownsGroupTurn(member.sessionID, request: target.id)
            }
            return plan
        }
        func drain() async throws {
            held = nil
            try await wait("The group did not finish its outstanding messages") { !shelf.running.contains(group) }
            try expect(!collision && shelf.issue == nil, "Never overlap native turns or lose a journal update")
        }

        let first = try await hold(a)
        let second = try await send("@设计 再看看搜索框")
        let third = try await send("@设计 最后看看按钮")
        let fast = try await send("@测试 请试一下登录")
        try await wait("A busy member blocked a different session in the same project") {
            receipts(fast).first?.phase == .replied
        }
        let other = try await send("@测试 提示语清楚吗？", topic: topic.id)
        try await wait("A busy conversation blocked a separate topic") { receipts(other).first?.phase == .replied }
        let reader = GroupArchive(file: file)
        let book = try await reader.load().first { $0.id == group }
        await reader.close()
        let journal = try (book?.entries ?? []).map { try JSONDecoder().decode(GroupMessage.self, from: $0.data) }
        try expect(journal.filter { $0.author == nil }.map(\.id) == [first.id, second.id, third.id, fast.id, other.id] &&
                   journal.filter { $0.replyTo == other.id }.map(\.topic) == [topic.id] &&
                   journal.filter { $0.id == second.id || $0.id == third.id }.flatMap(\.receipts).map(\.phase) == [.queued, .queued],
                   "Read the two pending messages and the independent topic reply from disk while the first is still busy")

        let stopped = try await send("@设计 跳过这条")
        var allowed = true
        let revoked = try await send("@设计 撤回授权", authorized: { allowed })
        allowed = false
        let after = try await send("@设计 这条仍要答复", topic: topic.id)
        shelf.stopAfterCurrent(group, plan: stopped.id)
        let latest = try await send("@测试 标点正确吗？", topic: topic.id)
        try await wait("An earlier queued message stalled the other member") { receipts(latest).first?.phase == .replied }
        try expect(calls.map(\.session) == [a.sessionID, b.sessionID, b.sessionID, b.sessionID],
                   "The held session cannot receive another turn before release")
        let discussion = try await send("周五下午见？")
        let all = try await send("@All 大家都在吗？")
        for plan in [discussion, all] {
            try expect(Set(plan.targets.map(\.member.id)) == [a.id, b.id] && plan.targets.count == 2,
                       "A queued group discussion or @All must not silently lose a member")
        }
        try expect(all.discussion == .round, "Addressing the whole room always keeps each reply read-only")
        try await drain()
        let delivered = [first, second, third, fast, other, after, latest, discussion, all]
        let requests = delivered.flatMap(\.targets).map(\.id)
        try expect(calls.count == requests.count && Set(calls.map(\.request)) == Set(requests) &&
                   receipts(stopped).map(\.phase) == [.skipped] && receipts(revoked).map(\.phase) == [.skipped],
                   "Cancel and revoke only their own queued requests and deliver the rest exactly once")
        let order = [first, second, third, after].flatMap(\.targets).map(\.id)
        try expect(calls.filter { $0.session == a.sessionID && order.contains($0.request) }.map(\.request) == order,
                   "Messages for one native session must stay in the submitted order")
        for plan in delivered {
            let answers = shelf.room(group)?.messages.filter { $0.replyTo == plan.id && $0.author != nil } ?? []
            try expect(receipts(plan).allSatisfy { $0.phase == .replied } && answers.count == plan.targets.count &&
                       plan.targets.allSatisfy { target in
                           answers.contains { $0.topic == plan.message.topic && $0.author?.id == target.member.id &&
                               $0.text.hasSuffix(target.id.uuidString) }
                       }, "A response belongs only to its original post, member and topic")
        }
        let saved = shelf.room(group)
        try expect(saved?.latestPost(in: nil) == all.id && saved?.lastReply(topic: topic.id)?.replyTo == latest.id,
                   "A delayed older reply cannot redirect a follow-up in either conversation")
        await shelf.load(retry: true)
        try expect(shelf.room(group) == saved && calls.count == requests.count, "Reopening history cannot replay a request")

        let manual = try await prepare("@设计 请核对字体")
        let lease = UUID(), outbox = store.conversationOutbox
        try expect(outbox.reserveGroupTurn(a.sessionID, request: lease), "Acquire an unrelated native session lease")
        guard let room = shelf.room(group) else { throw GroupIssue.storage }
        let available = shelf.available(in: room, store: store)
        for text in ["@设计 你有空吗？", "@All 大家都在吗？"] {
            let choice = GroupChoice.choose(.init(text: text), in: room, available: available, topic: nil, discussion: true)
            try expect(!choice.ready && choice.ids.isEmpty, "Never redirect a mention or shrink @All around a foreign lease")
        }
        do {
            try await shelf.submit(manual, store: store)
            throw AppCheckFailure("An unrelated native lease was mistaken for a group queue")
        } catch GroupIssue.unavailable {}
        try expect(outbox.ownsGroupTurn(a.sessionID, request: lease) && calls.count == requests.count,
                   "A foreign turn cannot be stolen or redirected")
        outbox.releaseGroupTurn(a.sessionID, request: lease)

        held = a.sessionID
        let both = try await send("@设计 @测试 请看首页")
        try expect(both.targets.map(\.member.id) == [a.id, b.id], "Keep the explicitly named recipients in order")
        try await wait("The first recipient of a shared post never started") {
            outbox.ownsGroupTurn(a.sessionID, request: both.targets[0].id)
        }
        let independent = try await send("@测试 单独确认一下")
        shelf.stopAfterCurrent(group, plan: both.id)
        try await wait("Stopping a pending recipient must free that session for other posts") {
            receipts(independent).first?.phase == .replied
        }
        try await drain()
        try expect(receipts(both).map(\.phase) == [.replied, .skipped] &&
                   calls.suffix(2).map(\.request) == [both.targets[0].id, independent.targets[0].id],
                   "Only unsent recipients of the stopped post are skipped")

        guard let current = shelf.room(group) else { throw GroupIssue.storage }
        var hosted = current.profile
        hosted.setHost(GroupHost(agent: .antigravity, model: "batch-test", effort: "medium"))
        try await shelf.save(hosted, revision: current.revision)
        let member = try await hold(a)
        let key = GroupDraftKey(group: group, topic: nil)
        let draft = GroupDraft(text: "把会议改到周三。")
        host.holding = true
        defer { host.holding = false }
        shelf.edit(draft, at: key)
        shelf.prepareHostWhileTyping(at: key, store: store, language: "zh-Hans")
        guard let id = shelf.draftID(key), shelf.takeDraft(key, id: id, enqueue: true) == draft else {
            throw GroupIssue.stale
        }
        try expect(!shelf.canPrepareHost(at: key), "An uncommitted draft owns its preparation")
        let post = try await prepare(draft.text)
        try await shelf.submit(post, store: store, draftID: id)
        shelf.finishDraft(key, id: id)
        try await wait("The host never received its post") { !host.inputs.isEmpty }
        try expect(shelf.canPrepareHost(at: key), "A sealed batch can overlap the next sign-in")
        host.holding = false
        try await wait("A busy member blocked a host reply") {
            receipts(post).first?.phase == .replied && shelf.canPrepareHost(at: key)
        }
        try expect(host.prepared == 1 && host.inputs.count == 1 && host.inputs[0].contains(draft.text) &&
                   receipts(member).first?.phase == .sending, "A member turn must not force a cold host startup")
        let paste = GroupDraft(text: String(repeating: "A", count: GroupLongRequest.threshold))
        shelf.edit(paste, at: key)
        guard let updated = shelf.room(group), let request = GroupLongRequest(paste, in: updated, available: []),
              let choice = await request.resolve(in: updated, discussion: true) else { throw GroupIssue.invalid }
        shelf.prepareHostWhileTyping(at: key, store: store, language: "zh-Hans", resolved: (request, choice))
        guard let pasteID = shelf.draftID(key), shelf.takeDraft(key, id: pasteID, enqueue: true) == paste else {
            throw GroupIssue.stale
        }
        let pasted = try await prepare(paste.text)
        try await shelf.submit(pasted, store: store, draftID: pasteID)
        shelf.finishDraft(key, id: pasteID)
        try await wait("The long post never settled") { receipts(pasted).first?.phase == .replied }
        try expect(host.prepared == 2 && host.inputs.count == 2 && host.inputs[1].contains(paste.text),
                   "A resolved paste and a typed post use the same idle host eligibility")
        try await drain()

        // Simulate a client still exiting after a cancelled speculative login.
        // Draining the last post must not reset the two-client budget.
        host.holding = true
        defer { host.closing?.resume() }
        _ = try await send("周二见。")
        try await wait("First host never started") { host.inputs.count == 3 }
        host.holdStartup = true
        let cancelled = try await send("这条先取消。")
        try await wait("Follow-up did not start signing in") { host.closing != nil }
        shelf.stopAfterCurrent(group, plan: cancelled.id)
        host.holding = false
        try await drain()
        try expect(host.active == 1 && !shelf.canPrepareHost(at: key),
                   "An exiting client still occupies its slot after the final post")
        host.holding = true
        _ = try await send("改在下周。")
        try await wait("One remaining slot must stay usable") { host.inputs.count == 4 }
        _ = try await send("这里换个标题。", topic: topic.id)
        host.closing?.resume()
        host.closing = nil
        try await wait("A separate topic must resume after exit") { host.inputs.count == 5 }
        host.holding = false
        try await drain()
        try expect(host.peak == 2 && host.active == 0 && shelf.canPrepareHost(at: key) &&
                   receipts(cancelled).first?.phase == .skipped, "No overbooking or delivery of a cancelled post")

        func follow(_ text: String) async throws -> GroupPlan {
            let draft = GroupDraft(text: text)
            let count = host.inputs.count
            shelf.edit(draft, at: key)
            shelf.prepareHostWhileTyping(at: key, store: store, language: "zh-Hans")
            try await wait("A sealed reply should allow one empty sign-in") { host.active == 2 }
            guard let id = shelf.draftID(key), shelf.takeDraft(key, id: id, enqueue: true) == draft else {
                throw GroupIssue.stale
            }
            let follow = try await prepare(text)
            try await shelf.submit(follow, store: store, draftID: id)
            shelf.finishDraft(key, id: id)
            try expect(!shelf.canPrepareHost(at: key) && host.inputs.count == count && receipts(follow).first?.phase == .queued,
                       "A queued post owns the spare client and cannot read input before the previous answer")
            return follow
        }
        let otherKey = GroupDraftKey(group: group, topic: topic.id)
        host.holding = true
        let firstColor = try await send("选个颜色。")
        try await wait("Host did not read the first question") { host.inputs.count == 6 }
        try expect(!shelf.canPrepareHost(at: otherKey), "A conversation cannot borrow a different topic's in-flight turn")
        let secondColor = try await follow("这个颜色适合标题吗？")
        host.holding = false
        try await drain()
        try expect(host.peak == 2 && host.active == 0 && host.prepared == 3 && host.inputs.count == 7 &&
                   host.inputs[6].contains("已选青色。") && host.inputs[6].contains(secondColor.message.text) &&
                   [firstColor, secondColor].allSatisfy { receipts($0).first?.phase == .replied },
                   "The follow-up must use the signed-in client once and see its predecessor's committed reply")

        // Independent work gets the spare slot. If the first answer arrives
        // during teardown, do not make the independent topic wait behind it.
        host.holding = true
        let parent = try await send("说说字体。")
        try await wait("Did not start answering") { host.inputs.count == 8 }
        host.holdStartup = true
        let displaced = try await follow("字号加一合适吗？")
        let unrelated = try await send("换个开头。", topic: topic.id)
        try await wait("An independent topic should evict an empty sign-in") { host.closingCancelled }
        host.holding = false
        try await wait("A free slot must serve the independent topic") { receipts(unrelated).first?.phase == .replied }
        try expect(host.active == 1 && receipts(parent).first?.phase == .replied &&
                   host.inputs.count == 9 && !host.inputs[8].contains(displaced.message.text),
                   "Keep a cancelled client out of the scheduler until it exits")
        host.closing?.resume()
        host.closing = nil
        try await drain()
        try expect(host.peak == 2 && host.active == 0 && host.prepared == 3 && host.inputs.count == 10 &&
                   host.inputs[9].contains(displaced.message.text) && !host.inputs[9].contains(unrelated.message.text) &&
                   receipts(displaced).first?.phase == .replied, "An interrupted empty sign-in cannot lose or replay a post")

        host.holding = true
        _ = try await send("继续看字体。")
        try await wait("The last topic did not start") { host.inputs.count == 11 }
        let cancelledDraft = try await follow("这一条撤回。")
        shelf.stopAfterCurrent(group, plan: cancelledDraft.id)
        try await wait("A cancelled draft still owns a client") { host.active == 1 }
        host.holding = false
        try await drain()
        try expect(host.active == 0 && host.inputs.count == 11 && receipts(cancelledDraft).first?.phase == .skipped,
                   "Stopping the next message must discard the sign-in without sending anything")

        let previous = calls.count
        _ = try await hold(a)
        let leaving = try await send("@设计 离开后不再发送")
        store.library.sessions[0].archived = true
        try await wait("Archive did not detach the queued member") { shelf.room(group)?.profile.member(a.id) == nil }
        try await drain()
        try expect(receipts(leaving).map(\.phase) == [.skipped] && calls.count == previous + 1,
                   "Do not dispatch or reassign an archived member's queued turn")

        _ = try await hold(b)
        let obsolete = try await send("@测试 旧来源的消息")
        let snapshot = store.library
        store.workspace.disabledAgents.insert(.antigravity)
        try await wait("The isolated source scan did not finish") { !store.loading }
        store.library = snapshot
        try expect(store.sourceGeneration != obsolete.generation && store.groupCandidate(b.sessionID) != nil,
                   "Keep the same valid target after changing the source generation")
        try await drain()
        try expect(receipts(obsolete).map(\.phase) == [.skipped] && calls.count == previous + 2,
                   "Changing sources must invalidate queued authority even if the same session comes back")
    }
}

#if !CONCERTINO_PORTABLE_TEST
import XCTest

final class GroupQueueTests: XCTestCase {
    @MainActor func testGroupQueue() async throws { try await GroupQueueChecks.run() }
}
#endif
