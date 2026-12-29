import Foundation
import os
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

/// All operations use the same in-memory fake, including first launch and failures.
enum RemoteIdentityChecks {
    private struct MemoryItem: DeviceKeychain.Item {
        struct State {
            var bytes: Data?
            var reads = 0
            var writes = 0
            var locked = false
            var refuse = false
            var drop = false
        }
        let state = OSAllocatedUnfairLock(initialState: State())
        func read() throws -> Data? {
            try state.withLock {
                $0.reads += 1
                guard !$0.locked else { throw AppCheckFailure("PRIVATE detail") }
                return $0.bytes
            }
        }
        func commit(_ bytes: Data?, replacing: Bool) throws {
            try state.withLock {
                guard !$0.refuse, replacing == ($0.bytes != nil) else { throw AppCheckFailure("PRIVATE detail") }
                $0.writes += 1
                if !$0.drop { $0.bytes = bytes }
            }
        }
    }

    private static func rejects(_ expected: DeviceKeychain.Failure, _ operation: () throws -> Void) throws {
        do {
            try operation()
            throw AppCheckFailure("A rejected vault operation appeared to succeed")
        } catch let failure as DeviceKeychain.Failure {
            try expect(failure == expected && !String(reflecting: failure).contains("PRIVATE"),
                       "Expose only the expected generic storage error")
        }
    }

    @MainActor static func run() async throws {
        let item = MemoryItem(), vault = DeviceKeychain(item: item)
        try rejects(.unavailable) { _ = try vault.load() }
        try rejects(.unavailable) { try vault.save([]) }
        try expect(item.state.withLock { $0.reads == 0 && $0.writes == 0 }, "No Keychain I/O on the UI thread")
        try await Task.detached { try await checkStorage(item) }.value
    }

    private static func checkStorage(_ item: MemoryItem) async throws {
        let vault = DeviceKeychain(item: item)
        try expect(try vault.load().isEmpty, "A new vault has no peers")
        try vault.save([])
        try expect(item.state.withLock { $0.writes == 0 }, "First launch cannot create an empty password")
        let first = RemotePeer(id: UUID(), name: "PRIVATE fixture", secret: Data(repeating: 41, count: 32),
                               host: "192.168.2.8", port: 42100, alternate: "paired.example.invalid",
                               canSend: false, created: Date())
        let second = RemotePeer(id: UUID(), name: "Test phone", secret: Data(repeating: 42, count: 32),
                                host: first.host, port: first.port, alternate: nil, canSend: true, created: Date())
        var debug = String(describing: first) + String(reflecting: [first])
        dump(first, to: &debug)
        for field in [first.id.uuidString, first.name, first.host, "paired.example.invalid", first.secret.base64EncodedString()] {
            try expect(!debug.contains(field), "Never include device details in logs")
        }
        item.state.withLock { $0.refuse = true }
        try rejects(.unavailable) { try vault.save([first]) }
        try expect(try vault.load().isEmpty, "A rejected pairing cannot appear on reload")
        item.state.withLock { $0.refuse = false }
        try vault.save([first])
        try vault.save([first, second])
        let reopened = DeviceKeychain(item: item)
        try expect(try reopened.load() == [first, second], "Keep both distinct credentials across launches")
        var invalid = first
        invalid.secret.removeLast()
        try rejects(.invalid) { try vault.save([invalid]) }
        invalid = second
        invalid.secret = first.secret
        try rejects(.invalid) { try vault.save([first, invalid]) }
        invalid = first
        invalid.secret = second.secret
        try rejects(.invalid) { try vault.save([first, invalid]) }
        invalid = first
        invalid.port = 0
        try rejects(.invalid) { try vault.save([invalid]) }
        try expect(item.state.withLock { $0.writes == 2 }, "Malformed and duplicate devices never reach the store")

        item.state.withLock { $0.locked = true }
        try rejects(.unavailable) { _ = try vault.load() }
        try rejects(.unavailable) { try vault.save([]) }
        item.state.withLock { $0.locked = false; $0.refuse = true }
        try rejects(.unavailable) { try vault.save([second]) }
        try rejects(.unavailable) { try vault.save([]) }
        item.state.withLock { $0.refuse = false; $0.drop = true }
        try rejects(.unavailable) { try vault.save([second]) }
        item.state.withLock { $0.drop = false }
        try expect(try vault.load() == [first, second], "A failed update preserves the original roster")
        try reopened.save([second])
        try expect(try vault.load() == [second], "A revoked device cannot return on reload")
        try await withThrowingTaskGroup(of: Void.self) { group in
            for n in 0..<12 {
                group.addTask { try reopened.save(n.isMultiple(of: 2) ? [first] : [first, second]) }
            }
            try await group.waitForAll()
        }
        let stored = try vault.load()
        try expect(stored == [first] || stored == [first, second], "Concurrent writes commit entire records")
        try vault.save([])
        try expect(item.state.withLock { $0.bytes == nil }, "Remove the password when the last peer leaves")
        let corrupt = Data("PRIVATE invalid record".utf8)
        item.state.withLock { $0.bytes = corrupt }
        try rejects(.invalid) { _ = try reopened.load() }
        try rejects(.invalid) { try reopened.save([first]) }
        try expect(item.state.withLock { $0.bytes == corrupt }, "Never overwrite an unreadable record")
    }
}

#if !CONCERTINO_PORTABLE_TEST
import XCTest

final class RemoteIdentityTests: XCTestCase {
    @MainActor func testDeviceCredentials() async throws { try await RemoteIdentityChecks.run() }
}
#endif
