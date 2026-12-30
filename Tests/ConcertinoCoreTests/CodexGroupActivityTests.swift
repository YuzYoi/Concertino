import Foundation
import SQLite3
#if !CONCERTINO_PORTABLE_TEST
import XCTest
@testable import ConcertinoCore
#endif

enum CodexGroupActivityChecks {
    private struct Failure: Error { let reason: String }

    private static func database(_ file: URL, _ sql: String, whileOpen: () throws -> Void = {}) throws {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open(file.path, &db) == SQLITE_OK, sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK
        else { throw Failure(reason: "Could not prepare the activity fixture") }
        try whileOpen()
    }

    static func run() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root.appendingPathComponent("sessions"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try verifySlices(in: root.appendingPathComponent("sessions"))
        let state = root.appendingPathComponent("state_10.sqlite")
        let history = root.appendingPathComponent("thread_history_12.sqlite")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        try database(root.appendingPathComponent("thread_history_9.sqlite"), "CREATE TABLE obsolete(id)")
        try database(state, """
            CREATE TABLE threads(id TEXT PRIMARY KEY, source TEXT, archived INTEGER, thread_source TEXT,
                project_id TEXT, attached_thread_parent_id TEXT, cwd TEXT, rollout_path TEXT);
            CREATE TABLE thread_spawn_edges(child_thread_id TEXT);
            """)
        try database(history, """
            CREATE TABLE thread_turns(thread_id TEXT, turn_id TEXT, rollout_ordinal INTEGER, status TEXT,
                started_at INTEGER, completed_at INTEGER, PRIMARY KEY(thread_id, rollout_ordinal));
            CREATE TABLE thread_history_projection_state(thread_id TEXT PRIMARY KEY,
                next_rollout_byte_offset INTEGER, next_rollout_ordinal INTEGER);
            """)
        func member(_ status: String, standalone: Bool = false) throws -> Session {
            let id = UUID().uuidString.lowercased()
            let path = "sessions/" + id + ".jsonl"
            let file = root.appendingPathComponent(path)
            // Intentionally unreadable and not a transcript. Only size and last write are relevant.
            try Data(repeating: 0xff, count: 43).write(to: file)
            try fm.setAttributes([.posixPermissions: 0, .modificationDate: now], ofItemAtPath: file.path)
            var session = Session(agent: .codex, uuid: id, title: "", roots: standalone ? [] : ["/Fixture"],
                                  created: nil, updated: now, archived: false, isChild: false, isSideChat: false,
                                  projectID: nil, sourceFile: file)
            session.codexDirectory = "/Fixture"
            session.codexProjectID = standalone ? nil : "p"
            session.isProjectless = standalone
            try database(state, """
                INSERT INTO threads VALUES ('\(id)','vscode',0,'user',\(standalone ? "NULL" : "'p'"),NULL,'/Fixture','\(path)');
                """)
            let end = status == "inProgress" ? "NULL" : "1799999999"
            try database(history, """
                INSERT INTO thread_turns VALUES ('\(id)','z',1,'completed',1799900000,1799901000);
                INSERT INTO thread_turns VALUES ('\(id)','a',8,'\(status)',1799978000,\(end));
                INSERT INTO thread_history_projection_state VALUES ('\(id)',43,10);
                """)
            return session
        }
        let live = try member("inProgress"), done = try member("completed", standalone: true)
        let stop = try member("interrupted"), failed = try member("failed"), other = try member("unknown")
        let all = [live, done, stop, failed, other]
        let snapshots = GroupSessionActivity.codex(all, root: root, now: now)
        guard snapshots == [live.id: .running, done.id: .completed, stop.id: .stopped,
                            failed.id: .failed, other.id: .unavailable]
        else { throw Failure(reason: "The last native turn, including one over six hours old, must win") }
        var outside = live
        outside.sourceFile = root.appendingPathComponent("sessions-copy/\(live.uuid).jsonl")
        try fm.createDirectory(at: outside.sourceFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0xff, count: 43).write(to: outside.sourceFile)
        try fm.setAttributes([.modificationDate: now], ofItemAtPath: outside.sourceFile.path)
        let mixed = GroupSessionActivity.codex([live, outside, done, done], root: root, now: now)
        guard mixed == [live.id: .unavailable, done.id: .completed] else { throw Failure(reason: "conflicting copies") }
        try database(state, "UPDATE threads SET rollout_path='sessions-copy/\(live.uuid).jsonl' WHERE id='\(live.uuid)'")
        guard GroupSessionActivity.codex([outside], root: root, now: now)[live.id] == .unavailable
        else { throw Failure(reason: "an index must not authorize a sibling of sessions/") }
        try database(state, "UPDATE threads SET rollout_path='sessions/\(live.uuid).jsonl' WHERE id='\(live.uuid)'")
        let later = now.addingTimeInterval(GroupSessionActivity.staleInterval + 1)
        let delayed = GroupSessionActivity.codex([live, done], root: root, now: later)
        guard delayed == [live.id: .stale, done.id: .completed] else { throw Failure(reason: "stale live turn") }
        func expect(_ value: GroupSessionActivity, _ reason: String) throws {
            guard GroupSessionActivity.codex([live], root: root, now: now)[live.id] == value
            else { throw Failure(reason: reason) }
        }
        for file in [state, history] {
            try database(file, "BEGIN EXCLUSIVE") {
                let before = ContinuousClock.now
                try expect(.unavailable, "locked index")
                guard before.duration(to: .now) < .seconds(1) else { throw Failure(reason: "waited for a database lock") }
            }
        }
        for change in ["archived=1", "thread_source='subagent'", "source='cli'", "attached_thread_parent_id='other'",
                       "project_id='other'", "cwd='/Other'", "rollout_path='sessions/other.jsonl'"] {
            let clean = "archived=0,thread_source='user',source='vscode',attached_thread_parent_id=NULL," +
                "project_id='p',cwd='/Fixture',rollout_path='sessions/\(live.uuid).jsonl'"
            try database(state, "UPDATE threads SET \(change) WHERE id='\(live.uuid)'")
            try expect(.unavailable, "conflicting identity: " + change)
            try database(state, "UPDATE threads SET \(clean) WHERE id='\(live.uuid)'")
        }
        try database(state, "INSERT INTO thread_spawn_edges VALUES ('\(live.uuid)')")
        try expect(.unavailable, "new child edge")
        try database(state, "DELETE FROM thread_spawn_edges")
        try database(history, "UPDATE thread_history_projection_state SET next_rollout_byte_offset=40")
        guard GroupSessionActivity.codex([done], root: root, now: now)[done.id] == .syncing
        else { throw Failure(reason: "a lagging projection must not report an old completion") }
        try database(history, "UPDATE thread_history_projection_state SET next_rollout_byte_offset=44")
        try expect(.unavailable, "truncated rollout")
        try database(history, "UPDATE thread_history_projection_state SET next_rollout_byte_offset=43")
        try expect(.running, "fresh after unlocking")
        try database(root.appendingPathComponent("thread_history_13.sqlite"), "CREATE TABLE unknown(id)")
        try expect(.unavailable, "unknown newer schema cannot reuse old activity")
        // A compatible index without the optional provenance and timestamp columns can still
        // attest to an independent thread. It cannot prove that a project assignment matches.
        try database(root.appendingPathComponent("state_11.sqlite"), """
            CREATE TABLE threads(id TEXT, source TEXT, archived INTEGER, cwd TEXT, rollout_path TEXT);
            INSERT INTO threads VALUES ('\(done.uuid)','desktop',0,'/Fixture','sessions/\(done.uuid).jsonl');
            INSERT INTO threads VALUES ('\(live.uuid)','desktop',0,'/Fixture','sessions/\(live.uuid).jsonl');
            """)
        let minimal = root.appendingPathComponent("thread_history_14.sqlite")
        try database(minimal, """
            CREATE TABLE thread_turns(thread_id TEXT, turn_id TEXT, rollout_ordinal INTEGER, status TEXT);
            CREATE TABLE thread_history_projection_state(thread_id TEXT, next_rollout_byte_offset INTEGER);
            INSERT INTO thread_history_projection_state VALUES ('\(done.uuid)',43),('\(live.uuid)',43);
            INSERT INTO thread_turns VALUES ('\(done.uuid)','a',1,'completed'),('\(live.uuid)','a',2,'inProgress');
            """)
        guard GroupSessionActivity.codex([live, done], root: root, now: now) == [live.id: .unavailable, done.id: .completed]
        else { throw Failure(reason: "optional columns cannot change the project identity") }
        try database(minimal, "INSERT INTO thread_turns VALUES ('\(done.uuid)','b',1,'inProgress')")
        guard GroupSessionActivity.codex([done], root: root, now: now)[done.id] == .unavailable
        else { throw Failure(reason: "ambiguous turn order") }
    }

