import Foundation
@testable import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

@MainActor enum GroupHostChecks {
    private static func until(_ reason: String, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !condition() {
            guard ContinuousClock.now < deadline else { throw AppCheckFailure(reason) }
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    @MainActor final class Probe {
        var spoken: [(GroupHost, String)] = []
        var delivered: [(String, String)] = []
        var held: Int?
        var busy: String?
        var result = #"{"reply":"好的，记住了。","assignments":[]}"#

        func answer(_ host: GroupHost, _ prompt: String) async throws -> String {
            let index = spoken.count
            spoken.append((host, prompt))
            let reply = result
            try await until("Release the simulated host") { self.held != index }
            return reply
        }
    }

    private static func draftOwnership(_ profile: GroupProfile, topic: UUID) async throws {
        let shelf = GroupShelf(file: nil)
        await shelf.load()
        try await shelf.save(profile, revision: 0)
        let group = profile.id
        guard let original = shelf.room(group) else { throw GroupIssue.storage }
        let main = GroupDraftKey(group: group, topic: nil)
        let side = GroupDraftKey(group: group, topic: topic)
        let post = GroupDraft(text: "稍后再确认。", quoting: UUID())
        let other = GroupDraft(text: "留个靠窗的位置。")
        shelf.edit(post, at: main)
        shelf.edit(other, at: side)
        guard let first = shelf.draftID(main), let separate = shelf.draftID(side) else {
            throw AppCheckFailure("Each draft needs an edit identity")
        }
        try expect(shelf.takeDraft(side, id: first) == nil && shelf.draft(side) == other && shelf.running.isEmpty,
                   "A send cannot claim another conversation's draft")
        try expect(shelf.takeDraft(main, id: first) == post && shelf.draftID(main) == nil &&
                   shelf.draft(main).isVacant && shelf.takeDraft(main, id: first) == nil && shelf.running.contains(group),
                   "Hand off exactly once and clear the composer immediately")

        func rejectWhileSending(_ action: () async throws -> Void) async throws {
            do {
                try await action()
                throw AppCheckFailure("A pending draft must protect its conversation and host")
            } catch GroupIssue.busy {}
            try expect(shelf.room(group) == original && shelf.running.contains(group),
                       "A blocked operation must leave the group and pending send intact")
        }
        var changed = original.profile
        changed.setHost(GroupHost(agent: .antigravity, model: "host-replacement", effort: "high"))
        try await rejectWhileSending { try await shelf.save(changed, revision: original.revision) }
        try await rejectWhileSending { try await shelf.deleteConversation(in: group, topic: nil, revision: original.revision) }
        try await rejectWhileSending { try await shelf.delete(group, revision: original.revision) }

        shelf.edit(post, at: main)
        guard let second = shelf.draftID(main), second != first else {
            throw AppCheckFailure("Retyping the same message needs a fresh identity")
        }
        try expect(shelf.takeDraft(main, id: second) == nil && shelf.draftID(main) == second,
                   "Allow editing while the first save still owns this conversation")
        shelf.lastTopic[group] = topic
        try expect(shelf.takeDraft(side, id: separate) == other, "A different conversation can save independently")
        shelf.finishDraft(main, id: first, failed: post)
        shelf.recoverDraft(main)
        try expect(shelf.takeDraft(main, id: first) == nil && shelf.draft(main) == post &&
                   shelf.draftID(main) == second && shelf.running.contains(group),
                   "A late failure cannot overwrite an identical new draft or release another conversation")
        shelf.finishDraft(side, id: separate, failed: other, composing: true)
        shelf.recoverDraft(side, composing: true)
        try expect(shelf.draft(side).isVacant && shelf.running.isEmpty, "Defer recovery during IME composition")
        let committed = GroupDraft(text: "靠过道也可以。")
        shelf.edit(committed, at: side)
        shelf.recoverDraft(side)
        try expect(shelf.draft(side) == committed, "Preserve the text committed by the input method")
        shelf.edit(.init(), at: side)
        shelf.recoverDraft(side)
        try expect(shelf.draft(side) == other, "Recover the failed draft in its own conversation when vacant")

        shelf.lastTopic[group] = nil
        try expect(shelf.takeDraft(main, id: second) == post, "The second send can proceed after the first save")
        shelf.finishDraft(main, id: first, failed: other)
        shelf.recoverDraft(main)
        try expect(shelf.running.contains(group) && shelf.draft(main).isVacant,
                   "A stale completion cannot release the current save or restore while pending")
        shelf.finishDraft(main, id: second)
        shelf.recoverDraft(main)
        try expect(shelf.draft(main) == post && shelf.draftID(main) != first && shelf.draftID(main) != second,
                   "The earlier failed draft returns once with its quote and a fresh identity")
        shelf.edit(.init(), at: main)
        shelf.finishDraft(main, id: second, failed: post)
        shelf.recoverDraft(main)
        try expect(shelf.draft(main).isVacant && shelf.draft(side) == other && shelf.running.isEmpty &&
                   shelf.room(group) == original, "Neither successful nor duplicate callbacks may resurrect sent drafts")
        shelf.lastTopic[group] = topic
        guard let retry = shelf.draftID(side), shelf.takeDraft(side, id: retry) == other else {
            throw AppCheckFailure("A recovered draft must remain sendable")
        }
        shelf.finishDraft(side, id: retry)
        shelf.recoverDraft(side)
        try expect(shelf.draft(side).isVacant && shelf.running.isEmpty, "Successful retries must stay cleared")
    }

    private static func queuedDrafts(_ profile: GroupProfile, topic: UUID) async throws {
        let shelf = GroupShelf(file: nil)
        await shelf.load()
        try await shelf.save(profile, revision: 0)
        let main = GroupDraftKey(group: profile.id, topic: nil)
        let side = GroupDraftKey(group: profile.id, topic: topic)
        func enqueue(_ draft: GroupDraft, at key: GroupDraftKey) throws -> UUID {
            shelf.edit(draft, at: key)
            guard let id = shelf.draftID(key), shelf.takeDraft(key, id: id, enqueue: true) == draft,
                  shelf.draftID(key) == nil, shelf.draft(key).isVacant else {
                throw AppCheckFailure("Each queued message must immediately free the editor")
            }
            return id
        }
        let first = GroupDraft(text: "A", quoting: UUID())
        let third = GroupDraft(text: "C")
        let a = try enqueue(first, at: main)
        let b = try enqueue(GroupDraft(text: "B"), at: main)
        let c = try enqueue(third, at: main)
        let d = GroupDraft(text: "D")
        shelf.edit(d, at: main)
        let edit = shelf.draftID(main)
        let independent = try enqueue(GroupDraft(text: "另一会话"), at: side)
        defer {
            for id in [a, b, c] { shelf.finishDraft(main, id: id) }
            shelf.finishDraft(side, id: independent)
        }

        var started = Set<UUID>()
        var results: [UUID: Bool] = [:]
        func wait(_ key: GroupDraftKey, _ id: UUID) {
            Task { @MainActor in
                started.insert(id)
                let allowed = await shelf.waitForDraftTurn(key, id: id)
                results[id] = allowed
            }
        }
        // The order of Return presses, not waiter scheduling, determines the next save.
        wait(main, c)
        try await until("C is waiting") { started.contains(c) }
        wait(main, b)
        wait(main, a)
        wait(side, independent)
        try await until("Both conversations can start") {
            started.count == 4 && results[a] != nil && results[independent] != nil
        }
        try expect(results == [a: true, independent: true], "B and C must wait for the first commit")
        shelf.finishDraft(side, id: independent)
        shelf.finishDraft(main, id: a, failed: first)
        try await until("A releases B") { results[b] != nil }
        try expect(results[b] == true && results[c] == nil, "Only B may start after A")
        shelf.finishDraft(main, id: b)
        try await until("B releases C") { results[c] != nil }
        try expect(results[c] == true, "C must be granted its own turn")
        shelf.finishDraft(main, id: c, failed: third)
        try expect(shelf.running.isEmpty && shelf.draft(main) == d && shelf.draftID(main) == edit &&
                   shelf.draft(side).isVacant, "Neither a failure nor another conversation may replace D")
        for expected in [first, third, GroupDraft()] {
            shelf.edit(.init(), at: main)
            shelf.recoverDraft(main)
            try expect(shelf.draft(main) == expected, "Only failed drafts return, once each and in order")
        }
    }

    private static func distantHostHistory(_ original: GroupRoom, topic: UUID, store: AppStore, shelf: GroupShelf) async throws {
        guard let reply = original.lastReply(topic: nil), let host = reply.host,
              let question = reply.replyTo.flatMap(original.message) else {
            throw AppCheckFailure("The main conversation needs a completed host exchange")
        }
        var room = original
        func post(_ text: String, topic: UUID?, phase: GroupReceipt.Phase) -> GroupMessage {
            let receipt = GroupReceipt(id: UUID(), memberID: host.id, alias: "管家", context: [], phase: phase)
            var message = GroupMessage(topic: topic, text: text, receipts: [receipt])
            message.addressedHost = host.id
            return message
        }
        // The same host has 128 complete exchanges and one pending post in the other conversation.
        for i in 0..<128 {
            let other = post("B-only question \(i)", topic: topic, phase: .replied)
            room.append(other)
            var answer = GroupMessage(topic: topic, text: "B-only answer \(i)", replyTo: other.id)
            answer.host = host
            room.append(answer)
        }
        room.append(post("B-only pending", topic: topic, phase: .sending))
        let next = post("刚才约的是什么时间？", topic: nil, phase: .sending)
        room.append(next)
        let turn = GroupHostTurn(host: host, post: next, room: room, store: store, shelf: shelf)
        let prompt = try await turn.prompt(in: room, language: "zh-Hans")
        try expect(prompt.contains(question.text) && prompt.contains(reply.text) && !prompt.contains("B-only"),
                   "257 unrelated messages must neither displace this conversation's history nor leak into it")
    }

    private static func hostSelection() throws {
        let both: Set<Agent> = [.codex, .antigravity]
        let model = ReplyCatalog.Model(id: "shared", title: "Shared", efforts: ["low", "high"], requiredEffort: nil)
        let limited = ReplyCatalog.Model(id: model.id, title: "Renamed", efforts: ["low"], requiredEffort: "low")
        let codex = GroupHostDraft.Selection(.codex, model.id, "high")
        let alternate = GroupHostDraft.Selection(.antigravity, model.id, "high")
        var fresh = GroupHostDraft(original: nil)
        fresh.beginLoading(both)
        fresh.receive([model], for: .antigravity)
        try expect(fresh.loading && fresh.selection == nil && !fresh.canSave(creating: true, enabled: both),
                   "An early catalog must not select its first combination")
        fresh.receive([model], for: .codex)
        try expect(!fresh.loading && fresh.makeHost() == nil && !fresh.canSave(creating: true, enabled: both),
                   "The last client to load must not supply a default either")

        let original = GroupHost(agent: .codex, model: model.id, effort: "high")
        var draft = GroupHostDraft(original: original)
        draft.beginLoading([.codex])
        draft.receive([model], for: .antigravity)
        draft.receive([model], for: .codex)
        draft.choose(alternate)
        draft.choose(.init(.codex, model.id, "unknown"))
        try expect(draft.selection == codex && draft.makeHost() == original && draft.models[.antigravity] == nil,
                   "Disabled clients and unknown efforts cannot replace the original host")
        draft.choose(.init(.codex, model.id, "low"))
        let lower = draft.makeHost()
        try expect(draft.changed && lower?.effort == "low" && lower?.id != original.id,
                   "An effort-only change starts a distinct host identity")
        draft.beginLoading(both)
        draft.receive([model], for: .antigravity)
        draft.choose(alternate)
        draft.receive([model], for: .codex)
        try expect(draft.selection == alternate && draft.makeHost()?.agent == .antigravity && draft.changed &&
                   draft.canSave(creating: false, enabled: both) && !draft.canSave(creating: false, enabled: [.codex]),
                   "A late catalog with identical model and effort must respect the chosen client")
        try expect(!draft.revalidate([:]) && draft.selection == alternate && draft.revalidate([.antigravity: [model]]),
                   "A transient catalog failure cannot clear the selection or accept it without verification")
        try expect(!draft.revalidate([.codex: [model], .antigravity: [limited]]) &&
                   draft.selection == alternate && !draft.canSave(creating: false, enabled: both),
                   "A refreshed catalog invalidates a removed effort without substituting a different client or effort")
        draft.choose(codex)
        try expect(!draft.changed && draft.makeHost() == original, "Returning to the exact combination keeps its identity")
    }

    static func run() async throws {
        try hostSelection()
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let suite = "GroupHostChecks." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let file = home.appendingPathComponent("Archive/Groups.sqlite3")
        var profile = GroupProfile(title: "团队", motif: 0)
        profile.hostMotif = 3
        let topic = GroupTopic("预订")
        profile.topics = [topic]
        let group = profile.id
        let main = GroupHost(agent: .codex, model: "host-test-alpha", effort: "medium")
        let side = GroupHost(agent: .antigravity, model: "host-test-beta", effort: "high")
        let before = profile
        profile.setHost(main)
        let after = profile
        var replacement = profile
        replacement.setHost(side)
        try expect(!before.sameWork(as: after) && !after.sameWork(as: replacement), "Host changes invalidate reviewed plans")
        try expect(profile.host(in: nil) == main && profile.host(in: topic.id) == main, "One host for the entire group")
        try expect(GroupRoom(after).deletingConversation(topic.id).room.deletingConversation(nil).room.profile.groupHost == main,
                   "Clearing the last conversation must keep the selected host")
        let cleared = GroupRoom(profile).deletingConversation(nil).room
        try expect(cleared.profile.host(in: nil) == nil && cleared.profile.host(in: topic.id) == main,
                   "Deleting main keeps the shared host and other conversations")
        try await draftOwnership(profile, topic: topic.id)
        try await queuedDrafts(profile, topic: topic.id)

        let probe = Probe()
        let shelf = GroupShelf(file: file, hostReply: { try await probe.answer($0, $1) }) { session, _, prompt, token, _, store in
            let outbox = store.conversationOutbox
            guard outbox.reserveGroupTurn(session.id, request: token) else { throw GroupTurnFailure.busy }
            defer { outbox.releaseGroupTurn(session.id, request: token) }
            probe.delivered.append((session.title, prompt))
            try await until("Release the simulated member") { probe.busy != session.id }
            return "独立答复 " + session.title
        }
        let store = AppStore(defaults: defaults, localIndex: LocalIndex(home: home), groupShelf: shelf,
                             fetchAntigravityQuota: { nil }, fetchCodexQuota: { nil })
        await shelf.load()
        try GroupRecallChecks.run(profile, host: main, store: store, shelf: shelf)
        try await shelf.save(profile, revision: 0)
        func current() throws -> GroupRoom {
            guard let room = shelf.room(group) else { throw GroupIssue.storage }
            return room
        }
        func prepare(_ text: String, at topic: UUID? = nil, quote: UUID? = nil) async throws -> GroupPlan {
            let room = try current()
            var draft = GroupDraft(quoting: quote)
            draft.replaceText(text, members: room.profile.members)
            let choice = GroupChoice.choose(draft, in: room, available: shelf.available(in: room, store: store),
                                            topic: topic, discussion: true)
            try expect(choice.ready, "Unroutable request: " + text)
            return try await GroupPlan.prepare(room: room, draft: draft, choice: choice,
                                               topic: topic, language: "zh-Hans", store: store)
        }
        @discardableResult func post(_ text: String, at topic: UUID? = nil, quote: UUID? = nil) async throws -> GroupPlan {
            let plan = try await prepare(text, at: topic, quote: quote)
            try await shelf.submit(plan, store: store)
            try expect(try current().message(plan.id) != nil, "A sent post must already be durable")
            return plan
        }
        func drain() async throws {
            try await until("Drain pending turns") { !shelf.running.contains(group) }
            try expect(shelf.issue == nil, "The journal must remain available")
        }
        let hello = try await post("明天下午三点，先留个时间。")
        try await drain()
        try expect(hello.targets.isEmpty && hello.host == main && probe.spoken.count == 1 && probe.delivered.isEmpty,
                   "A conversation without members still has a real host")
        try expect(try current().lastReply(topic: nil)?.host == main, "Track a host answer separately from user text")
        try await distantHostHistory(current(), topic: topic.id, store: store, shelf: shelf)

        var library = Library()
        for (i, alias) in ["Allen", "设计", "仅点名"].enumerated() {
            let uuid = UUID().uuidString.lowercased()
            let session = Session(agent: .codex, uuid: uuid, title: alias, roots: [home.path], updated: Date(),
                                  archived: false, isChild: false, isSideChat: false, projectID: nil,
                                  sourceFile: home.appendingPathComponent(".codex/sessions/\(uuid).jsonl"),
                                  codexDirectory: home.path, codexProjectID: "project")
            library.sessions.append(session)
            profile.set(GroupMember(session: session, directory: home.path, alias: alias, role: "",
                                    motif: i, participation: i == 2 ? .named : .smart, joinedAfter: try current().messages.count))
        }
        library.projects = [Project(path: home.path, agents: [.codex], sessions: library.sessions)]
        store.library = library
        let first = profile.members[0], second = profile.members[1]
        try await shelf.save(profile, revision: current().revision)
        let actual = try current()
        try await GroupRecallChecks.sharedReports(in: actual, topic: topic.id, defaults: defaults, store: store, shelf: shelf)
        func choice(_ text: String, in room: GroupRoom) -> GroupChoice {
            GroupChoice.choose(GroupDraft(text: text), in: room, available: Set(room.profile.members.map(\.id)), discussion: true)
        }
        try expect(choice("只发给 @Allen 明天的安排", in: actual).ids == [first.id] &&
                   choice("只发给 @all 明天的安排", in: actual).kind == .invalid,
                   "An alias beginning in All is not a broadcast")
        try expect(!choice("@不存在 你好", in: actual).ready && !choice("@设计", in: actual).ready,
                   "Unresolved addresses or tokens alone are not host messages")
        var offline = actual
        offline.profile.setHost(nil)
        try expect(!choice("谁来安排", in: offline).ready && choice("@设计 看下", in: offline).ids == [second.id],
                   "A new offline room never silently grants permission to broadcast")
        let directed = try await post("@设计 只问你，票号 8272。")
        try await drain()
        try expect(directed.host == nil && probe.spoken.count == 1 && probe.delivered.map(\.0) == ["设计"],
                   "A named message bypasses the host and other members")

        probe.busy = first.sessionID
        let all = try await post("@All 窗边还是过道？")
        try await until("Other members should not have to wait for the first") {
            probe.delivered.count == 3 && shelf.room(group)?.message(all.id)?.receipts.last?.phase == .replied
        }
        try expect(all.targets.count == 2 && probe.delivered.count == 3 && probe.spoken.count == 1,
                   "Only eligible members hear the broadcast")
        probe.held = probe.spoken.count
        let pending = try await post("谁还在处理？")
        try await until("The host must be reachable while a member is busy") { probe.spoken.count == 2 }
        let prompt = probe.spoken[1].1
        try expect(prompt.contains("in_progress") && prompt.contains("\"canPropose\":true") &&
                   prompt.contains("明天下午") && !prompt.contains("仅点名")
                   && !prompt.contains("8272") && prompt.contains("窗边") && prompt.contains("独立答复 设计")
                   && !prompt.contains("独立答复 Allen") && !prompt.contains(first.sessionID)
                   && !prompt.contains(home.path), "Use only published broadcast replies, not private or pending turns")
        let secondPost = try await post("接着刚才说。")
        try await post("帮我留个靠窗的位置。", at: topic.id)
        try await until("One group host handles unrelated conversations independently") {
            shelf.room(group)?.lastReply(topic: topic.id)?.host == main
        }
        try expect(probe.spoken.count == 3 && probe.spoken[2].0 == main && !probe.spoken[2].1.contains("明天下午"),
                   "Separate conversation context on the same host")
        probe.held = nil
        try await until("Two posts to the same host stay ordered") {
            shelf.room(group)?.lastReply(topic: nil)?.replyTo == secondPost.id
        }
        try expect(!probe.spoken[1].1.contains("接着刚才") && probe.spoken[3].1.contains(pending.message.text) &&
                   !probe.spoken[3].1.contains("靠窗"), "No future message or other conversation leaks into history")
        probe.busy = nil
        try await drain()
        try expect(try current().lastReply(topic: nil)?.replyTo == secondPost.id, "A slow member cannot take over the host turn")

        // A status read is independent of the busy host. It must not join
        // the previous request or consume the next one on either client.
        probe.held = probe.spoken.count
        let held = try await post("把刚才的选项整理一下。")
        try await until("The model has the earlier request") { probe.spoken.count == 5 }
        let quick = try await post("谁有空？")
        try await until("A plain activity check cannot wait behind a model turn") {
            shelf.room(group)?.message(quick.id)?.receipts.first?.phase == .replied
        }
        let checked = try current()
        let replies = checked.messages.filter { $0.replyTo == quick.id }
        try expect(replies.count == 1 && replies.first?.host == main && replies[0].text.contains("Allen") &&
                   replies[0].text.contains("设计") && !replies[0].text.contains("仅点名")
                   && checked.message(held.id)?.receipts.first?.phase == .sending &&
                   probe.spoken.count == 5 && probe.delivered.count == 3,
                   "A status query names only current participants and has no new model or member turn")
        probe.held = nil
        try await drain()
        try await post("谁有空？", quote: hello.id)
        try await drain()
        try expect(probe.spoken.count == 6 && probe.spoken[5].1.contains(hello.message.text),
                   "A quoted question always reaches the model with its exact reference")

        probe.result = #"{"reply":"可以让设计先看一眼。","assignments":[{"member":2,"task":"检查文字大小"}]}"#
        try await post("找人看一下按钮。")
        try await drain()
        let planned = try current()
        guard let proposal = planned.lastReply(topic: nil), let part = proposal.proposal?.parts.first else {
            throw AppCheckFailure("Missing single-person proposal")
        }
        try expect(part.memberID == second.id && probe.delivered.count == 3 && proposal.text == "可以让设计先看一眼。",
                   "A proposal is visible but has no execution side effects")
        try expect(proposal.visibleText == proposal.text + "\n\n" + (proposal.proposal?.summary ?? "") &&
                   proposal.visibleText.components(separatedBy: "检查文字大小").count == 2,
                   "Copy includes the visible assignments exactly once without executing them")
        let run = try GroupPlan.execution(for: proposal, in: planned, language: "zh-Hans", store: store)
        try await shelf.submit(run, store: store)
        try await drain()
        try expect(probe.delivered.count == 4 && probe.delivered.last?.0 == "设计" &&
                   probe.delivered.last?.1.contains("检查文字大小") == true, "The approved step reaches exactly one person")

        let bad = #"{"reply":"忙","assignments":[{"member":8,"task":"跳过用户"}]}"#
        probe.result = bad
        let malformed = try await post("这次再看看。")
        try await drain()
        try expect(try current().message(malformed.id)?.receipts.first?.phase == .failed &&
                   current().lastReply(topic: nil) == nil && probe.delivered.count == 4, "Invalid responses stay out of the timeline")
        for unsafe in [bad, #"{"reply":"好","assignments":[],"command":"shell"}"#,
                       #"{"reply":"好","reply":"坏","assignments":[]}"#,
                       #"{"assignments":[{"member":1.0,"task":"x"}],"reply":"好"}"#,
                       #"{"reply":"好","assignments":[{"member":2,"task":"a"},{"member":2,"task":"b"}]}"#,
                       #"{"reply":"NO_REPLY","assignments":[]}"#] {
            try expect(GroupArrangement.hostAnswer(unsafe, memberCount: 2) == nil, "Reject invalid structured output")
        }
        probe.held = probe.spoken.count
        let stop = try await post("先等等。")
        try await until("Host received input") { probe.spoken.count > (probe.held ?? Int.max) }
        let queued = try await post("排队的也取消。")
        shelf.stopAfterCurrent(group, plan: queued.id)
        shelf.stopAfterCurrent(group, plan: stop.id)
        try await drain()
        probe.held = nil
        let stopped = try current()
        try expect(stopped.message(stop.id)?.receipts.first?.phase == .ended &&
                   stopped.message(queued.id)?.receipts.first?.phase == .skipped,
                   "A stopped call and queued successor cannot create a late reply")

        let stale = try await prepare("换人前的草稿")
        var next = stopped.profile
        next.setHost(GroupHost(agent: main.agent, model: main.model, effort: main.effort))
        try await shelf.save(next, revision: stopped.revision)
        do {
            try await shelf.submit(stale, store: store)
            throw AppCheckFailure("Replaced host received a stale message")
        } catch GroupIssue.stale {}
        probe.result = #"{"assignments":[],"reply":"收到。"}"#
        try await post("新对话")
        try await drain()
        try expect(probe.spoken.last?.1.contains("明天下午") == false, "Changing host identity resets the context")
        let final = try current()
        let count = probe.spoken.count
        await shelf.load(retry: true)
        try expect(try current() == final && probe.spoken.count == count, "Reopen without replaying model turns")
        try GroupQuickReplyChecks.run()
        try await GroupDependencyChecks.run()
        try await GroupHostBatchChecks.run()
        try GroupHostFileChecks.run()
        try await GroupHostSessionChecks.run()
        try await GroupHostToolsChecks.run()
        #if CONCERTINO_PORTABLE_TEST
        try await GroupHostWebChecks.run()
        #endif
    }
}

#if !CONCERTINO_PORTABLE_TEST
import XCTest
final class GroupHostTests: XCTestCase {
    @MainActor func testConversationHost() async throws { try await GroupHostChecks.run() }
}
#endif
