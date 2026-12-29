import Combine
import CryptoKit
import Darwin
import Foundation
import Network
import Security

enum RemoteError: Error {
    case connection, invalid, expired, unavailable, storage, busy, tooLarge
}

/// Keep the synchronous vault off the main actor. All its operations use one
/// queue, including when a service is torn down and immediately recreated.
final class RemoteStore: Sendable {
    private static let queue = DispatchQueue(label: "concertino.remote.vault", qos: .userInitiated)
    private let vault: any RemoteVault
    private let directory: URL
    @MainActor private var issued: Set<String> = []

    #if DEBUG || CONCERTINO_PORTABLE_TEST
    static let testDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    #endif

    init(_ vault: any RemoteVault, side: String, directory: URL? = nil) {
        self.vault = vault
        var root = directory
        #if DEBUG || CONCERTINO_PORTABLE_TEST
        if root == nil, !(vault is DeviceKeychain) { root = Self.testDirectory }
        #endif
        let storage = root ?? URL.applicationSupportDirectory
            .appendingPathComponent("io.github.idealstarry.concertino/Remote/Restrictions")
        self.directory = storage.appendingPathComponent(side, isDirectory: true)
    }

    // Only a one-way tag of the random pairing UUID and the restrictive action
    // leaves Keychain. No name, address, key, request or reusable grant is stored.
    private func tag(_ id: UUID, remove: Bool) -> Data {
        Data(SHA256.hash(data: Data(((remove ? "remove/" : "read/") + id.uuidString).utf8)))
    }

    // Record the intent before queuing any vault operation. A fresh file per
    // gesture prevents an older completion from deleting a newer restriction.
    @MainActor func restrict(_ id: UUID, remove: Bool) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let file = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension("pending")
        try tag(id, remove: remove).write(to: file, options: .atomic)
        issued.insert(file.lastPathComponent)
    }

    private func restrictions() throws -> [URL: Data] {
        let files: [URL]
        do { files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) }
        catch CocoaError.fileReadNoSuchFile { return [:] }
        var pending: [URL: Data] = [:]
        for file in files where file.pathExtension == "pending" {
            let data = try Data(contentsOf: file)
            guard data.count == SHA256.byteCount else { throw RemoteError.storage }
            pending[file] = data
        }
        return pending
    }

    // A cold launch must repair and verify the keychain before publishing even
    // one peer. A failed write/read-back leaves the intent for the next launch.
    private func reconcile(_ proposed: [RemotePeer]? = nil, acknowledging: Set<String>) throws -> [RemotePeer] {
        let pending = try restrictions()
        let records = try proposed ?? vault.load()
        if pending.isEmpty {
            if let proposed { try vault.save(proposed) }
            return records
        }
        let tags = Set(pending.values)
        let safe = records.compactMap { peer -> RemotePeer? in
            guard !tags.contains(tag(peer.id, remove: true)) else { return nil }
            var peer = peer
            if tags.contains(tag(peer.id, remove: false)) { peer.canSend = false }
            return peer
        }
        // Do not let a superseded save consume a newer intent.
        if let proposed, proposed != safe { throw RemoteError.storage }
        if proposed != nil || safe != records { try vault.save(safe) }
        guard try vault.load() == safe else { throw RemoteError.storage }
        // A queued write may see a later, identical downgrade. Only consume
        // markers already present when that write was requested. A cold read
        // also repairs markers left by a previous process.
        for file in pending.keys where proposed == nil || acknowledging.contains(file.lastPathComponent) {
            try FileManager.default.removeItem(at: file)
        }
        return safe
    }

    @MainActor func load() async throws -> [RemotePeer] {
        let batch = issued
        let records: [RemotePeer] = try await withCheckedThrowingContinuation { continuation in
            Self.queue.async { [self] in
                do { continuation.resume(returning: try reconcile(acknowledging: batch)) }
                catch { continuation.resume(throwing: RemoteError.storage) }
            }
        }
        issued.subtract(batch)
        return records
    }

    @MainActor func enqueue(_ peers: [RemotePeer], completion: @MainActor @Sendable @escaping (Bool) -> Void) {
        let batch = issued
        Self.queue.async { [self] in
            let saved = (try? reconcile(peers, acknowledging: batch)) != nil
            DispatchQueue.main.async { [self] in
                if saved { issued.subtract(batch) }
                completion(saved)
            }
        }
    }

    @MainActor func save(_ peers: [RemotePeer]) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            enqueue(peers) { saved in
                if saved { continuation.resume() }
                else { continuation.resume(throwing: RemoteError.storage) }
            }
        }
    }
}

