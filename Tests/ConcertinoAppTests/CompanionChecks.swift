import Foundation
import os
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

#if DEBUG || CONCERTINO_PORTABLE_TEST
@MainActor enum CompanionChecks {
    /// Separate durable-in-test stores for the two endpoints. No production storage is opened.
    private struct MemoryVault: RemoteVault {
        private let state = OSAllocatedUnfairLock(initialState: (loaded: false, blocked: false, rejectWrites: false, peers: [RemotePeer]()))
        var loaded: Bool { state.withLock { $0.loaded } }
        var peers: [RemotePeer] { state.withLock { $0.peers } }
        func block(_ blocked: Bool) { state.withLock { $0.blocked = blocked } }
        func rejectWrites(_ reject: Bool) { state.withLock { $0.rejectWrites = reject } }
        func load() throws -> [RemotePeer] {
            try state.withLock { record in
                guard !Thread.isMainThread, !record.blocked else { throw RemoteError.storage }
                record.loaded = true
                return record.peers
            }
        }
        func save(_ peers: [RemotePeer]) throws {
            try state.withLock {
                guard !Thread.isMainThread, !$0.blocked, !$0.rejectWrites else { throw RemoteError.storage }
                $0.peers = peers
            }
        }
    }

    /// Fake application that uses the Mac's current permission on every write.
    @MainActor private final class Recorder {
        let write = Data([1]), denied = Data([0])
        var requests = 0
        var writes = 0
        var holdReceipt = false
        var revoked: [UUID] = []

        func attach(to host: RemoteHost) {
            host.onRevoked = { self.revoked.append($0) }
            host.onRequest = { [weak host] id, data in
                self.requests += 1
                guard let peer = host?.peers.first(where: { $0.id == id }) else { return self.denied }
                guard data == self.write else { return data }
                guard peer.canSend else { return self.denied }
                self.writes += 1
                while self.holdReceipt && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
                return data
            }
        }
    }

    static func run() async throws {
        try expect(try RemotePair.macName(String(repeating: "音", count: 32)).count == 32, "Mac name boundary")
        for name in [" ", "A\nB", String(repeating: "音", count: 33)] {
            try expect((try? RemotePair.macName(name)) == nil, "Reject invalid device names")
        }
        try expect(RemotePair.alternate("100.68.2.1") && RemotePair.alternate("wss://relay.invalid/relay"),
                   "Explicit private tunnel and WSS relay")
        for address in ["8.8.8.8", "127.0.0.1", "ws://relay.invalid", "wss://me@relay.invalid",
                        "wss://relay.invalid?data", "wss://relay.invalid/relay#fragment"] {
            try expect(!RemotePair.alternate(address), "Reject untrusted or ambiguous destinations")
        }
        let desktop = MemoryVault(), mobile = MemoryVault()
        let app = Recorder()
        let host = RemoteHost(vault: desktop, loopback: true)
        let phone = RemoteClient(vault: mobile, loopback: true)
        defer { app.holdReceipt = false; phone.pause(); host.stop() }
        app.attach(to: host)
        host.start()
        phone.start()
        try await wait("Load two empty test stores") { desktop.loaded && mobile.loaded }
        try expect(host.peers.isEmpty && host.online.isEmpty && host.invitation == nil && !phone.online,
                   "Starting without a pairing grants no access")
        let id = try await pair(host, phone, desktop, mobile, app)
        try expect(host.code == nil && host.pendingName == nil && phone.code == nil, "Clear verification state")
        try expect(try await phone.request(Data()).isEmpty && app.requests == 1, "Empty payload is not a heartbeat")
        let readable = Data("組曲 ♪\n明日のリハーサル".utf8)
        try expect(try await phone.request(readable) == readable, "Read over an authenticated session")
        try expect(try await phone.request(app.write) == app.denied && app.writes == 0, "Read-only pairing")
        let full = Data(String(repeating: "🎵", count: 131_072).utf8)
        try expect(try await phone.request(full) == full, "Exactly 512 KiB must round-trip intact")
        let count = app.requests
        try expect((try? await phone.request(full + Data([0]))) == nil && app.requests == count,
                   "Reject a single excess byte before invoking the application")
        host.allow(id, canSend: true)
        try await wait("Persist the new permission") {
            host.peers.first?.canSend == true && desktop.peers.first?.canSend == true && phone.online
        }
        try expect(try await phone.request(app.write) == app.write && app.writes == 1, "Allow one explicit write")

        // The application has acted but the phone has no receipt when the link goes away.
        app.holdReceipt = true
        let pending = Task { try? await phone.request(app.write) }
        defer { pending.cancel() }
        try await wait("Dispatch a write before disconnecting") { app.writes == 2 }
        phone.pause()
        try expect(await pending.value == nil, "A lost receipt must not report success")
        try await wait("Release the old connection") { !phone.online && host.online.isEmpty }
        app.holdReceipt = false
        phone.connect(id)
        try await wait("Reconnect without a new invitation") { phone.online && host.online.contains(id) }
        try expect(try await phone.request(readable) == readable && app.writes == 2,
                   "Reconnection must never replay an interrupted write")
        phone.pause()
        host.stop()
        try await restoreAndRevoke(id, desktop, mobile, app)
        try await storageAndIsolation()
        try await coldRestrictions()
    }

