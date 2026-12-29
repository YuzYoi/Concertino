import Combine
import Foundation
import Network

/// One selected Mac, one TLS stream, and no replay across connections.
@MainActor final class RemoteClient: ObservableObject, RemoteDesignNotifications {
    @Published private(set) var peers: [RemotePeer] = []
    @Published private(set) var activeID: UUID?
    @Published private(set) var online = false
    @Published private(set) var code: String?
    @Published private(set) var issue: String?
    var onDesignChange: (@MainActor () -> Void)?

    private let store: RemoteStore
    private let loopback: Bool
    private var running = false
    private var offering = false
    private var storageBlocked = false
    private var epoch = UUID()
    private var removals: Set<UUID> = []
    private var storage: Task<Void, Never>?
    private var attempt: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var channel: RemoteChannel?
    private var relay: RemoteRelay?

    private struct Call: Sendable {
        let id: UUID
        let body: Data
        let completion: CheckedContinuation<Data, Error>
    }
    private var waiting: [Call] = []
    private var current: Call?
    private var exchange: Task<Void, Never>?
    private var incoming: Task<Data, Error>?
    private var expectingReply = false

    init(vault: any RemoteVault = DeviceKeychain()) {
        store = RemoteStore(vault, side: "Client")
        loopback = false
    }

    #if DEBUG || CONCERTINO_PORTABLE_TEST
    init(vault: any RemoteVault, loopback: Bool, restrictionDirectory: URL = RemoteStore.testDirectory) {
        store = RemoteStore(vault, side: "Client", directory: restrictionDirectory)
        self.loopback = loopback
    }
    #endif

    deinit {
        attempt?.cancel()
        timer?.cancel()
        exchange?.cancel()
        incoming?.cancel()
        current?.completion.resume(throwing: RemoteError.connection)
        for call in waiting { call.completion.resume(throwing: RemoteError.connection) }
        if let channel { Task { @MainActor in channel.close() } }
        if let relay { Task { @MainActor in relay.stop() } }
    }

    func start() {
        guard !running else { return }
        select(activeID, recover: true)
    }

    func pause() {
        running = false
        offering = false
        reset()
        if !storageBlocked { issue = nil }
    }

    func connect(_ id: UUID) {
        guard !removals.contains(id), !online || activeID != id else { return }
        select(id, remember: true)
    }

    func cancelOffer() {
        guard offering else { return }
        select(activeID)
    }

    func forget(_ id: UUID) {
        guard !storageBlocked else { return }
        removals.insert(id)
        do { try store.restrict(id, remove: true) }
        catch {
            storageFailure()
            withRoster(recover: true) { _, _ in }
            return
        }
        if activeID == id {
            reset()
            activeID = nil
            issue = nil
            offering = false
        }
        peers.removeAll { $0.id == id }
        // Explicit revocation must be durable even if the app pauses during this write.
        withRoster { _, _ in }
    }

    private func reset() {
        epoch = UUID()
        timer?.cancel()
        timer = nil
        attempt?.cancel()
        attempt = nil
        exchange?.cancel()
        exchange = nil
        incoming?.cancel()
        incoming = nil
        expectingReply = false
        onDesignChange = nil
        channel?.onClose = nil
        channel?.close()
        channel = nil
        relay?.stop()
        relay = nil
        current?.completion.resume(throwing: RemoteError.connection)
        current = nil
        for call in waiting { call.completion.resume(throwing: RemoteError.connection) }
        waiting.removeAll()
        online = false
        code = nil
    }

    // Serialize whole read-modify-write operations in invocation order. An old
    // pairing must finish its rollback before the next selection reads the vault.
    private func withRoster(_ token: UUID? = nil, recover: Bool = false,
                            _ apply: @escaping @MainActor (RemoteStore, [RemotePeer]) async throws -> Void) {
        let previous = storage
        let pending = removals
        storage = Task { [weak self, store, loopback] in
            await previous?.value
            if let token, self?.epoch != token { return }
            if !recover, self?.storageBlocked == true { return }
            do {
                let records = try await store.load()
                let kept = records.filter { !pending.contains($0.id) }
                if kept.count != records.count { try await store.save(kept) }
                self?.removals.subtract(pending)
                guard kept.count <= RemotePair.maximum, Set(kept.map(\.id)).count == kept.count else {
                    throw RemoteError.storage
                }
                for peer in kept {
                    try RemotePair.check(peer, loopback: loopback)
                    _ = try RemotePair.macName(peer.name)
                }
                if let token, self?.epoch != token { return }
                if recover { self?.storageBlocked = false }
                try await apply(store, kept)
            } catch {
                // Even a late failure from a previous selection invalidates access.
                self?.storageFailure()
            }
        }
    }