enum RemotePair {
    static let maximum = 16

    static func name(_ text: String) throws -> String {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...512).contains(name.utf8.count), !name.unicodeScalars.contains(where: {
            CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) ||
            (0x202A...0x202E).contains($0.value) || (0x2066...0x2069).contains($0.value)
        }) else { throw RemoteError.invalid }
        return name
    }

    static func macName(_ text: String) throws -> String {
        let name = try name(text)
        guard name.count <= 32 else { throw RemoteError.invalid }
        return name
    }

    static func alternate(_ text: String) -> Bool {
        text.utf8.count <= 512 && (RemoteLink.validAlternate(text) || RemoteRelay.valid(text))
    }

    static func service(_ id: UUID) -> String { id.uuidString.lowercased() }

    static func check(_ peer: RemotePeer, loopback: Bool) throws {
        guard peer.secret.count == 32, peer.port >= 1024, try name(peer.name) == peer.name,
              let ip = IPv4Address(peer.host), peer.host == ip.rawValue.map(String.init).joined(separator: "."),
              loopback ? ip == .loopback : RemoteLink.isPrivate(ip),
              peer.alternate.map(alternate) ?? true,
              peer.created.timeIntervalSince1970.isFinite, peer.created.timeIntervalSince1970 > 0 else {
            throw RemoteError.invalid
        }
    }

    static func secret() throws -> Data {
        var key = Data(count: 32)
        let result = key.withUnsafeMutableBytes { bytes in
            SecRandomCopyBytes(kSecRandomDefault, bytes.count, bytes.baseAddress!)
        }
        guard result == errSecSuccess else { throw RemoteError.unavailable }
        return key
    }
}

/// Short-lived, single-use bootstrap. Persistent keys never enter a QR code.
struct RemoteInvitation {
    static let lifetime: TimeInterval = 90
    let address: IPv4Address
    let port: NWEndpoint.Port
    let expires: Date
    let key: Data

    var encoded: String {
        let ip = address.rawValue.map(String.init).joined(separator: ".")
        return "ConcertinoRemote/1|\(ip)|\(port.rawValue)|\(Int64(expires.timeIntervalSince1970))|\(key.base64EncodedString())"
    }

    init(address: IPv4Address, port: NWEndpoint.Port, expires: Date, key: Data) {
        self.address = address
        self.port = port
        self.expires = expires
        self.key = key
    }

    init(scanned: String, loopback: Bool) throws {
        guard scanned.utf8.count <= 100 else { throw RemoteError.invalid }
        let parts = scanned.split(separator: "|", omittingEmptySubsequences: false)
        guard parts.count == 5, parts[0] == "ConcertinoRemote/1",
              let ip = IPv4Address(String(parts[1])),
              loopback ? ip == .loopback : RemoteLink.isPrivate(ip),
              let number = UInt16(parts[2]), number >= 1024,
              let port = NWEndpoint.Port(rawValue: number),
              let seconds = Int64(parts[3]), seconds > 0, seconds < 10_000_000_000,
              let key = Data(base64Encoded: String(parts[4])), key.count == 32 else {
            throw RemoteError.invalid
        }
        let expires = Date(timeIntervalSince1970: Double(seconds))
        let remaining = expires.timeIntervalSinceNow
        guard remaining > 0, remaining <= Self.lifetime + 5 else { throw RemoteError.expired }
        self.init(address: ip, port: port, expires: expires, key: key)
        guard encoded == scanned else { throw RemoteError.invalid }
    }
}


/// Candidate routes only. Bind the selected link, connect to a checked numeric address
/// and authenticate the peer independently of its IP or DNS name.
struct RemoteLink: Sendable, Equatable {
    let local: IPv4Address
    let mask: IPv4Address
    let virtual: Bool

    static var loopback: Self { Self(local: .loopback, mask: .loopback, virtual: false) }
    var host: String { Self.literal(local) }

    static func isPrivate(_ address: IPv4Address) -> Bool {
        let bytes = address.rawValue
        return bytes[0] == 10 || (bytes[0] == 172 && (16...31).contains(bytes[1])) ||
            (bytes[0] == 192 && bytes[1] == 168)
    }

