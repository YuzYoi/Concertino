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
                   "Exclude CLI, standalone, child, archived, exec and look-alike paths")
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