    private func storageFailure() {
        storageBlocked = true
        pause()
        peers = []
        issue = "Device storage is unavailable."
    }

    // Keep keys out of observable state. A fresh selection reloads the credential.
    private func display(_ records: [RemotePeer]) {
        peers = records.filter { !removals.contains($0.id) }.map {
            var summary = $0
            summary.secret = Data()
            return summary
        }
    }

    private func select(_ id: UUID?, remember: Bool = false, recover: Bool = false) {
        guard !storageBlocked || recover else { return }
        reset()
        running = true
        offering = false
        activeID = id
        issue = nil
        withRoster(epoch, recover: recover) { [weak self, epoch] store, records in
            var records = records.filter { self?.removals.contains($0.id) == false }
            guard let i = records.firstIndex(where: { id == nil || $0.id == id }) else {
                self?.display(records)
                self?.activeID = nil
                return
            }
            let peer = records[i]
            self?.activeID = peer.id
            if remember && i != 0 {
                records.insert(records.remove(at: i), at: 0)
                try await store.save(records)
            }
            guard self?.epoch == epoch else { return }
            self?.display(records)
            self?.dial(peer)
        }
    }

    func pair(_ scan: String, name: String) {
        guard !storageBlocked else { return }
        reset()
        running = true
        offering = true
        issue = nil
        do {
            let invite = try RemoteInvitation(scanned: scan, loopback: loopback)
            let name = try RemotePair.name(name)
            let deadline = ContinuousClock.now.advanced(by: .seconds(invite.expires.timeIntervalSinceNow))
            timer = Task { [weak self, epoch] in
                do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
                if self?.epoch == epoch { self?.reject("Pairing expired.") }
            }
            withRoster(epoch) { [weak self] _, records in
                self?.display(records)
                guard records.count < RemotePair.maximum else {
                    self?.reject("Remove an old device first.")
                    return
                }
                self?.bootstrap(invite, name: name, deadline: deadline, known: Set(records.map(\.id)))
            }
        } catch RemoteError.expired { reject("Pairing expired.") }
        catch { reject("Invalid pairing code.") }
    }

    private func reject(_ reason: String) {
        reset()
        issue = reason
    }

    private func bootstrap(_ invite: RemoteInvitation, name: String, deadline: ContinuousClock.Instant, known: Set<UUID>) {
        attempt = Task { [weak self, loopback, epoch] in
            let links = await Self.links(loopback)
            guard self?.epoch == epoch else { return }
            guard let link = links.first(where: { !$0.virtual && $0.includes(invite.address) }) else {
                self?.reject("Check the local network.")
                return
            }
            do {
                let endpoint = NWEndpoint.hostPort(host: .ipv4(invite.address), port: invite.port)
                let channel = try RemoteChannel(to: endpoint, key: invite.key, link: link)
                self?.channel = channel
                let digits = try await channel.open()
                guard .now < deadline, invite.expires > Date() else { throw RemoteError.expired }
                try await channel.send(Data(name.utf8))
                guard self?.epoch == epoch else { return }
                self?.code = digits
                let data = try await channel.read(timeout: min(90, invite.expires.timeIntervalSinceNow))
                guard data.count <= 4096 else { throw RemoteError.invalid }
                let peer = try JSONDecoder().decode(RemotePeer.self, from: data)
                try RemotePair.check(peer, loopback: loopback)
                _ = try RemotePair.macName(peer.name)
                guard !known.contains(peer.id), IPv4Address(peer.host) == invite.address,
                      .now < deadline, invite.expires > Date() else { throw RemoteError.invalid }
                try await channel.send(Data([1]))
                guard try await channel.read(timeout: min(90, invite.expires.timeIntervalSinceNow)) == Data([2]),
                      self?.epoch == epoch else { throw RemoteError.connection }
                channel.close()
                self?.channel = nil
                self?.commit(peer, expiry: invite.expires, deadline: deadline)
            } catch {
                guard self?.epoch == epoch else { return }
                self?.reject(.now >= deadline || invite.expires <= Date() ? "Pairing expired." : "Pairing failed.")
            }
        }
    }