    private static func eligible(_ address: IPv4Address) -> Bool {
        let bytes = address.rawValue
        return isPrivate(address) || (bytes[0] == 100 && (64...127).contains(bytes[1]))
    }

    private static func number(_ address: IPv4Address) -> UInt32 {
        address.rawValue.reduce(0) { $0 << 8 | UInt32($1) }
    }

    private var validLAN: Bool {
        guard Self.isPrivate(local) else { return false }
        let bits = Self.number(mask)
        let prefix = bits.nonzeroBitCount
        let minimum = local.rawValue[0] == 10 ? 8 : (local.rawValue[0] == 172 ? 12 : 16)
        guard (minimum...30).contains(prefix), (~bits).leadingZeroBitCount == prefix else { return false }
        let hostPart = Self.number(local) & ~bits
        return hostPart != 0 && hostPart != ~bits
    }

    var canBind: Bool {
        if local == .loopback { return !virtual }
        return virtual ? Self.eligible(local) : validLAN
    }

    func includes(_ remote: IPv4Address) -> Bool {
        if local == .loopback { return remote == .loopback }
        guard local.rawValue != remote.rawValue else { return false }
        if virtual { return Self.eligible(local) && Self.eligible(remote) }
        guard validLAN, Self.isPrivate(remote) else { return false }
        let address = Self.number(remote), bits = Self.number(mask)
        let hostPart = address & ~bits
        return address & bits == Self.number(local) & bits && hostPart != 0 && hostPart != ~bits
    }

    private static func address(_ pointer: UnsafeMutablePointer<sockaddr>?, mask: Bool = false) -> IPv4Address? {
        guard let pointer, pointer.pointee.sa_family == AF_INET,
              let offset = MemoryLayout<sockaddr_in>.offset(of: \.sin_addr) else { return nil }
        // BSD masks may omit trailing zeros. Never read beyond the supplied address.
        let count = min(4, Int(pointer.pointee.sa_len) - offset)
        guard count == 4 || (mask && count > 0) else { return nil }
        var bytes = Data(bytes: UnsafeRawPointer(pointer).advanced(by: offset), count: count)
        bytes.count = 4
        return IPv4Address(bytes)
    }

    static func available() -> [Self] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(first) }
        var lan = [Self](), tunnels = [Self]()
        let required = UInt32(IFF_UP | IFF_RUNNING)
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let item = entry.pointee
            guard item.ifa_flags & required == required, item.ifa_flags & UInt32(IFF_LOOPBACK) == 0,
                  let ip = address(item.ifa_addr), eligible(ip) else { continue }
            let name = String(cString: item.ifa_name)
            let mask = address(item.ifa_netmask, mask: true)
            if name.hasPrefix("en"), item.ifa_flags & UInt32(IFF_BROADCAST) != 0, let mask {
                let link = Self(local: ip, mask: mask, virtual: false)
                if link.validLAN, !lan.contains(link) { lan.append(link) }
            } else if ["utun", "tun", "tap", "wg", "ppp"].contains(where: name.hasPrefix) {
                let link = Self(local: ip, mask: mask ?? .broadcast, virtual: true)
                if !tunnels.contains(link) { tunnels.append(link) }
            }
        }
        return lan + tunnels
    }

    private static func literal(_ address: IPv4Address) -> String {
        address.rawValue.map(String.init).joined(separator: ".")
    }

    static func validAlternate(_ text: String) -> Bool {
        guard text.utf8.count <= 15, let ip = IPv4Address(text), literal(ip) == text else { return false }
        return eligible(ip)
    }
}

#if os(macOS)
/// The application rechecks canSend on the current Mac roster before each write.
/// This layer only frames opaque request and response bytes.
@MainActor final class RemoteHost: ObservableObject {
    @Published private(set) var peers: [RemotePeer] = []
    @Published private(set) var online: Set<UUID> = []
    @Published private(set) var invitation: String?
    @Published private(set) var pendingName: String?
    @Published private(set) var code: String?
    @Published private(set) var issue: String?
    var onRequest: (@MainActor (UUID, Data) async -> Data)?
    var onRevoked: (@MainActor (UUID) -> Void)?

    private let store: RemoteStore
    private let loopback: Bool
    private var started = false
    private var loaded = false
    private var epoch = UUID()
    private var desired = [RemotePeer]()
    private var revision = UUID()
    private var offerState: Offer?
    private var refreshTask: Task<Void, Never>?

