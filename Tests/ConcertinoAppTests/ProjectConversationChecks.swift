import Combine
import Foundation
@testable import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

/// No desktop client, network connection or shared conversation store.
@MainActor enum ProjectConversationChecks {
    private static func session(_ agent: Agent, in home: URL, project: String = "fixture") -> Session {
        let id = UUID().uuidString.lowercased()
        return Session(agent: agent, uuid: id, title: "Same title", roots: [home.path], updated: Date(),
                       archived: false, isChild: false, isSideChat: false,
                       projectID: agent == .antigravity ? project : nil, sourceFile: home.appendingPathComponent(id),
                       antigravityOrigin: agent == .antigravity ? .desktop : nil,
                       codexDirectory: agent == .codex ? home.path : nil, codexProjectID: agent == .codex ? project : nil)
    }

    private nonisolated static func receipt(_ turn: ConversationTurn, target: Session, status: String = "completed",
                                            surface: String = "desktop") -> AgentTurnStatus {
        let reply = ReplyReference(sessionID: target.id, step: 1, length: 2, fingerprint: ReplyReference.hash("OK"))
        return AgentTurnStatus(surface: surface, status: status, requestID: turn.id.uuidString.lowercased(),
                               callerURI: turn.source.link.absoluteString, projectPath: turn.directory,
                               uri: target.link.absoluteString, projectID: target.codexProjectID ?? target.projectID,
                               replyLength: status == "completed" ? 2 : nil, replyRef: status == "completed" ? reply.token : nil)
    }

    static func run() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let projectID = UUID().uuidString.lowercased()
        let source = session(.codex, in: home), other = session(.codex, in: home)
        let desktop = session(.antigravity, in: home, project: projectID)
        let target = session(.codex, in: home)
        func choices(_ sessions: [Session], _ enabled: Set<Agent>, _ connection: DesktopProjectConnection? = nil,
                     codexIDs: Set<String> = ["fixture"]) -> [ProjectConversation] {
            let project = Project(path: home.path, agents: Set(sessions.map(\.agent)), sessions: sessions)
            return ProjectConversation.references(in: project, enabled: enabled, codexIDs: codexIDs, connection: connection)
        }
        let both = [source, desktop], agents = Set(Agent.allCases)
        let options = choices(both, agents, .connected(projectID))
        try expect(options.map(\.agent) == Agent.allCases && choices(both, [.codex]).map(\.agent) == [.codex] &&
                   choices(both, [.antigravity], .connected(projectID)).map(\.agent) == [.antigravity],
                   "Each desktop works alone, without enabling a peer")
        try expect(choices(both, agents, .offline(projectID)).map(\.agent) == [.codex] &&
                   choices(both, [.antigravity], .connected("wrong")).isEmpty &&
                   choices(both, [.codex], codexIDs: ["one", "two"]).isEmpty &&
                   choices(both, [.codex], codexIDs: ["wrong"]).isEmpty, "Reject unavailable and ambiguous projects")
        var cli = source, terminal = desktop, orphan = source, nested = source, child = source, archived = source
        cli.isCodexCLI = true
        terminal.antigravityOrigin = .cli
        orphan.isProjectless = true
        nested.codexDirectory = home.path + "/nested"
        child.isChild = true
        archived.archived = true
        let elsewhere = session(.codex, in: home.appendingPathComponent("other"))
        try expect(choices([cli, terminal, orphan, nested, child, archived, elsewhere], agents, .connected(projectID)).isEmpty,
                   "Only eligible native roots may supply a project identity")
        let draft = options[0], turn = try draft.turn("  New message  ")
        let agy = try options[1].turn("New message")
        for request in [turn, agy] {
            let preview = try request.preview
            try expect(preview == "New message" && request.agent == request.source.agent && request.target == nil &&
                       !request.review && !request.isReply && request.options == ReplyOptions() && request.directory == home.path,
                       "The request contains no old message, model selection, peer, review or resume ID")
        }
        for text in ["  \n", "x\0y", String(repeating: "群", count: 21_334)] {
            try expect(!ConversationOutbox.validMessage(text) && (try? draft.turn(text)) == nil, "Invalid drafts never submit")
        }
        let mismatch = [receipt(turn, target: source), receipt(turn, target: desktop),
                        receipt(turn, target: session(.codex, in: home, project: "different")),
                        receipt(turn, target: target, surface: "cli"), receipt(try draft.turn("New message"), target: target)]
        try expect(mismatch.allSatisfy { (try? ProjectReceipt($0).check(turn)) == nil },
                   "Reject source, wrong agent, wrong project, CLI and unrelated receipt IDs")
        try journal(agy, target: session(.antigravity, in: home, project: projectID), in: home)

