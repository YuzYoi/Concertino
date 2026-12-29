import Foundation
import Security

struct RemotePeer: Codable, Sendable, Equatable, Identifiable {
    let id: UUID
    var name: String
    var secret: Data
    var host: String
    var port: UInt16
    var alternate: String?
    var canSend: Bool
    var created: Date
}

extension RemotePeer: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String { "RemotePeer(<private>)" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// Synchronous Keychain I/O belongs on the remote service's serial worker.
protocol RemoteVault: Sendable {
    func load() throws -> [RemotePeer]
    func save(_ peers: [RemotePeer]) throws
}

struct DeviceKeychain: RemoteVault {
    enum Failure: Error { case unavailable, invalid }

    /// The entire roster is a single generic password. An update never
    /// deletes the previous value first, including when revoking a device.
    protocol Item: Sendable {
        func read() throws -> Data?
        func commit(_ bytes: Data?, replacing: Bool) throws
    }

    private struct Roster: Codable {
        let version: Int
        let peers: [RemotePeer]
    }

    private static let lock = NSLock()
    private let item: any Item

    init() { item = SystemItem() }
    init(item: any Item) { self.item = item }

    func load() throws -> [RemotePeer] {
        guard !Thread.isMainThread else { throw Failure.unavailable }
        return try Self.lock.withLock { try read() }
    }

    func save(_ peers: [RemotePeer]) throws {
        guard !Thread.isMainThread else { throw Failure.unavailable }
        try Self.lock.withLock {
            guard Self.valid(peers) else { throw Failure.invalid }
            let previous = try read()
            guard previous != peers else { return }
            var bytes: Data?
            if !peers.isEmpty {
                let encoder = PropertyListEncoder()
                encoder.outputFormat = .binary
                guard let encoded = try? encoder.encode(Roster(version: 1, peers: peers)),
                      try Self.decode(encoded) == peers else { throw Failure.invalid }
                bytes = encoded
            }
            do { try item.commit(bytes, replacing: !previous.isEmpty) }
            catch { throw Failure.unavailable }
            guard try read() == peers else { throw Failure.unavailable }
        }
    }

    private func read() throws -> [RemotePeer] {
        let bytes: Data?
        do { bytes = try item.read() }
        catch { throw Failure.unavailable }
        guard let bytes else { return [] }
        return try Self.decode(bytes)
    }

    private static func decode(_ bytes: Data) throws -> [RemotePeer] {
        guard bytes.count <= 65_536,
              let roster = try? PropertyListDecoder().decode(Roster.self, from: bytes),
              roster.version == 1, !roster.peers.isEmpty, valid(roster.peers) else { throw Failure.invalid }
        return roster.peers
    }

    private static func valid(_ peers: [RemotePeer]) -> Bool {
        func label(_ text: String) -> Bool {
            text.utf8.count <= 512 && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                text.rangeOfCharacter(from: .controlCharacters) == nil
        }
        return Set(peers.map(\.id)).count == peers.count && Set(peers.map(\.secret)).count == peers.count &&
            peers.allSatisfy { peer in
                peer.secret.count == 32 && peer.port != 0 && peer.created.timeIntervalSinceReferenceDate.isFinite &&
                    label(peer.name) && label(peer.host) && peer.alternate.map(label) != false
            }
    }
}

private extension DeviceKeychain {
    struct SystemItem: Item {
        private func query(adding: Bool = false) throws -> [String: Any] {
            var fields: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: "io.github.idealstarry.concertino.remote",
                kSecAttrAccount as String: "paired-devices",
                kSecAttrSynchronizable as String: false
            ]
            #if os(macOS)
            // Local Mac builds have no provisioned keychain access group.
            // Scope every operation to the user's file-based login keychain.
            let path = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Keychains/login.keychain-db")
            var reference: SecKeychain?
            var state: SecKeychainStatus = 0
            guard SecKeychainOpen(path.path, &reference) == errSecSuccess, let reference,
                  SecKeychainGetStatus(reference, &state) == errSecSuccess, state & kSecUnlockStateStatus != 0
            else { throw Failure.unavailable }
            if adding { fields[kSecUseKeychain as String] = reference }
            else { fields[kSecMatchSearchList as String] = [reference] }
            #else
            if adding { fields[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly }
            #endif
            return fields
        }

        func read() throws -> Data? {
            var fields = try query()
            // Absence is the only empty state. Never request password data on first launch.
            let status = SecItemCopyMatching(fields as CFDictionary, nil)
            if status == errSecItemNotFound { return nil }
            guard status == errSecSuccess else { throw Failure.unavailable }
            fields[kSecReturnData as String] = true
            fields[kSecMatchLimit as String] = kSecMatchLimitOne
            var value: CFTypeRef?
            guard SecItemCopyMatching(fields as CFDictionary, &value) == errSecSuccess,
                  let bytes = value as? Data else { throw Failure.unavailable }
            return bytes
        }

        func commit(_ bytes: Data?, replacing: Bool) throws {
            var fields = try query(adding: !replacing)
            let status: OSStatus
            if let bytes {
                if replacing {
                    status = SecItemUpdate(fields as CFDictionary, [kSecValueData as String: bytes] as CFDictionary)
                } else {
                    fields[kSecValueData as String] = bytes
                    status = SecItemAdd(fields as CFDictionary, nil)
                }
            } else {
                guard replacing else { throw Failure.invalid }
                status = SecItemDelete(fields as CFDictionary)
            }
            guard status == errSecSuccess else { throw Failure.unavailable }
        }
    }
}