    private struct Route: Hashable {
        let id: UUID
        let ip: String
    }
    private var listeners = [Route: RemoteListener]()
    private var relays = [UUID: RemoteRelay]()
    private var connections = [UUID: RemoteChannel]()
    private var watching = [ObjectIdentifier: RemoteDesign]()
    private var outgoing = [ObjectIdentifier: Task<Void, Error>]()
    private var handshakes = [ObjectIdentifier: (UUID, RemoteChannel)]()
    private var sessions = [ObjectIdentifier: Task<Void, Never>]()

    @MainActor private final class Offer {
        let name: String
        let alternate: String?
        var link: RemoteLink?
        var listener: RemoteListener?
        var channel: RemoteChannel?
        var reserved: RemoteListener?
        var candidate: RemotePeer?
        var timer: Task<Void, Never>?
        var expires = Date.distantPast
        var deadline = ContinuousClock.now
        var valid: Bool { expires > Date() && deadline > .now }

        init(name: String, alternate: String?) {
            self.name = name
            self.alternate = alternate
        }
    }

    init(vault: any RemoteVault = DeviceKeychain()) {
        store = RemoteStore(vault, side: "Host")
        loopback = false
    }

    #if DEBUG || CONCERTINO_PORTABLE_TEST
    init(vault: any RemoteVault, loopback: Bool, restrictionDirectory: URL = RemoteStore.testDirectory) {
        store = RemoteStore(vault, side: "Host", directory: restrictionDirectory)
        self.loopback = loopback
    }
    #endif

    deinit {
        refreshTask?.cancel()
        for session in sessions.values { session.cancel() }
        Task { @MainActor [offerState, relays] in
            offerState?.timer?.cancel()
            offerState?.listener?.close()
            offerState?.channel?.close()
            offerState?.reserved?.close()
            for relay in relays.values { relay.stop() }
        }
    }

    func start() {
        guard !started else { return }
        started = true
        issue = nil
        let run = UUID()
        epoch = run
        // Always reconcile the current vault, never write back a roster cached
        // by an older instance before another service repaired a restriction.
        Task { [weak self, store, loopback] in
            do {
                let saved = try await store.load()
                guard saved.count <= RemotePair.maximum, Set(saved.map(\.id)).count == saved.count,
                      Set(saved.map(\.secret)).count == saved.count, Set(saved.map(\.port)).count == saved.count
                else { throw RemoteError.storage }
                for peer in saved { try RemotePair.check(peer, loopback: loopback) }
                guard let self, self.epoch == run else { return }
                self.desired = saved
                self.activate()
            } catch {
                if self?.epoch == run { self?.storageFailure() }
            }
        }
    }

    private func activate() {
        guard started else { return }
        loaded = true
        peers = desired
        refresh()
        if let offerState, offerState.timer == nil { prepare(offerState) }
    }

    func stop() {
        started = false
        loaded = false
        epoch = UUID()
        cancelOffer()
        revision = UUID()
        refreshTask?.cancel()
        refreshTask = nil
        for id in Set(listeners.keys.map(\.id)).union(connections.keys).union(handshakes.values.map(\.0)).union(relays.keys) {
            disconnect(id)
        }
        peers = []
        desired = []
        issue = nil
    }

    private func storageFailure() {
        // A vault can report a read-back error after mutating the item.
        // Do not promote an unconfirmed grant on the next launch.
        let granted = Set(peers.filter(\.canSend).map(\.id))
        for peer in desired where peer.canSend && !granted.contains(peer.id) {
            try? store.restrict(peer.id, remove: false)
        }
        stop()
        issue = "Device storage is unavailable."
    }

    func allow(_ id: UUID, canSend: Bool) {
        guard loaded, let index = desired.firstIndex(where: { $0.id == id }),
              let visible = peers.firstIndex(where: { $0.id == id }),
              desired[index].canSend != canSend else { return }
        desired[index].canSend = canSend
        // Restrict immediately. Enable only after a successful durable write.
        if !canSend {
            peers[visible].canSend = false
            do { try store.restrict(id, remove: false) }
            catch { persist(); return storageFailure() }
        }
        persist()
    }

