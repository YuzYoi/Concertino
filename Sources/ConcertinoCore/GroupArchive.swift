import Darwin
import Foundation
import SQLite3

/// One private SQLite file per archive. The caller owns the JSON format of both blobs.
public actor GroupArchive {
    public struct Book: Sendable {
        public let id: UUID
        public let revision: Int
        public let header: Data
        public let entries: [Entry]
    }

    public struct Entry: Sendable {
        public let id: UUID
        public let data: Data

        public init(id: UUID, data: Data) {
            self.id = id
            self.data = data
        }
    }

    public enum Failure: Error, Equatable {
        case conflict, inUse, invalidInput, unsafePath, invalidArchive, unsupportedVersion
        case database(Int32)
    }

    private let file: URL?
    private let exclusive: Bool
    private var connection: Connection?

    /// Supply a file in a dedicated directory, or nil for an isolated in-memory archive.
    /// Exclusive owners acquire a nonblocking directory lock before opening SQLite.
    public init(file: URL?, exclusive: Bool = false) {
        self.file = file
        self.exclusive = exclusive
    }

    /// The next operation opens a new connection. Closing an in-memory archive discards its contents.
    public func close() { connection = nil }

    /// An indexed lookup avoids loading the entire journal to resolve one receipt.
    public func header(for id: UUID) throws -> Data? {
        try transaction(writing: false) { db in
            let query = try Statement(db, "SELECT header FROM books WHERE id = ?")
            try query.bind([.id(id)])
            return try query.next() ? query.blob(0) : nil
        }
    }

    public func load() throws -> [Book] {
        try transaction(writing: false) { db in
            let books = try Statement(db, "SELECT id, revision, header FROM books ORDER BY rowid")
            let messages = try Statement(db, "SELECT id, data FROM entries WHERE book = ? ORDER BY sequence")
            var result: [Book] = []
            while try books.next() {
                let id = try books.uuid(0)
                let revision = books.integer(1)
                guard revision > 0 else { throw Failure.invalidArchive }
                try messages.bind([.id(id)])
                var entries: [Entry] = []
                while try messages.next() {
                    entries.append(try Entry(id: messages.uuid(0), data: messages.blob(1)))
                }
                result.append(try Book(id: id, revision: revision, header: books.blob(2), entries: entries))
            }
            return result
        }
    }

    /// Revision zero creates a book. Removals must belong to this book, and surviving entries keep their sequence.
    public func commit(id: UUID, expectedRevision: Int, header: Data, entries: [Entry], removing: [UUID] = []) throws -> Int {
        let updates = Set(entries.lazy.map(\.id))
        guard (0..<Int.max).contains(expectedRevision), expectedRevision > 0 || removing.isEmpty,
              updates.count == entries.count, Set(removing).count == removing.count,
              updates.isDisjoint(with: removing) else {
            throw Failure.invalidInput
        }
        return try transaction(writing: true) { db in
            if expectedRevision == 0 {
                let insert = try Statement(db, "INSERT INTO books VALUES (?, 1, ?) ON CONFLICT(id) DO NOTHING")
                try insert.run(.id(id), .blob(header))
            } else {
                let update = try Statement(db, "UPDATE books SET revision = revision + 1, header = ? WHERE id = ? AND revision = ?")
                try update.run(.blob(header), .id(id), .integer(expectedRevision))
            }
            guard sqlite3_changes(db) == 1 else { throw Failure.conflict }
            if !removing.isEmpty {
                let delete = try Statement(db, "DELETE FROM entries WHERE book = ? AND id = ?")
                for entryID in removing {
                    try delete.run(.id(id), .id(entryID))
                    guard sqlite3_changes(db) == 1 else { throw Failure.conflict }
                }
            }
            if !entries.isEmpty {
                let upsert = try Statement(db, """
                    INSERT INTO entries(book, id, data) VALUES (?, ?, ?)
                    ON CONFLICT(book, id) DO UPDATE SET data = excluded.data
                    """)
                for entry in entries {
                    try upsert.run(.id(id), .id(entry.id), .blob(entry.data))
                }
            }
            return expectedRevision + 1
        }
    }

    public func remove(id: UUID, expectedRevision: Int) throws {
        try transaction(writing: true) { db in
            let delete = try Statement(db, "DELETE FROM books WHERE id = ? AND revision = ?")
            try delete.run(.id(id), .integer(expectedRevision))
            guard sqlite3_changes(db) == 1 else { throw Failure.conflict }
        }
    }

    private func transaction<T>(writing: Bool, _ body: (OpaquePointer) throws -> T) throws -> T {
        let current = try connection ?? Connection(file: file, exclusive: exclusive)
        if let file, connection != nil { try current.checkLocation(file) }
        try current.execute(writing || connection == nil ? "BEGIN IMMEDIATE" : "BEGIN")
        do {
            try current.checkSchema(opening: connection == nil)
            let result = try body(current.db)
            try current.execute("COMMIT")
            connection = current
            return result
        } catch {
            try? current.execute("ROLLBACK")
            throw error
        }
    }

    private final class Connection {
        let db: OpaquePointer
        private let location: Location?
        private var emptyAtOpen = false

        init(file: URL?, exclusive: Bool) throws {
            location = try file.map { try Location($0, create: true, exclusive: exclusive) }
            var handle: OpaquePointer?
            let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOFOLLOW | (file == nil ? SQLITE_OPEN_CREATE : 0)
            let status = sqlite3_open_v2(location?.path ?? ":memory:", &handle, flags, nil)
            guard status == SQLITE_OK, let handle else {
                sqlite3_close(handle)
                throw Failure.database(status)
            }
            db = handle
            guard sqlite3_db_readonly(db, "main") == 0 else { throw Failure.database(SQLITE_READONLY) }
            sqlite3_busy_timeout(db, 2_000)
            try execute("""
                PRAGMA trusted_schema = OFF;
                PRAGMA foreign_keys = ON;
                PRAGMA secure_delete = ON;
                PRAGMA synchronous = FULL;
                PRAGMA temp_store = MEMORY;
                """)
            // BEGIN IMMEDIATE allocates page one even on a brand-new archive.
            emptyAtOpen = try scalar("PRAGMA page_count") == 0
        }

        deinit { sqlite3_close(db) }

        func checkLocation(_ file: URL) throws {
            guard let location, try Location(file, create: false).identity == location.identity else {
                throw Failure.unsafePath
            }
        }

        func execute(_ sql: String) throws {
            let code = sqlite3_exec(db, sql, nil, nil, nil)
            guard code == SQLITE_OK else { throw Failure.database(code) }
        }

        private func scalar(_ sql: String) throws -> Int {
            let statement = try Statement(db, sql)
            guard try statement.next() else { throw Failure.invalidArchive }
            return statement.integer(0)
        }

        private static let schema = [
            "CREATE TABLE books(id TEXT PRIMARY KEY, revision INTEGER NOT NULL CHECK(revision > 0), header BLOB NOT NULL) STRICT",
            """
            CREATE TABLE entries(
                sequence INTEGER PRIMARY KEY,
                book TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
                id TEXT NOT NULL,
                data BLOB NOT NULL,
                UNIQUE(book, id)
            ) STRICT
            """,
            "CREATE INDEX entries_order ON entries(book, sequence)"
        ]

        func checkSchema(opening: Bool) throws {
            // Recheck inside every transaction in case another app version upgraded the file.
            let version = try scalar("PRAGMA user_version")
            if opening, emptyAtOpen, version == 0, try scalar("PRAGMA schema_version") == 0,
               try scalar("PRAGMA application_id") == 0 {
                for sql in Self.schema { try execute(sql) }
                try execute("PRAGMA application_id = 0x43475250; PRAGMA user_version = 1")
                return
            }
            guard version == 1 else { throw Failure.unsupportedVersion }
            guard try scalar("PRAGMA application_id") == 0x43475250 else { throw Failure.invalidArchive }
            let schema = try Statement(db, "SELECT sql FROM sqlite_schema WHERE sql IS NOT NULL ORDER BY rowid")
            for sql in Self.schema {
                guard try schema.next(), schema.text(0) == sql else { throw Failure.invalidArchive }
            }
            guard try !schema.next() else { throw Failure.invalidArchive }
            guard opening else { return }
            let check = try Statement(db, "PRAGMA quick_check(1)")
            guard try check.next(), check.text(0) == "ok",
                  try !Statement(db, "PRAGMA foreign_key_check").next() else { throw Failure.invalidArchive }
        }
    }

    /// Walk components relative to open directories. Never open and close an existing
    /// SQLite file ourselves, as that can release another connection's POSIX locks.
    private final class Location {
        let path: String
        let identity: (dev_t, ino_t, dev_t, ino_t)
        private let lockedDirectory: Int32

        deinit { if lockedDirectory >= 0 { Darwin.close(lockedDirectory) } }

        init(_ file: URL, create: Bool, exclusive: Bool = false) throws {
            guard file.isFileURL, !file.hasDirectoryPath, file.host?.isEmpty != false,
                  !file.path.contains("\0") else { throw Failure.unsafePath }
            // Foundation can return the standard macOS /var and /tmp aliases.
            path = (file.path.hasPrefix("/var/") || file.path.hasPrefix("/tmp/") ? "/private" : "") + file.path
            let parts = path.split(separator: "/").map(String.init)
            guard parts.count >= 2, let name = parts.last, !parts.contains("."), !parts.contains("..") else {
                throw Failure.unsafePath
            }
            let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
            var directory = open("/", flags)
            guard directory >= 0 else { throw Failure.unsafePath }
            defer { if directory >= 0 { Darwin.close(directory) } }
            for part in parts.dropLast() {
                var next = openat(directory, part, flags)
                if next < 0, errno == ENOENT, create {
                    guard mkdirat(directory, part, 0o700) == 0 || errno == EEXIST else { throw Failure.unsafePath }
                    next = openat(directory, part, flags)
                }
                guard next >= 0 else { throw Failure.unsafePath }
                Darwin.close(directory)
                directory = next
            }
            var info = stat()
            guard fstat(directory, &info) == 0, info.st_uid == geteuid(),
                  info.st_mode & 0o700 == 0o700 else { throw Failure.unsafePath }
            let parent = (info.st_dev, info.st_ino)
            // Lock the verified directory, not SQLite's own inode or a replaceable
            // sentinel file. The kernel releases the lock even on abnormal exit.
            if exclusive {
                while flock(directory, LOCK_EX | LOCK_NB) != 0 {
                    if errno == EWOULDBLOCK { throw Failure.inUse }
                    guard errno == EINTR else { throw Failure.unsafePath }
                }
            }
            let suffixes = ["-journal", "-wal", "-shm", ""]
            if info.st_mode & 0o7777 != 0o700 {
                // Only tighten permissions on the archive's own dedicated directory.
                let contents = try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path)
                guard create, Set(contents).isSubset(of: suffixes.map { name + $0 }), fchmod(directory, 0o700) == 0 else {
                    throw Failure.unsafePath
                }
            }
            var hasSidecar = false
            for suffix in suffixes {
                let item = name + suffix
                var status = fstatat(directory, item, &info, AT_SYMLINK_NOFOLLOW)
                // On macOS a concurrent SQLite commit can unlink its rollback journal
                // during fstatat. Recheck that name once and validate the fresh result.
                if status == 0, suffix == "-journal", info.st_nlink == 0,
                   info.st_uid == geteuid(), info.st_mode == S_IFREG | 0o600 {
                    status = fstatat(directory, item, &info, AT_SYMLINK_NOFOLLOW)
                }
                if status != 0 {
                    guard errno == ENOENT else { throw Failure.unsafePath }
                    if !suffix.isEmpty { continue }
                    guard create else { throw Failure.unsafePath }
                    guard !hasSidecar else { throw Failure.invalidArchive }
                    let fd = openat(directory, item, O_CREAT | O_EXCL | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
                    if fd >= 0 { Darwin.close(fd) }
                    guard fstatat(directory, item, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw Failure.unsafePath }
                }
                guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
                      info.st_nlink == 1, info.st_mode & 0o600 == 0o600 else {
                    throw Failure.unsafePath
                }
                // SQLite can misidentify very short, nonempty files as empty databases.
                if suffix.isEmpty {
                    guard info.st_size >= 100 || (create && info.st_size == 0) else {
                        throw Failure.invalidArchive
                    }
                } else { hasSidecar = true }
                if info.st_mode & 0o7777 != 0o600 {
                    guard create, fchmodat(directory, item, 0o600, AT_SYMLINK_NOFOLLOW) == 0 else {
                        throw Failure.unsafePath
                    }
                }
            }
            identity = (parent.0, parent.1, info.st_dev, info.st_ino)
            lockedDirectory = exclusive ? directory : -1
            if exclusive { directory = -1 }
        }
    }

    private final class Statement {
        enum Parameter { case id(UUID), integer(Int), blob(Data) }
        private let handle: OpaquePointer
        private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

        init(_ db: OpaquePointer, _ sql: String) throws {
            var result: OpaquePointer?
            let code = sqlite3_prepare_v2(db, sql, -1, &result, nil)
            guard code == SQLITE_OK, let result else { throw Failure.database(code) }
            handle = result
        }

        deinit { sqlite3_finalize(handle) }

        func run(_ parameters: Parameter...) throws {
            try bind(parameters)
            guard try !next() else { throw Failure.invalidArchive }
        }

        func bind(_ parameters: [Parameter]) throws {
            sqlite3_reset(handle)
            for (offset, value) in parameters.enumerated() {
                let index = Int32(offset + 1)
                let code: Int32
                switch value {
                case .id(let id): code = sqlite3_bind_text(handle, index, id.uuidString, -1, Self.transient)
                case .integer(let n): code = sqlite3_bind_int64(handle, index, Int64(n))
                case .blob(let bytes):
                    code = bytes.isEmpty ? sqlite3_bind_zeroblob(handle, index, 0) : bytes.withUnsafeBytes {
                        sqlite3_bind_blob64(handle, index, $0.baseAddress, UInt64($0.count), Self.transient)
                    }
                }
                guard code == SQLITE_OK else { throw Failure.database(code) }
            }
        }

        func next() throws -> Bool {
            switch sqlite3_step(handle) {
            case SQLITE_ROW: return true
            case SQLITE_DONE: return false
            case let code: throw Failure.database(code)
            }
        }

        func integer(_ column: Int32) -> Int { Int(sqlite3_column_int64(handle, column)) }
        func text(_ column: Int32) -> String? { sqlite3_column_text(handle, column).map { String(cString: $0) } }
        func uuid(_ column: Int32) throws -> UUID {
            guard let raw = text(column), let id = UUID(uuidString: raw), id.uuidString == raw,
                  sqlite3_column_bytes(handle, column) == 36 else { throw Failure.invalidArchive }
            return id
        }

        func blob(_ column: Int32) throws -> Data {
            guard sqlite3_column_type(handle, column) == SQLITE_BLOB else { throw Failure.invalidArchive }
            let size = Int(sqlite3_column_bytes(handle, column))
            if size == 0 { return Data() }
            guard let bytes = sqlite3_column_blob(handle, column) else { throw Failure.invalidArchive }
            return Data(bytes: bytes, count: size)
        }
    }
}