    private func commit(_ peer: RemotePeer, expiry: Date, deadline: ContinuousClock.Instant) {
        withRoster(epoch) { [weak self, epoch] store, records in
            guard .now < deadline, expiry > Date() else { self?.reject("Pairing expired."); return }
            guard records.count < RemotePair.maximum, !records.contains(where: { $0.id == peer.id }),
                  self?.removals.contains(peer.id) == false else { self?.reject("Pairing failed."); return }
            let updated = [peer] + records
            do { try await store.save(updated) }
            catch {
                // A failed read-back can follow a successful keychain mutation.
                self?.removals.insert(peer.id)
                try store.restrict(peer.id, remove: true)
                throw error
            }
            guard let self, self.epoch == epoch, .now < deadline, expiry > Date(),
                  !self.removals.contains(peer.id) else {
                self?.removals.insert(peer.id)
                try store.restrict(peer.id, remove: true)
                try await store.save(records)
                self?.removals.remove(peer.id)
                if self?.epoch == epoch { self?.reject("Pairing expired.") }
                return
            }
            self.reset()
            self.offering = false
            self.activeID = peer.id
            self.display(updated)
            self.dial(peer)
        }
    }

    private static func links(_ loopback: Bool) async -> [RemoteLink] {
        #if DEBUG || CONCERTINO_PORTABLE_TEST
        if loopback { return [.loopback] }
        #endif
        return await Task.detached(priority: .utility) { RemoteLink.available() }.value
    }