    private static func invitation(_ host: RemoteHost) async throws -> String {
        host.offer(name: "Test Mac", alternate: nil)
        try await wait("Offer pairing on loopback only") { host.invitation != nil }
        guard let code = host.invitation else { throw AppCheckFailure("Missing pairing invitation") }
        _ = try RemoteInvitation(scanned: code, loopback: true)
        try expect(code.contains("|127.0.0.1|"), "Test invitations must be confined to loopback")
        return code
    }

    private static func compare(_ host: RemoteHost, _ phone: RemoteClient, _ code: String) async throws {
        phone.pair(code, name: "Test iPhone")
        try await wait("Compare six digits on the active encrypted link") {
            guard let digits = host.code else { return false }
            return digits == phone.code && digits.count == 6 && digits.allSatisfy(\.isNumber) &&
                host.pendingName == "Test iPhone"
        }
    }

    private static func pair(_ host: RemoteHost, _ phone: RemoteClient, _ desktop: MemoryVault,
                             _ mobile: MemoryVault, _ app: Recorder) async throws -> UUID {
        let sample = try await invitation(host)
        var fields = sample.components(separatedBy: "|")
        guard fields.count == 5 else { throw AppCheckFailure("Unexpected pairing format") }
        var expired = fields
        expired[3] = "1"
        for value in [expired.joined(separator: "|"), sample + "|extra", "https://example.invalid"] {
            try expect((try? RemoteInvitation(scanned: value, loopback: true)) == nil,
                       "Reject expired or malformed invitations")
        }
        fields[4] = Data(repeating: 8, count: 32).base64EncodedString()
        phone.pair(fields.joined(separator: "|"), name: "Unknown phone")
        try await wait("An unrelated pairing secret must fail authentication") { phone.issue != nil }
        try expect(host.code == nil && phone.code == nil && desktop.peers.isEmpty && mobile.peers.isEmpty,
                   "Failed authentication cannot establish trust")
        phone.cancelOffer()
        host.cancelOffer()

        let first = try await invitation(host)
        host.approve(canSend: true)
        try await compare(host, phone, first)
        try expect((try? await phone.request(app.write)) == nil && app.requests == 0 &&
                   desktop.peers.isEmpty && mobile.peers.isEmpty && !phone.online,
                   "Approval before pairing has no effect and verification grants no access")
        host.cancelOffer()
        host.approve(canSend: true)
        try await wait("Cancelling during verification clears both codes") {
            host.code == nil && phone.code == nil && host.invitation == nil
        }
        try expect(desktop.peers.isEmpty && mobile.peers.isEmpty, "A cancelled device cannot be remembered")
        phone.cancelOffer()

        let next = try await invitation(host)
        try expect(next.split(separator: "|").last != first.split(separator: "|").last,
                   "Every offer has a fresh bootstrap secret")
        try await compare(host, phone, next)
        host.approve(canSend: false)
        try await wait("Both endpoints save a single approved identity and connect") {
            host.peers.count == 1 && phone.peers.count == 1 && host.online.count == 1 && phone.online &&
                desktop.peers.count == 1 && mobile.peers.count == 1
        }
        guard let peer = desktop.peers.first, let saved = mobile.peers.first else {
            throw AppCheckFailure("Approved identity missing")
        }
        try expect(peer.id == saved.id && phone.activeID == peer.id && host.online.contains(peer.id) &&
                   peer.secret == saved.secret && peer.secret.count == 32 && !peer.canSend &&
                   !next.contains(peer.secret.base64EncodedString()) && host.invitation == nil,
                   "The persistent identity is distinct from the one-time invitation")
        return peer.id
    }

