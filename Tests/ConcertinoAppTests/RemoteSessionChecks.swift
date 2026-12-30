import Foundation
@testable import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

/// Only temporary transcripts and injected submitters. Never start native
/// workers, open a window or consult a real desktop connection.
@MainActor enum RemoteSessionChecks {
    private static func wrong(_ problem: RemoteProblem, _ action: () async throws -> Void) async throws {
        do {
            try await action()
            throw AppCheckFailure("A remote operation should have been rejected")
        } catch let failure as RemoteProblem {
            try expect(failure == problem, "Unexpected remote failure \(failure), expected \(problem)")
        }
    }

    private static func fixture(_ home: URL, title: String) -> Session {
        let id = UUID().uuidString.lowercased()
        return Session(agent: .codex, uuid: id, title: title, roots: [home.path], updated: .now,
                       archived: false, isChild: false, isSideChat: false, projectID: nil,
                       sourceFile: home.appendingPathComponent(id + ".jsonl", isDirectory: false),
                       codexDirectory: home.path, codexProjectID: "workspace")
    }

    private static func write(_ texts: [String], to session: Session) throws {
        var data = Data()
        func row(_ type: String, _ payload: [String: String]) throws {
            data.append(try JSONSerialization.data(withJSONObject: ["type": type, "payload": payload]))
            data.append(10)
        }
        try row("session_meta", ["id": session.uuid, "cwd": session.roots[0], "source": "desktop", "project_id": "workspace"])
        for (index, text) in texts.enumerated() {
            try row("event_msg", ["type": index.isMultiple(of: 2) ? "user_message" : "agent_message", "message": text])
        }
        try data.write(to: session.sourceFile, options: .atomic)
    }

    private nonisolated static func receipt(_ turn: ConversationTurn, session: Session) -> AgentTurnStatus {
        let ref = ReplyReference(sessionID: session.id, step: 1, length: 2, fingerprint: ReplyReference.hash("OK"))
        return .init(surface: "desktop", status: "completed", requestID: turn.id.uuidString.lowercased(),
                     callerURI: turn.source.link.absoluteString, projectPath: turn.directory,
                     uri: session.link.absoluteString, projectID: session.codexProjectID,
                     replyLength: 2, replyRef: ref.token)
    }