    // Cancellation ends the wait even if a relay no longer has a callback to deliver.
    private static func relayPort(_ relay: RemoteRelay) async -> NWEndpoint.Port? {
        let (ports, sink) = AsyncStream<UInt16>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            sink.finish()
        }
        defer { timeout.cancel(); sink.finish() }
        relay.connect { value in
            if let value, value >= 1024 { sink.yield(value) }
            sink.finish()
        }
        for await port in ports { return NWEndpoint.Port(rawValue: port) }
        return nil
    }

    // Resolve a device-specific local service only after the remembered IP fails.
    // Only a configured WSS bridge or a private virtual interface can be a fallback.
    private func dial(_ peer: RemotePeer, retry: Int = 0) {
        issue = retry == 0 ? "Connecting to Mac…" : "Check the local network."
        attempt = Task { [weak self, loopback, epoch] in
            if retry > 0 {
                do { try await Task.sleep(for: .seconds(1 << min(5, retry - 1))) } catch { return }
            }
            let links = await Self.links(loopback)
            guard self?.epoch == epoch, let port = NWEndpoint.Port(rawValue: peer.port),
                  let ip = IPv4Address(peer.host) else { return }
            let local = links.filter { !$0.virtual }
            var routes: [(NWEndpoint, RemoteLink)] = []
            for link in local where link.includes(ip) {
                routes.append((.hostPort(host: .ipv4(ip), port: port), link))
            }
            if !loopback {
                let service = NWEndpoint.service(name: RemotePair.service(peer.id), type: "_concertino._tcp",
                                                 domain: "local.", interface: nil)
                for link in local.prefix(2) { routes.append((service, link)) }
            }
            for stage in 0...1 {
                if stage == 1 {
                    guard !loopback, let alternate = peer.alternate, self?.epoch == epoch else { break }
                    if RemoteRelay.valid(alternate) {
                        let bridge = RemoteRelay(peer: peer)
                        self?.relay = bridge
                        guard let localPort = await Self.relayPort(bridge) else { break }
                        routes = [(.hostPort(host: .ipv4(.loopback), port: localPort), .loopback)]
                    } else {
                        guard RemoteLink.validAlternate(alternate), let address = IPv4Address(alternate) else { break }
                        routes = links.filter { $0.virtual && $0.includes(address) }.map {
                            (.hostPort(host: .ipv4(address), port: port), $0)
                        }
                    }
                }
                for (endpoint, link) in routes {
                    guard self?.epoch == epoch else { return }
                    do {
                        let channel = try RemoteChannel(to: endpoint, key: peer.secret, link: link)
                        self?.channel = channel
                        channel.onClose = { [weak self, weak channel] in
                            guard let self, let channel, self.channel === channel else { return }
                            if self.online {
                                self.reset()
                                self.dial(peer, retry: 1)
                            } else {
                                self.channel = nil
                            }
                        }
                        _ = try await channel.open()
                        guard try await channel.read(timeout: 8) == Data([3]), self?.channel === channel else {
                            throw RemoteError.connection
                        }
                        self?.attempt = nil
                        self?.issue = nil
                        self?.online = true
                        self?.pump()
                        return
                    } catch {
                        guard self?.epoch == epoch else { return }
                        self?.channel?.close()
                        self?.channel = nil
                    }
                }
            }
            if self?.epoch == epoch {
                self?.relay?.stop()
                self?.relay = nil
                self?.dial(peer, retry: min(6, retry + 1))
            }
        }
    }

    func request(_ payload: Data) async throws -> Data {
        guard payload.count <= RemoteChannel.limit else { throw RemoteError.tooLarge }
        guard online, channel != nil else { throw RemoteError.connection }
        guard waiting.count < 8 else { throw RemoteError.busy }
        try Task.checkCancellation()
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiting.append(Call(id: id, body: payload, completion: continuation))
                pump()
            }
        } onCancel: { [weak self] in
            Task { @MainActor in self?.cancel(id) }
        }
    }

    private func cancel(_ id: UUID) {
        if current?.id == id {
            // Drain a possibly submitted request before using the stream again.
            current?.completion.resume(throwing: CancellationError())
            current = nil
        } else if let index = waiting.firstIndex(where: { $0.id == id }) {
            waiting.remove(at: index).completion.resume(throwing: CancellationError())
        }
    }

    private func pump(heartbeat: Bool = false) {
        guard online, let channel, exchange == nil else { return }
        timer?.cancel()
        timer = nil
        // Watch for a revocation or FIN while idle, before the next heartbeat.
        // A one-shot design notice is never a response to the pending call.
        // Reject all other unsolicited frames, including duplicate notices.
        if incoming == nil {
            incoming = Task { [weak self] in
                while self?.channel === channel {
                    let bytes = try await channel.read(timeout: 65)
                    guard let self, self.channel === channel else { break }
                    if bytes == RemoteWire.designChanged, let notify = self.onDesignChange {
                        self.onDesignChange = nil
                        notify()
                        continue
                    }
                    guard self.expectingReply else { break }
                    return bytes
                }
                channel.close()
                throw RemoteError.connection
            }
        }
        guard let incoming else { return }
        if waiting.isEmpty && !heartbeat {
            timer = Task { [weak self, weak channel] in
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
                if let channel, self?.channel === channel { self?.pump(heartbeat: true) }
            }
            return
        }
        current = waiting.isEmpty ? nil : waiting.removeFirst()
        exchange = Task { [weak self, current] in
            guard self?.channel === channel else { return }
            do {
                if let current {
                    if self?.current?.id == current.id {
                        try await channel.send(Data([1]))
                        guard self?.channel === channel, self?.current?.id == current.id else {
                            return channel.close()
                        }
                        self?.expectingReply = true
                        try await channel.send(current.body)
                    } else {
                        self?.exchange = nil
                        self?.pump()
                        return
                    }
                } else {
                    self?.expectingReply = true
                    try await channel.send(Data())
                }
                guard self?.channel === channel else { return }
                let deadline = Task {
                    do { try await Task.sleep(for: .seconds(current == nil ? 10 : 45)) } catch { return }
                    channel.close()
                }
                defer { deadline.cancel() }
                let reply = try await incoming.value
                guard self?.channel === channel else { return }
                guard current != nil || reply.isEmpty else { throw RemoteError.connection }
                self?.expectingReply = false
                self?.incoming = nil
                self?.current?.completion.resume(returning: reply)
                self?.current = nil
                self?.exchange = nil
                self?.pump()
            } catch {
                channel.close()
            }
        }
    }
}
