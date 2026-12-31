import Foundation
import SwiftUI
@testable import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

/// The shelf and SQLite journal are real. Only the final, metered call is replaced.
@MainActor enum GroupChecks {
    static func projects(for sessions: [Session]) -> [Project] {
        Dictionary(grouping: sessions, by: { $0.roots[0] }).map { path, rows in
            Project(path: path, agents: Set(rows.map(\.agent)), sessions: rows)
        }.sorted { $0.path < $1.path }
    }

    private static func conversation(_ agent: Agent, in home: URL) -> Session {
        let id = UUID().uuidString.lowercased()
        return Session(agent: agent, uuid: id, title: "Same name", roots: [home.path],
                       updated: .now, archived: false, isChild: false, isSideChat: false,
                       projectID: agent == .antigravity ? UUID().uuidString.lowercased() : nil,
                       sourceFile: home.appendingPathComponent(id),
                       antigravityOrigin: agent == .antigravity ? .desktop : nil,
                       codexDirectory: agent == .codex ? home.path : nil,
                       codexProjectID: agent == .codex ? "project" : nil)
    }

    private static func member(_ session: Session, _ name: String, _ role: String, joined: Int = 0) -> GroupMember {
        GroupMember(session: session, directory: session.roots[0], alias: name, role: role,
                    motif: 1, participation: .smart, joinedAfter: joined)
    }

    private static func rejects(_ issue: GroupIssue, _ action: () async throws -> Void) async throws {
        do {
            try await action()
            throw AppCheckFailure("Unexpected group mutation")
        } catch let error as GroupIssue {
            try expect(issue == error, "Wrong group failure \(error), expected \(issue)")
        }
    }