    private static func restoreAndRevoke(_ id: UUID, _ desktop: MemoryVault, _ mobile: MemoryVault,
                                         _ app: Recorder) async throws {
        let host = RemoteHost(vault: desktop, loopback: true)
        let phone = RemoteClient(vault: mobile, loopback: true)
        defer { phone.pause(); host.stop() }
        app.attach(to: host)
        host.start()
        try await wait("Restore the paired Mac service") { host.peers.first?.id == id }
        phone.start()
        try await wait("Automatically reconnect on cold start") {
            phone.activeID == id && phone.online && host.online.contains(id)
        }
        try expect(try await phone.request(app.write) == app.write && app.writes == 3,
                   "Restore the saved permission without replaying requests")
        host.allow(id, canSend: false)
        try await wait("Remove write access on the existing session") {
            host.peers.first?.canSend == false && desktop.peers.first?.canSend == false
        }
        try expect(try await phone.request(app.write) == app.denied && app.writes == 3,
                   "The Mac rechecks the current grant")
        host.revoke(id)
        try await wait("Revocation removes trust and ends the service") {
            host.peers.isEmpty && desktop.peers.isEmpty && host.online.isEmpty && app.revoked == [id] && !phone.online
        }
        let previous = app.requests
        try expect((try? await phone.request(app.write)) == nil && app.requests == previous && app.writes == 3,
                   "A revoked phone cannot invoke the application")
        phone.forget(id)
        try await wait("Forget the remaining local identity") {
            mobile.peers.isEmpty && phone.peers.isEmpty && phone.activeID == nil
        }
    }

    private static func storageAndIsolation() async throws {
        let desktop = MemoryVault(), mobile = MemoryVault()
        let host = RemoteHost(vault: desktop, loopback: true)
        let a = RemoteClient(vault: mobile, loopback: true)
        let b = RemoteClient(vault: MemoryVault(), loopback: true)
        defer { a.pause(); b.pause(); host.stop() }
        host.onRequest = { id, _ in Data(id.uuidString.utf8) }
        desktop.block(true)
        host.offer(name: "Test Mac", alternate: nil)
        try await wait("A failed read cannot start pairing") { host.issue != nil && host.invitation == nil }
        desktop.block(false)
        for phone in [a, b] {
            let code = try await invitation(host)
            try await compare(host, phone, code)
            host.approve(canSend: false)
            try await wait("Pair a second device independently") { phone.online }
        }
        guard let first = a.activeID, let second = b.activeID else { throw AppCheckFailure("Missing device") }
        try expect(host.online == [first, second] && first != second &&
                   Set(desktop.peers.map(\.port)).count == 2 && Set(desktop.peers.map(\.secret)).count == 2,
                   "Each phone has its own listener, key and authorization")
        host.revoke(second)
        try await wait("Remove only the selected device") { host.online == [first] && !b.online && desktop.peers.count == 1 }
        try expect(try await a.request(Data()) == Data(first.uuidString.utf8), "Unaffected phone stays connected")
        desktop.block(true)
        host.allow(first, canSend: true)
        try await wait("A failed write must suspend all access") { host.issue != nil && host.online.isEmpty }
        try expect((try? await a.request(Data())) == nil, "A blocked credential cannot be used")
        desktop.block(false)
        host.start()
        a.connect(first)
        try await wait("Recover without reapplying a failed escalation") {
            host.peers.first?.canSend == false && a.online
        }
        desktop.block(true)
        host.revoke(first)
        try await wait("Failed revocation is reported and access stays closed") { host.issue != nil && host.online.isEmpty }
        desktop.block(false)
        host.start()
        try await wait("Retry a revocation before accepting connections") { desktop.peers.isEmpty && host.peers.isEmpty }
    }