    func revoke(_ id: UUID) {
        guard loaded, peers.contains(where: { $0.id == id }) else { return }
        desired.removeAll { $0.id == id }
        peers.removeAll { $0.id == id }
        disconnect(id)
        do { try store.restrict(id, remove: true) }
        catch { persist(); storageFailure(); onRevoked?(id); return }
        persist()
        onRevoked?(id)
    }

    /// Enqueue snapshots synchronously in mutation order, even across stop/start.
    /// Only the latest successful revision can grant access or finish a pairing.
    private func persist() {
        let version = UUID()
        revision = version
        store.enqueue(desired) { [weak self] saved in
            guard let self, self.revision == version else { return }
            guard saved else { return self.storageFailure() }
            guard self.started else { self.desired = []; return }
            if let offer = self.offerState, let candidate = offer.candidate,
               self.desired.contains(where: { $0.id == candidate.id }) {
                guard offer.valid, let channel = offer.channel, let listener = offer.reserved,
                      let link = offer.link else { return self.fail(offer, "Pairing expired.") }
                offer.reserved = nil
                offer.channel = nil
                offer.candidate = nil
                channel.onClose = nil
                self.cancelOffer()
                self.install(listener, id: candidate.id, link: link)
                self.activate()
                Task {
                    defer { channel.close() }
                    try? await channel.send(Data([2]))
                }
            } else {
                self.activate()
            }
        }
    }

    func offer(name: String, alternate: String?) {
        cancelOffer()
        guard let label = try? RemotePair.macName(name) else { issue = "Check the device name."; return }
        let address = alternate?.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = address == "" ? nil : address
        guard target.map(RemotePair.alternate) ?? true else { issue = "Check the private address."; return }
        if !started { start() }
        issue = nil
        let offer = Offer(name: label, alternate: target)
        offerState = offer
        if loaded { prepare(offer) }
    }

    private func prepare(_ offer: Offer) {
        guard desired.count < RemotePair.maximum else { return fail(offer, "Remove an old device first.") }
        offer.timer = Task { [weak self, weak offer] in
            do { try await Task.sleep(for: .seconds(RemoteInvitation.lifetime)) } catch { return }
            if let offer { self?.fail(offer, "Pairing expired.") }
        }
        offer.deadline = .now.advanced(by: .seconds(RemoteInvitation.lifetime))
        offer.expires = Date().addingTimeInterval(RemoteInvitation.lifetime)
        Task { [weak self, loopback, offer] in
            do {
                let routes = await Self.links(loopback)
                guard self?.offerState === offer else { return }
                guard let link = routes.first(where: { !$0.virtual }) else { throw RemoteError.unavailable }
                let key = try RemotePair.secret()
                let listener = try RemoteListener(link: link, port: 0, key: key, service: nil)
                offer.link = link
                offer.listener = listener
                listener.onClose = { [weak self, weak offer] in
                    if let offer { self?.fail(offer, "Check the local network.") }
                }
                listener.onAccept = { [weak self, weak offer] channel in
                    guard let self, let offer, self.offerState === offer, self.invitation != nil,
                          offer.valid, offer.channel == nil else { return channel.close() }
                    self.verify(channel, offer: offer)
                }
                let number = try await listener.open()
                guard self?.offerState === offer, offer.valid, let port = NWEndpoint.Port(rawValue: number)
                else { return listener.close() }
                self?.invitation = RemoteInvitation(address: link.local, port: port, expires: offer.expires, key: key).encoded
            } catch { self?.fail(offer, "Check the local network.") }
        }
    }

    private func verify(_ channel: RemoteChannel, offer: Offer) {
        // Consume the invitation on the first eligible connection, even on TLS failure.
        offer.listener?.onClose = nil
        offer.listener?.close()
        offer.listener = nil
        invitation = nil
        offer.channel = channel
        channel.onClose = { [weak self, weak offer] in
            if let offer { self?.fail(offer, "Pairing failed.") }
        }
        Task { [weak self] in
            do {
                let digits = try await channel.open()
                let data = try await channel.read(timeout: 8)
                guard data.count <= 512, let label = String(data: data, encoding: .utf8),
                      try RemotePair.name(label) == label, self?.offerState === offer, offer.valid
                else { throw RemoteError.invalid }
                self?.pendingName = label
                self?.code = digits
                // Waiting here also observes a phone cancellation during human verification.
                let receipt = try await channel.read(timeout: RemoteInvitation.lifetime)
                guard receipt == Data([1]), self?.offerState === offer, offer.valid,
                      let candidate = offer.candidate else { throw RemoteError.invalid }
                self?.desired.append(candidate)
                self?.persist()
            } catch { self?.fail(offer, "Pairing failed.") }
        }
    }

