import Foundation
@testable import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

/// Exercise published values directly. No desktop client, archive, index or
/// request worker participates, even for cases with active deliveries.
@MainActor enum ConversationActivityChecks {
    static func run() throws {
        let path = "/ActivityFixture"
        let now = Date()
        let enabled = Set(Agent.allCases)
        let activity = ConversationActivity(enabled: enabled)
        func session(_ agent: Agent, project: String? = nil) -> Session {
            let id = UUID().uuidString.lowercased()
            return Session(agent: agent, uuid: id, title: "Same name", roots: [path], updated: now,
                           archived: false, isChild: false, isSideChat: false,
                           projectID: agent == .antigravity ? project ?? UUID().uuidString.lowercased() : nil,
                           sourceFile: URL(fileURLWithPath: path + "/" + id, isDirectory: false),
                           antigravityOrigin: agent == .antigravity ? .desktop : nil,
                           codexDirectory: agent == .codex ? path : nil, codexProjectID: agent == .codex ? project : nil)
        }
        let caller = session(.codex), target = session(.antigravity)
        let turn = try ConversationTurn(source: caller, project: path, destination: .linked(target), prompt: "PRIVATE")
        var delivery = ConversationOutbox.Delivery(turn: turn)
        func record(_ phase: AgentLoopRecord.Phase, reverse: Bool = false, request: UUID = turn.id,
                    at date: Date = now, targetURI: String? = target.link.absoluteString) -> AgentLoopRecord {
            AgentLoopRecord(id: request.uuidString, requestID: request.uuidString,
                            direction: reverse ? .antigravityToCodex : .codexToAntigravity, phase: phase,
                            surface: "desktop", callerURI: (reverse ? target : caller).link.absoluteString,
                            targetURI: reverse ? caller.link.absoluteString : targetURI,
                            projectPath: path, promptPreview: "PRIVATE", model: "PRIVATE", error: "PRIVATE",
                            startedAt: date, updatedAt: date)
        }
        activity.update(deliveries: [caller.id: delivery], at: now)
        activity.update(loops: [record(.running), record(.running, reverse: true)], now: now)
        try expect(activity.entries.count == 2 && activity.entries.allSatisfy { $0.section == .working },
                   "Collapse a handoff only for the same caller, receiver and request")
        delivery.phase = .received
        delivery.targetID = target.id
        activity.update(deliveries: [caller.id: delivery], at: now)
        try expect(activity.entries.last?.link == .session(target.id, target.sourceFile) &&
                   activity.entries.last?.section == .recent, "A stale running journal cannot resurrect a finished turn")
        activity.update(deliveries: [:], at: now)
        activity.update(loops: [], now: now)
        try expect(activity.entries.count == 1, "Keep the last completed send after the composer is reused")
        let original = try ConversationTurn(source: caller, project: path, destination: .original, prompt: "PRIVATE")
        var reply = ConversationOutbox.Delivery(turn: original)
        reply.phase = .error("PRIVATE")
        activity.update(deliveries: [caller.id: reply], at: now)
        try expect(activity.entries.first?.link == .session(caller.id, caller.sourceFile) &&
                   activity.entries.first?.section == .attention && !String(describing: activity.entries).contains("PRIVATE"),
                   "Open the exact draft owner and withhold prompts, transport errors and previews")
        let start = try ConversationTurn(source: caller, project: path, destination: .newInProject, prompt: "PRIVATE")
        activity.update(deliveries: ["new": .init(turn: start)], at: now)
        try expect(activity.entries.first?.link == .project(path), "Never navigate to a new chat's reference session")
        activity.reset(enabled)
        activity.update(deliveries: [caller.id: delivery], at: nil)
        try expect(activity.entries.isEmpty, "An undated preexisting delivery must not be stamped with the current time")
        activity.update(loops: [record(.replied, at: now)], now: now)
        try expect(activity.entries.first?.date == now, "Reuse a verified completion date from the receipt")
        var retry = delivery
        retry.phase = .uncertain
        activity.update(deliveries: [caller.id: retry], at: now.addingTimeInterval(1))
        try expect(activity.entries.first?.section == .attention, "An old receipt must not clear a later retry")
        activity.update(loops: [record(.completed, at: now.addingTimeInterval(2))], now: now.addingTimeInterval(2))
        try expect(activity.entries.first?.section == .recent, "A newer confirmed receipt can resolve an uncertain handoff")
        activity.reset(enabled)
        activity.update(loops: [record(.syncing, request: UUID(), targetURI: caller.link.absoluteString),
                                record(.failed, request: UUID(), targetURI: nil)], now: now)
        try expect(activity.entries.first?.link == nil && activity.entries.last?.link == .project(path),
                   "Reject a target from the wrong client and preserve a verified project fallback")
        let older = now.addingTimeInterval(-7200)
        activity.reset(enabled)
        activity.update(loops: [record(.running, request: UUID(), at: now.addingTimeInterval(-90000)),
                                record(.awaitingRetry, request: UUID(), at: older),
                                record(.completed, request: UUID(), at: older),
                                record(.replied, request: UUID()),
                                record(.completed, request: UUID(), at: now.addingTimeInterval(-90000))], now: now)
        try expect(activity.visible(hours: 1, now: now).count == 3 && activity.visible(hours: 6, now: now).count == 4 &&
                   activity.entries.last?.date == older, "Time filters apply to recent work only and sort newest first")
        activity.update(loops: (0..<100).map { record(.completed, request: UUID(), at: now.addingTimeInterval(-Double($0))) }
                              + [record(.running), record(.awaitingRetry, reverse: true)], now: now)
        try expect(activity.entries.count == ConversationActivity.limit + 2 &&
                   !String(describing: activity.entries).contains("PRIVATE"), "Limit finished rows independently of live work")

        var profile = GroupProfile(title: "Room", motif: 0)
        let topic = GroupTopic("Topic")
        profile.topics.append(topic)
        func member(_ session: Session) -> GroupMember {
            .init(session: session, directory: path, alias: session.agent.name, role: "", motif: 0,
                  participation: .smart, joinedAfter: 0)
        }
        let first = member(caller), second = member(target)
        profile.set(first)
        profile.set(second)
        var room = GroupRoom(profile)
        let message = GroupMessage(topic: topic.id, text: "PRIVATE", receipts: [
            .init(id: UUID(), memberID: first.id, alias: first.alias, context: [], phase: .replied),
            .init(id: UUID(), memberID: second.id, alias: second.alias, context: [], phase: .queued)
        ], date: older)
        room.append(message)
        activity.reset(enabled)
        activity.update(rooms: [room], now: now)
        try expect(activity.entries.last?.link == nil, "A missing recorded reply must not open the question instead")
        let firstReply = GroupMessage(topic: topic.id, text: "PRIVATE", author: first, replyTo: message.id, date: now)
        room.append(firstReply)
        activity.update(rooms: [room], now: now)
        try expect(activity.entries.count == 2 && activity.entries.first?.status == "Queued" &&
                   activity.entries.first?.link == .group(room.id, topic.id, message.id) &&
                   activity.entries.last?.link == .group(room.id, topic.id, firstReply.id) &&
                   activity.entries.last?.date == now, "Show exact group topic and reply receipt, never double-count replies")
        var completed = room
        _ = completed.setPhase(.replied, request: message.receipts[1].id, messageID: message.id)
        let secondReply = GroupMessage(topic: topic.id, text: "PRIVATE", author: second, replyTo: message.id)
        completed.append(secondReply)
        let later = GroupMessage(topic: topic.id, text: "PRIVATE", receipts: [
            .init(id: UUID(), memberID: first.id, alias: first.alias, context: [], phase: .replied)
        ])
        completed.append(later)
        let laterReply = GroupMessage(topic: topic.id, text: "PRIVATE", author: first, replyTo: later.id)
        completed.append(laterReply)
        activity.update(rooms: [completed])
        for (receipt, answer) in zip(message.receipts + later.receipts, [firstReply, secondReply, laterReply]) {
            let entry = activity.entries.first { $0.id.request == receipt.id }
            try expect(entry?.link == .group(room.id, topic.id, answer.id),
                       "Resolve each group result by sender and request, even within the same topic")
        }
        var planning = GroupRoom(profile)
        let question = GroupMessage(topic: topic.id, text: "PRIVATE", receipts: [
            .init(id: UUID(), memberID: first.id, alias: first.alias, context: [], phase: .replied)
        ])
        planning.append(question)
        var response = GroupMessage(topic: topic.id, text: "PRIVATE", author: first, replyTo: question.id)
        response.proposal = GroupProposal(answer: #"[{"member":1,"task":"PRIVATE"},{"member":2,"task":"PRIVATE"}]"#,
                                          roster: [first, second])
        planning.append(response)
        activity.update(rooms: [planning])
        try expect(activity.entries.count == 1 && activity.entries.first?.section == .attention &&
                   activity.entries.first?.status == "Review tasks" &&
                   activity.entries.first?.link == .group(room.id, topic.id, response.id) &&
                   !String(describing: activity.entries).contains("PRIVATE"),
                   "An actionable proposal replaces its receipt without showing the plan")
        activity.reset([.codex])
        activity.update(rooms: [planning])
        try expect(activity.entries.first?.section == .recent, "Do not offer a plan that targets a disabled client")
        activity.reset(enabled)
        planning.append(GroupMessage(topic: topic.id, text: "PRIVATE"))
        activity.update(rooms: [planning])
        try expect(activity.entries.first?.section == .recent, "A later message retires the plan for its topic")
        activity.update(rooms: [], now: now)
        try expect(activity.entries.isEmpty, "Withdraw a deleted or unavailable archive")
        let id = UUID()
        func run(_ phase: EnsembleStore.Phase) -> ConversationActivity.Entry? {
            ConversationActivity.run(id: id, path: path, phase: phase, date: now)
        }
        activity.update(ensemble: run(.confirming), now: now)
        try expect(activity.entries.first?.section == .attention && activity.entries.first?.link == .ensemble(path),
                   "Ensemble approval needs a user action")
        activity.update(ensemble: run(.working), now: now)
        try expect(activity.entries.first?.section == .working, "Replace the same run's approval with progress")
        activity.update(ensemble: run(.done), now: now)
        activity.update(ensemble: run(.idle), now: now)
        try expect(activity.entries.count == 1 && activity.entries.first?.section == .recent, "Retain a completed run once")
        activity.reset([.codex])
        activity.update(loops: [record(.running), record(.failed, reverse: true)], now: now)
        activity.update(deliveries: [caller.id: delivery], at: now)
        activity.update(ensemble: run(.working), now: now)
        activity.update(rooms: [room], now: now)
        try expect(activity.entries.count == 1 && activity.entries.first?.subtitle == first.alias,
                   "Source changes discard prior history and hide disabled members, handoffs and ensemble activity")

        let suite = "ConversationActivityChecks." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let home = URL(fileURLWithPath: path, isDirectory: true)
        let store = AppStore(defaults: defaults, localIndex: LocalIndex(home: home, codexHome: home),
                             fetchCodexQuota: { nil })
        store.library.sessions = [caller, target]
        store.library.projects = [Project(path: path, agents: enabled, sessions: [caller, target])]
        store.conversationActivity.update(loops: [record(.running)], now: now)
        let request = ConversationActivity.ID.turn(caller.id, target.agent, turn.id)
        let destination = ConversationActivity.Destination(id: request, generation: store.sourceGeneration,
                                                           link: .session(target.id, target.sourceFile))
        var replaced = target
        replaced.sourceFile = home.appendingPathComponent("replacement", isDirectory: false)
        store.library.sessions = [caller, replaced]
        store.openConversationActivity(destination)
        try expect(store.trail.isEmpty, "Reject stale navigation after an index replacement")
        store.library.sessions = [caller, target]
        store.openConversationActivity(destination)
        try expect(store.trail == [target.id], "Open only the verified recipient when two session titles are identical")

        let feed = store.conversationActivity
        feed.reset(enabled)
        let projectID = "fixture"
        let a = session(.codex, project: projectID), b = session(.codex, project: projectID)
        let next = try ConversationTurn(source: caller, project: path, destination: .newInProject, prompt: "PRIVATE")
        let firstSend = ConversationOutbox.Delivery(turn: start, phase: .received, targetID: a.id, projectID: projectID)
        var secondSend = ConversationOutbox.Delivery(turn: next, phase: .sending, targetID: b.id, projectID: projectID)
        func locate(_ turn: ConversationTurn) -> ConversationActivity.Destination? {
            feed.entries.first { $0.id.request == turn.id }.flatMap(store.activityDestination)
        }
        store.library.codexProjectIDs[path] = [projectID]
        feed.update(deliveries: ["new": firstSend], at: now)
        feed.update(deliveries: [:], at: now)
        try expect(locate(start) == nil, "Wait for the actual desktop target instead of guessing from the project")
        let laterRecords = (0..<ConversationActivity.limit).map { _ in
            record(.completed, request: UUID(), at: now.addingTimeInterval(1))
        }
        feed.update(loops: laterRecords, now: now.addingTimeInterval(1))
        store.library.sessions = [caller, target, a, b]
        feed.update(loops: [], now: now.addingTimeInterval(1))
        feed.update(deliveries: ["new": secondSend], at: now)
        guard let saved = locate(start) else { throw AppCheckFailure("Dismissed receipt lost its target before indexing") }
        try expect(saved.link == .session(a.id, a.sourceFile) && locate(next)?.link == .session(b.id, b.sourceFile),
                   "A second busy send cannot redirect a finished result")
        secondSend.phase = .received
        feed.update(deliveries: ["new": secondSend], at: now)
        feed.update(deliveries: [:], at: now)
        store.openConversationActivity(saved)
        try expect(store.trail.last == a.id && locate(next)?.link == .session(b.id, b.sourceFile),
                   "Dismissed sends retain separate destinations")
        store.library.sessions = [caller, target, b]
        try expect(locate(start) == nil, "Removing the target must not fall back to the reference or another result")
        var moved = a
        moved.sourceFile = home.appendingPathComponent("another-file", isDirectory: false)
        store.library.sessions = [caller, target, moved, b]
        try expect(locate(start) == nil, "Reject a replacement file even if its native session ID is reused")
        store.library.sessions = [caller, target, a, b]
        store.library.codexProjectIDs[path] = ["other"]
        try expect(locate(start) == nil && locate(next) == nil, "A changed Codex project invalidates old destinations")
        let desktop = session(.antigravity, project: target.projectID)
        let ag = try ConversationTurn(source: target, project: path, destination: .newInProject, prompt: "PRIVATE")
        let created = ConversationOutbox.Delivery(turn: ag, phase: .received, targetID: desktop.id, projectID: target.projectID)
        store.library.sessions = [target, desktop]
        feed.update(deliveries: ["new": created], at: now)
        feed.update(deliveries: [:], at: now)
        try expect(locate(ag)?.link == .session(desktop.id, desktop.sourceFile), "Retain the verified Antigravity project")
        feed.reset([.codex])
        try expect(locate(ag) == nil && locate(start) == nil, "A source change retires all saved project destinations")
    }
}

#if !CONCERTINO_PORTABLE_TEST
import XCTest

final class ConversationActivityTests: XCTestCase {
    @MainActor func testConversationActivity() throws { try ConversationActivityChecks.run() }
}
#endif