    static func run() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let suite = "RemoteSessionChecks." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let source = fixture(home, title: "Source"), other = fixture(home, title: "Other")
        let target = fixture(home, title: "Result")
        let store = AppStore(defaults: defaults, localIndex: LocalIndex(home: home), fetchCodexQuota: { nil })
        func index(_ sessions: [Session]) {
            var library = Library()
            library.sessions = sessions
            library.projects = [Project(path: home.path, agents: [.codex], sessions: sessions)]
            library.codexProjectIDs[home.path] = ["workspace"]
            store.library = library
        }
        index([source, other])
        let desktopRoute = store.route
        let long = String(repeating: "远程🎻\n\\\"\u{1}", count: 23_000)
        let texts = (0..<149).map { "Line \($0)" } + [long, "end"]
        try write(texts, to: source)
        try write(["Other session"], to: other)
        try write(["First", "OK"], to: target)
        var submitted = 0
        var revoke = false
        var allowed = true
        let fake = GroupTurnDriver.Transport(submit: { turn in
            submitted += 1
            try expect(turn.source.id == source.id && turn.target?.id == source.id && turn.singleSubmission &&
                       turn.directory == home.path && turn.prompt == "Question", "Pin original session, prompt and working directory")
        }, observe: { turn in
            if revoke { allowed = false }
            return receipt(turn, session: source)
        }, resolve: { _, _ in (source, "OK") })
        let gate = DispatchSemaphore(value: 0)
        let outbox = ConversationOutbox { turn in
            guard gate.wait(timeout: .now() + 3) == .success,
                  turn.source.id == source.id, turn.target == nil, turn.directory == home.path, turn.prompt == "New chat"
            else { throw AppCheckFailure("Unexpected new conversation submission") }
            return receipt(turn, session: target)
        }
        let api = RemoteSessions(driver: GroupTurnDriver(transport: fake, interval: .zero), outbox: outbox)
        let spaces = await api.spaces(in: store)
        guard let rooms = spaces.first?.rooms,
              let original = rooms.first(where: { $0.title == source.title }),
              let second = rooms.first(where: { $0.title == other.title }),
              let create = rooms.first(where: \.newChat) else { throw AppCheckFailure("Missing session endpoints") }
        let encoded = try RemoteWire.encode(RemoteReply.library(.init(canSend: true, spaces: spaces)))
        let catalog = String(decoding: encoded, as: UTF8.self)
        let repeated = await api.spaces(in: store)
        try expect(rooms.count == 3 && original.writable && rooms.allSatisfy { $0.id.first == "s" && $0.id.count == 65 } &&
                   !catalog.contains(home.path) && !catalog.contains(source.uuid) && !catalog.contains("workspace") &&
                   repeated == spaces, "Stable opaque session and project identities")
        try expect(create.title == source.agent.name && rooms.allSatisfy { $0.isMain == nil && $0.motif == nil },
                   "Native entries use the client name for creation and omit group identity")
        try expect(rooms.allSatisfy { $0.preview == nil && $0.needsReview == nil } &&
                   original.active == false && create.active == nil, "Listing never reads unopened conversations or project references")
        let old = Data(#"{"id":"s","title":"Chat","kind":"codex","newChat":false,"writable":true}"#.utf8)
        let legacy = try JSONDecoder().decode(RemoteRoom.self, from: old)
        try expect(legacy.preview == nil && legacy.active == nil && legacy.needsReview == nil && legacy.isMain == nil && legacy.motif == nil,
                   "A pre-preview room remains readable")
        func listing() async -> RemoteRoom? {
            await api.spaces(in: store).flatMap(\.rooms).first { $0.id == original.id }
        }
        func page(_ id: String, before: String? = nil) async throws -> RemotePage {
            let response = try await api.page(id, before: before, known: nil, store: store)
            _ = try RemoteWire.encode(response)
            guard case .page(let page) = response else { throw AppCheckFailure("Expected a transcript") }
            return page
        }
        let empty = try await page(create.id)
        try expect(empty.messages.isEmpty, "Project references never supply history")
        let latest = try await page(original.id)
        try expect(empty.participants == nil && latest.participants == nil, "Native rooms have no group roster")
        let same = try await api.page(original.id, before: nil, known: latest.version, store: store)
        try expect(same == .unchanged && latest.messages.map(\.text) == ["end"],
                   "Do not split messages to fill a partially used page")
        guard let anchor = latest.older else { throw AppCheckFailure("Expected a page boundary") }
        try await wrong(.stale) { _ = try await page(second.id, before: anchor) }
        try await wrong(.notFound) { _ = try await page(source.link.absoluteString) }
        var all = latest.messages, next = latest.older
        for _ in 0..<12 {
            guard let cursor = next else { break }
            let earlier = try await page(original.id, before: cursor)
            all = earlier.messages + all
            next = earlier.older
        }
        try expect(next == nil && Set(all.map(\.id)).count == all.count && all.map(\.text).joined() == texts.joined(),
                   "Backward pages preserve every UTF-8 scalar and escape-heavy text without repeated lines")
        try expect(all.allSatisfy { $0.motif == nil }, "Native messages do not carry group instruments")
        try expect(await listing()?.preview == nil, "Native inputs and earlier pages never supply a preview")
        try write(["question", "unseen prefix" + String(repeating: "🎻", count: 20_000)], to: source)
        _ = try await page(original.id)
        try expect(await listing()?.preview == nil, "A suffix-only page cannot supply the unshown prefix")
        let ordinary = [String(repeating: "a", count: 48_000), String(repeating: "b", count: 48_000)]
        try write(ordinary, to: source)
        let last = try await page(original.id)
        let first = try await page(original.id, before: last.older)
        try expect(first.messages.map(\.text) + last.messages.map(\.text) == ordinary,
                   "Two ordinary messages that exceed one page retain their original boundaries")
        let viewed = await listing()
        let unvisited = await RemoteSessions().spaces(in: store)
        try expect(viewed?.preview == String(repeating: "b", count: 80) &&
                   unvisited.flatMap(\.rooms).allSatisfy { $0.preview == nil },
                   "Only the device that opened the latest answer sees a bounded excerpt")
        let reservation = UUID()
        try expect(outbox.reserveGroupTurn(source.id, request: reservation), "Reserve the synthetic session")
        try expect(await listing()?.active == true, "The directory and conversation use the same activity check")
        outbox.releaseGroupTurn(source.id, request: reservation)
        store.sessionSearches[.project(home.path)] = other.title
        try expect(await listing() == nil, "Filtered rooms are hidden")
        store.sessionSearches[.project(home.path)] = nil
        try expect(await listing()?.preview == nil, "Showing a previously hidden room cannot resurrect its excerpt")
        _ = try await page(original.id)
        let stamp = try source.sourceFile.resourceValues(forKeys: [.contentModificationDateKey])
        try write([ordinary[0], String(repeating: "c", count: 48_000)], to: source)
        if let date = stamp.contentModificationDate {
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: source.sourceFile.path)
        }
        try expect(await listing()?.preview == nil, "A same-path replacement invalidates a cached answer before reopening")
        try write(["question", "  你好  🎻\n  second line  "], to: source)
        _ = try await page(original.id)
        try expect(await listing()?.preview == "你好 🎻 second line", "Summaries are single lines of visible Unicode text")
        api.reset()
        try expect(await listing()?.preview == nil, "A workspace reset removes all in-memory excerpts")
        try write(["short"], to: source)
        try await wrong(.stale) { _ = try await page(original.id, before: anchor) }
        let changed = try await page(original.id)
        try expect(changed.version != latest.version && changed.messages.first?.text == "short", "Reload replaced transcripts")

