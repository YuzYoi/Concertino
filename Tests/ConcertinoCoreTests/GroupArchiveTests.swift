import Darwin
import Foundation
import SQLite3
#if !CONCERTINO_PORTABLE_TEST
import XCTest
@testable import ConcertinoCore
#endif

enum GroupArchiveChecks {
    private typealias Entry = GroupArchive.Entry
    private struct Failure: Error { let reason: String }

    private static func check(_ value: Bool, _ reason: String) throws {
        if !value { throw Failure(reason: reason) }
    }

    private static func reject(_ expected: GroupArchive.Failure? = nil, _ action: () async throws -> Void) async throws {
        do { try await action() }
        catch let error as GroupArchive.Failure {
            if let expected, expected != error { throw error }
            return
        }
        throw Failure(reason: "An invalid archive operation succeeded")
    }

    static func run(in directory: URL = FileManager.default.temporaryDirectory) async throws {
        let scratch = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: scratch) }
        try await deltas()
        try await roundTrip(scratch.appendingPathComponent("nested/groups/history.sqlite"))
        try await removingEntries(scratch.appendingPathComponent("removing/history.sqlite"))
        try await concurrentOpen(scratch.appendingPathComponent("opening/history.sqlite"))
        try await exclusiveOwners(scratch.appendingPathComponent("exclusive/history.sqlite"))
        try await recovery(scratch.appendingPathComponent("recovery/history.sqlite"))
        try await writers(scratch.appendingPathComponent("writers/history.sqlite"))
        try await failures(scratch.appendingPathComponent("failures/history.sqlite"))
        try await unsafePaths(scratch)
    }

    private static func deltas() async throws {
        let store = GroupArchive(file: nil)
        let id = UUID(), other = UUID()
        let a = Entry(id: UUID(), data: Data([1, 0, 2]))
        let b = Entry(id: UUID(), data: Data())
        let c = Entry(id: UUID(), data: Data([3]))
        let edit = Entry(id: a.id, data: Data([4]))
        let first = try await store.commit(id: id, expectedRevision: 0, header: Data(), entries: [a, b])
        let second = try await store.commit(id: id, expectedRevision: first, header: Data([2]), entries: [c, edit])
        let third = try await store.commit(id: id, expectedRevision: second, header: Data([3]), entries: [])
        try check([first, second, third] == [1, 2, 3], "Revisions must advance exactly once per commit")
        _ = try await store.commit(id: other, expectedRevision: 0, header: Data(), entries: [a])
        for stale in [0, 1, 2] {
            try await reject(.conflict) {
                _ = try await store.commit(id: id, expectedRevision: stale, header: Data(), entries: [a])
            }
        }
        try await reject(.invalidInput) {
            _ = try await store.commit(id: id, expectedRevision: third, header: Data(), entries: [a, edit])
        }
        try await reject(.conflict) { try await store.remove(id: id, expectedRevision: second) }
        let books = try await store.load()
        try check(books.map(\.id) == [id, other] && books[0].revision == third && books[0].header == Data([3]),
                  "Header-only edits or stale writes changed the wrong revision")
        try check(books[0].entries.map(\.id) == [a.id, b.id, c.id] && books[0].entries.map(\.data) == [edit.data, b.data, c.data],
                  "Updates must preserve order, existing entries and empty blobs")
        try await store.remove(id: id, expectedRevision: third)
        try await reject(.conflict) {
            _ = try await store.commit(id: id, expectedRevision: third, header: Data(), entries: [edit])
        }
        let left = try await store.load()
        try check(left.map(\.id) == [other] && left[0].entries.map(\.data) == [a.data], "Group deletion crossed book boundaries")
        try check(try await GroupArchive(file: nil).load().isEmpty, "In-memory archives must be isolated")
    }

    private static func roundTrip(_ file: URL) async throws {
        let id = UUID()
        let marker = Data(UUID().uuidString.utf8)
        let batch = (0..<1_000).map { Entry(id: UUID(), data: marker + Data(repeating: UInt8($0 % 251), count: 512)) }
        _ = try await GroupArchive(file: file).commit(id: id, expectedRevision: 0, header: marker, entries: batch)
        let group = file.deletingLastPathComponent()
        for (url, mode) in [(file, 0o600), (group, 0o700), (group.deletingLastPathComponent(), 0o700)] {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            try check(attributes[.posixPermissions] as? Int == mode, "Archive permissions were not private")
        }
        try check(try Data(contentsOf: file).range(of: marker) != nil, "Missing delete fixture")
        let reopened = GroupArchive(file: file)
        let books = try await reopened.load()
        try check(books.map(\.id) == [id] && books[0].header == marker && books[0].revision == 1 &&
                  books[0].entries.map(\.id) == batch.map(\.id) && books[0].entries.map(\.data) == batch.map(\.data),
                  "A thousand-message batch did not survive reopening intact")
        try await reopened.remove(id: id, expectedRevision: 1)
        try check(try await GroupArchive(file: file).load().isEmpty, "Deleted group reappeared after reopening")
        try check(try Data(contentsOf: file).range(of: marker) == nil, "Deleted payload survived on database pages")
    }

    private static func removingEntries(_ file: URL) async throws {
        let store = GroupArchive(file: file), id = UUID(), other = UUID()
        let marker = Data(UUID().uuidString.utf8)
        let batch = (0..<2_048).map { _ in Entry(id: UUID(), data: marker) }
        let first = Entry(id: UUID(), data: Data([1])), last = Entry(id: UUID(), data: Data([2]))
        let edit = Entry(id: last.id, data: Data([3])), next = Entry(id: UUID(), data: Data([4]))
        let shared = Entry(id: batch[0].id, data: Data([5])), foreign = Entry(id: UUID(), data: Data([6]))
        try await reject(.invalidInput) {
            _ = try await store.commit(id: id, expectedRevision: 0, header: marker, entries: [], removing: [shared.id])
        }
        _ = try await store.commit(id: other, expectedRevision: 0, header: Data(), entries: [shared, foreign])
        let original = [first, batch[0], last] + batch.dropFirst()
        _ = try await store.commit(id: id, expectedRevision: 0, header: marker, entries: original)
        try await reject(.conflict) {
            _ = try await store.commit(id: id, expectedRevision: 2, header: Data(), entries: [], removing: [first.id])
        }
        for ids in [[first.id, foreign.id], [first.id, UUID()]] {
            try await reject(.conflict) {
                _ = try await store.commit(id: id, expectedRevision: 1, header: Data(), entries: [next], removing: ids)
            }
        }
        for ids in [[first.id, first.id], [last.id]] {
            try await reject(.invalidInput) {
                _ = try await store.commit(id: id, expectedRevision: 1, header: Data(), entries: [edit], removing: ids)
            }
        }
        let before = try await store.load()
        try check(before.count == 2 && before[1].revision == 1 && before[1].header == marker &&
                  before[1].entries.map(\.id) == original.map(\.id), "Rejected deletion was only partially rolled back")

        let revision = try await store.commit(id: id, expectedRevision: 1, header: Data([2]), entries: [next, edit],
                                              removing: batch.map(\.id))
        await store.close()
        let books = try await store.load()
        try check(books.map(\.id) == [other, id] && books[0].revision == 1 &&
                  books[0].entries.map(\.data) == [shared.data, foreign.data], "Entry removal crossed group boundaries")
        try check(revision == 2 && books[1].revision == 2 && books[1].header == Data([2]) &&
                  books[1].entries.map(\.id) == [first.id, last.id, next.id] &&
                  books[1].entries.map(\.data) == [first.data, edit.data, next.data], "Mixed removal changed survivor order")
        try check(try Data(contentsOf: file).range(of: marker) == nil, "Removed entries survived on database pages")
        try await reject(.conflict) {
            _ = try await store.commit(id: id, expectedRevision: 1, header: Data(), entries: [], removing: [last.id])
        }
        _ = try await store.commit(id: id, expectedRevision: 2, header: Data([3]), entries: [], removing: [next.id])
        _ = try await store.commit(id: id, expectedRevision: 3, header: Data([4]), entries: [batch[0]])
        let final = try await GroupArchive(file: file).load()
        try check(final.map(\.id) == [other, id] && final[1].revision == 4 && final[1].header == Data([4]) &&
                  final[1].entries.map(\.id) == [first.id, last.id, batch[0].id],
                  "Appending after a tail deletion reused the wrong position")
    }

    private static func concurrentOpen(_ file: URL) async throws {
        let ids = (0..<8).map { _ in UUID() }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for id in ids {
                group.addTask {
                    _ = try await GroupArchive(file: file).commit(id: id, expectedRevision: 0, header: Data(), entries: [])
                }
            }
            try await group.waitForAll()
        }
        let books = try await GroupArchive(file: file).load()
        try check(Set(books.map(\.id)) == Set(ids), "Simultaneous first opens lost a group")
    }

    private static func exclusiveOwners(_ file: URL) async throws {
        let first = GroupArchive(file: file, exclusive: true)
        let second = GroupArchive(file: file, exclusive: true)
        let id = UUID(), entry = Entry(id: UUID(), data: Data([7]))
        try check(try await first.load().isEmpty, "A new exclusive archive should be empty")
        try await reject(.inUse) { _ = try await second.load() }
        _ = try await first.commit(id: id, expectedRevision: 0, header: Data([1]), entries: [entry])
        try await reject(.inUse) {
            _ = try await second.commit(id: UUID(), expectedRevision: 0, header: Data(), entries: [])
        }
        try await reject(.inUse) { try await second.remove(id: id, expectedRevision: 1) }
        await first.close()
        let books = try await second.load()
        try check(books.map(\.id) == [id] && books[0].entries.map(\.data) == [entry.data],
                  "The next owner should recover all committed entries")
        await first.close()
        try await reject(.inUse) { _ = try await first.load() }
        await second.close()
        _ = try await GroupArchive(file: file, exclusive: true).commit(
            id: id, expectedRevision: 1, header: Data([2]), entries: [])
        try check(try await first.load().first?.revision == 2, "A deallocated owner retained its lock")
        try check(try await GroupArchive(file: nil, exclusive: true).load().isEmpty,
                  "An in-memory archive must not acquire a disk lock")
        await first.close()
    }

    private static func recovery(_ file: URL) async throws {
        let fm = FileManager.default, dir = file.deletingLastPathComponent()
        let id = UUID(), header = Data([8])
        _ = try await GroupArchive(file: file).commit(id: id, expectedRevision: 0, header: header, entries: [])
        let store = GroupArchive(file: file, exclusive: true)
        for (url, mode, restored) in [(file, 0o400, 0o600), (dir, 0o500, 0o700)] {
            try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
            try await reject(.unsafePath) { _ = try await store.load() }
            let permission = try fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
            try fm.setAttributes([.posixPermissions: restored], ofItemAtPath: url.path)
            try check(permission == mode, "Opening an archive silently made read-only storage writable")
        }
        try check(try await store.load().first?.header == header, "A failed open leaked the exclusive lock")
        let backup = dir.appendingPathComponent("backup")
        try fm.moveItem(at: file, to: backup)
        try fm.copyItem(at: backup, to: file)
        try await reject(.unsafePath) { _ = try await store.load() }
        try await reject(.inUse) { _ = try await GroupArchive(file: file, exclusive: true).load() }
        await store.close()
        let books = try await store.load()
        try check(books.map(\.id) == [id] && books[0].header == header && books[0].revision == 1,
                  "An explicit reload failed to reopen a restored database")
        await store.close()
    }

    private static func writers(_ file: URL) async throws {
        let id = UUID(), a = GroupArchive(file: file), b = GroupArchive(file: file)
        _ = try await a.commit(id: id, expectedRevision: 0, header: Data(), entries: [])
        _ = try await b.load()
        @Sendable func write(_ store: GroupArchive, _ byte: UInt8) async throws -> Bool {
            let bytes = Data([byte])
            do {
                _ = try await store.commit(id: id, expectedRevision: 1, header: bytes, entries: [Entry(id: UUID(), data: bytes)])
                return true
            } catch GroupArchive.Failure.conflict { return false }
        }
        async let first = write(a, 1)
        async let second = write(b, 2)
        let result = try await [first, second]
        let winner = Data([result[0] ? 1 : 2])
        let books = try await b.load()
        try check(result[0] != result[1] && books.count == 1 && books[0].revision == 2 &&
                  books[0].header == winner && books[0].entries.map(\.data) == [winner],
                  "Exactly one concurrent writer must win a given revision")

        // A reader in another connection lets the write begin, then blocks COMMIT.
        var reader: OpaquePointer?
        try check(sqlite3_open_v2(file.path, &reader, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, "Reader fixture")
        defer { sqlite3_close(reader) }
        try check(sqlite3_exec(reader, "BEGIN; SELECT * FROM books", nil, nil, nil) == SQLITE_OK, "Reader lock")
        try await reject(.database(SQLITE_BUSY)) {
            _ = try await a.commit(id: id, expectedRevision: 2, header: Data(), entries: [Entry(id: UUID(), data: Data())],
                                   removing: books[0].entries.map(\.id))
        }
        try check(sqlite3_exec(reader, "ROLLBACK", nil, nil, nil) == SQLITE_OK, "Unlock reader")
        let recovered = try await a.load()
        try check(recovered.count == 1 && recovered[0].revision == 2 && recovered[0].header == winner &&
                  recovered[0].entries.map(\.data) == [winner], "A failed COMMIT left a partial group")
        try await a.remove(id: id, expectedRevision: 2)
        try check(try await b.load().isEmpty, "A connection failed to observe a committed deletion")
    }

    private static func failures(_ file: URL) async throws {
        let store = GroupArchive(file: file)
        _ = try await store.load()
        var external: OpaquePointer?
        try check(sqlite3_open(file.path, &external) == SQLITE_OK, "Version fixture")
        defer { sqlite3_close(external) }
        try check(sqlite3_exec(external, "PRAGMA user_version = 99", nil, nil, nil) == SQLITE_OK, "Version fixture")
        let bytes = try Data(contentsOf: file)
        try await reject(.unsupportedVersion) {
            _ = try await store.commit(id: UUID(), expectedRevision: 0, header: Data(), entries: [])
        }
        try await reject(.unsupportedVersion) { _ = try await GroupArchive(file: file).load() }
        try check(try Data(contentsOf: file) == bytes, "A future schema was overwritten")
        try check(sqlite3_exec(external, "PRAGMA user_version = 1; DROP TABLE entries", nil, nil, nil) == SQLITE_OK,
                  "Damaged schema fixture")
        try await reject(.invalidArchive) {
            _ = try await store.commit(id: UUID(), expectedRevision: 0, header: Data(), entries: [])
        }
        let damaged = file.deletingLastPathComponent().appendingPathComponent("broken.sqlite")
        for sample in [Data([0]), Data(repeating: 42, count: 512)] {
            try sample.write(to: damaged)
            try await reject {
                _ = try await GroupArchive(file: damaged).commit(id: UUID(), expectedRevision: 0, header: Data(), entries: [])
            }
            try check(try Data(contentsOf: damaged) == sample, "A corrupt database was overwritten")
        }
    }

    private static func unsafePaths(_ root: URL) async throws {
        let fm = FileManager.default
        let dir = root.appendingPathComponent("links")
        try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let target = root.appendingPathComponent("target")
        let bytes = Data("unrelated file".utf8)
        try bytes.write(to: target)
        let file = dir.appendingPathComponent("archive.sqlite")
        let alias = root.appendingPathComponent("alias")
        try fm.createSymbolicLink(at: alias, withDestinationURL: dir)
        try await reject(.unsafePath) {
            _ = try await GroupArchive(file: alias.appendingPathComponent("archive.sqlite"), exclusive: true).load()
        }
        try fm.createSymbolicLink(at: file, withDestinationURL: target)
        try await reject(.unsafePath) { _ = try await GroupArchive(file: file, exclusive: true).load() }
        try fm.removeItem(at: file)
        try fm.linkItem(at: target, to: file)
        try await reject(.unsafePath) { _ = try await GroupArchive(file: file).load() }
        try fm.removeItem(at: file)
        try check(mkfifo(file.path, 0o600) == 0, "FIFO fixture")
        try await reject(.unsafePath) { _ = try await GroupArchive(file: file).load() }
        try fm.removeItem(at: file)
        let store = GroupArchive(file: file)
        _ = try await store.load()
        try fm.createSymbolicLink(atPath: file.path + "-journal", withDestinationPath: target.path)
        try await reject(.unsafePath) {
            _ = try await store.commit(id: UUID(), expectedRevision: 0, header: Data(), entries: [])
        }
        try check(try Data(contentsOf: target) == bytes, "Storage followed a link outside its directory")
        try fm.removeItem(atPath: file.path + "-journal")
        let journal = URL(fileURLWithPath: file.path + "-journal")
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        try fm.linkItem(at: target, to: journal)
        try await reject(.unsafePath) { _ = try await GroupArchive(file: file).load() }
        try await reject(.unsafePath) { _ = try await store.load() }
        try check(try Data(contentsOf: target) == bytes, "A linked journal must never be treated as removed")
        try fm.removeItem(at: journal)
        try fm.moveItem(at: file, to: dir.appendingPathComponent("moved.sqlite"))
        _ = try await GroupArchive(file: file).load()
        try await reject(.unsafePath) { _ = try await store.load() }
    }
}

#if !CONCERTINO_PORTABLE_TEST
final class GroupArchiveTests: XCTestCase {
    func testGroupArchive() async throws { try await GroupArchiveChecks.run() }
}
#endif
