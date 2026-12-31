import Foundation
import SQLite3
#if !CONCERTINO_PORTABLE_TEST
import XCTest
@testable import ConcertinoCore
#endif

enum AntigravityActivityChecks {
    private struct Failure: Error { let reason: String }

    static func run() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".db")
        defer { try? FileManager.default.removeItem(at: file) }
        var handle: OpaquePointer?
        guard sqlite3_open(file.path, &handle) == SQLITE_OK, let db = handle else { throw Failure(reason: "open") }
        defer { sqlite3_close(db) }
        func sql(_ script: String) throws {
            guard sqlite3_exec(db, script, nil, nil, nil) == SQLITE_OK else { throw Failure(reason: "fixture") }
        }
        func field(_ tag: Int, _ value: Data) -> Data {
            let key = tag * 8 + 2
            let prefix = key < 128 ? [UInt8(key)] : [UInt8(key & 127) | 128, UInt8(key >> 7)]
            precondition(value.count < 128)
            return Data(prefix + [UInt8(value.count)]) + value
        }
        func text(_ tag: Int, _ value: String) -> Data { field(tag, Data(value.utf8)) }
        func blob(_ value: Data) -> String { "X'" + value.map { String(format: "%02x", $0) }.joined() + "'" }
        func metadata(_ key: Data) -> String { blob(field(8, Data([8, 42])) + field(9, field(11, key))) }
        func generation(_ key: Data, _ model: String, _ title: String) -> String {
            blob(field(1, field(4, field(11, key)) + text(19, model) + text(21, title)))
        }
        // The two keys compare equal after a lossy UTF-8 conversion.
        let first = Data([255, 0, 1]), last = Data([254, 0, 1]), conflict = Data([42])
        let question = blob(field(19, text(1, "Ask")))
        let reply = blob(field(20, text(8, "Reply") + text(3, "Never render")))
        let source = Session(agent: .antigravity, uuid: UUID().uuidString, title: "Fixture", roots: [],
                             updated: Date(), archived: false, isChild: false, isSideChat: false,
                             projectID: nil, sourceFile: file)
        try sql("""
            CREATE TABLE steps(idx INTEGER PRIMARY KEY, step_type INTEGER, status INTEGER, step_payload BLOB, metadata BLOB);
            INSERT INTO steps VALUES
                (2,14,3,\(question),\(metadata(first))), (11,15,3,\(reply),\(metadata(first))),
                (12,17,3,\(reply),\(metadata(first))), (13,15,6,\(reply),\(metadata(first))),
                (19,15,3,\(reply),NULL), (20,15,3,\(reply),\(metadata(Data([0, 1])))),
                (23,15,3,\(reply),\(metadata(conflict))), (24,15,3,\(reply),\(metadata(Data([98])))),
                (29,15,3,\(reply),\(metadata(last)));
            """)
        let legacy = try AntigravitySource.transcript(in: source, includeActivity: true)
        guard legacy.replyModels.isEmpty, legacy.messages.map(\.id) == [2, 11, 12, 13, 19, 20, 23, 24, 29],
              legacy.messages.map(\.text) == ["Ask"] + Array(repeating: "Reply", count: 8)
        else { throw Failure(reason: "Missing generation table must not change the transcript") }
        let old = generation(first, "gemini-high", "Gemini (High)")
        let other = generation(conflict, "gemini", "Gemini")
        try sql("""
            CREATE TABLE gen_metadata(idx INTEGER PRIMARY KEY, data BLOB);
            INSERT INTO gen_metadata(data) VALUES(\(old)),(\(old)),(\(other)),
                (\(generation(conflict, "claude", "Claude"))),(\(other)),(X'FF'),
                (\(generation(Data([98]), "gemini-low", "Gemini (High)")));
            WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i<20)
                INSERT INTO gen_metadata(data) SELECT \(generation(Data([99]), "tool", "Tool")) FROM n;
            INSERT INTO gen_metadata(data) VALUES(\(generation(last, "claude-low", "Claude (Low)"))),
                (\(generation(Data([100]), "summary", "Summary")));
            """)
        let normal = try AntigravitySource.transcript(in: source, includeSettings: true)
        let reader = try AntigravitySource.transcript(in: source, includeSettings: true, includeActivity: true)
        let early = RecordedReplySettings(model: "gemini", title: "Gemini", effort: "high")
        let late = RecordedReplySettings(model: "claude", title: "Claude", effort: "low")
        guard normal.replyModels.isEmpty, reader.replyModels == [11: early, 29: late],
              normal.settings == late, reader.settings == normal.settings,
              reader.messages.map(\.id) == legacy.messages.map(\.id),
              reader.messages.map(\.text) == legacy.messages.map(\.text),
              reader.messages.allSatisfy({ $0.timestamp == nil })
        else { throw Failure(reason: "Only unambiguous, completed responses may have a model") }
        let search = try AntigravitySource.transcript(in: source, forSearch: true, includeActivity: true)
        guard search.replyModels == reader.replyModels, search.messages.first?.timestamp?.timeIntervalSince1970 == 42
        else { throw Failure(reason: "Search and model metadata must be independent") }
        try sql("ALTER TABLE steps RENAME TO typed; CREATE VIEW steps AS SELECT idx,step_payload,metadata FROM typed WHERE idx=11;")
        let payload = try AntigravitySource.transcript(in: source, includeActivity: true)
        guard payload.replyModels == [11: early] else { throw Failure(reason: "Payload-only transcript") }
        try sql("DROP VIEW steps; CREATE VIEW steps AS SELECT idx,step_payload FROM typed;")
        let bare = try AntigravitySource.transcript(in: source, includeActivity: true)
        guard bare.replyModels.isEmpty, bare.messages.map(\.id) == legacy.messages.map(\.id)
        else { throw Failure(reason: "No model without step metadata") }
    }
}

#if !CONCERTINO_PORTABLE_TEST
final class AntigravityActivityTests: XCTestCase {
    func testRecordedModels() throws { try AntigravityActivityChecks.run() }
}
#endif