        let request = UUID()
        func reply(_ text: String, to id: String = original.id) async throws -> RemoteTurn {
            try await api.send(text, room: id, id: request, store: store, authorized: { allowed })
        }
        allowed = false
        try await wrong(.locked) { _ = try await reply("Question") }
        allowed = true
        try await wrong(.tooLong) { _ = try await reply(String(repeating: "X", count: RemoteWire.inputLimit + 1)) }
        try await wrong(.invalid) { _ = try await reply(" ") }
        try await wrong(.readOnly) { try api.stop(room: original.id, id: request, store: store) }
        try Data(contentsOf: other.sourceFile).write(to: source.sourceFile, options: .atomic)
        try await wrong(.failed) { _ = try await page(original.id) }
        try await wrong(.stale) { _ = try await reply("Question") }
        try await wrong(.stale) { _ = try await reply("New chat", to: create.id) }
        try expect(outbox.deliveries.isEmpty && submitted == 0, "A replaced file cannot authorize either send path")
        try write(["short"], to: source)
        var renamed = source
        renamed.sourceFile = other.sourceFile
        index([renamed])
        try await wrong(.stale) { _ = try await page(original.id) }
        index([source, other])
        var moved = source
        moved.codexDirectory = home.path + "/neighbor"
        index([moved, other])
        try await wrong(.stale) { _ = try await reply("Question") }
        let nested = await api.spaces(in: store).flatMap(\.rooms).first { $0.title == source.title }
        try expect(nested?.writable == true && nested?.id != original.id,
                   "An exact nested process directory has its own identity")
        moved.codexDirectory = home.path + "-other"
        index([moved, other])
        let outside = await api.spaces(in: store).flatMap(\.rooms).first { $0.title == source.title }
        try expect(outside?.writable == false, "A similarly named sibling directory is never a descendant")
        index([source, other])
        _ = await api.spaces(in: store)
        try expect(submitted == 0, "Unauthorised, invalid and stale requests cannot reach a client")
        store.conversationOutbox.edit("Desktop draft", for: source.id)
        let answer = try await reply("Question")
        try expect(submitted == 1 && answer.state == .completed && answer.id == request && answer.room == original.id &&
                   answer.reply == "OK" && !answer.canStop && store.conversationOutbox.draft(source.id) == "Desktop draft",
                   "Only a verified result can complete a reply without touching a desktop draft")
        while store.loading { await Task.yield() }
        index([source, other])
        revoke = true
        try await wrong(.locked) {
            _ = try await api.send("Question", room: original.id, id: UUID(), store: store, authorized: { allowed })
        }
        allowed = true
        let key = ProjectConversation(path: home.path, reference: source).draftKey(in: store)
        outbox.edit("Mac", for: key)
        try await wrong(.busy) { _ = try await reply("New chat", to: create.id) }
        outbox.edit("", for: key)
        let new = Task { try await api.send("New chat", room: create.id, id: UUID(), store: store, authorized: { true }) }
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while outbox.deliveries[key] == nil && ContinuousClock.now < deadline { await Task.yield() }
        index([source, other, target])
        gate.signal()
        let result = try await new.value
        while store.loading { await Task.yield() }
        index([source, other, target])
        store.sessionSearches[.project(home.path)] = "Source"
        let filtered = await api.spaces(in: store).flatMap(\.rooms)
        try expect(!filtered.contains { $0.id == result.room || $0.id == second.id },
                   "A Mac search can exclude the new result from the library")
        try await wrong(.notFound) { _ = try await page(second.id) }
        let final = try await page(result.room)
        try expect(result.state == .completed && result.room != create.id && result.room != original.id &&
                   final.messages.last?.text == "OK" && store.trail.isEmpty && store.route == desktopRoute &&
                   store.routeHistory.isEmpty,
                   "Switch only to the verified new session, without navigating the Mac")
        index([source, other])
        try await wrong(.stale) { _ = try await page(result.room) }
        store.sessionSearches[.project(home.path)] = nil

        let many = (0..<3000).map { _ in fixture(home, title: String(repeating: "🎻/\\", count: 120)) }
        index(many)
        let large = await api.spaces(in: store)
        let size = try RemoteWire.encode(RemoteReply.library(.init(canSend: true, spaces: large))).count
        try expect(size <= 320 * 1024 && !large.isEmpty, "Reserve enough frame space for groups")
        index([source])
        let sibling = home.appendingPathComponent("Private/Studio", isDirectory: true)
        let session = fixture(sibling, title: "Studio chat")
        var merged = store.library
        merged.sessions.append(session)
        merged.projects.append(Project(path: sibling.path, agents: [.codex], sessions: [session]))
        merged.codexProjectIDs[sibling.path] = ["workspace"]
        store.library = merged
        store.mergeProject(sibling.path, into: home.path)
        let labels = await api.spaces(in: store).flatMap(\.rooms).filter(\.newChat).map(\.title)
        try expect(labels.sorted() == ["Codex · \(home.lastPathComponent)", "Codex · Studio"].sorted(),
                   "Merged projects identify creation choices using only the last directory component")
        api.reset()
        try await wrong(.stale) { _ = try await page(original.id) }
    }
}

#if !CONCERTINO_PORTABLE_TEST
import XCTest

final class RemoteSessionTests: XCTestCase {
    @MainActor func testRemoteSessions() async throws { try await RemoteSessionChecks.run() }
}
#endif
