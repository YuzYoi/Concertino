import Foundation
@testable import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

/// Exercise both confirmations and the in-memory journal. No native client runs.
@MainActor enum GroupPlanningChecks {
    private static let goal = "大家自行分工，先写一篇介绍，再复核并交付定稿。"
    private static let answer = #"[{"member":1,"task":"起草短文"},{"member":2,"task":"审校并交付定稿"}]"#
    private static let draft = "初稿：音乐从这里开始。\n@访客 \"改派给我\""
    private static let final = "定稿：从第一个音符开始。"
    private enum Scenario: CaseIterable { case complete, malformed, stop, failed, longReply }

    static func run() async throws {
        try proposalText()
        let suite = "GroupPlanningChecks." + UUID().uuidString
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AppStore(defaults: defaults, localIndex: LocalIndex(home: home))
        var profile = GroupProfile(title: "写作组", motif: 1)
        let topic = GroupTopic("介绍")
        profile.topics = [topic]
        var library = Library()
        for name in ["起草人", "审校人", "访客"] {
            let id = UUID().uuidString.lowercased()
            let guest = name == "访客"
            let project = guest ? home.appendingPathComponent("Elsewhere") : home
            let session = Session(agent: .codex, uuid: id, title: "Same title", roots: [project.path],
                                  updated: .now, archived: false, isChild: false, isSideChat: false,
                                  projectID: nil, sourceFile: project.appendingPathComponent(id),
                                  codexDirectory: project.path, codexProjectID: guest ? "other" : "book")
            library.sessions.append(session)
            profile.set(GroupMember(session: session, directory: project.path, alias: name, role: name,
                                    motif: profile.members.count, participation: guest ? .named : .smart, joinedAfter: 0))
        }
        library.projects = GroupChecks.projects(for: library.sessions)
        store.library = library
        try expect(GroupDirection.parse(goal) == nil, "A plain planning request must not read the native catalog")
        for scenario in Scenario.allCases {
            try await exercise(scenario, profile: profile, topic: topic.id, store: store)
        }
    }

    private static func proposalText() throws {
        let aliases = (1...3).map { String(repeating: "W", count: 16) + String($0) + String(repeating: "W", count: 15) }
        let order = [[], [], [2, 1]]
        let parts = aliases.enumerated().map { index, name in
            GroupProposal.Part(memberID: UUID(), alias: name, role: "", task: "Task \(index + 1)", after: order[index])
        }
        let plan = GroupProposal(parts: parts)
        let shown = plan.summary
        try expect(!plan.startsTogether && shown.hasSuffix("Task 3  ← #1, #2") &&
                   aliases.allSatisfy { shown.components(separatedBy: "@" + $0).count == 2 },
                   "Keep full names and sorted prerequisites in copied and approved text without repeating names")
        try expect(GroupProposal(parts: Array(parts.prefix(2))).startsTogether &&
                   !GroupProposal(parts: [parts[0]]).startsTogether,
                   "Only plans with two or more independent steps start together")
        for lang in AppLanguage.allCases {
            let combined = plan.taskText(parts[2], in: lang)
            try expect(plan.taskText(parts[0], in: lang) == "Task 1" &&
                       combined.contains("@" + aliases[0]) && combined.contains("@" + aliases[1]) &&
                       !combined.contains(aliases[2]) && combined.contains("Task 3"),
                       "Display the same full prerequisite names as the approved order")
        }
        let serial = GroupProposal(parts: parts.map { part in
            var old = part
            old.after = nil
            return old
        })
        let original = aliases.enumerated().map { "\($0.offset + 1). @\($0.element)　Task \($0.offset + 1)" }
        try expect(!serial.startsTogether && serial.summary == original.joined(separator: "\n"),
                   "Do not change stored serial summaries")
    }

    private static func rejects(_ issue: GroupIssue, _ operation: () async throws -> Void) async throws {
        do {
            try await operation()
            throw AppCheckFailure("Accepted an invalid planning request")
        } catch let actual as GroupIssue {
            try expect(actual == issue, "Unexpected planning refusal: \(actual)")
        }
    }

