import Foundation
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

/// A disconnected phone is allowed to read a receipt but cannot trigger a
/// second native submission, including across a full service restart.
@MainActor enum RemoteReceiptChecks {
    private final class Calls {
        var ids = [UUID]()
        var release = false
    }

    static func run() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("receipts.sqlite3")
        let device = UUID(), other = UUID(), id = UUID(), room = "s" + UUID().uuidString
        let privateReply = String(repeating: "Receipt body must not be retained on disk. ", count: 50)
        let calls = Calls()
        let start: @MainActor (RemoteReceipts, UUID) async throws -> RemoteTurn = { ledger, request in
            try await ledger.launch(request, device: device, room: room, canStop: false, authorized: { true }) {
                calls.ids.append(request)
                while !calls.release { try await Task.sleep(for: .milliseconds(5)) }
                return RemoteTurn(id: request, room: room, state: .completed, reply: privateReply, problem: nil, canStop: false)
            }
        }
        let pending = UUID()
        do {
            let ledger = RemoteReceipts(file: file)
            let jobs = (0..<16).map { _ in Task { @MainActor in try await start(ledger, id) } }
            for job in jobs {
                let turn = try await job.value
                try expect(turn.id == id && turn.state == .running, "A retried send resolves to the existing receipt")
            }
            do {
                _ = try await ledger.lookup(id, device: other)
                throw AppCheckFailure("Cross-device receipt access")
            } catch RemoteProblem.unknown {}
            do {
                _ = try await start(ledger, UUID())
                throw AppCheckFailure("Two writers in the same room")
            } catch RemoteProblem.busy {}
            calls.release = true
            for _ in 0..<300 {
                if try await ledger.lookup(id, device: device)?.state == .completed { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            let repeated = try await start(ledger, id)
            try expect(calls.ids == [id] && repeated.reply == privateReply,
                       "One native submission and one in-memory answer")
            calls.release = false
            _ = try await start(ledger, pending)
            ledger.reset(device: device)
            try expect(try await ledger.lookup(pending, device: device)?.state == .interrupted,
                       "Revocation clears active work without replaying it")
        }
        calls.release = true
        let count = calls.ids.count
        let restarted = RemoteReceipts(file: file)
        let finished = try await start(restarted, id)
        let interrupted = try await start(restarted, pending)
        try expect(finished.state == .completed && finished.reply == nil && interrupted.state == .interrupted &&
                   calls.ids.count == count, "Only outcome metadata survives restart, never a replay")
        for path in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            let bytes = try Data(contentsOf: path)
            try expect(bytes.range(of: Data(privateReply.prefix(20).utf8)) == nil, "Persisted receipt contains private text")
        }

        let queries: [RemoteQuery] = [.library, .open(room: room, before: nil, known: "v"),
            .send(room: room, id: id, text: "音楽 🎹"), .review(room: room, proposal: "p"),
            .confirm(room: room, id: id, ticket: pending), .status(id: id), .stop(room: room, id: id)]
        for item in queries {
            let roundTrip = try RemoteWire.decode(RemoteQuery.self, from: RemoteWire.encode(item))
            try expect(item == roundTrip, "Versioned device command")
        }
        try expect((try? RemoteWire.decode(RemoteQuery.self,
                   from: Data(#"{"version":2,"body":{"library":{}}}"#.utf8))) == nil, "Reject unknown wire versions")
    }
}
