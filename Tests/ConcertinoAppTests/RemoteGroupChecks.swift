import Foundation
@testable import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
import XCTest
@testable import Concertino
#endif

/// Exercise the same journal and recipient checks as the Mac composer.
/// Nothing in this fixture can launch a desktop, read a catalog or use a peer.
@MainActor enum RemoteGroupChecks {
    private final class Worker {
        var calls: [(session: String, prompt: String, id: UUID)] = []
        var respond: @MainActor () async throws -> String = { "Public answer" }
        var allowed = true
    }

    private static func rejects(_ problem: RemoteProblem, _ action: () async throws -> Void) async throws {
        do {
            try await action()
            throw AppCheckFailure("Remote group operation should have failed with \(problem)")
        } catch let actual as RemoteProblem {
            try expect(problem == actual, "Expected \(problem), received \(actual)")
        }
    }

    static func run() async throws {
        let suite = "RemoteGroupChecks." + UUID().uuidString
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AppStore(defaults: defaults, localIndex: LocalIndex(home: home), fetchCodexQuota: { nil })
        let worker = Worker()
        let shelf = GroupShelf(file: nil) { session, _, prompt, id, _, _ in
            worker.calls.append((session.id, prompt, id))
            return try await worker.respond()
        }
        let remote = RemoteGroups(shelf: shelf)
        defer { worker.respond = { throw GroupTurnFailure.failed }; remote.reset() }
        var profile = GroupProfile(title: "Studio", motif: 1)
        let topic = GroupTopic(store.language.text("Main conversation"))
        profile.topics = [topic]
        var library = Library()
        for (name, role) in [("Writer", "翻译、用词与术语"), ("Editor", "测试和复现缺陷"),
                             ("Guest", "交互设计"), ("Paused", "网络与代理性能")] {
            let id = UUID().uuidString.lowercased()
            let guest = name == "Guest"
            let root = guest ? home.appendingPathComponent("Elsewhere") : home
            let session = Session(agent: .codex, uuid: id, title: "PRIVATE TITLE", roots: [root.path],
                                  updated: .now, archived: false, isChild: false, isSideChat: false,
                                  projectID: nil, sourceFile: root.appendingPathComponent(id),
                                  codexDirectory: root.path, codexProjectID: guest ? "other" : "private-project")
            library.sessions.append(session)
            profile.set(GroupMember(session: session, directory: root.path, alias: name, role: role, motif: name == "Editor" ? 11 : 0,
                                    participation: guest ? .named : name == "Paused" ? .paused : .smart, joinedAfter: 0))
        }
        store.library = library
        await shelf.load()
        try await shelf.save(profile, revision: 0)
        let spaces = remote.spaces(in: store)
        guard let space = spaces.first, space.rooms.count == 2 else { throw AppCheckFailure("Missing topic or main room") }
        let main = space.rooms[0].id, other = space.rooms[1].id
        try expect(space.rooms[0].title == space.rooms[1].title && space.rooms.map(\.isMain) == [true, false],
                   "A topic can have the same localized title as the main room")
        try expect(space.rooms.map(\.motif) == [1, 1], "Main and topic icons follow the group's own instrument")
        func row(_ id: String) -> RemoteRoom? {
            remote.spaces(in: store).flatMap(\.rooms).first { $0.id == id }
        }
        try expect(space.rooms.allSatisfy { $0.preview == nil && $0.active == false && $0.needsReview == false },
                   "An empty topic does not expose a draft or a request")
        let identity = [main, other, space.id]
        try expect(space.group && spaces == remote.spaces(in: store) && Set(identity).count == 3 &&
                   identity.allSatisfy { $0.hasPrefix("g") && !$0.contains("/") && !$0.contains(profile.id.uuidString) },
                   "Distinct ephemeral room and topic handles")
        let key = GroupDraftKey(group: profile.id, topic: topic.id)
        shelf.lastTopic[profile.id] = topic.id
        shelf.edit(.init(text: "PRIVATE LOCAL DRAFT"), at: key)
        func page(_ room: String, before: String? = nil) async throws -> RemotePage {
            guard case .page(let value) = try await remote.page(room, before: before, known: nil, store: store)
            else { throw AppCheckFailure("Expected a page") }
            _ = try RemoteWire.encode(RemoteReply.page(value))
            return value
        }
        func prepare(_ room: String, _ text: String) async throws -> (RemoteReview, GroupPlan) {
            try await remote.prepare(room: room, text: text, proposal: nil, store: store)
        }
        func run(_ plan: GroupPlan, _ room: String, id: UUID = UUID()) async throws -> RemoteTurn {
            try await remote.run(plan, room: room, id: id, store: store, authorized: { worker.allowed })
        }
        let empty = try await page(main)
        let unchanged = try await remote.page(main, before: nil, known: empty.version, store: store)
        try expect(empty.members == ["Writer", "Editor", "Guest"] && empty.messages.isEmpty && unchanged == .unchanged,
                   "A paused participant cannot be suggested and an unchanged page needs no refresh")
        try expect(empty.participants?.map(\.name) == empty.members && empty.participants?.map(\.motif) == [0, 11, 0] &&
                   empty.participants?.allSatisfy { $0.agent == "Codex" } == true,
                   "The identity list follows the authorized mention list in order, including named guests")
        store.library.sessions.remove(at: 2)
        guard case .page(let reduced) = try await remote.page(main, before: nil, known: empty.version, store: store)
        else { throw AppCheckFailure("Removing a session must invalidate the phone's roster") }
        try expect(reduced.participants?.map(\.name) == ["Writer", "Editor"] && reduced.members == ["Writer", "Editor"],
                   "An unavailable member disappears from both lists even when the message history is unchanged")
        store.library = library
        try expect(try await page(main).participants == empty.participants, "The original session restores the same instruments")
        try await rejects(.invalid) { _ = try await remote.prepare(room: main, text: nil, proposal: nil, store: store) }
        try await rejects(.invalid) { _ = try await remote.prepare(room: main, text: "@Writer Hi", proposal: "1", store: store) }
        try await rejects(.tooLong) { _ = try await prepare(main, String(repeating: "x", count: RemoteWire.inputLimit + 1)) }
        for text in ["@Paused test", "@Missing test", "不用回复，只做记录", "帮我看看", "大家都怎么看？"] {
            try await rejects(.noMember) { _ = try await prepare(main, text) }
        }
        let (review, single) = try await prepare(main, "请翻译这句话")
        try expect(review.tasks.map(\.recipient) == ["Writer"] && review.tasks.map(\.motif) == [0] &&
                   review.tasks.map(\.task) == single.targets.map(\.prompt) &&
                   worker.calls.isEmpty && shelf.room(profile.id)?.messages.isEmpty == true,
                   "Smart nomination previews one exact prompt without submitting it")
        let preview = String(decoding: try RemoteWire.encode(RemoteReply.review(review)), as: UTF8.self)
        try expect(!preview.contains(home.path) && !preview.contains(profile.members[0].sessionID) &&
                   !preview.contains("private-project") && !preview.contains("PRIVATE TITLE"),
                   "Reviews never expose native session and project metadata")
        worker.allowed = false
        try await rejects(.locked) { _ = try await run(single, main) }
        worker.allowed = true
        try await rejects(.stale) { _ = try await run(single, other) }
        try expect(worker.calls.isEmpty && shelf.running.isEmpty, "Reject revoked and cross-topic requests before dispatch")
        let done = try await run(single, main)
        try expect(done.state == .completed && done.reply == "Public answer" && !done.canStop &&
                   worker.calls.count == 1 && worker.calls[0].id == single.targets[0].id &&
                   worker.calls[0].session == profile.members[0].sessionID && worker.calls[0].prompt == review.tasks[0].task,
                   "Completion waits for the original confirmed request")
        try await rejects(.stale) { _ = try await run(single, main) }
        guard let room = shelf.room(profile.id) else { throw AppCheckFailure("Missing shelf") }
        let note = try GroupPlan(room: room, draft: .init(text: "PRIVATE NOTE", address: .note), topic: nil,
                                 recipientIDs: [], language: "en", store: store)
        try await shelf.submit(note, store: store)
        let mainLines = try await page(main)
        let clean = try await page(other)
        try expect(mainLines.messages.map(\.text) == ["请翻译这句话", "Public answer"] && clean.messages.isEmpty &&
                   mainLines.messages.map(\.fromMe) == [true, false] && shelf.draft(key).text == "PRIVATE LOCAL DRAFT" &&
                   shelf.lastTopic[profile.id] == topic.id, "No private notes, topic bleed or edits to Mac navigation")
        let wire = try RemoteWire.encode(RemoteReply.page(mainLines))
        let serialized = String(decoding: wire, as: UTF8.self)
        try expect(mainLines.messages.map(\.motif) == [nil, 0] && !serialized.contains("private-project") &&
                   profile.members.allSatisfy { !serialized.contains($0.id.uuidString) && !serialized.contains($0.sessionID) &&
                       !serialized.contains($0.role) },
                   "Only an authorized author's instrument is sent, without membership or session IDs")
        try expect(row(main)?.preview == "Public answer" && row(other)?.preview == nil,
                   "A local note or another topic's draft cannot replace the last visible exchange")

        let (all, multi) = try await prepare(other, "@all verify")
        let request = UUID()
        try expect(all.tasks.map(\.recipient) == ["Writer", "Editor"], "Broadcast excludes guests and paused members")
        worker.respond = {
            let active = try await page(other), inactive = try await page(main)
            try expect(active.active && !inactive.active && active.messages.isEmpty, "Activity and visibility are topic-specific")
            try expect(row(other)?.active == true && row(main)?.active == false && row(other)?.preview == nil,
                       "Report the running topic without revealing incomplete work")
            try await rejects(.notFound) { try remote.stop(room: main, id: request, store: store) }
            try await rejects(.notFound) { try remote.stop(room: other, id: UUID(), store: store) }
            try expect(shelf.stopping.isEmpty, "A foreign request cannot stop an active plan")
            try remote.stop(room: other, id: request, store: store)
            return "PRIVATE PARTIAL"
        }
        let stopped = try await run(multi, other, id: request)
        let stoppedPage = try await page(other)
        try expect(stopped.state == .stopped && stopped.reply == nil && worker.calls.count == 2 &&
                   shelf.room(profile.id)?.message(multi.id)?.receipts.map(\.phase) == [.replied, .skipped] &&
                   stoppedPage.messages.isEmpty, "Stop only subsequent steps, keep the Mac record and hide partial delivery")

        let (_, revocable) = try await prepare(other, "@Writer @Editor verify")
        worker.respond = { worker.allowed = false; return "PRIVATE REVOKED" }
        let revoked = try await run(revocable, other)
        worker.allowed = true
        try expect(revoked.state == .interrupted && revoked.reply == nil && worker.calls.count == 3 &&
                   shelf.room(profile.id)?.message(revocable.id)?.receipts.map(\.phase) == [.replied, .skipped],
                   "Revocation during a native turn prevents the next dispatch and hides its result")
        let (_, uncertain) = try await prepare(other, "@Writer check")
        worker.respond = { throw GroupTurnFailure.uncertain }
        let unknown = try await run(uncertain, other)
        let hidden = try await page(other)
        try expect(unknown.problem == .unknown && unknown.reply == nil && hidden.messages.isEmpty && worker.calls.count == 4,
                   "No resend or disclosure after an unconfirmed delivery")
        try expect(row(other)?.preview == nil && row(other)?.active == false,
                   "Stopped, revoked and uncertain turns never reach the directory")

        let goal = "大家自行分工，先写一篇介绍，再复核并交付定稿。"
        let (firstReview, planner) = try await prepare(other, goal)
        try expect(firstReview.tasks.map(\.recipient) == ["Writer"] && worker.calls.count == 4,
                   "Planning confirms only the planner")
        worker.respond = { #"[{"member":1,"task":"起草短文"},{"member":2,"task":"审校并交付定稿"}]"# }
        _ = try await run(planner, other)
        let proposed = try await page(other)
        guard let line = proposed.messages.last, line.proposal else { throw AppCheckFailure("Missing proposal action") }
        try expect(row(other)?.needsReview == true && row(main)?.needsReview == false &&
                   row(other)?.preview?.contains("起草短文") == true && row(other)?.preview?.contains("member") == false,
                   "Show a visible proposal and its human-readable summary in the correct topic only")
        func reviewPlan(_ room: String) async throws -> (RemoteReview, GroupPlan) {
            try await remote.prepare(room: room, text: nil, proposal: line.id, store: store)
        }
        try await rejects(.stale) { _ = try await reviewPlan(main) }
        try await rejects(.noMember) { _ = try await prepare(other, "继续") }
        let (reviewTasks, assignments) = try await reviewPlan(other)
        try expect(reviewTasks.ticket != firstReview.ticket && reviewTasks.tasks.map(\.recipient) == ["Writer", "Editor"] &&
                   reviewTasks.tasks.map(\.motif) == [0, 11] &&
                   reviewTasks.tasks[0].task.contains("起草短文") && reviewTasks.tasks[0].summary == "起草短文" && worker.calls.count == 5,
                   "Only the current proposal can open a distinct task confirmation without executing it")
        worker.respond = { worker.calls.count == 6 ? "Public draft" : "Final answer" }
        let final = try await run(assignments, other)
        try expect(final.state == .completed && final.reply == "Final answer" && worker.calls.count == 7 &&
                   worker.calls.last?.prompt.contains("Public draft") == true, "Confirmed handoff uses the real group sequence")
        try expect(row(other)?.needsReview == false && row(other)?.preview == "Final answer",
                   "Completion clears the review badge and previews only the public answer")
        try await rejects(.stale) { _ = try await reviewPlan(other) }

        let long = "🌱" + String(repeating: "á\n山🗨️", count: 13_000)
        worker.respond = { long }
        let (_, large) = try await prepare(main, "@Editor check")
        _ = try await run(large, main)
        let recent = try await page(main)
        guard let cursor = recent.older else { throw AppCheckFailure("Large response was lost") }
        try await rejects(.stale) { _ = try await page(other, before: cursor) }
        try await rejects(.stale) { _ = try await page(main, before: cursor + "x") }
        var fragments = recent.messages, older = recent.older
        for _ in 0..<6 {
            guard let anchor = older else { break }
            let preceding = try await page(main, before: anchor)
            try expect(preceding.participants == recent.participants, "Earlier pages retain the same authorized roster")
            fragments = preceding.messages + fragments
            older = preceding.older
        }
        try expect(older == nil && Set(fragments.map(\.id)).count == fragments.count &&
                   fragments.filter { $0.name == "Editor" }.allSatisfy { $0.motif == 11 } &&
                   fragments.filter { $0.name == "Editor" }.map(\.text).joined().utf8.elementsEqual(long.utf8),
                   "Bounded pages preserve the author's instrument and exact Unicode without exposing another topic")

        let second = RemoteGroups(shelf: shelf)
        try expect(second.spaces(in: store) == remote.spaces(in: store),
                   "A newly connected device can restore both the main conversation and the topic")
        let (_, frozen) = try await prepare(main, "@Writer check")
        guard let current = shelf.room(profile.id) else { throw AppCheckFailure("Lost room") }
        var changed = current.profile
        changed.motif = 12
        changed.members.removeFirst()
        changed.members[0].motif = -1
        changed.set(GroupMember(session: library.sessions[0], directory: home.path, alias: "Writer", role: "翻译",
                                motif: 12, participation: .smart, joinedAfter: current.messages.count))
        try await shelf.save(changed, revision: current.revision)
        try await rejects(.stale) { _ = try await run(frozen, main) }
        try expect(row(other)?.preview == nil && row(other)?.needsReview == false && row(other)?.motif == nil,
                   "Reusing an alias cannot revive a former member's handoff summary")
        try await rejects(.stale) { _ = try await prepare(main, "@Writer old name") }
        let afterRejoin = try await page(main)
        try expect(afterRejoin.participants?.map(\.name) == ["Editor", "Guest", "Writer"] &&
                   afterRejoin.participants?.map(\.motif) == [nil, 0, nil],
                   "Rejoining with the same name cannot restore an old or out-of-range instrument")
        try expect(afterRejoin.messages.last?.motif == 11, "Historical replies use their recorded author, not the current roster")
        try expect(!afterRejoin.messages.contains(where: { $0.name == "Writer" }) && worker.calls.count == 8,
                   "A reused alias cannot adopt history or an old ticket")
        let (updatedReview, updated) = try await prepare(main, "@Writer new membership")
        try expect(updated.targets.first?.member.id == changed.members.last?.id && updatedReview.tasks.map(\.motif) == [nil],
                   "The refreshed device must review the new member")
        try await rejects(.stale) {
            _ = try await second.prepare(room: main, text: "@Writer old name", proposal: nil, store: store)
        }
        remote.reset()
        try await rejects(.stale) { _ = try await page(main) }
        try expect(remote.spaces(in: store).first?.rooms.map(\.id) == [main, other], "A fresh library restores the same room handles")

        let (_, renewed) = try await prepare(other, goal)
        worker.respond = { #"[{"member":1,"task":"复核"},{"member":2,"task":"交付"}]"# }
        _ = try await run(renewed, other)
        let pending = try await page(other)
        guard let proposal = pending.messages.last, proposal.proposal, let beforeChange = shelf.room(profile.id)
        else { throw AppCheckFailure("Missing renewed proposal") }
        try expect(proposal.motif == nil, "Out-of-range instruments are omitted instead of mapped to a different member")
        let (_, oldPlan) = try await remote.prepare(room: other, text: nil, proposal: proposal.id, store: store)
        var differentRole = beforeChange.profile
        differentRole.members[0].role = "财务"
        try await shelf.save(differentRole, revision: beforeChange.revision)
        try await rejects(.stale) { _ = try await run(oldPlan, other) }
        let invalidated = try await page(other)
        try expect(invalidated.messages.last?.proposal == false && row(other)?.needsReview == false,
                   "Changed responsibilities invalidate the action and the review badge")
        try await rejects(.stale) {
            _ = try await remote.prepare(room: other, text: nil, proposal: proposal.id, store: store)
        }
        try expect(worker.calls.count == 9, "No execution after a member's role changes")

        var largeRoom = GroupProfile(title: "Many topics", motif: 1)
        largeRoom.topics = (0..<700).map { GroupTopic(String(repeating: "山", count: 72) + String($0)) }
        try await shelf.save(largeRoom, revision: 0)
        let listing = remote.spaces(in: store)
        let encoded = try RemoteWire.encode(RemoteReply.library(.init(canSend: true, spaces: listing)))
        try expect(listing.count == 2 && listing[1].rooms.count > 1 && encoded.count < 177 * 1024,
                   "Group listings leave room for native sessions in the same frame")
        try checkWire()
    }

    private static func checkWire() throws {
        let oldPage = Data(#"{"version":"v","messages":[],"members":["Writer"],"active":false}"#.utf8)
        let oldTask = Data(#"{"recipient":"Writer","agent":"Codex","task":"Draft"}"#.utf8)
        let page = try JSONDecoder().decode(RemotePage.self, from: oldPage)
        let task = try JSONDecoder().decode(RemoteReview.Item.self, from: oldTask)
        try expect(page.members == ["Writer"] && page.participants == nil && task.motif == nil,
                   "Older servers can still supply plain member names and task previews")

        let names = (10..<34).map { String($0) + String(repeating: "\u{0301}", count: 99) }
        let people = names.map { RemotePage.Participant(name: $0, motif: 11, agent: "Antigravity") }
        let text = String(repeating: "\u{1}", count: 72 * 1024 / 64)
        let token = String(repeating: "g", count: 25)
        let lines = (0..<64).map { RemotePage.Line(id: token + String($0), name: names[$0 % 24], fromMe: false,
                                                   text: text, date: .now, proposal: false, motif: 11) }
        let full = RemotePage(version: token, messages: lines, older: token, members: names, active: false, participants: people)
        let data = try RemoteWire.encode(RemoteReply.page(full))
        try expect(data.count < RemoteWire.maximumBytes,
                   "A full roster and 64 lines of escape-heavy text fit in a single frame")
    }
}

#if !CONCERTINO_PORTABLE_TEST
final class RemoteGroupTests: XCTestCase {
    @MainActor func testRemoteGroups() async throws { try await RemoteGroupChecks.run() }
}
#endif