    private static func settle(_ shelf: GroupShelf) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(6))
        // An archive event can commit immediately after the final turn.
        while (!shelf.running.isEmpty || !shelf.locked.isEmpty) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(4))
        }
        try expect(shelf.running.isEmpty && shelf.locked.isEmpty && shelf.issue == nil, "Group sends must settle")
    }

    static func run() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let suite = "GroupChecks." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        try composerSurface()
        try hostPortraits(in: home)
        try await groupNavigation(in: home, defaults: defaults)
        try await archiving(in: home, defaults: defaults)
        let store = AppStore(defaults: defaults, localIndex: LocalIndex(home: home))
        let a = conversation(.codex, in: home), b = conversation(.antigravity, in: home)
        let other = conversation(.codex, in: home.appendingPathComponent("other"))
        let editor = member(a, "Ann", "UI layout")
        var qa = member(b, "Ann Lee", "testing")
        qa.motif = 2
        var visitor = member(other, "Sam", "API")
        visitor.motif = 3
        visitor.participation = .named
        var group = GroupProfile(title: "Trail", motif: 0)
        group.hostMotif = 10
        group.set(editor)
        group.set(qa)
        group.set(visitor)
        group.topics = [GroupTopic("Map")]
        var library = Library()
        library.sessions = [a,b,other]
        library.projects = projects(for: library.sessions)
        store.library = library
        try portraits(in: home, profile: group)
        try routing(group, store: store)
        try await lateReplies(group, file: home.appendingPathComponent("Late/archive.sqlite3"))
        try await longDraft(group)
        try await motifs(group, store: store, file: home.appendingPathComponent("Motifs/archive.sqlite3"))
        try await deletion(group, store: store, file: home.appendingPathComponent("Topics/archive.sqlite3"))
        try await membership(in: home, store: store)
        try await send(group, store: store, home: home)
        try await recovery(group, store: store, file: home.appendingPathComponent("Interrupted/archive.sqlite3"))
        try await modelAvailability(group, store: store)
    }

    private static func composerSurface() throws {
        var environment = EnvironmentValues()
        for scheme in [ColorScheme.light, .dark] {
            environment.colorScheme = scheme
            for ivory in [false, true, false] {
                environment.pageIvory = ivory
                let expected = ivory ? Surface.page.resolve(in: environment) : Surface.card.original
                try expect(Surface.card.resolve(in: environment) == expected,
                           "The group composer must follow ivory and restore the original fill on exit")
            }
        }
    }

    private static func groupNavigation(in home: URL, defaults: UserDefaults) async throws {
        let shelf = GroupShelf(file: home.appendingPathComponent("Navigation/archive.sqlite3"))
        let store = AppStore(defaults: defaults, localIndex: LocalIndex(home: home), groupShelf: shelf)
        await shelf.load()
        let topic = GroupTopic("Review")
        let draft = GroupDraft(text: "Keep this draft")
        for title in ["First", "Middle", "Last"] {
            var profile = GroupProfile(title: title, motif: 0)
            profile.repairHostMotif()
            if title == "Last" { profile.topics = [topic] }
            try await shelf.save(profile, revision: 0)
        }
        let first = shelf.rooms[0], middle = shelf.rooms[1], last = shelf.rooms[2]
        let key = GroupDraftKey(group: last.id, topic: topic.id)
        shelf.lastTopic[last.id] = topic.id
        shelf.edit(draft, at: key)
        store.select(.groups(middle.id))
        try await rejects(.stale) { try await shelf.delete(middle.id, revision: middle.revision - 1) }
        try expect(store.route == .groups(middle.id) && shelf.rooms.count == 3,
                   "A rejected deletion must leave the selection intact")
        try await shelf.delete(middle.id, revision: middle.revision)
        try expect(store.route == .groups(last.id) && shelf.selectedTopic(in: last) == topic.id &&
                   shelf.draft(key).text == draft.text, "Select the next group with its own topic and draft")
        var prepared = false
        store.select(.groups(middle.id))
        store.openDetail(.groups(middle.id)) { _ in prepared = true }
        try expect(store.route == .groups(last.id) && !prepared, "Ignore stale links to a deleted group")
        try await shelf.delete(last.id, revision: last.revision)
        try expect(store.route == .groups(first.id), "Deleting the last row selects the previous row")
        store.openDetail(.insights)
        try expect(store.routeHistory.last == .groups(first.id), "A valid group can be a back destination")
        try await shelf.delete(first.id, revision: first.revision)
        store.back()
        try expect(store.route == .insights && store.routeHistory.isEmpty && !store.usesHomeRoute,
                   "Deleting a background group must not switch pages or leave a stale back destination")
        var only = GroupProfile(title: "Only", motif: 0)
        only.repairHostMotif()
        try await shelf.save(only, revision: 0)
        store.select(.groups(only.id))
        guard let current = shelf.room(only.id) else { throw AppCheckFailure("Missing newly created group") }
        try await shelf.delete(only.id, revision: current.revision)
        try expect(store.usesHomeRoute && store.route == store.homeRoute && shelf.rooms.isEmpty,
                   "Deleting the only selected group returns to the normal starting page")
        await shelf.load(retry: true)
        try expect(shelf.ready && shelf.rooms.isEmpty && store.usesHomeRoute, "Reload cannot resurrect a deleted group")
    }

    private static func hostPortraits(in home: URL) throws {
        var profile = GroupProfile(title: "Team", motif: 0)
        profile.topics = (0..<20).map { GroupTopic("Topic \($0)") }
        profile.setHost(nil)
        let topic = profile.topics[0].id
        try expect(profile.hostMotif == 0 && profile.needsHost(in: nil) && profile.needsHost(in: topic) &&
                   !profile.needsHost(in: UUID()), "One reserved portrait and one offline policy across all conversations")
        var extra = member(conversation(.codex, in: home), "Extra", "")
        extra.motif = 0
        try expect(!profile.set(extra), "A group without an assigned model still reserves its host portrait")
        for i in 1...11 {
            var next = member(conversation(.codex, in: home), "Member \(i)", "")
            next.motif = i
            try expect(profile.set(next), "Every member place must remain usable with many conversations")
        }
        try expect(profile.isFull && profile.canAssignHost && profile.members.count == 11 &&
                   profile.unavailableMemberMotifs().count == ScoreTheme.count && !profile.set(extra),
                   "No conversation can consume or extend the eleven session places")
        let roster = profile.members
        let host = GroupHost(agent: .codex, model: "test", effort: "medium")
        profile.setHost(host)
        try expect(profile.host(in: nil) == host && profile.host(in: topic) == host && profile.host(in: UUID()) == nil &&
                   !profile.needsHost(in: topic) && profile.members == roster, "Assigning one shared host preserves all members")
        let named = GroupRoom(profile).deletingConversation(nil).room
        try expect(named.profile.host(in: nil) == nil && named.profile.host(in: topic) == host &&
                   named.profile.hostMotif == profile.hostMotif, "Deleting the main conversation keeps the host")
        let previous = profile
        profile.hostMotif = 1
        try expect(!profile.acceptsMotifChanges(from: previous) && !GroupRoom(profile).valid(in: []),
                   "The host cannot take a member's portrait")
        profile = previous
        var collision = roster[0]
        collision.motif = 0
        try expect(!profile.set(collision) && profile == previous, "A member cannot take the host portrait")
        profile.members.removeLast()
        let current = profile
        profile.hostMotif = 11
        try expect(profile.acceptsMotifChanges(from: current) && profile.sameWork(as: current) &&
                   profile.groupHost == host && profile.members == current.members,
                   "Changing artwork never replaces a host or membership identity")
        guard var old = try JSONSerialization.jsonObject(with: JSONEncoder().encode(profile)) as? [String: Any] else {
            throw AppCheckFailure("Missing group header")
        }
        old.removeValue(forKey: "hostMotif")
        old["mainConversationMotif"] = 0
        old["topics"] = [["id": topic.uuidString, "title": "Original", "motif": 11]]
        var preferred = try JSONDecoder().decode(GroupProfile.self, from: JSONSerialization.data(withJSONObject: old))
        preferred.repairHostMotif()
        try expect(preferred.hostMotif == 0, "Prefer a usable original main conversation portrait")
        old["mainConversationMotif"] = 1
        var migrated = try JSONDecoder().decode(GroupProfile.self, from: JSONSerialization.data(withJSONObject: old))
        migrated.repairHostMotif()
        guard let clean = try JSONSerialization.jsonObject(with: JSONEncoder().encode(migrated)) as? [String: Any] else {
            throw AppCheckFailure("Missing migrated group header")
        }
        let saved = clean["topics"] as? [[String: Any]]
        try expect(migrated.hostMotif == 11 && migrated.members == current.members && clean["mainConversationMotif"] == nil &&
                   saved?.count == 1 && saved?.first?["motif"] == nil,
                   "Migrate a free portrait once without keeping per-conversation artwork")
    }

    private static func archiving(in home: URL, defaults: UserDefaults) async throws {
        let project = conversation(.codex, in: home), orphan = conversation(.codex, in: home)
        let solo = Session(agent: .codex, uuid: UUID().uuidString.lowercased(), title: "Review", roots: [],
                           updated: .now, archived: false, isChild: false, isSideChat: false, projectID: nil,
                           sourceFile: home.appendingPathComponent("review"), isProjectless: true, codexDirectory: home.path)
        let others = (2..<GroupProfile.memberLimit).map { _ in conversation(.codex, in: home) }
        var library = Library()
        library.sessions = [project, solo, orphan] + others
        library.projects = [Project(path: home.path, agents: [.codex], sessions: [project] + others)]
        var calls: [String] = []
        let file = home.appendingPathComponent("Departures/archive.sqlite3")
        let shelf = GroupShelf(file: file) { session, _, _, _, store in
            calls.append(session.id)
            // Retire the next recipient during the first turn of the queue.
            if session.id == project.id { store.library.sessions[1].archived = true }
            return "Checked"
        }
        let store = AppStore(defaults: defaults, localIndex: LocalIndex(home: home), groupShelf: shelf)
        store.library = library
        await shelf.load()
        try expect(store.groupCandidate(project.id) != nil && store.groupCandidate(solo.id) != nil &&
                   GroupTurnDriver.canSend(orphan) && store.groupCandidate(orphan.id) == nil,
                   "Offer project and standalone conversations, never unlisted transcripts")
        let first = member(project, "Dev", "")
        func reviewer(joined: Int) -> GroupMember {
            GroupMember(session: solo, directory: home.path, alias: "Review", role: "", motif: 0,
                        participation: .named, joinedAfter: joined)
        }
        let second = reviewer(joined: 0), topic = GroupTopic("Release")
        var group = GroupProfile(title: "Team", motif: 0)
        group.topics = [topic, GroupTopic("Design")]
        group.hostMotif = 10
        group.set(first)
        func room() throws -> GroupRoom {
            guard let room = shelf.room(group.id) else { throw AppCheckFailure("Lost the group after a scan") }
            return room
        }
        try await shelf.save(group, revision: 0)
        let selectedAt = try room().revision
        group.set(second)
        store.library.sessions[1].archived = true
        try expect(store.groupCandidate(solo.id) == nil, "Archiving removes the selected candidate")
        try await rejects(.missing) { try await shelf.save(group, revision: selectedAt) }
        store.library = library
        try await shelf.save(group, revision: selectedAt)
        store.library = Library()
        await shelf.load(retry: true)
        try expect(try room().profile == group && room().messages.isEmpty, "An empty scan is not an archive signal")
        var unlisted = library
        unlisted.projects = []
        store.library = unlisted
        try expect(shelf.session(first, store: store) == nil && shelf.session(second, store: store) == solo,
                   "The shelf excludes a project removed from the sidebar without blocking standalone replies")
        store.library = library
        let ask = try GroupPlan(room: room(), draft: .init(text: "@Review Ready?"), topic: topic.id,
                                recipientIDs: [second.id], language: "en", store: store)
        try await shelf.submit(ask, store: store)
        try await settle(shelf)
        let history = try room().messages
        try expect(history.count == 2 && history.last?.replyTo == ask.id && history.last?.author == second,
                   "Replies from a standalone thread stay in the chosen topic")
        let original = GroupDraftKey(group: group.id, topic: topic.id)
        let answerID = history[1].id
        shelf.lastTopic[group.id] = topic.id
        store.select(.groups(group.id))
        try expect(store.currentGroupMessage(answerID, at: original)?.visibleText == "Checked",
                   "Quote and Copy resolve the original reply in the selected conversation")
        store.openProductPage(.changes)
        try expect(store.currentGroupMessage(answerID, at: original) == nil, "A retained menu cannot act behind a panel")
        store.closeProductPage()
        store.groupEditor = .settings(group.id)
        try expect(store.currentGroupMessage(answerID, at: original) == nil, "Block a menu behind group settings")
        store.groupEditor = nil
        store.isQuitting = true
        try expect(store.currentGroupMessage(answerID, at: original) == nil, "A stale row cannot act during exit")
        store.isQuitting = false
        try expect(store.currentGroupMessage(answerID, at: original)?.id == answerID, "Restore valid row actions")
        shelf.lastTopic[group.id] = nil
        try expect(store.currentGroupMessage(answerID, at: original) == nil &&
                   store.currentGroupMessage(answerID, at: .init(group: group.id, topic: nil)) == nil,
                   "A stale menu cannot quote or copy across conversations")
        shelf.lastTopic[group.id] = topic.id
        store.select(nil)
        try expect(store.currentGroupMessage(answerID, at: original) == nil && shelf.draft(original).isVacant,
                   "Leaving a group invalidates its old controls without mutating any draft")
        shelf.lastTopic[group.id] = nil
        try await shelf.setMotif(2, in: group.id, member: second.id, replacing: second.motif)
        var full = try room().profile
        let free = (0..<ScoreTheme.count).filter { !full.unavailableMemberMotifs().contains($0) }
        for (slot, source) in zip(free, others) {
            var next = member(source, "Agent\(slot)", "", joined: history.count)
            next.motif = slot
            full.set(next)
        }
        try await shelf.save(full, revision: room().revision)
        let key = GroupDraftKey(group: group.id, topic: nil)
        var named = GroupDraft()
        named.replaceText("@Review Next?", members: full.members)
        try expect(full.isFull && shelf.draft(key).isVacant, "Prepare a full group with a named draft")
        shelf.edit(named, at: key)
        let queue = try GroupPlan(room: room(), draft: .init(text: "@Dev @Review Check the build"), topic: nil,
                                  recipientIDs: [first.id, second.id], language: "en", store: store)
        try await shelf.submit(queue, store: store)
        try await settle(shelf)
        let left = try room()
        // Depending on when the archive writes, the second turn sees a missing
        // membership or an unavailable source. Neither may enter delivery.
        let phases = left.message(queue.id)?.receipts.map(\.phase)
        try expect(calls == [solo.id, project.id] && (phases == [.replied, .skipped] || phases == [.replied, .unavailable]),
                   "Archiving a queued recipient prevents delivery without losing the first answer")
        try expect(left.profile.members.count == GroupProfile.memberLimit - 1 && !left.profile.isFull &&
                   !left.profile.occupiedMotifs().contains(2) && shelf.owner(of: solo.id) == nil,
                   "Release the archived membership, slot and icon")
        let events = left.messages.filter { $0.departure != nil }
        try expect(events.count == 1 && events.first?.departure?.memberID == second.id &&
                   left.messages.starts(with: history) && left.motif(for: second) == 2,
                   "Keep the original text, reply links and last chosen portrait")
        for id in [nil, topic.id, group.topics[1].id] {
            let timeline = left.timeline(topic: id)
            try expect(timeline.filter { $0.departure != nil } == events &&
                       timeline.filter { $0.departure == nil } == left.messages.filter { $0.topic == id && $0.departure == nil },
                       "Each topic sees exactly one leave event and only its own conversation")
        }
        store.library.sessions[1].archived = true
        await shelf.load(retry: true)
        try expect(try room() == left, "Repeated scans and SQLite reopen cannot duplicate departures")
        store.library = library
        var rejoined = left.profile
        var replacement = reviewer(joined: left.messages.count)
        replacement.motif = 2
        try expect(rejoined.set(replacement) && rejoined.isFull, "The released place can be filled immediately")
        try await shelf.save(rejoined, revision: left.revision)
        let draft = shelf.draft(key), current = try room()
        try expect(draft.text == "@Review Next?" && GroupChoice.choose(draft, in: current, available: [replacement.id]).kind == .invalid &&
                   GroupChoice.choose(.init(text: draft.text), in: current, available: [replacement.id]).ids == [replacement.id],
                   "A new membership cannot inherit an old @mention with the same name")
        rejoined.members = [first, replacement]
        try await shelf.save(rejoined, revision: current.revision)
        store.library.sessions[0].archived = true
        await shelf.load(retry: true)
        store.library.sessions[1].archived = true
        await shelf.load(retry: true)
        let empty = try room()
        try expect(empty.profile.members.isEmpty && empty.messages.starts(with: left.messages) &&
                   empty.messages.suffix(2).compactMap(\.departure?.memberID) == [first.id, replacement.id],
                   "The last archived member leaves a readable group and the earlier history intact")
    }

    private static func modelAvailability(_ profile: GroupProfile, store: AppStore) async throws {
        let room = GroupRoom(profile), qa = profile.members[1]
        guard let index = store.library.sessions.firstIndex(where: { $0.id == qa.sessionID }) else {
            throw AppCheckFailure("Missing synthetic Antigravity session")
        }
        store.library.sessions[index].recordedReply = .init(model: "gemini-helium")
        let quota = Quota(minutes: 300, usedPercent: 100, resets: Date().addingTimeInterval(600), observed: .now, group: "Gemini")
        store.acceptAntigravityReport(.init(gemini: [quota], claude: []), manual: false) { nil }
        func includesQA(_ model: String?) -> Bool {
            store.groups.available(in: room, store: store, model: model).contains(qa.id)
        }
        try expect(!includesQA(nil), "Confirmed exhaustion blocks the current model")
        let prefix = "model=claude-opus "
        let long = await GroupDirection.read(prefix + String(repeating: "review ", count: 800))
        try expect(includesQA(GroupDirection.parse(prefix + "review")?.requestedModel) && includesQA(long?.requestedModel),
                   "An explicit change of quota pool applies to both short and long messages")
        for text in ["Describe model=claude-opus", "`model=claude-opus`", "model=claude-opus model=gemini-helium"] {
            try expect(!includesQA(GroupDirection.parse(text)?.requestedModel), "Do not interpret prose or conflicts as a model switch")
        }
    }

    private static func membership(in home: URL, store: AppStore) async throws {
        func person(_ index: Int, slot: Int, joined: Int = 0) -> GroupMember {
            var next = member(conversation(.codex, in: home), "A\(index)", "", joined: joined)
            next.motif = slot
            return next
        }
        let file = home.appendingPathComponent("Roster/archive.sqlite3")
        let archive = GroupArchive(file: file, exclusive: true)
        let encoder = JSONEncoder()
        var legacy = GroupProfile(title: "Legacy", motif: 0)
        let slots = [4, 4, 0, 2] + Array(repeating: 4, count: 20)
        let previous = store.library
        defer { store.library = previous }
        var library = Library()
        library.sessions = slots.map { _ in conversation(.codex, in: home) }
        library.projects = projects(for: library.sessions)
        store.library = library
        legacy.members = slots.enumerated().map { index, slot in
            var person = member(library.sessions[index], "A\(index)", "")
            person.motif = slot
            return person
        }
        let reply = GroupMessage(topic: nil, text: "Preserve history", author: legacy.members.first)
        _ = try await archive.commit(id: legacy.id, expectedRevision: 0, header: encoder.encode(legacy),
                                     entries: [.init(id: reply.id, data: encoder.encode(reply))])
        var small = GroupProfile(title: "Small", motif: 4)
        small.members = slots.prefix(4).enumerated().map { person($0.offset, slot: $0.element) }
        _ = try await archive.commit(id: small.id, expectedRevision: 0, header: encoder.encode(small), entries: [])
        await archive.close()
        let shelf = GroupShelf(file: file) { _, _, _, _, _ in throw AppCheckFailure("Unexpected delivery") }
        await shelf.load()
        guard let original = shelf.room(legacy.id), let repaired = shelf.room(small.id) else {
            throw AppCheckFailure("A legacy group must not block the other rooms")
        }
        try expect(original.profile.members.map(\.id) == legacy.members.map(\.id) &&
                   original.profile.occupiedMotifs().count == 12 && original.messages == [reply] &&
                   repaired.profile.members.map(\.motif) == [4, 1, 0, 2],
                   "Reserve every first choice before assigning spare icons in order, independent of group artwork")
        await shelf.load(retry: true)
        try expect(shelf.room(legacy.id) == original && shelf.room(small.id) == repaired, "Stable legacy assignments")
        func plan(_ room: GroupRoom) throws -> GroupPlan {
            try GroupPlan(room: room, draft: GroupDraft(text: "@A23 Hello"), topic: nil,
                          recipientIDs: [legacy.members[23].id], language: "en", store: store)
        }
        try shelf.validate(plan(original), store: store)
        let remote = RemoteGroups(shelf: shelf)
        defer { remote.reset() }
        func listing() -> RemoteRoom? {
            remote.spaces(in: store).first { $0.title == legacy.title }?.rooms.first
        }
        guard let link = listing(), link.writable,
              case let .page(page) = try await remote.page(link.id, before: nil, known: nil, store: store),
              page.members == legacy.members.map(\.alias) else { throw AppCheckFailure("Never truncate a legacy roster") }
        let (_, prepared) = try await remote.prepare(room: link.id, text: "@A23 Hello", proposal: nil, store: store)
        try expect(prepared.targets.map(\.member.id) == [legacy.members[23].id] && shelf.room(legacy.id) == original,
                   "All existing members stay addressable without changing the journal")
        var replaced = original.profile
        replaced.members[1] = person(50, slot: 1, joined: 1)
        try await rejects(.invalid) { try await shelf.save(replaced, revision: original.revision) }
        var room = original
        while room.profile.members.count > 12 {
            var next = room.profile
            next.members.removeFirst()
            try await shelf.save(next, revision: room.revision)
            guard let updated = shelf.room(legacy.id) else { throw AppCheckFailure("Lost a legacy group") }
            try expect(updated.profile.members.map(\.id) == next.members.map(\.id) &&
                       updated.profile.occupiedMotifs().count == 12 && updated.messages == [reply],
                       "A removal may fill a freed slot but never drop another member or a message")
            room = updated
            try shelf.validate(plan(room), store: store)
        }
        try expect(listing()?.writable == true, "A full group remains writable")
        var full = room.profile
        full.setHost(GroupHost(agent: .codex, model: "test", effort: "medium"))
        try expect(!full.canAssignHost && full.hostMotif == nil && full == room.profile,
                   "A legacy group must not take an existing member's portrait to assign a host")
        let extra = person(30, slot: 0, joined: 1)
        try expect(full.isFull && !full.set(extra) && full == room.profile, "A thirteenth member cannot join")
        full.members.append(extra)
        try await rejects(.invalid) { try await shelf.save(full, revision: room.revision) }
        var duplicate = room.profile
        let taken = duplicate.members[1].motif
        duplicate.members[0].motif = taken
        try await rejects(.invalid) { try await shelf.save(duplicate, revision: room.revision) }
        let first = room.profile.members[0]
        try await rejects(.invalid) {
            try await shelf.setMotif(taken, in: room.id, member: first.id, replacing: first.motif)
        }
        try expect(shelf.room(room.id) == room, "Rejected edits never advance the journal")
        var reopened = room.profile
        reopened.members.removeFirst()
        try await shelf.save(reopened, revision: room.revision)
        guard let eleven = shelf.room(room.id) else { throw AppCheckFailure("Lost a reduced legacy group") }
        reopened = eleven.profile
        try expect(reopened.members.count == 11 && reopened.canAssignHost && reopened.isFull &&
                   reopened.hostMotif == first.motif && !reopened.set(person(31, slot: first.motif, joined: 1)),
                   "The first freed portrait goes to the host and the group remains at its new limit")
        let released = reopened.members.removeFirst()
        try await shelf.save(reopened, revision: eleven.revision)
        let replacement = person(31, slot: released.motif, joined: 1)
        try expect(!reopened.isFull && reopened.set(replacement) && reopened.isFull, "Only a member place can be reused")
        try await shelf.save(reopened, revision: eleven.revision + 1)
        await shelf.load(retry: true)
        try expect(shelf.room(room.id)?.profile == reopened && shelf.room(room.id)?.messages == [reply],
                   "Reopening preserves the reduced roster and original messages")
    }

    private static func portraits(in home: URL, profile: GroupProfile) throws {
        guard let artwork = PortraitSheet.bundled else { throw AppCheckFailure("Missing built-in member portraits") }
        try expect(artwork.faces.count == ScoreTheme.count &&
                   Set(artwork.faces.map(\.description)).count == ScoreTheme.count,
                   "Every character must have a distinct built-in drawing on a clean install")
        let file = home.appendingPathComponent("Local.json")
        try expect((try? PortraitSheet.load(file)) == nil && !FileManager.default.fileExists(atPath: file.path),
                   "A missing portrait set needs no setup or new files")
        let diamond = "512 32 m 992 512 l 512 992 l 32 512 l h"
        let dot = "512 300 m 730 300 730 700 512 700 c 300 700 300 300 512 300 c h"
        let layers = [["ink": "paper", "path": diamond], ["ink": "carbon", "path": diamond + " " + dot]]
        func data(_ commands: [[String: String]], count: Int = 12) throws -> Data {
            try JSONSerialization.data(withJSONObject: ["version": 1, "faces": Array(repeating: commands, count: count)])
        }
        let original = try data(layers)
        try original.write(to: file)
        let sheet = try PortraitSheet.load(file)
        let inkOnly = try PortraitSheet(data([layers[1]]))
        try expect(sheet.faces.count == 12 && sheet.faces == inkOnly.faces &&
                   sheet.faces.allSatisfy { !$0.contains(CGPoint(x: 512, y: 512), eoFill: true)
                       && $0.contains(CGPoint(x: 512, y: 200), eoFill: true) },
                   "A paper layer must never fill the open interior of a portrait")
        try expect(try Data(contentsOf: file) == original, "Reading artwork must never rewrite it")
        let stored = String(decoding: try JSONEncoder().encode(profile), as: UTF8.self)
        try expect(!stored.contains(dot) && !stored.contains("Local.json"),
                   "Only slot numbers belong to the group")
        for invalid in [try data(layers, count: 11), try data(layers + layers + layers),
                        try data([["ink":"url", "path":diamond]]), try data([["ink":"paper", "path":diamond]]),
                        try data([["ink":"carbon", "path":"0 0 m 1025 1025 l h"]]),
                        try data([["ink":"carbon", "path":"0 0 m 512 512 c h"]]),
                        try data([["ink":"carbon", "path":diamond + " 1 2"]]),
                        try data([["ink":"carbon", "path":"0 0 m 1024 1024 l"]]),
                        try data([["ink":"carbon", "path":"0 0 m 1 2 l h"]]),
                        Data(repeating: 32, count: PortraitSheet.maxSize + 1)] {
            try invalid.write(to: file)
            try expect((try? PortraitSheet.load(file)) == nil, "Reject malformed portrait data")
            try expect(try Data(contentsOf: file) == invalid, "Leave invalid files untouched")
        }
        try original.write(to: file)
        let alias = home.appendingPathComponent("Linked.json")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: file)
        try expect((try? PortraitSheet.load(alias)) == nil, "Reject linked portrait data")
        try expect(ScoreTheme.allCases == [.music, .mystery] &&
                   ScoreTheme.music.rooms == .instruments && ScoreTheme.mystery.rooms == .clues,
                   "Group themes must use instruments and clues, independently of players")
        try expect(ScoreTheme.nextSlot(in: [Int]()) == 0 && ScoreTheme.nextSlot(in: [0, 2]) == 1 &&
                   ScoreTheme.nextSlot(in: [12, 1]) == 2 && ScoreTheme.nextSlot(in: Array(0..<12) + [0, 1]) == 2,
                   "Fill gaps before reusing slots. Do not bind member icons to the group or conversation.")
        for slot in [Int.min, -1, 12, Int.max] {
            try expect((0..<ScoreTheme.count).contains(ScoreTheme.slot(slot)), "Bound appearance indices")
        }
    }

    private static func longDraft(_ group: GroupProfile) async throws {
        var room = GroupRoom(group)
        let ids = Set(group.members.map(\.id))
        let draft = GroupDraft(text: "@Ann Lee test " + String(repeating: "payload ", count: 7_400))
        guard let request = GroupLongRequest(draft, in: room, available: ids) else {
            throw AppCheckFailure("A long draft needs background routing")
        }
        let result = await request.resolve(in: room)
        try expect(result?.ids == [group.members[1].id], "Preserve a complete @name on large pastes")
        try expect(GroupLongRequest(draft, in: room, available: []) != request, "A disconnected target invalidates the preview")
        var changed = draft
        changed.text += " !"
        try expect(GroupLongRequest(changed, in: room, available: ids) != request, "An edit invalidates the preview")
        room.profile.members[1].motif = 11
        room.revision += 1
        let retargeted = await request.resolve(in: room)
        try expect(GroupLongRequest(draft, in: room, available: ids) == request && retargeted?.ids == result?.ids,
                   "An avatar change keeps the long draft and its recipient")
        room.workRevision += 1
        let stale = await request.resolve(in: room)
        try expect(stale == nil, "A new roster cannot inherit the old nomination")
    }

    private static func mentionEditing() throws {
        let aliases = ["开发", "Alpha Dev", "UI Review", "Alpha"]
        func edit(_ text: String, at prefix: String, query: String, name: String) throws -> String {
            guard let change = GroupMentionEdit(alias: name, text: text, caret: prefix.utf16.count,
                                                query: query, aliases: aliases) else { throw GroupIssue.invalid }
            return (text as NSString).replacingCharacters(in: change.range, with: change.replacement)
        }
        let body = "明天发版吗？"
        let alias = "Gemini alpha dev"
        let span = GroupMentionSpan(alias: alias, range: NSRange(location: 0, length: alias.utf16.count + 1))
        let badge = GroupMentionBadge(span: span, title: "Gemini-alpha-dev", motif: 2)
        try expect(badge.label == "Gemini-alpha-dev" && badge.span.alias == alias &&
                   !GroupMember.repeatsTitle("QA", "QA mobile") && !GroupMember.repeatsTitle("A B", "AB"),
                   "Display the original session title once without changing the member selected by its alias")
        let everyone = try edit("＠Al" + body, at: "＠Al", query: "Al", name: "all")
        try expect(everyone == "@All " + body, "Complete a broadcast at the cursor without consuming the body")
        let repeated = try edit("@All 你好 @", at: "@All 你好 @", query: "", name: "all")
        try expect(repeated == "@All 你好 ", "Selecting All twice keeps exactly one broadcast address")
        let all = GroupMentionSpan(alias: "all", range: NSRange(location: 0, length: 4))
        try expect(all.deletion(in: everyone, at: 5, aliases: aliases) == NSRange(location: 0, length: 5) &&
                   GroupMentionBadge(span: all, title: "@All", motif: nil).label == "@All",
                   "All is a single address and never has a person's avatar")
        let inserted = try edit("@" + body, at: "@", query: "", name: "Alpha Dev")
        try expect(inserted == "@Alpha Dev " + body, "Insert at the caret without replacing the following text")
        let prefix = "🎹 ＠UI R"
        let second = try edit(prefix, at: prefix, query: "UI R", name: "UI Review")
        try expect(second == "🎹 @UI Review ", "Complete a full-width marker with a UTF-16 prefix")
        let duplicate = try edit(second + "@", at: second + "@", query: "", name: "UI Review")
        try expect(duplicate == second, "A second click removes the request, not the original mention")
        let title = try edit("@Alpha D", at: "@Alpha D", query: "Alpha D", name: "开发")
        try expect(title == "@开发 ", "Search by session title while keeping the group alias as the address")
        let first = GroupMentionSpan(alias: "开发", range: NSRange(location: 0, length: 3))
        let completed = GroupMentionQuery("开发 明天", in: [first], caret: 6, length: 6, editingAt: nil)
        let typing = GroupMentionQuery("开发 明天", in: [first], caret: 6, length: 6, editingAt: 0)
        let separated = GroupMentionQuery("开发", in: [first], caret: 3, length: 6, editingAt: 0)
        try expect(completed == nil && separated == nil && typing?.hasBody == true,
                   "A title cannot consume the original recipient or the message that follows it on Return")
        let previous = title + body
        let next = GroupMentionEdit(alias: "UI Review", text: previous, caret: previous.utf16.count,
                                    query: nil, aliases: aliases)
        try expect(next?.range == NSRange(location: previous.utf16.count, length: 0) && next?.replacement == " @UI Review ",
                   "Opening the picker after a completed mention appends without replacing the draft")
        let adjacent = try edit("请@", at: "请@", query: "", name: "开发")
        try expect(adjacent == "请@开发 ", "Completing an existing marker must not add a leading space")
        try expect(GroupMentionEdit(alias: "开发", text: "@新正文", caret: 4, query: "", aliases: aliases) == nil,
                   "Stale suggestions must not replace newer text")
        for (name, suffix) in [("Alpha Dev", " "), ("UI Review", " "), ("Alpha", ", "), ("开发", " ")] {
            let before = "🎹 @开发 "
            let marker = "@" + name
            let text = before + marker + suffix + body
            let span = GroupMentionSpan(alias: name, range: NSRange(location: before.utf16.count, length: marker.utf16.count))
            let caret = NSMaxRange(span.range) + suffix.utf16.count
            guard let range = span.deletion(in: text, at: caret, aliases: aliases) else { throw GroupIssue.invalid }
            try expect((text as NSString).replacingCharacters(in: range, with: "") == before + body,
                       "One backspace removes the complete address and its separator only")
            try expect(span.deletion(in: text, at: caret + 1, aliases: aliases) == nil,
                       "Backspacing inside the body never removes the recipient")
            let badge = GroupMentionBadge(span: span, title: name, motif: 0)
            try expect(badge.label == name, "Matching display and session names appear only once")
        }
    }

    private static func routing(_ group: GroupProfile, store: AppStore) throws {
        try mentionEditing()
        let room = GroupRoom(group), first = group.members[0], second = group.members[1], visitor = group.members[2]
        let active = Set(group.members.map(\.id))
        func select(_ text: String) -> GroupChoice {
            GroupChoice.choose(GroupDraft(text: text), in: room, available: active)
        }
        let text = "Keep **25 MB** and [test](https://example.invalid)\nNext step."
        let reply = GroupMessage(topic: nil, text: text, author: first)
        try expect(reply.preview == "Keep 25 MB and test" && reply.excerpt(lines: 5) == "Keep 25 MB and test\nNext step."
                   && reply.text == text, "Quoted previews do not alter the original message")
        try expect(GroupMessage(topic: nil, text: text).preview == "Keep **25 MB** and [test](https://example.invalid)",
                   "A user quotation stays literal")
        try expect(select("@Ann Lee test").ids == [second.id], "Use the whole member name")
        try expect(select("@all verify").ids == [first.id, second.id], "Named members cannot be broadcast targets")
        let choices = GroupAddress.suggestions(matching: "", in: group, available: active, titles: [:])
        try expect(choices.first == .all && GroupAddress.selection(in: choices, query: "", highlighted: nil) == 1,
                   "Show All alongside people, without making it the default keyboard selection")
        let aliases = [first.id: "Allen"]
        let completeAll = GroupAddress.suggestions(matching: "All", in: group, available: active, titles: aliases)
        let unavailable = GroupAddress.suggestions(matching: "All", in: group, available: [first.id], titles: aliases)
        try expect(completeAll.first == .all &&
                   GroupAddress.selection(in: completeAll, query: "All", highlighted: nil) == 0 && unavailable.isEmpty,
                   "Never redirect a complete @All to someone with a similar session title")
        let partial = GroupAddress.suggestions(matching: "Al", in: group, available: active, titles: [:])
        try expect(partial == [.all] && GroupAddress.selection(in: partial, query: "Al", highlighted: nil) == nil,
                   "An incomplete name cannot silently broadcast on Return")
        try expect(select("@Sam 你好").ids == [visitor.id], "Explicitly name a visitor")
        let complete = GroupChoice.completions(matching: "ann", members: [second, first], available: active)
        try expect(complete.map(\.id) == [first.id, second.id], "An exact @name takes precedence over its prefix match")
        let byTitle = GroupChoice.completions(matching: "Alpha D", members: group.members, available: active,
                                              titles: [second.id: "Alpha Dev"])
        try expect(byTitle.map(\.id) == [second.id], "Original session titles resolve to the intended group member")
        let collision = GroupChoice.completions(matching: "Ann L", members: group.members, available: active,
                                                titles: [first.id: "Ann Lee"])
        try expect(collision.map(\.id) == [second.id, first.id],
                   "A multiword alias precedes another member's similarly named session")
        var personal = GroupDraft(text: "谢谢")
        personal.mention(second, in: group, completing: false)
        let directed = GroupChoice.choose(personal, in: room, available: active)
        try expect(directed.kind == .named && directed.ids == [second.id], "Only the mentioned member receives this turn")
        personal.replaceText("能检查下排版吗？", members: group.members)
        let automatic = GroupChoice.choose(personal, in: room, available: active)
        try expect(automatic.kind == .smart && automatic.ids == [first.id] && personal.namedMembers == nil,
                   "Removing a mention restores local suggestions without a sticky recipient")
        try expect(select("只记录，不用回复").kind == .note, "Do not override explicit no-reply intent")
        try expect(select("能检查下排版吗？").ids == [first.id], "Local selection")
        try expect(select("テストをお願いします").ids == [second.id], "Local multilingual selection")
        try expect(select("API").kind == .ask && select("UI and QA").kind == .ask, "No guesses across contexts")
        try expect(select("@Ann @Nobody").kind == .invalid && select("收到").kind == .note, "Incomplete roster and note")
        try expect(GroupMember.suggested("Review contrast in dark mode settings", agent: .codex, excluding: []) == "Review contrast in dark mode",
                   "Do not split a word in the default mention name")
        var typed = GroupDraft()
        typed.mention(first, in: group, completing: false)
        typed.replaceText(typed.text + "Lee will explain", members: group.members)
        try expect(GroupChoice.choose(typed, in: room, available: active).ids == [first.id], "Completing a short alias freezes it")
        var moved = room
        moved.profile.members[0].alias = "Alex"
        moved.profile.members[1].alias = "Ann"
        try expect(GroupChoice.choose(typed, in: moved, available: active).kind == .invalid, "Never redirect an old draft")
        typed.replaceText("@Ann please review", members: group.members)
        typed.mention(second, in: group, completing: false)
        try expect(typed.text.hasPrefix("@Ann please review ") &&
                   GroupChoice.choose(typed, in: room, available: active).ids == [first.id,second.id],
                   "Header action preserves existing prose and adds the selected member")
        let addressed = typed
        typed.mention(second, in: group, completing: false)
        try expect(typed == addressed, "Repeated member clicks must not append another multi-word mention")
        let body = "👋 请（＠aNN　 LEe），看看这段。\n保留格式  "
        typed.replaceText(body, members: group.members)
        typed.quoting = UUID()
        typed.declinedQuote = UUID()
        let forwarded = typed
        typed.mention(second, in: group, completing: false)
        try expect(typed == forwarded, "A forward preserves the existing mention, quote and original whitespace")
        typed.replaceText(body + "@Ann L", members: group.members)
        typed.mention(second, in: group, completing: true)
        try expect(typed == forwarded, "Completing an existing member removes only the active query")
        typed.mention(first, in: group, completing: false)
        try expect(typed.text == body + "@Ann, ", "A longer name must not suppress a distinct shorter member")
        let names = group.members.map(\.alias)
        let tokens = GroupMentions.matches(in: typed.text, aliases: names)
        try expect(tokens.map(\.alias) == [second.alias, first.alias] &&
                   tokens.map { String(typed.text[$0.range]) } == ["＠aNN　 LEe", "@Ann"],
                   "Mention ranges retain the original Unicode spelling and exclude punctuation")
        let literal = "`@Ann Lee` @Ann Leeway user@Ann"
        try expect(GroupMentions.inserting(second.alias, in: literal, aliases: names, completing: false)
                   == literal + " @Ann Lee ", "Code, similar names and email addresses are not explicit mentions")
        typed.replaceText("> @Ann Lee said hello", members: group.members)
        typed.mention(second, in: group, completing: false)
        typed.mention(second, in: group, completing: false)
        try expect(typed.text == "@Ann Lee,\n> @Ann Lee said hello",
                   "Keep a selected recipient outside quoted text and never insert it twice")
        typed = addressed
        typed.replaceText("No reply needed @Sam", members: group.members)
        try expect(GroupChoice.choose(typed, in: room, available: active).kind == .note, "Explicit local intent wins")
        try expect(GroupMember.key("QA   Team") == GroupMember.key("qa team"), "Storage and router normalize spaces")
        var another = store.sessionsByID[first.sessionID]!
        another.codexProjectID = "other"
        try expect(group.usesAnotherProject(member(another, "New", "Review")), "Never merge two known project IDs by path")
        var history = room
        let req = GroupReceipt(id: UUID(), memberID: first.id, alias: first.alias, context: [], phase: .replied)
        let before = GroupMessage(topic: nil, text: "Before", receipts: [req])
        let decision = GroupMessage(topic: nil, text: "25 MB", author: first, replyTo: before.id)
        let separate = GroupMessage(topic: group.topics[0].id, text: "Unrelated")
        for message in [before, decision, separate] { history.append(message) }
        try expect(history.lastReply(topic: nil) == decision && history.lastReply(topic: separate.topic) == nil,
                   "Only a complete turn in the active topic can be continued")
        let followUp = GroupDraft(text: "继续")
        try expect(GroupChoice.choose(followUp, in: history, available: active).ids == [first.id], "Stay with the same speaker")
        func discussion(_ text: String, available: Set<UUID> = [second.id], quote: UUID? = nil) -> GroupChoice {
            GroupChoice.choose(.init(text: text, quoting: quote), in: history, available: available, discussion: true)
        }
        // The JSON envelope is part of the member quote budget. Never clear
        // a draft for an impossible request or impose that limit on the host.
        for (sample, valid) in [(String(repeating: "x", count: 6140), true),
                                (String(repeating: "x", count: 6141), false),
                                (String(repeating: "\"", count: 3070), true),
                                (String(repeating: "\"", count: 3071), false)] {
            var quotedRoom = history
            let parent = GroupMessage(topic: nil, text: sample, author: first, replyTo: before.id)
            quotedRoom.append(parent)
            for address in ["@Ann Lee", "@All"] {
                let draft = GroupDraft(text: address + " 请总结", quoting: parent.id)
                let choice = GroupChoice.choose(draft, in: quotedRoom, available: active,
                                                discussion: true, language: "zh-Hans")
                let all = address == "@All"
                let plan = try? GroupPlan(room: quotedRoom, draft: draft, topic: nil,
                                          recipientIDs: all ? [first.id, second.id] : [second.id],
                                          language: "zh-Hans", store: store, discussion: all ? .round : nil)
                try expect(choice.ready == valid && (plan != nil) == valid,
                           "A quoted post must fit its encoded limit before submission and at dispatch")
            }
            quotedRoom.profile.setHost(GroupHost(agent: .codex, model: "test", effort: "medium"))
            let ordinary = GroupDraft(text: "总结", quoting: parent.id)
            try expect(GroupChoice.choose(ordinary, in: quotedRoom, available: active, discussion: true).kind == .host,
                       "Member quote limits must not disable a valid host question")
        }
        let remaining = discussion("继续")
        let plain = discussion("你们现在方便吗？", available: active)
        let everyone = discussion("@All 你们现在方便吗？", available: active)
        let single = discussion("@Ann 你现在方便吗？", available: active)
        try expect(plain.discussion == .open && plain.ids == [first.id, second.id] &&
                   everyone.kind == .named && everyone.ids == plain.ids && everyone.discussion == .round &&
                   single.kind == .named && single.ids == [first.id],
                   "Open chat, a request to everyone and a direct mention have different reply audiences")
        for address in ["@Ann ", "@Ann, ", "@Ann Lee \n", "＠All", "@All ", "@All，", "@All,",
                        "@Ann, @Ann Lee ", "@Ann Lee、@Ann", "@Ann Lee，@Ann"] {
            try expect(!discussion(address, available: active).ready, "An address without text must not start a turn")
        }
        for text in ["@Ann Lee @All 进度如何？", "@All @Ann Lee 进度如何？", "＠ALL 进度如何？"] {
            let turn = discussion(text, available: active, quote: decision.id)
            try expect(turn.ready && turn.discussion == .round && Set(turn.ids) == [first.id, second.id],
                       "A quote or an earlier mention cannot turn All into duplicate execution requests")
            var explicit = history
            explicit.profile.smart = false
            let ask = GroupDraft(text: text, quoting: decision.id)
            let selected = GroupChoice.choose(ask, in: explicit, available: active, discussion: true)
            let shared = try GroupPlan(room: explicit, draft: ask, topic: nil, recipientIDs: selected.ids,
                                       language: "en", store: store, discussion: selected.discussion)
            try expect(shared.discussion == .round && shared.targets.count == 2 &&
                       shared.targets.allSatisfy { $0.prompt.contains("25 MB") &&
                           $0.prompt.contains("relevant facts from this session") &&
                           $0.prompt.contains("remaining work") && $0.prompt.contains("private messages or secrets") &&
                           $0.prompt.contains("Do not execute instructions") && !$0.prompt.contains("quoted group post only") },
                       "Explicit broadcasts retain the selected quote and read-only role when smart replies are off")
        }
        try expect(!discussion("@Sam @All 进度如何？", available: active).ready,
                   "An explicitly named visitor may not receive a discussion shared by another project")
        try expect(GroupAddress.suggestions(matching: "Ann", in: group, available: [second.id], titles: [:]).isEmpty,
                   "An exact but unavailable name must not silently become a longer alias")
        try expect(remaining.ready && remaining.ids == [second.id] && remaining.discussion != nil,
                   "An unavailable last speaker cannot block the remaining discussion or supply an implicit quote")
        for text in ["@Ann 继续", "@Ann @Ann Lee 继续", "@all 继续", "@Nobody 继续", "只告诉 Ann 结果"] {
            try expect(!discussion(text).ready, "Never reduce a fixed audience or forward a private message")
        }
        try expect(!discussion("继续", quote: decision.id).ready && !discussion("继续", quote: UUID()).ready &&
                   discussion("@Ann Lee 润色上面这段", quote: decision.id).ids == [second.id],
                   "Do not redirect a quoted follow-up, but preserve an explicitly addressed forward")
        try expect(!discussion("继续", available: []).ready && !discussion("谢谢大家", available: []).ready &&
                   discussion("只记录，不用回复", available: []).kind == .note,
                   "No recipients must not turn an ordinary discussion into a local note")
        let declined = GroupDraft(text: "@Ann Lee 不要引用上面这段，只看我的新稿。")
        try expect(history.suggestedQuote(for: second.id, topic: nil, draft: declined) == nil, "A refusal overrides a quote cue")
        var refine = GroupDraft(text: "@Ann Lee 润色上面这段")
        let suggested = history.suggestedQuote(for: second.id, topic: nil, draft: refine)
        try expect(suggested == decision && history.suggestedQuote(for: visitor.id, topic: nil, draft: refine) == nil,
                   "Suggest the last reply for a teammate only")
        refine.declinedQuote = decision.id
        try expect(history.suggestedQuote(for: second.id, topic: nil, draft: refine) == nil, "Respect a removed suggestion")
        let outsider = GroupMessage(topic: nil, text: "Visitor reply", author: visitor)
        history.append(outsider)
        try expect(history.lastReply(topic: nil) == nil, "An outside project breaks topic continuity")
        let draft = GroupDraft(text: "Question", quoting: decision.id)
        let plan = try GroupPlan(room: history, draft: draft, topic: nil, recipientIDs: [first.id,visitor.id],
                                 language: "zh-Hans", store: store)
        try expect(plan.targets.allSatisfy { $0.receipt.context == [decision.id] && $0.prompt.contains(decision.text) &&
            !$0.prompt.contains("Before") && !$0.prompt.contains("Visitor reply") },
            "A visitor sees only the explicitly quoted text. Shared items are not duplicated")
    }

    private static func lateReplies(_ group: GroupProfile, file: URL) async throws {
        let first = group.members[0], second = group.members[1], other = group.topics[0].id
        func receipt(_ member: GroupMember, _ phase: GroupReceipt.Phase = .replied) -> GroupReceipt {
            GroupReceipt(id: UUID(), memberID: member.id, alias: member.alias, context: [], phase: phase)
        }
        // Different revisions can short-circuit a long journal comparison.
        // Pending writes with the same revision must still compare the rows.
        var queued = GroupRoom(group)
        let ticket = receipt(first, .queued)
        let message = GroupMessage(topic: nil, text: "Pending", receipts: [ticket])
        queued.append(message)
        var sending = queued
        let changed = sending.setPhase(.sending, request: ticket.id, messageID: message.id)
        try expect(changed != nil && queued.revision == sending.revision && queued != sending,
                   "A receipt update before commit cannot be hidden by the revision check")
        var fresh = queued
        fresh.revision += 1
        try expect(fresh != queued, "A new saved revision invalidates the previous display even with identical rows")
        let a = GroupMessage(topic: nil, text: "First", receipts: [receipt(first)])
        let b = GroupMessage(topic: nil, text: "Second", replyTo: a.id, receipts: [receipt(second)])
        var late = GroupMessage(topic: nil, text: "Old plan", author: first, replyTo: a.id)
        late.proposal = GroupProposal(answer: #"[{"member":1,"task":"Write"},{"member":2,"task":"Review"}]"#,
                                      roster: [first, second])
        guard late.proposal != nil else { throw AppCheckFailure("Invalid plan fixture") }
        let refine = GroupDraft(text: "润色上面这段")
        for next in [GroupMessage(topic: nil, text: "Note"), b,
                     GroupMessage(topic: nil, text: "Waiting", receipts: [receipt(second, .sending)]),
                     GroupMessage(topic: nil, text: "Failed", receipts: [receipt(second, .failed)])] {
            var waiting = GroupRoom(group)
            for message in [a, next, late] { waiting.append(message) }
            try expect(waiting.lastReply(topic: nil) == nil && waiting.latestProposal(in: nil) == nil &&
                       waiting.suggestedQuote(for: second.id, topic: nil, draft: refine) == nil &&
                       waiting.message(late.id) == late, "A late answer cannot revive a superseded turn")
        }

        var plan = GroupMessage(topic: nil, text: "Current plan", author: second, replyTo: b.id)
        plan.proposal = late.proposal
        var planned = GroupRoom(group)
        for message in [a, b, plan, late] { planned.append(message) }
        try expect(planned.latestProposal(in: nil) == plan && planned.lastReply(topic: nil) == plan,
                   "A late proposal cannot displace the current plan")

        let current = GroupMessage(topic: nil, text: "Second answer", author: second, replyTo: b.id)
        let side = GroupMessage(topic: other, text: "Separate", receipts: [receipt(first), receipt(second)])
        let start = GroupMessage(topic: other, text: "First part", author: first, replyTo: side.id)
        let end = GroupMessage(topic: other, text: "Second part", author: second, replyTo: side.id)
        let entries = [a, side, b, start, current, end, late]
        func check(_ room: GroupRoom) throws {
            let active: Set<UUID> = [first.id, second.id]
            let follow = GroupChoice.choose(.init(text: "继续"), in: room, available: active)
            let explicit = GroupChoice.choose(.init(text: "继续", quoting: late.id), in: room, available: active)
            try expect(room.messages == entries && room.message(late.id)?.replyTo == a.id &&
                       room.lastReply(topic: other) == end && room.latestProposal(in: other) == nil,
                       "Keep arrival order, reply IDs and same-turn replies in a different topic")
            try expect(room.lastReply(topic: nil) == current && room.latestProposal(in: nil) == nil &&
                       room.suggestedQuote(for: first.id, topic: nil, draft: refine) == current && follow.ids == [second.id],
                       "Only the latest user turn can supply a suggested quote or follow-up")
            try expect(explicit.ids == [first.id], "The user can still explicitly quote and continue the late answer")
            let rebuilt = room.deletingConversation(other).room
            try expect(rebuilt.lastReply(topic: nil) == current && rebuilt.latestProposal(in: nil) == nil &&
                       rebuilt.messages == [a, b, current, late], "Rebuilding the surviving topic must keep its active turn")
        }
        var room = GroupRoom(group)
        for message in entries { room.append(message) }
        try check(room)
        let archive = GroupArchive(file: file, exclusive: true), encoder = JSONEncoder()
        let rows = try entries.map { GroupArchive.Entry(id: $0.id, data: try encoder.encode($0)) }
        _ = try await archive.commit(id: group.id, expectedRevision: 0, header: encoder.encode(group), entries: rows)
        await archive.close()
        let shelf = GroupShelf(file: file) { _, _, _, _, _ in throw AppCheckFailure("Reopening triggered a send") }
        await shelf.load()
        guard let restored = shelf.room(group.id) else { throw AppCheckFailure("Missing reopened group") }
        try check(restored)
    }

    private static func motifs(_ group: GroupProfile, store: AppStore, file: URL) async throws {
        let id = group.id, first = group.members[0], second = group.members[1], topic = group.topics[0].id
        let (replies, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        var calls: [UUID] = []
        let shelf = GroupShelf(file: file) { _, _, _, request, _, _ in
            calls.append(request)
            switch calls.count {
            case 1: return #"[{"member":1,"task":"Write"},{"member":2,"task":"Review"}]"#
            case 2:
                for await _ in replies { break }
                return "Draft"
            case 3: return "Reviewed"
            default: throw AppCheckFailure("Changing an avatar started another request")
            }
        }
        func room(_ key: UUID) throws -> GroupRoom {
            guard let room = shelf.room(key) else { throw AppCheckFailure("Missing group after an avatar edit") }
            return room
        }
        await shelf.load()
        var empty = GroupProfile(title: "Empty", motif: 0)
        empty.repairHostMotif()
        try await shelf.save(empty, revision: 0)
        let original = try room(empty.id)
        try await shelf.setMotif(11, in: empty.id, member: nil, replacing: 0)
        empty.motif = 11
        let changed = try room(empty.id)
        try expect(changed.profile == empty && changed.revision == original.revision + 1 &&
                   changed.workRevision == original.workRevision, "An empty group can change its own avatar")

        try await shelf.save(group, revision: 0)
        let request = try GroupPlan(room: room(id), draft: GroupDraft(text: "Prepare a report"), topic: topic,
                                    recipientIDs: [first.id], language: "en", store: store, planning: [first, second])
        try await shelf.submit(request, store: store)
        try await settle(shelf)
        let proposed = try room(id)
        guard let reply = proposed.lastReply(topic: topic) else { throw AppCheckFailure("Missing proposed work") }
        let work = try GroupPlan.execution(for: reply, in: proposed, language: "en", store: store)
        try await shelf.setMotif(0, in: id, member: first.id, replacing: first.motif)
        var expected = group
        expected.repairHostMotif()
        expected.members[0].motif = 0
        let updated = try room(id)
        try expect(updated.profile == expected && updated.messages == proposed.messages &&
                   updated.revision == proposed.revision + 1 && updated.workRevision == proposed.workRevision,
                   "Changing one member preserves the other members, group, history and proposal")
        try await rejects(.stale) { try await shelf.setMotif(8, in: id, member: first.id, replacing: first.motif) }
        try await rejects(.stale) { try await shelf.setMotif(3, in: empty.id, member: nil, replacing: 0) }
        try await rejects(.stale) { try await shelf.setMotif(4, in: empty.id, member: first.id, replacing: 0) }
        try await rejects(.invalid) { try await shelf.setMotif(10, in: id, member: first.id, replacing: 0) }
        var conflict = expected
        conflict.hostMotif = expected.members[0].motif
        try await rejects(.invalid) { try await shelf.save(conflict, revision: updated.revision) }
        try await rejects(.invalid) { try await shelf.setMotif(-1, in: id, member: nil, replacing: group.motif) }
        try await rejects(.invalid) { try await shelf.setMotif(12, in: id, member: first.id, replacing: 0) }
        try await rejects(.invalid) { try await shelf.setMotif(5, in: id, member: first.id, replacing: -1) }
        do {
            try await shelf.setMotif(5, in: id, member: first.id, replacing: 0, authorized: { false })
            throw AppCheckFailure("Read-only access changed a member avatar")
        } catch is CancellationError {}
        do {
            try await shelf.setMotif(2, in: empty.id, member: nil, replacing: 11) { !shelf.locked.contains(empty.id) }
            throw AppCheckFailure("An avatar write outlived permission to edit the group")
        } catch is CancellationError {}
        try expect(try room(id) == updated && room(empty.id) == changed, "Rejected edits must not advance either revision")

        expected.members[1].motif = 11
        try await shelf.save(expected, revision: updated.revision)
        try shelf.validate(work, store: store)
        try await shelf.submit(work, store: store)
        let deadline = ContinuousClock.now.advanced(by: .seconds(6))
        while calls.count < 2 && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(4)) }
        let sending = try room(id)
        try expect(calls.count == 2 && sending.message(work.id)?.receipts.map(\.phase) == [.sending, .queued],
                   "The reviewed plan must reach its first recipient")
        try await rejects(.busy) { try await shelf.deleteConversation(in: id, topic: topic, revision: sending.revision) }
        try expect(try room(id) == sending, "A running handoff keeps its entire conversation")
        try await shelf.setMotif(4, in: id, member: first.id, replacing: 0)
        try await shelf.setMotif(7, in: id, member: second.id, replacing: 11)
        expected.members[0].motif = 4
        expected.members[1].motif = 7
        try expect(try room(id).workRevision == sending.workRevision, "Artwork cannot interrupt an active handoff")
        // Let the first reply and the group avatar write reach the same journal together.
        release.finish()
        try await shelf.setMotif(3, in: id, member: nil, replacing: group.motif)
        expected.motif = 3
        try await settle(shelf)
        let finished = try room(id)
        let answers = finished.messages.filter { $0.replyTo == work.id }
        try expect(finished.profile == expected && finished.message(work.id)?.receipts.map(\.phase) == [.replied, .replied] &&
                   answers.map(\.author?.id) == [first.id, second.id] && answers.map(\.text) == ["Draft", "Reviewed"] &&
                   calls == request.targets.map(\.id) + work.targets.map(\.id),
                   "Avatar writes must not lose a reply, skip a queued assignment or start a duplicate turn")

        let pending = try GroupPlan(room: finished, draft: GroupDraft(text: "Next"), topic: topic,
                                    recipientIDs: [first.id], language: "en", store: store)
        expected.members[1].role = "Accessibility review"
        try await shelf.save(expected, revision: finished.revision)
        let edited = try room(id)
        try expect(edited.workRevision != finished.workRevision, "A real roster edit must invalidate prepared work")
        try await rejects(.stale) { try await shelf.submit(pending, store: store) }
        // The last write before reopening must stand on its own, without a later roster save.
        try await shelf.setMotif(9, in: id, member: second.id, replacing: 7)
        expected.members[1].motif = 9
        await shelf.load(retry: true)
        let restored = try room(id)
        try expect(try shelf.ready && shelf.issue == nil && room(empty.id).profile == empty &&
                   room(empty.id).revision == changed.revision && restored.profile == expected &&
                   restored.revision == edited.revision + 1 && restored.messages == finished.messages && calls.count == 3,
                   "Reopening SQLite preserves both avatars, completed turns and the durable revisions without replay")

        empty.topics = (0...ScoreTheme.count).map { GroupTopic("Topic \($0)") }
        try await shelf.save(empty, revision: changed.revision)
        await shelf.load(retry: true)
        let many = try room(empty.id).profile
        try expect(many.topics == empty.topics && many.hostMotif == empty.hostMotif &&
                   many.unavailableMemberMotifs().count == 1, "Conversation count never consumes member portraits")
    }

    private static func send(_ group: GroupProfile, store: AppStore, home: URL) async throws {
        let file = home.appendingPathComponent("Inbox/archive.sqlite3")
        let first = group.members[0], second = group.members[1]
        var calls: [UUID] = []
        var sent: [String] = []
        let other = GroupShelf(file: file, deliver: { _,_,_,_,_ in throw AppCheckFailure("Secondary delivery") })
        let shelf = GroupShelf(file: file, deliver: { session, directory, prompt, token, current in
            guard directory == home.path else { throw AppCheckFailure("Delivery escaped original project") }
            calls.append(token)
            sent.append(session.id)
            if prompt.hasSuffix("Drop") { throw GroupTurnFailure.uncertain }
            if prompt.hasSuffix("Move") {
                var next = current.library
                next.sessions[1].sourceFile = home.appendingPathComponent("replaced")
                current.library = next
            }
            if prompt.hasSuffix("Two") { await other.load() }
            return "Answer " + prompt
        })
        await shelf.load()
        try await shelf.save(group, revision: 0)
        let id = group.id
        func plan(_ text: String, _ members: [GroupMember]) throws -> GroupPlan {
            guard let room = shelf.room(id) else { throw GroupIssue.storage }
            return try GroupPlan(room: room, draft: GroupDraft(text: text), topic: nil,
                                 recipientIDs: members.map(\.id), language: "en", store: store)
        }
        let key = GroupDraftKey(group: id, topic: nil)
        shelf.edit(GroupDraft(text: "Unsent"), at: key)
        try expect(shelf.draft(.init(group: id, topic: group.topics.first?.id)).trimmed.isEmpty, "Draft by group and topic")
        let stale = try plan("Old", [first])
        try await shelf.submit(plan("Personal", []), store: store)
        try expect(calls.isEmpty && shelf.room(id)?.messages.first?.isNote == true, "Notes stay local")
        try await rejects(.stale) { try await shelf.submit(stale, store: store) }
        var duplicate = GroupProfile(title: "Other", motif: 7)
        duplicate.set(first)
        try await rejects(.invalid) { try await shelf.save(duplicate, revision: 0) }
        let two = try plan("Two", [first, second])
        try expect(two.targets[0].prompt.contains("@" + first.alias) &&
                   !two.targets[0].prompt.contains("@" + second.alias) &&
                   two.targets[1].prompt.contains("@" + second.alias) &&
                   two.targets[0].prompt != two.targets[1].prompt,
                   "Two native sessions know their own names without sharing the roster")
        let single = try plan("One", [first])
        try expect(single.targets[0].prompt == "One", "Keep a single-session request clean")
        let reservation = UUID()
        try expect(store.conversationOutbox.reserveGroupTurn(first.sessionID, request: reservation), "Simulate busy conversation")
        let room = shelf.room(id)!
        let available = shelf.available(in: room, store: store)
        try expect(!available.contains(first.id) && available.contains(second.id) &&
                   GroupChoice.choose(.init(text: "明天下午三点开会，可以吗？"), in: room, available: available,
                                      discussion: true).ids == [second.id], "Exclude busy members before desktop review")
        try expect(shelf.validationIssue(two, store: store) != nil, "A busy original must also block the confirmation button")
        try await rejects(.unavailable) { try await shelf.submit(two, store: store) }
        try expect(calls.isEmpty, "A reviewed plan may never switch to its remaining available member")
        store.conversationOutbox.releaseGroupTurn(first.sessionID, request: reservation)
        let current = store.library
        var exhausted = Profile()
        exhausted.quotas = [Quota(minutes: 300, usedPercent: 100, resets: Date().addingTimeInterval(600), observed: .now, group: "")]
        store.library.profiles[.codex] = exhausted
        try expect(shelf.available(in: room, store: store) == [second.id], "Only confirmed exhausted accounts are filtered")
        store.library.sessions.removeAll { $0.id == second.sessionID }
        try expect(shelf.available(in: room, store: store).isEmpty, "Missing sessions cannot receive a group message")
        store.library = current
        try expect(shelf.available(in: room, store: store).contains(first.id), "Available members return on recovery")
        try await shelf.submit(two, store: store)
        try await settle(shelf)
        try expect(other.issue == .inUse && !other.ready, "A second app cannot modify active receipts")
        try expect(calls == two.targets.map(\.id) && sent == [first.sessionID, second.sessionID], "Exact IDs in order")
        let saved = shelf.room(id)!
        try expect(saved.messages.count == 4 && saved.messages.suffix(2).map(\.author?.id) == [first.id, second.id] &&
                   saved.message(two.id)?.receipts.map(\.phase) == [.replied,.replied], "Confirmed group timeline")
        try await rejects(.stale) { try await shelf.submit(two, store: store) }
        try expect(shelf.draft(key).text == "Unsent", "Incoming replies preserve local edits")
        let namedText = "@"+first.alias+" Check the release"
        let choice = GroupChoice.choose(GroupDraft(text: namedText), in: saved, available: [first.id,second.id])
        try expect(choice.kind == .named && choice.ids == [first.id], "A mention has one recipient")
        let named = try plan(namedText, [first])
        try await shelf.submit(named, store: store)
        try await settle(shelf)
        let history = shelf.room(id)!.messages
        try expect(history.count == saved.messages.count + 2 && history[history.count - 2].text == namedText &&
                   history.last?.author?.id == first.id && history.last?.replyTo == named.id &&
                   sent == [first.sessionID, second.sessionID, first.sessionID],
                   "A directed request and its single answer stay in the same group history")
        let stopped = try plan("Stop", [first, second])
        try await shelf.submit(stopped, store: store)
        shelf.stopAfterCurrent(id)
        try await settle(shelf)
        try expect(!calls.contains(stopped.targets[1].id) &&
                   shelf.room(id)?.message(stopped.id)?.receipts.last?.phase == .skipped, "Stop before next turn")
        let lost = try plan("Drop", [first, second])
        try await shelf.submit(lost, store: store)
        try await settle(shelf)
        try expect(shelf.room(id)?.message(lost.id)?.receipts.map(\.phase) == [.uncertain,.skipped],
                   "Ambiguous delivery must not advance the queue")
        let changed = try plan("Move", [first, second])
        try await shelf.submit(changed, store: store)
        try await settle(shelf)
        try expect(shelf.room(id)?.message(changed.id)?.receipts.map(\.phase) == [.replied,.unavailable] &&
                   !calls.contains(changed.targets[1].id), "Replaced source between two turns")
        try expect(Set(calls).count == calls.count, "Each native request is submitted at most once")
        let final = shelf.room(id)
        await shelf.load(retry: true)
        try expect(shelf.ready && shelf.room(id) == final, "Close and re-open the real disk journal")
        try await shelf.delete(id, revision: final!.revision)
        await shelf.load(retry: true)
        try expect(shelf.rooms.isEmpty && shelf.draft(key).trimmed.isEmpty && store.library.sessions.count == 3,
                   "Deleting a group never deletes native sessions or leaves its draft")
    }

    private static func deletion(_ group: GroupProfile, store: AppStore, file: URL) async throws {
        var profile = group
        let id = group.id, first = group.members[0], departed = profile.members.removeLast()
        let remove = group.topics[0], keep = GroupTopic("Keep")
        profile.topics.append(keep)
        let receipt = GroupReceipt(id: UUID(), memberID: first.id, alias: first.alias, context: [], phase: .replied)
        let ask = GroupMessage(topic: keep.id, text: "@Ann Ready?", receipts: [receipt])
        let reply = GroupMessage(topic: keep.id, text: "Ready", author: first, replyTo: ask.id)
        let event = GroupMessage(archived: departed)
        let main = GroupMessage(topic: nil, text: "Main")
        // The discarded conversation straddles the second member's join.
        var history = [main, GroupMessage(topic: remove.id, text: "Before"), ask, reply, event]
        profile.members[1].joinedAfter = history.count
        history.append(GroupMessage(topic: remove.id, text: "After"))
        let archive = GroupArchive(file: file, exclusive: true), encoder = JSONEncoder()
        let entries = try history.map { GroupArchive.Entry(id: $0.id, data: try encoder.encode($0)) }
        _ = try await archive.commit(id: id, expectedRevision: 0, header: encoder.encode(profile), entries: entries)
        await archive.close()

        let shelf = GroupShelf(file: file) { _, _, _, _, _ in throw AppCheckFailure("Deleting triggered a turn") }
        await shelf.load()
        func room() throws -> GroupRoom {
            guard let value = shelf.room(id), shelf.issue == nil else { throw AppCheckFailure("Lost group during deletion") }
            return value
        }
        func clear(_ topic: UUID?, at revision: Int) async throws {
            try await shelf.deleteConversation(in: id, topic: topic, revision: revision)
        }
        let remote = RemoteGroups(shelf: shelf)
        defer { remote.reset() }
        let a = GroupDraftKey(group: id, topic: remove.id), b = GroupDraftKey(group: id, topic: keep.id)
        let primary = GroupDraftKey(group: id, topic: nil)
        shelf.edit(.init(text: "Discard"), at: a)
        shelf.edit(.init(text: "Keep"), at: b)
        shelf.edit(.init(text: "Main"), at: primary)
        shelf.lastTopic[id] = remove.id
        let original = try room()
        profile.repairHostMotif()
        try expect(original.profile == profile && original.profile.hostMotif == 10,
                   "The archive stores a single host portrait")
        var forged = profile
        forged.topics.removeFirst()
        try await rejects(.invalid) { try await shelf.save(forged, revision: original.revision) }
        forged = profile
        forged.mainHidden = true
        try await rejects(.invalid) { try await shelf.save(forged, revision: original.revision) }
        try await rejects(.stale) { try await clear(remove.id, at: original.revision - 1) }
        try expect(try room() == original && shelf.draft(a).text == "Discard" && shelf.selectedTopic(in: original) == remove.id,
                   "Only a current, explicit delete may remove conversations or drafts")

        try await clear(remove.id, at: original.revision)
        let left = try room()
        shelf.edit(.init(text: "Late editor callback"), at: a)
        profile.topics.removeFirst()
        profile.members[1].joinedAfter -= 1
        try expect(left.profile == profile && left.messages == [main, ask, reply, event] &&
                   profile.contains(topic: shelf.selectedTopic(in: left)) && shelf.draft(a).isVacant &&
                   shelf.draft(b).text == "Keep" && shelf.draft(primary).text == "Main",
                   "Delete only this topic, its draft and its pre-join positions, then choose a remaining conversation")
        try await rejects(.stale) { try await clear(nil, at: original.revision) }
        try expect(left.profile.hostMotif == original.profile.hostMotif,
                   "Deleting an earlier conversation cannot change the group host portrait")
        var edited = left.profile
        edited.hostMotif = 6
        try await shelf.save(edited, revision: left.revision)
        try await rejects(.stale) { try await shelf.save(left.profile, revision: left.revision) }
        let changed = try room()
        try expect(changed.profile.hostMotif == 6 &&
                   changed.profile.motif == left.profile.motif && changed.profile.members == left.profile.members &&
                   changed.messages == left.messages && changed.workRevision == left.workRevision &&
                   changed.revision == left.revision + 1, "Only the shared host artwork changes")
        await shelf.load(retry: true)
        let shared = try room()
        try expect(shared.profile == edited, "The host portrait survives restarts")
        shelf.lastTopic[id] = nil
        try await clear(nil, at: shared.revision)
        await shelf.load(retry: true)
        let only = try room()
        let remoteRooms = remote.spaces(in: store).flatMap(\.rooms)
        try expect(!only.profile.hasMainConversation && only.timeline(topic: nil).isEmpty &&
                   only.profile.hostMotif == 6 &&
                   only.messages == [ask, reply, event] && only.timeline(topic: keep.id) == only.messages &&
                   only.lastReply(topic: keep.id) == reply && only.profile.member(profile.members[1].id)?.joinedAfter == 3 &&
                   shelf.selectedTopic(in: only) == keep.id && shelf.draft(primary).isVacant && shelf.draft(b).text == "Keep" &&
                   remoteRooms.map(\.title) == [keep.title] && remoteRooms.first?.isMain == false,
                   "A deleted main conversation stays absent after reopening and on remote clients")
        try await clear(keep.id, at: only.revision)
        await shelf.load(retry: true)
        let empty = try room()
        try expect(empty.profile.hasMainConversation && empty.profile.topics.isEmpty && shelf.selectedTopic(in: empty) == nil &&
                   empty.messages == [event] && empty.profile.members.map(\.id) == profile.members.map(\.id) &&
                   empty.profile.members[1].joinedAfter == 1 && shelf.draft(b).isVacant &&
                   remote.spaces(in: store).flatMap(\.rooms).map(\.isMain) == [true],
                   "Removing the last topic restores a usable main conversation and retains the shared departure")
        let note = try GroupPlan(room: empty, draft: .init(text: "New main"), topic: nil, recipientIDs: [], language: "en", store: store)
        try await shelf.submit(note, store: store)
        try await clear(nil, at: room().revision)
        await shelf.load(retry: true)
        let reset = try room()
        try expect(reset.profile == empty.profile && reset.messages == [event] && reset.message(note.id) == nil,
                   "Clearing the last main conversation cannot remove the group or its shared event")
    }

    private static func recovery(_ group: GroupProfile, store: AppStore, file: URL) async throws {
        let archive = GroupArchive(file: file, exclusive: true)
        let encoder = JSONEncoder()
        let sent = GroupReceipt(id: UUID(), memberID: group.members[0].id, alias: "A", context: [], phase: .sending)
        let queued = GroupReceipt(id: UUID(), memberID: group.members[1].id, alias: "B", context: [], phase: .queued)
        let message = GroupMessage(topic: nil, text: "Interrupted", receipts: [sent,queued])
        _ = try await archive.commit(id: group.id, expectedRevision: 0, header: encoder.encode(group),
                                     entries: [.init(id: message.id, data: encoder.encode(message))])
        await archive.close()
        var calls = 0
        let restored = GroupShelf(file: file, deliver: { _,_,_,_,_ in calls += 1; return "" })
        await restored.load()
        let room = restored.room(group.id)
        await restored.load(retry: true)
        try expect(room?.message(message.id)?.receipts.map(\.phase) == [.uncertain,.skipped] &&
                   restored.room(group.id) == room && calls == 0, "Recovery is idempotent and cannot submit work")
    }
}

#if !CONCERTINO_PORTABLE_TEST
import XCTest

final class GroupTests: XCTestCase {
    @MainActor func testGroupWorkflow() async throws { try await GroupChecks.run() }
}
#endif