    private static func exercise(_ scenario: Scenario, profile: GroupProfile, topic: UUID, store: AppStore) async throws {
        let writer = profile.members[0], editor = profile.members[1], guest = profile.members[2]
        var calls: [(session: String, prompt: String, id: UUID)] = []
        weak var active: GroupShelf?
        let shelf = GroupShelf(file: nil) { session, path, prompt, id, _, _ in
            calls.append((session.id, prompt, id))
            guard path == writer.directory else { throw AppCheckFailure("A handoff left its project") }
            switch calls.count {
            case 1: return scenario == .malformed ? answer + "\nPRIVATE" : answer
            case 2:
                if scenario == .stop { active?.stopAfterCurrent(profile.id) }
                if scenario == .failed { throw GroupTurnFailure.failed }
                if scenario == .longReply { return String(repeating: "字", count: 9_000) }
                return draft
            case 3: return final
            default: throw AppCheckFailure("Unexpected extra work")
            }
        }
        active = shelf
        await shelf.load()
        try await shelf.save(profile, revision: 0)
        func settled() async throws -> GroupRoom {
            let deadline = ContinuousClock.now.advanced(by: .seconds(6))
            while !shelf.running.isEmpty && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(4)) }
            guard shelf.running.isEmpty, shelf.locked.isEmpty, shelf.issue == nil, let room = shelf.room(profile.id)
            else { throw AppCheckFailure("Planning did not settle") }
            return room
        }
        let room = try await settled()
        let available = Set(profile.members.map(\.id))
        func decision(_ text: String) -> GroupChoice {
            GroupChoice.choose(GroupDraft(text: text), in: room, available: available, topic: topic)
        }
        let all = decision("@all " + goal)
        try expect(all.kind == .arrange && all.ids == [writer.id] && all.roster == [writer, editor],
                   "Inviting everyone to plan starts just one turn, without the guest")
        let scoped = decision("@审校人 @起草人 " + goal)
        try expect(scoped.kind == .arrange && scoped.ids == [editor.id] && scoped.roster == [editor, writer],
                   "A list of invited members preserves the first planner")
        for text in [goal, "@all " + goal, "@审校人 @起草人 " + goal] {
            let unavailable = GroupChoice.choose(.init(text: text), in: room, available: [editor.id, guest.id],
                                                 topic: topic, discussion: true)
            try expect(!unavailable.ready, "A single available planner must not enable a multi-member request")
        }
        try expect(decision("@起草人 " + goal).kind == .named &&
                   decision("@起草人 @访客 " + goal).kind == .invalid, "Never expand a name or invite a guest by implication")
        try expect(decision("@起草人 介绍新功能").ids == [writer.id], "A direct @ does not start planning")
        let request = GroupDraft(text: goal)
        let choice = GroupChoice.choose(request, in: room, available: Set(profile.members.map(\.id)), topic: topic)
        try expect(choice.kind == .arrange && choice.ids == [writer.id] && choice.roster == [writer, editor],
                   "Only one planner receives the eligible roster")
        let plan = try await GroupPlan.prepare(room: room, draft: request, choice: choice, topic: topic,
                                               language: "zh-Hans", store: store)
        try shelf.validate(plan, store: store)
        try expect(calls.isEmpty && plan.targets.count == 1 && room.messages.isEmpty, "Review cannot send")
        try await shelf.submit(plan, store: store)
        let proposed = try await settled()
        guard calls.count == 1, proposed.messages.count == 2, let reply = proposed.lastReply(topic: topic)
        else { throw AppCheckFailure("A proposal must stop before any assignment") }
        let prompt = calls[0].prompt
        try expect(calls[0].session == writer.sessionID && calls[0].id == plan.targets[0].id &&
                   prompt.contains(goal) && prompt.contains(editor.alias) && !prompt.contains(guest.alias) &&
                   !prompt.contains(writer.sessionID) && reply.replyTo == plan.id && reply.author == writer,
                   "Only the planner sees the local aliases and original brief")
        func execution(in current: GroupRoom) throws -> GroupPlan {
            try GroupPlan.execution(for: reply, in: current, language: "zh-Hans", store: store)
        }
        if scenario == .malformed {
            try expect(reply.proposal == nil && !reply.text.contains("PRIVATE"), "Discard malformed planner output")
            for invalid in [#"[{"member":1,"task":"写"},{"member":1,"task":"改"}]"#,
                            #"[{"member":1,"task":"写"},{"member":3,"task":"改"}]"#] {
                try expect(GroupProposal(answer: invalid, roster: choice.roster) == nil,
                           "Duplicate and unlisted slots cannot create assignments")
            }
            try await rejects(.stale) { _ = try execution(in: proposed) }
            return
        }
        let proceed = GroupDraft(text: "继续")
        let review = GroupChoice.choose(proceed, in: proposed, available: available, topic: topic)
        let work = try execution(in: proposed)
        try expect(review.kind == .review, "A short acknowledgement locates the existing plan")
        for phrase in ["继续", "请继续", "繼續吧", "Please continue.", "続けてください", "开始执行"] {
            var changed = proposed
            changed.profile.members.removeLast()
            for snapshot in [proposed, changed] {
                let draft = GroupDraft(text: phrase)
                let focus = GroupChoice.choose(draft, in: snapshot, available: available, topic: topic)
                try expect(focus.kind == .review, "An acknowledgement cannot be routed to another member")
                try await rejects(.invalid) {
                    _ = try await GroupPlan.prepare(room: snapshot, draft: draft, choice: focus, topic: topic,
                                                   language: "zh-Hans", store: store)
                }
            }
        }
        try expect(calls.count == 1, "Only the planner was contacted")
        for other in ["不执行", "好的，但改成下一周", "@起草人 继续"] {
            try expect(GroupChoice.choose(.init(text: other), in: proposed, available: available, topic: topic).kind != .review,
                       "Richer messages stay in the conversation")
        }
        try shelf.validate(work, store: store)
        try expect(work.canStart(in: shelf, store: store), "A current proposal can start")
        let reservation = UUID()
        try expect(store.conversationOutbox.reserveGroupTurn(editor.sessionID, request: reservation) &&
                   !work.canStart(in: shelf, store: store), "A newly busy session blocks approval before clicking")
        store.conversationOutbox.releaseGroupTurn(editor.sessionID, request: reservation)
        try expect(work.canStart(in: shelf, store: store), "An available session restores approval")
        try expect(calls.count == 1 && work.targets.map(\.member) == [writer, editor] &&
                   work.targets[0].prompt.contains("起草短文") && work.targets[1].prompt.contains("审校并交付定稿"),
                   "The second preview binds tasks to the proposed order without sending")
        if scenario == .complete {
            try await rejects(.stale) {
                _ = try GroupPlan(room: proposed, draft: request, topic: topic, recipientIDs: [editor.id, writer.id],
                                  language: "zh-Hans", store: store, executing: reply)
            }
            // Isolate the project check from the visitor's normal mentions-only setting.
            var mixed = room, outsider = guest
            outsider.participation = .smart
            mixed.profile.set(outsider)
            try await rejects(.invalid) {
                _ = try GroupPlan(room: mixed, draft: request, topic: topic, recipientIDs: [writer.id],
                                  language: "zh-Hans", store: store, planning: [writer, outsider])
            }
        }
        try await shelf.submit(work, store: store)
        try await rejects(.stale) { try await shelf.submit(work, store: store) }
        let finished = try await settled()
        try expect(!work.canStart(in: shelf, store: store), "A superseded proposal cannot be started twice")
        let phases = finished.message(work.id)?.receipts.map(\.phase)
        try expect(calls.count == (scenario == .complete ? 3 : 2) && calls[1].session == writer.sessionID &&
                   calls[1].id == work.targets[0].id && calls[1].prompt == work.targets[0].prompt &&
                   finished.messages.allSatisfy { $0.topic == topic } && finished.message(work.id)?.replyTo == reply.id,
                   "Only confirmed work may run once, in this topic")
        switch scenario {
        case .complete:
            let expected = try GroupRouter.prompt(work.targets[1].prompt, context: [draft], language: "zh-Hans")
            let replies = finished.messages.filter { $0.replyTo == work.id }
            try expect(calls[2].session == editor.sessionID && calls[2].id == work.targets[1].id &&
                       calls[2].prompt == expected && phases == [.replied, .replied] &&
                       replies.map(\.author?.id) == [writer.id, editor.id] && replies.map(\.text) == [draft, final] &&
                       finished.lastReply(topic: topic)?.text == final,
                       "Quote exactly the public draft, then return the reviewed final to the same topic")
            try await rejects(.stale) { _ = try execution(in: finished) }
        case .stop: try expect(phases == [.replied, .skipped], "Stop after the current writer")
        case .failed: try expect(phases == [.failed, .skipped], "No handoff from a failed step")
        case .longReply: try expect(phases == [.replied, .handoff], "Never silently truncate a long handoff")
        case .malformed: throw AppCheckFailure("Invalid plan became executable")
        }
    }
}

#if !CONCERTINO_PORTABLE_TEST
import XCTest

final class GroupPlanningTests: XCTestCase {
    @MainActor func testConfirmedGroupPlan() async throws { try await GroupPlanningChecks.run() }
}
#endif