        let suite = "ProjectConversationChecks." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AppStore(defaults: defaults, localIndex: LocalIndex(home: home), fetchCodexQuota: { nil })
        func index(_ sessions: [Session]) {
            var library = Library()
            library.sessions = sessions
            library.projects = [Project(path: home.path, agents: [.codex], sessions: sessions)]
            library.codexProjectIDs = [home.path: ["fixture"]]
            store.library = library
        }
        index([source, other])
        try expect(!ProjectConversation.supported(in: "", store: store) && ProjectConversation.supported(in: home.path, store: store) &&
                   ProjectConversation.choices(in: "", store: store).isEmpty &&
                   ProjectConversation.choices(in: home.path, store: store).map(\.agent) == [.codex],
                   "Standalone is excluded and one native desktop is sufficient")
        let counter = Counter()
        let outbox = ConversationOutbox(observeProject: { request in
            ProjectReceipt(receipt(request, target: target))
        }, transport: { request in
            counter.increment()
            return receipt(request, target: target, status: "running")
        })
        outbox.edit("Old draft", for: source.id)
        outbox.select(ReplySelection(mode: .plan, speed: .fast), for: source.id)
        let editor = ProjectConversationDraft(draft, store: store)
        let peer = ProjectConversationDraft(options[1], store: store)
        let raw = "  New message  "
        editor.edit(raw, store: store, outbox: outbox)
        try expect(outbox.draft(peer.key).isEmpty, "Switching clients never carries a first message across")
        peer.edit("別の相談", store: store, outbox: outbox)
        let reopened = ProjectConversationDraft(ProjectConversation(path: home.path, reference: other), store: store)
        let folder = ProjectConversationDraft(ProjectConversation(path: elsewhere.roots[0], reference: elsewhere), store: store)
        let replacement = ProjectConversation(path: home.path, reference: session(.codex, in: home, project: "different"))
        try expect(outbox.draft(reopened.key) == raw && outbox.draft(peer.key) == "別の相談" &&
                   outbox.draft(folder.key).isEmpty && outbox.draft(replacement.draftKey(in: store)).isEmpty,
                   "Reopening keeps the draft across references, never across projects or native folders")
        try expect(!editor.submit(raw, in: "", store: store, outbox: outbox) &&
                   !editor.submit("Stale", in: home.path, store: store, outbox: outbox) &&
                   outbox.draft(editor.key) == raw && outbox.deliveries.isEmpty,
                   "A stale field or changed sidebar group cannot submit or clear a draft")
        let duplicate = try draft.turn(turn.prompt)
        try expect(editor.submit(raw, in: home.path, store: store, outbox: outbox) && !outbox.send(duplicate, store: store) &&
                   outbox.busy(draft.key) && !outbox.busy(source.id) && outbox.draft(editor.key).isEmpty &&
                   outbox.deliveries[draft.key]?.turn.prompt == turn.prompt && outbox.draft(peer.key) == "別の相談",
                   "One accepted send clears only its own untrimmed draft")
        func initial() -> Agent? {
            ProjectConversationDraft.initial(in: home.path, choices: options, store: store, outbox: outbox)?.agent
        }
        try expect(initial() == .antigravity, "A waiting receipt does not hide an editable draft on reopening")
        store.select(.insights)
        for _ in 0..<250 where outbox.busy(draft.key) || store.loading { try await Task.sleep(for: .milliseconds(10)) }
        guard let sent = outbox.deliveries[draft.key] else { throw AppCheckFailure("Lost project delivery") }
        try expect(counter.value == 1 && sent.phase == .received && sent.targetID == target.id &&
                   outbox.deliveries[source.id] == nil && outbox.draft(source.id) == "Old draft" &&
                   outbox.selection(source.id) == ReplySelection(mode: .plan, speed: .fast),
                   "Only one submission, with passive completion and no reference UI changes")
        index([source, other])
        try expect(initial() == .antigravity, "The other client's draft remains accessible after completion")
        peer.edit("", store: store, outbox: outbox)
        try expect(initial() == .codex, "Reopen the receipt when there is no unfinished draft")
        editor.edit("Next message", store: store, outbox: outbox)
        try expect(!editor.submit("Next message", in: home.path, store: store, outbox: outbox) &&
                   outbox.draft(editor.key) == "Next message" && counter.value == 1,
                   "A receipt blocking the next send leaves the new text untouched")
        try expect(sent.projectSession(in: store) == nil, "Wait for the exact target to appear")
        var invalid = target
        invalid.codexDirectory = home.path + "/other"
        index([invalid, source])
        try expect(sent.projectSession(in: store) == nil, "A reassigned target is not a valid navigation destination")
        index([target, source, other])
        try expect(sent.projectSession(in: store)?.id == target.id && store.route == .insights && store.trail.isEmpty &&
                   store.pairs.isEmpty, "A late receipt never steals focus or pairs conversations")
        store.openInLibrary(target.id, rememberRoute: true)
        try expect(store.activeReaderID == target.id, "The confirmed conversation opens inside Concertino")
        let stale = ConversationOutbox { request in receipt(request, target: other) }
        // Canonically equivalent strings can have different source bytes.
        editor.edit("é", store: store, outbox: stale)
        let change = stale.$deliveries.dropFirst().prefix(1).sink { _ in
            editor.edit("e\u{301}", store: store, outbox: stale)
        }
        try expect(editor.submit("é", in: home.path, store: store, outbox: stale) &&
                   stale.draft(editor.key).utf8.elementsEqual("e\u{301}".utf8),
                   "Publishing the first receipt must not erase a concurrent edit")
        change.cancel()
        for _ in 0..<100 where stale.busy(draft.key) || store.loading { try await Task.sleep(for: .milliseconds(10)) }
        index([source, other])
        try expect(stale.deliveries[draft.key]?.targetID == nil && stale.deliveries[draft.key]?.phase.retryable == true &&
                   !stale.send(duplicate, store: store), "A pre-existing conversation cannot be the new target or trigger a resend")
        stale.dismiss(draft.key)
        var moved = source
        moved.sourceFile = home.appendingPathComponent("moved")
        index([moved])
        try expect(!stale.send(duplicate, store: store), "Revalidate the pinned source at send time")
        var legacy = source
        legacy.codexProjectID = nil
        index([legacy])
        let untagged = ProjectConversation(path: home.path, reference: legacy)
        let known = ProjectConversationDraft(untagged, store: store)
        try expect(known.key == editor.key, "A unique registry ID binds a legacy reference to its native project")
        let legacyOutbox = ConversationOutbox { request in receipt(request, target: target) }
        known.edit("One", store: store, outbox: legacyOutbox)
        try expect(known.submit("One", in: home.path, store: store, outbox: legacyOutbox) &&
                   legacyOutbox.deliveries[editor.key]?.turn.source.id == legacy.id &&
                   legacyOutbox.draft(known.key).isEmpty,
                   "The receipt uses the same registered destination even if the reference has no project ID")
        store.library.codexProjectIDs = [home.path: ["different"]]
        let reassigned = untagged.draftKey(in: store)
        try expect(!known.current(in: home.path, store: store) && outbox.draft(reassigned).isEmpty &&
                   legacyOutbox.deliveries[reassigned] == nil,
                   "Reassigning the registry entry cannot inherit the previous project's text or receipt")
        legacyOutbox.reset()
        outbox.reset()
        try expect(outbox.deliveries.isEmpty && outbox.draft(source.id).isEmpty && outbox.draft(editor.key).isEmpty,
                   "Reset clears both conversation and project state")
        editor.edit("Temporary", store: store, outbox: store.conversationOutbox)
        store.workspace.disabledAgents.insert(.antigravity)
        editor.edit("Delayed edit", store: store, outbox: store.conversationOutbox)
        for _ in 0..<250 where store.loading { try await Task.sleep(for: .milliseconds(10)) }
        index([source])
        try expect(store.conversationOutbox.draft(editor.key).isEmpty && !editor.current(in: home.path, store: store) &&
                   ProjectConversationDraft(draft, store: store).current(in: home.path, store: store),
                   "A stale text field cannot restore drafts after a source reset even if the project still exists")
        try codexJournal(turn, target: target, in: home)
    }

    private static func codexJournal(_ turn: ConversationTurn, target: Session, in home: URL) throws {
        let job = home.appendingPathComponent("CodexTurns/Replies/\(turn.source.uuid)/\(turn.id.uuidString.lowercased())")
        let codex = home.appendingPathComponent(".codex")
        let file = codex.appendingPathComponent("sessions/\(target.uuid).jsonl")
        for directory in [job, file.deletingLastPathComponent()] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let lines = """
        {"type":"session_meta","payload":{"id":"\(target.uuid)","cwd":"\(home.path)","project_id":"fixture","source":"desktop"}}
        {"type":"event_msg","payload":{"type":"agent_message","message":"OK"}}
        """
        try Data(lines.utf8).write(to: file)
        guard let message = try CodexSource.session(uuid: target.uuid, at: codex).flatMap({ try CodexSource.messages(in: $0).first })
        else { throw AppCheckFailure("Missing isolated transcript") }
        var result = receipt(turn, target: target)
        result.replyRef = ReplyReference(sessionID: target.id, message: message).token
        try JSONEncoder().encode(result).write(to: job.appendingPathComponent("receipt.json"))
        func read() throws -> ProjectReceipt? {
            try ProjectReceipt.read(turn, support: home, home: home, codexHome: codex)
        }
        try expect(try read()?.check(turn).0 == .received, "Check the native receipt against the exact reply")
        try Data(lines.replacingOccurrences(of: "OK", with: "NO").utf8).write(to: file)
        try expect(try read() == nil, "Same-length text cannot stand in for the referenced reply")
    }

    private static func journal(_ turn: ConversationTurn, target: Session, in home: URL) throws {
        let job = home.appendingPathComponent("AgentTurns/Replies/\(turn.source.uuid)/\(turn.id.uuidString.lowercased())")
        try FileManager.default.createDirectory(at: job, withIntermediateDirectories: true)
        func read() throws -> ProjectReceipt? {
            try ProjectReceipt.read(turn, support: home, home: home, codexHome: home.appendingPathComponent(".codex"))
        }
        try expect(try read() == nil, "An absent receipt stays pending")
        let result = receipt(turn, target: target, status: "ended_without_reply")
        try JSONEncoder().encode(result).write(to: job.appendingPathComponent("receipt.json"))
        try expect((try? read()) == nil, "Require the native desktop binding")
        try Data("desktop".utf8).write(to: job.appendingPathComponent("surface"))
        try Data((target.projectID ?? "").utf8).write(to: job.appendingPathComponent("desktop-project"))
        try Data(target.uuid.utf8).write(to: job.appendingPathComponent("desktop-id"))
        try expect(try read()?.check(turn).0 == .unanswered, "Preserve a confirmed end without a reply")
        try FileManager.default.removeItem(at: job.appendingPathComponent("receipt.json"))
        let error = job.appendingPathComponent("error")
        try Data("PRIVATE".utf8).write(to: error)
        try expect((try? read()) == nil && FileManager.default.fileExists(atPath: error.path),
                   "An error never consumes the worker's retry marker")
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func increment() { lock.withLock { count += 1 } }
        var value: Int { lock.withLock { count } }
    }
}