    private static func verifySlices(in directory: URL) throws {
        let id = UUID().uuidString.lowercased()
        let file = directory.appendingPathComponent(id + ".jsonl")
        let session = Session(agent: .codex, uuid: id, title: "", roots: ["/Fixture"], created: nil,
                              updated: .distantPast, archived: false, isChild: false, isSideChat: false,
                              projectID: nil, sourceFile: file)
        let header = Data(("{\"type\":\"session_meta\",\"payload\":{\"id\":\"\(id)\"}}\n").utf8)
        func event(_ text: String, user: Bool = false) throws -> Data {
            try JSONSerialization.data(withJSONObject: [
                "timestamp": "2026-12-30T12:34:56Z", "type": "event_msg",
                "payload": ["type": user ? "user_message" : "agent_message", "message": text]
            ]) + Data([10])
        }
        let request = """
            # Response annotations:
            <response-annotations>[{"id":"note","text":"old quote","annotation":"改标题"}]</response-annotations>
            # Files mentioned by the user:
            ## sample.txt: /fixture/sample.txt
            ## My request:
            用短一点的标题
            """
        let item = #"{"type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"已改"}]}}"#
        let source = try header + event(request, user: true) + event("已改") + Data(item.utf8)
        try source.write(to: file)
        let result = try session.codexMessageSlice()
        guard !result.incomplete, result.messages.map(\.text) == ["改标题\n\n用短一点的标题", "已改"],
              result.messages.map(\.isUser) == [true, false], result.messages.allSatisfy({ $0.timestamp != nil && $0.annotations == nil }),
              try LocalIndex.messages(for: session).map(\.text) == [request, "已改"],
              try Data(contentsOf: file) == source else { throw Failure(reason: "visible text only, original untouched") }
        let broken = try header + event(request, user: true) + event(#":codex-annotation{index="1" id="note"}"#)
        let metadata = try event("# Files mentioned by the user:\n## sample.txt: /fixture/sample.txt", user: true)
        try (broken + metadata + Data("{\"broken\":\n".utf8) + event("新消息")).write(to: file)
        let partial = try session.codexMessageSlice()
        guard partial.incomplete, partial.messages.map(\.text) == ["改标题\n\n用短一点的标题", "新消息"]
        else { throw Failure(reason: "a malformed wrapper or a bare citation exposed metadata") }
        func reject(_ selected: Session) throws {
            do { _ = try selected.codexMessageSlice(); throw Failure(reason: "unverified source") }
            catch is SourceError {}
        }
        var link = session
        link.sourceFile = directory.appendingPathComponent("link.jsonl")
        try FileManager.default.createSymbolicLink(at: link.sourceFile, withDestinationURL: file)
        try reject(link)
        let hardLink = directory.appendingPathComponent("other.jsonl")
        try FileManager.default.linkItem(at: file, to: hardLink)
        try reject(session)
        try FileManager.default.removeItem(at: hardLink)
        let conflict = Data("{\"type\":\"session_meta\",\"payload\":{\"id\":\"other\"}}\n".utf8)
        let child = Data("{\"type\":\"session_meta\",\"payload\":{\"id\":\"\(id)\",\"thread_source\":\"subagent\"}}\n".utf8)
        for invalid in [Data(), conflict, header + conflict, child] {
            try (invalid + event("other")).write(to: file)
            try reject(session)
        }
        var many = header
        for n in 0..<130 { many += try event(String(n)) }
        try many.write(to: file)
        let recent = try session.codexMessageSlice()
        guard recent.incomplete, recent.messages.map(\.id) == Array(0..<128),
              recent.messages.map(\.text) == (2..<130).map(String.init) else { throw Failure(reason: "latest 128") }
        try (header + event(String(repeating: "界", count: 200_000))).write(to: file)
        let long = try session.codexMessageSlice()
        guard long.incomplete, long.messages.first?.text == String(repeating: "界", count: 524_288 / 3)
        else { throw Failure(reason: "UTF-8 budget") }
        // A sparse gap makes an accidental whole-file scan observable without storing gigabytes.
        try header.write(to: file)
        let handle = try FileHandle(forWritingTo: file)
        try handle.seek(toOffset: UInt64(4) << 30)
        try handle.write(contentsOf: Data([10]) + event(String(repeating: "a", count: 1 << 20)) +
                         event("最新消息") + Data("{\"type\":".utf8))
        try handle.close()
        let huge = try session.codexMessageSlice()
        guard huge.incomplete, huge.messages.map(\.text) == ["最新消息"]
        else { throw Failure(reason: "oversized record or incomplete tail") }
    }
}

#if !CONCERTINO_PORTABLE_TEST
final class CodexGroupActivityTests: XCTestCase {
    func testNativeActivity() throws { try CodexGroupActivityChecks.run() }
}
#endif