    private static func coldRestrictions() async throws {
        let desktop = MemoryVault(), mobile = MemoryVault()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        func newHost() -> RemoteHost { RemoteHost(vault: desktop, loopback: true, restrictionDirectory: folder) }
        func newPhone() -> RemoteClient { RemoteClient(vault: mobile, loopback: true, restrictionDirectory: folder) }
        func pending(_ side: String) throws -> [URL] {
            try FileManager.default.contentsOfDirectory(at: folder.appendingPathComponent(side),
                                                        includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "pending" }
        }
        var host = newHost(), phone = newPhone()
        defer { phone.pause(); host.stop(); try? FileManager.default.removeItem(at: folder) }
        let invite = try await invitation(host)
        try await compare(host, phone, invite)
        host.approve(canSend: true)
        try await wait("A saved writable pairing") { phone.online && host.peers.first?.canSend == true }
        guard let id = phone.activeID else { throw AppCheckFailure("Missing device") }
        desktop.rejectWrites(true)
        host.allow(id, canSend: false)
        try await wait("Fail a downgrade despite readable credentials") { host.issue != nil && host.online.isEmpty }
        try expect(desktop.peers.first?.canSend == true, "The old grant is still in the fake vault")
        let marker = try pending("Host")
        try expect(marker.count == 1 && !marker[0].lastPathComponent.contains(id.uuidString),
                   "No device identifier in the restriction file name")
        let bytes = try Data(contentsOf: marker[0])
        try expect(bytes.count == 32 && bytes != desktop.peers.first?.secret, "Store only an opaque restriction tag")
        host = newHost()
        host.start()
        try await wait("A fresh service must resolve outstanding restrictions") { host.issue != nil || !host.peers.isEmpty }
        try expect(host.peers.isEmpty && host.online.isEmpty, "A cold start cannot restore a failed downgrade")
        desktop.rejectWrites(false)
        host = newHost()
        host.start()
        try await wait("Repair the downgrade before accepting connections") {
            host.peers.first?.canSend == false && desktop.peers.first?.canSend == false
        }
        try expect(try pending("Host").isEmpty, "Clear a restriction only after verified repair")
        host.allow(id, canSend: true)
        host.allow(id, canSend: false)
        try await wait("A superseded grant cannot consume a restriction") {
            (try? pending("Host").isEmpty) == true && host.peers.first?.canSend == false && desktop.peers.first?.canSend == false
        }
        desktop.rejectWrites(true)
        host.revoke(id)
        try await wait("Fail to persist a revocation") { host.issue != nil }
        try expect(desktop.peers.count == 1, "The revoked device is still in the fake vault")
        desktop.rejectWrites(false)
        host = newHost()
        host.start()
        try await wait("Cold start removes stale credentials") { desktop.peers.isEmpty && host.peers.isEmpty }

        mobile.rejectWrites(true)
        phone.forget(id)
        phone.pause()
        phone = newPhone()
        phone.start()
        try await wait("Forget survives immediate teardown and blocks cold start") {
            phone.issue == "Device storage is unavailable." && !phone.online && phone.peers.isEmpty
        }
        try expect(mobile.peers.count == 1, "The forgotten Mac is still in the fake vault")
        mobile.rejectWrites(false)
        phone = newPhone()
        phone.start()
        try await wait("A fresh phone cannot reconnect to a forgotten Mac") {
            mobile.peers.isEmpty && phone.activeID == nil && phone.peers.isEmpty && !phone.online
        }
        let next = try await invitation(host)
        try await compare(host, phone, next)
        host.approve(canSend: false)
        try await wait("Explicit pairing with a fresh identity after recovery") {
            phone.online && phone.activeID != id && host.peers.first?.canSend == false
        }
        try expect(try pending("Host").isEmpty && pending("Client").isEmpty, "No stale restrictions after repair")
    }

    private static func wait(_ description: String, until ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !ready() {
            guard ContinuousClock.now < deadline else { throw AppCheckFailure(description) }
            try await Task.sleep(for: .milliseconds(15))
        }
    }
}
#endif
