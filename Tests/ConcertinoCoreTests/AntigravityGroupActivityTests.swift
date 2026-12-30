import Foundation
import SQLite3
#if !CONCERTINO_PORTABLE_TEST
import XCTest
@testable import ConcertinoCore
#endif

enum AntigravityGroupActivityChecks {
    private struct Failure: Error { let reason: String }

    static func run() throws {
        let fm = FileManager.default
        let fixture = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = fixture.appendingPathComponent(".gemini/antigravity")
        let cli = fixture.appendingPathComponent(".gemini/antigravity-cli")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: fixture) }
        let db = root.appendingPathComponent("conversation_summaries.db")
        let mirror = cli.appendingPathComponent(db.lastPathComponent)
        let project = UUID().uuidString.lowercased()
        let workspace = "/Users/fixture/Desktop/Project"
        let now = try Date.ISO8601FormatStyle().parse("2026-12-30T10:45:00Z")
        let epoch = Int(now.timeIntervalSince1970)
        let fresh = "'2026-12-30 10:44:45.512762+00:00'"
        let running = "CASCADE_RUN_STATUS_RUNNING"
        let idle = "CASCADE_RUN_STATUS_IDLE"
        func execute(_ sql: String, in file: URL? = nil, whileOpen: () throws -> Void = {}) throws {
            var handle: OpaquePointer?
            guard sqlite3_open((file ?? db).path, &handle) == SQLITE_OK, let handle else {
                throw Failure(reason: "fixture setup")
            }
            defer { sqlite3_close(handle) }
            guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw Failure(reason: "fixture SQL") }
            try whileOpen()
        }

        func session() -> Session {
            let id = UUID().uuidString.lowercased()
            return Session(agent: .antigravity, uuid: id, title: "Same name", roots: [workspace],
                           created: nil, updated: now, archived: false, isChild: false, isSideChat: false,
                           projectID: project, sourceFile: root.appendingPathComponent("conversations/\(id).db"),
                           antigravityOrigin: .desktop)
        }
        let schema = """
            CREATE TABLE metadata (
                conversation_id TEXT, project_id TEXT, workspace_uris TEXT, parent_conversation_id TEXT,
                source TEXT, app_data_dir TEXT, status TEXT, not_fully_idle, last_modified_time
            );
            CREATE VIEW conversation_summaries AS SELECT *, abs(-9223372036854775808) AS title,
                abs(-9223372036854775808) AS preview, abs(-9223372036854775808) AS raw_summary FROM metadata;
            CREATE VIRTUAL TABLE conversations_fts USING fts5(conversation_id UNINDEXED, archived UNINDEXED, body);
            """
        try execute(schema)
        let first = session(), second = session(), third = session()
        func insert(_ target: Session, status: String, busy: String, date: String, into file: URL? = nil) throws {
            try execute("""
                INSERT INTO metadata VALUES ('\(target.uuid)', '\(project)', '["file://\(workspace)"]',
                    '', '', 'antigravity', '\(status)', \(busy), \(date));
                """, in: file)
        }
        try insert(first, status: idle, busy: "0", date: "0")
        try insert(second, status: running, busy: "1", date: fresh)
        try insert(third, status: idle, busy: "1", date: "\(epoch * 1000)")
        let all = GroupSessionActivity.antigravity([first, second, third], root: root, now: now)
        guard all == [first.id: .idle, second.id: .running, third.id: .syncing] else { throw Failure(reason: "batch") }

        func expect(_ expected: GroupSessionActivity, _ reason: String, for target: Session? = nil) throws {
            let member = target ?? first
            let observed = GroupSessionActivity.antigravity([member], root: root, now: now)
            guard observed == [member.id: expected] else { throw Failure(reason: reason) }
        }
        func set(_ values: String) throws {
            try execute("UPDATE metadata SET \(values) WHERE conversation_id = '\(first.uuid)' COLLATE NOCASE;")
        }
        try set("status='\(running)', last_modified_time=\(epoch - 901)")
        try expect(.stale, "stale running")
        try set("last_modified_time=\(epoch - 60)")
        try expect(.running, "recent seconds")
        try set("last_modified_time='2026-12-30 10:44:45'")
        try expect(.running, "SQLite UTC")
        try set("last_modified_time=\(epoch + 3600)")
        try expect(.unavailable, "future timestamp")
        try set("status='\(idle)', not_fully_idle=1, last_modified_time='invalid'")
        try expect(.stale, "unconfirmed age")
        try set("not_fully_idle=NULL")
        try expect(.unavailable, "null is not zero")
        try set("not_fully_idle='n/a'")
        try expect(.unavailable, "noninteger is not zero")
        try set("not_fully_idle=0, status='unknown'")
        try expect(.unavailable, "unknown status")
        try set("status='\(idle)', source='cli'")
        try expect(.unavailable, "CLI origin")
        try set("source='', parent_conversation_id='\(second.uuid)'")
        try expect(.unavailable, "nested session")
        try set("parent_conversation_id='', project_id='\(UUID().uuidString)'")
        try expect(.unavailable, "different project")
        try set("project_id='\(project)', workspace_uris='[\"file:///Users/fixture/Desktop/Elsewhere\"]'")
        try expect(.unavailable, "moved directory")
        try set("workspace_uris='[]', conversation_id=upper(conversation_id)")
        try expect(.idle, "project roots and case insensitive ID")
        try execute("INSERT INTO conversations_fts VALUES ('\(first.uuid)',0,'fixture'), ('\(first.uuid)',1,'fixture');")
        try expect(.unavailable, "archived search chunk")
        try execute("DELETE FROM conversations_fts;")
        try execute("INSERT INTO metadata SELECT * FROM metadata WHERE conversation_id = '\(first.uuid.uppercased())';")
        try expect(.unavailable, "ambiguous desktop")
        try execute("DELETE FROM metadata WHERE rowid = (SELECT max(rowid) FROM metadata);")
        let start = ProcessInfo.processInfo.systemUptime
        try execute("BEGIN EXCLUSIVE;") { try expect(.unavailable, "locked index") }
        guard ProcessInfo.processInfo.systemUptime - start < 1 else { throw Failure(reason: "waited for lock") }
        try expect(.idle, "released lock")
        try fm.createDirectory(at: cli, withIntermediateDirectories: false)
        try execute(schema, in: mirror)
        try insert(first, status: running, busy: "1", date: fresh, into: mirror)
        try expect(.idle, "mirror cannot supply status")
        try execute("UPDATE metadata SET source='CORTEX_TRAJECTORY_SOURCE_CLI';", in: mirror)
        try expect(.unavailable, "conflicting origins")
        try execute("UPDATE metadata SET source=''; INSERT INTO conversations_fts VALUES ('\(first.uuid)',1,'fixture');", in: mirror)
        try expect(.unavailable, "archived mirror")
        try execute("DELETE FROM conversations_fts; DELETE FROM metadata;", in: mirror)
        try execute("ALTER TABLE metadata ADD COLUMN archived INTEGER DEFAULT 0;")
        try set("archived=1")
        try expect(.unavailable, "native archive")
        try set("archived=0")
        var copy = first
        copy.sourceFile = second.sourceFile
        try expect(.unavailable, "wrong source file", for: copy)
        copy = first
        copy.sourceFile = cli.appendingPathComponent("conversations/\(first.uuid).db")
        try expect(.idle, "mirrored body, native activity", for: copy)
        copy = first
        copy.archived = true
        guard GroupSessionActivity.antigravity([first, copy], root: root, now: now)[first.id] == .unavailable else {
            throw Failure(reason: "ambiguous request")
        }
        try execute("ALTER TABLE metadata DROP COLUMN not_fully_idle;")
        try expect(.unavailable, "absent idle flag")

        // A private lookup is narrower than member activity. Only the
        // explicitly selected summary may be read. No transcript exists.
        let selected = """
            DROP VIEW conversation_summaries;
            ALTER TABLE metadata ADD COLUMN short_name TEXT DEFAULT 'Same name';
            CREATE VIEW conversation_summaries AS SELECT *,
              CASE WHEN lower(conversation_id) = '\(first.uuid)' THEN short_name
                   ELSE abs(-9223372036854775808) END AS title,
              abs(-9223372036854775808) AS raw_summary,
              abs(-9223372036854775808) AS agent_name,
              abs(-9223372036854775808) AS preview FROM metadata;
            """
        try execute(selected)
        try insert(first, status: idle, busy: "0", date: fresh, into: mirror)
        try execute(selected, in: mirror)
        try execute("UPDATE metadata SET source='cli', app_data_dir='antigravity-cli', short_name='Other title';", in: mirror)
        func check(_ original: Session, accepted: Bool, _ reason: String) throws {
            do {
                let resolved = try SessionLinkReader.currentSource(for: original, home: fixture)
                guard accepted, resolved.id == original.id, resolved.sourceFile == original.sourceFile,
                      resolved.title == original.title, resolved.antigravityOrigin == original.antigravityOrigin
                else { throw Failure(reason: reason) }
            } catch is SourceError where !accepted {}
        }
        try check(first, accepted: true, "selected summary only")
        try execute("BEGIN EXCLUSIVE;", in: mirror) {
            try check(first, accepted: true, "unavailable mirror")
        }
        var selectedCLI = first
        selectedCLI.sourceFile = cli.appendingPathComponent("conversations/\(first.uuid).db")
        selectedCLI.antigravityOrigin = .cli
        selectedCLI.title = "Other title"
        try check(selectedCLI, accepted: true, "selected CLI summary only")
        try execute("INSERT INTO conversations_fts VALUES ('\(first.uuid)','1','fixture');", in: mirror)
        try check(selectedCLI, accepted: false, "CLI search archive")
        try check(first, accepted: true, "other index must not override selected source")
        var wrong = first
        wrong.sourceFile = second.sourceFile
        try check(wrong, accepted: false, "different conversation file")
        try set("short_name='Changed'")
        try check(first, accepted: false, "renamed conversation")
        try set("short_name='Same name', workspace_uris='not a path'")
        try check(first, accepted: false, "invalid workspace")
        try set("workspace_uris='[]', source='cli'")
        try check(first, accepted: false, "changed origin")
        try set("source='', project_id='\(UUID().uuidString)'")
        try check(first, accepted: false, "changed project")
        try set("project_id='\(project)', archived=1")
        try check(first, accepted: false, "archived selected source")
        try set("archived=0, parent_conversation_id='\(second.uuid)'")
        try check(first, accepted: false, "nested selected source")
        try set("parent_conversation_id=''")
        try execute("INSERT INTO metadata SELECT * FROM metadata WHERE lower(conversation_id)='\(first.uuid)';")
        try check(first, accepted: false, "duplicate source")
        try execute("DELETE FROM metadata WHERE lower(conversation_id)='\(first.uuid)';")
        try check(first, accepted: false, "missing source")
    }
}

#if !CONCERTINO_PORTABLE_TEST
final class AntigravityGroupActivityTests: XCTestCase {
    func testNativeStatusWithoutTranscript() throws { try AntigravityGroupActivityChecks.run() }
}
#endif
