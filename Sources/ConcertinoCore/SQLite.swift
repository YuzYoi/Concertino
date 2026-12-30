import Foundation
import SQLite3

enum SourceError: LocalizedError {
    case unavailable(String)
    var errorDescription: String? {
        switch self { case .unavailable(let message): return message }
    }
}

final class ReadDatabase {
    private let connection: OpaquePointer

    init(_ file: URL, waitIfBusy: Bool = true) throws {
        let file = file.resolvingSymlinksInPath()
        // In particular, never let SQLite block a refresh opening a named pipe.
        var info = stat()
        guard stat(file.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw SourceError.unavailable("Could not read \(file.lastPathComponent).")
        }
        var handle: OpaquePointer?
        // WAL databases need their live sidecars. A closed WAL-mode database with no
        // sidecars can still be read on a read-only volume using an immutable handle.
        func open(_ path: String) -> Int32 {
            let result = sqlite3_open_v2(path, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX, nil)
            guard result == SQLITE_OK, let handle else { return result }
            // Validate the schema under the same busy timeout as normal reads.
            sqlite3_busy_timeout(handle, waitIfBusy ? 1500 : 0)
            return sqlite3_exec(handle, "SELECT count(*) FROM sqlite_schema", nil, nil, nil)
        }
        let fm = FileManager.default
        var result = open(file.path)
        if result != SQLITE_OK, result != SQLITE_BUSY, result != SQLITE_LOCKED, fm.fileExists(atPath: file.path),
           !fm.fileExists(atPath: file.path + "-wal"), !fm.fileExists(atPath: file.path + "-journal") {
            sqlite3_close(handle)
            handle = nil
            result = open(file.absoluteString + "?mode=ro&immutable=1")
        }
        guard result == SQLITE_OK, let opened = handle else {
            sqlite3_close(handle)
            throw SourceError.unavailable("Could not read \(file.lastPathComponent).")
        }
        connection = opened
    }
    deinit { sqlite3_close(connection) }

    func rows(_ sql: String, _ visit: (Row) throws -> Void) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(connection, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw SourceError.unavailable("Unsupported local index format (\(String(cString: sqlite3_errmsg(connection)))).")
        }
        defer { sqlite3_finalize(statement) }
        var rc = sqlite3_step(statement)
        while rc == SQLITE_ROW {
            try visit(Row(statement: statement))
            rc = sqlite3_step(statement)
        }
        guard rc == SQLITE_DONE else { throw SourceError.unavailable("The local index could not be read.") }
    }

    func columns(_ table: String) throws -> Set<String> {
        var names: Set<String> = []
        try rows("PRAGMA table_info(\(table))") { names.insert($0.string(1)) }
        return names
    }
}

struct Row {
    let statement: OpaquePointer
    func string(_ column: Int32) -> String {
        guard let value = sqlite3_column_text(statement, column) else { return "" }
        let size = Int(sqlite3_column_bytes(statement, column))
        return String(decoding: UnsafeBufferPointer(start: value, count: size), as: UTF8.self)
    }
    func number(_ column: Int32) -> Int64 { sqlite3_column_int64(statement, column) }
    func bytes(_ column: Int32) -> Data {
        let size = Int(sqlite3_column_bytes(statement, column))
        guard size > 0, let bytes = sqlite3_column_blob(statement, column) else { return Data() }
        return Data(bytes: bytes, count: size)
    }
}