    func approve(canSend: Bool) {
        guard let offer = offerState, loaded, code != nil, let phoneName = pendingName,
              let link = offer.link, let channel = offer.channel, offer.reserved == nil else { return }
        guard offer.valid else { return fail(offer, "Pairing expired.") }
        do {
            let id = UUID()
            let secret = try RemotePair.secret()
            let listener = try RemoteListener(link: link, port: 0, key: secret,
                                              service: loopback ? nil : RemotePair.service(id))
            offer.reserved = listener
            Task { [weak self] in
                do {
                    let port = try await listener.open()
                    guard self?.offerState === offer, offer.valid, port >= 1024,
                          self?.desired.contains(where: { $0.port == port }) == false else { throw RemoteError.invalid }
                    var peer = RemotePeer(id: id, name: offer.name, secret: secret, host: link.host, port: port,
                                          alternate: offer.alternate, canSend: canSend, created: Date())
                    let encoded = try JSONEncoder().encode(peer)
                    peer.name = phoneName
                    offer.candidate = peer
                    try await channel.send(encoded)
                } catch { self?.fail(offer, "Pairing failed.") }
            }
        } catch { fail(offer, "Pairing failed.") }
    }

    private func fail(_ offer: Offer, _ message: String) {
        guard offerState === offer else { return }
        cancelOffer()
        issue = message
    }

    func cancelOffer() {
        guard let offer = offerState else { return }
        offerState = nil
        offer.timer?.cancel()
        offer.listener?.close()
        offer.channel?.close()
        offer.reserved?.close()
        invitation = nil
        pendingName = nil
        code = nil
        if let id = offer.candidate?.id, desired.contains(where: { $0.id == id }) {
            desired.removeAll { $0.id == id }
            try? store.restrict(id, remove: true)
            persist()
        }
    }

    private nonisolated static func links(_ loopback: Bool) async -> [RemoteLink] {
        if loopback { return [.loopback] }
        return RemoteLink.available()
    }

    // Periodically re-evaluate the local addresses and retry transient
    // listener failures without ever changing a device's persisted port.
    private func refresh() {
        refreshTask?.cancel()
        guard !peers.isEmpty else { refreshTask = nil; return }
        refreshTask = Task { [weak self, loopback] in
            var initialRetries = [200, 800, 2_000].makeIterator()
            repeat {
                let links = await Self.links(loopback)
                guard !Task.isCancelled, let devices = self?.peers else { return }
                for device in devices {
                    let lan = links.filter { !$0.virtual }
                    let primary = lan.first { $0.host == device.host } ?? lan.first
                    var routes = primary.map { [$0] } ?? []
                    if !loopback, let other = device.alternate {
                        if RemoteRelay.valid(other) {
                            routes.append(.loopback)
                        } else if let direct = IPv4Address(other) {
                            if let link = links.first(where: { $0.virtual && $0.local == direct }) {
                                routes.append(link)
                            }
                        }
                    }
                    self?.reconcile(routes, peer: device)
                }
                // A stopped process can relinquish its port asynchronously.
                let delay = initialRetries.next() ?? 12_000
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
            } while !Task.isCancelled
        }
    }

    private func reconcile(_ routes: [RemoteLink], peer: RemotePeer) {
        let expected = Set(routes.map(\.host))
        for key in listeners.keys where key.id == peer.id && !expected.contains(key.ip) {
            listeners.removeValue(forKey: key)?.close()
            if key.ip == RemoteLink.loopback.host { relays.removeValue(forKey: key.id)?.stop() }
        }
        for link in routes { listen(peer, link: link) }
        if routes.isEmpty && !loopback && issue == nil && offerState == nil { issue = "Check the local network." }
    }

