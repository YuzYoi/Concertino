import Foundation
@testable import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

/// The shelf and SQLite journal are real. Only the final, metered call is replaced.
@MainActor enum GroupChecks {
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
        while !shelf.running.isEmpty && ContinuousClock.now < deadline {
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
        let store = AppStore(defaults: defaults, localIndex: LocalIndex(home: home))
        let a = conversation(.codex, in: home), b = conversation(.antigravity, in: home)
        let other = conversation(.codex, in: home.appendingPathComponent("other"))
        let editor = member(a, "Ann", "UI layout"), qa = member(b, "Ann Lee", "testing")
        var visitor = member(other, "Sam", "API")
        visitor.participation = .named
        var group = GroupProfile(title: "Trail", motif: 0)
        group.set(editor)
        group.set(qa)
        group.set(visitor)
        group.topics = [GroupTopic("Map")]
        var library = Library()
        library.sessions = [a,b,other]
        library.projects = [Project(path: home.path, agents: [.codex, .antigravity], sessions: [a,b])]
        store.library = library
        try portraits(in: home, profile: group)
        try routing(group, store: store)
        try await longDraft(group)
        try await motifs(group, store: store, file: home.appendingPathComponent("Motifs/archive.sqlite3"))
        try await send(group, store: store, home: home)
        try await recovery(group, store: store, file: home.appendingPathComponent("Interrupted/archive.sqlite3"))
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

    private static func routing(_ group: GroupProfile, store: AppStore) throws {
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
        try expect(select("@Sam 你好").ids == [visitor.id], "Explicitly name a visitor")
        let complete = GroupChoice.completions(matching: "ann", members: [second, first], available: active)
        try expect(complete.map(\.id) == [first.id, second.id], "An exact @name takes precedence over its prefix match")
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
        expected.members[0].motif = 0
        let updated = try room(id)
        try expect(updated.profile == expected && updated.messages == proposed.messages &&
                   updated.revision == proposed.revision + 1 && updated.workRevision == proposed.workRevision,
                   "Changing one member preserves the other members, group, history and proposal")
        try await rejects(.stale) { try await shelf.setMotif(8, in: id, member: first.id, replacing: first.motif) }
        try await rejects(.stale) { try await shelf.setMotif(3, in: empty.id, member: nil, replacing: 0) }
        try await rejects(.stale) { try await shelf.setMotif(4, in: empty.id, member: first.id, replacing: 0) }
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
        try expect(shelf.validationIssue(two, store: store) != nil, "A busy original must also block the confirmation button")
        try await rejects(.unavailable) { try await shelf.submit(two, store: store) }
        store.conversationOutbox.releaseGroupTurn(first.sessionID, request: reservation)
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