    private func listen(_ peer: RemotePeer, link: RemoteLink) {
        let key = Route(id: peer.id, ip: link.host)
        guard listeners[key] == nil, loaded, peers.contains(where: { $0.id == peer.id }) else { return }
        do {
            let service = (link.virtual || link.local == .loopback) ? nil : RemotePair.service(peer.id)
            let listener = try RemoteListener(link: link, port: peer.port, key: peer.secret, service: service)
            install(listener, id: peer.id, link: link)
            Task { [weak self] in
                do {
                    let port = try await listener.open()
                    guard let self, self.listeners[key] === listener, port == peer.port else { return listener.close() }
                    if !self.loopback, link.local == .loopback, let other = peer.alternate, RemoteRelay.valid(other) {
                        let relay = RemoteRelay(peer: peer)
                        self.relays[peer.id] = relay
                        relay.serve()
                    }
                    if self.issue == "Check the local network." { self.issue = nil }
                } catch { listener.close() }
            }
        } catch { if offerState == nil { issue = "Check the local network." } }
    }

    private func install(_ listener: RemoteListener, id: UUID, link: RemoteLink) {
        let key = Route(id: id, ip: link.host)
        listeners[key] = listener
        listener.onClose = { [weak self, weak listener] in
            guard let self, let listener, self.listeners[key] === listener else { return }
            self.listeners[key] = nil
            if link.local == .loopback { self.relays.removeValue(forKey: id)?.stop() }
            if self.offerState == nil { self.issue = "Check the local network." }
        }
        listener.onAccept = { [weak self, weak listener] channel in
            guard let self, let listener, self.listeners[key] === listener, self.loaded,
                  self.peers.contains(where: { $0.id == id }), self.handshakes.count < 8,
                  self.handshakes.values.filter({ $0.0 == id }).count < 2 else { return channel.close() }
            self.accept(channel, id: id)
        }
    }

    private func disconnect(_ id: UUID) {
        relays.removeValue(forKey: id)?.stop()
        for route in listeners.keys where route.id == id { listeners.removeValue(forKey: route)?.close() }
        for (peer, channel) in handshakes.values where peer == id { channel.close() }
        connections[id]?.close()
    }

    func noteDesign(_ design: RemoteDesign, for id: UUID, subscribe: Bool = false) {
        guard let channel = connections[id] else { return }
        let key = ObjectIdentifier(channel)
        if subscribe || watching[key] != nil { watching[key] = design }
    }

    func designChanged(to design: RemoteDesign) {
        for channel in connections.values {
            let key = ObjectIdentifier(channel)
            guard let previous = watching[key], previous != design else { continue }
            watching[key] = nil
            write(RemoteWire.designChanged, to: channel)
        }
    }

    // A notice can coincide with a response or heartbeat. Keep the channel's
    // single-writer invariant, including while a previous send is suspended.
    @discardableResult
    private func write(_ data: Data, to channel: RemoteChannel) -> Task<Void, Error> {
        let key = ObjectIdentifier(channel), previous = outgoing[key]
        let task = Task {
            try await previous?.value
            try await channel.send(data)
        }
        outgoing[key] = task
        return task
    }

    private func accept(_ channel: RemoteChannel, id: UUID) {
        let key = ObjectIdentifier(channel)
        handshakes[key] = (id, channel)
        channel.onClose = { [weak self, weak channel] in
            guard let self else { return }
            self.handshakes[key] = nil
            self.watching[key] = nil
            self.outgoing[key] = nil
            self.sessions.removeValue(forKey: key)?.cancel()
            if self.connections[id] === channel {
                self.connections[id] = nil
                self.online.remove(id)
            }
        }
        sessions[key] = Task { [weak self] in
            defer { channel.close() }
            do {
                _ = try await channel.open()
                guard self?.handshakes.removeValue(forKey: key) != nil,
                      self?.peers.contains(where: { $0.id == id }) == true else { return }
                self?.connections[id]?.close()
                self?.connections[id] = channel
                try await channel.send(Data([3]))
                guard self?.connections[id] === channel else { return }
                self?.online.insert(id)
                var control = try await channel.read()
                while !Task.isCancelled, self?.connections[id] === channel {
                    if control.isEmpty {
                        try await self?.write(Data(), to: channel).value
                        control = try await channel.read()
                        continue
                    }
                    guard control == Data([1]) else { return }
                    let payload = try await channel.read()
                    guard self?.connections[id] === channel, let request = self?.onRequest else { return }
                    // Observe EOF while the application is preparing a response.
                    async let next = channel.read()
                    let reply = await request(id, payload)
                    guard !Task.isCancelled, self?.connections[id] === channel else { return }
                    try await self?.write(reply, to: channel).value
                    control = try await next
                }
            } catch { return }
        }
    }
}
#endif
