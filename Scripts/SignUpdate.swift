import CryptoKit
import Darwin
import Foundation
import Security

/// Build once with Sources/Concertino/UpdateSignature.swift and keep this
/// executable in a private, stable location outside the build tree.
@main enum SignUpdate {
    private typealias Key = Curve25519.Signing.PrivateKey

    private enum Failure: Error {
        case usage, keychain(OSStatus), invalidKey, invalidFile, invalidRelease, wrongKey

        var message: String {
            switch self {
            case .usage: "Usage: SignUpdate create | public-key | sign <tag> <commit> <Info.plist> <DMG>"
            case .keychain(errSecDuplicateItem): "The release key already exists. Use public-key to read its public key."
            case .keychain(errSecItemNotFound): "No release key found in the login keychain."
            case .keychain(let status): "Keychain operation stopped (OSStatus \(status))."
            case .invalidKey: "The stored release key could not be read."
            case .invalidFile: "Expected a readable, unchanged regular file."
            case .invalidRelease: "Check the tag, commit, original Info.plist and disk image name."
            case .wrongKey: "The release key does not match the public key in Info.plist."
            }
        }
    }

    // The file-based login keychain works with a standalone, locally built
    // tool. Explicitly scope both operations to it, never the full search list.
    private static func login() throws -> SecKeychain {
        let path = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Keychains/login.keychain-db")
        var result: SecKeychain?
        let status = SecKeychainOpen(path.path, &result)
        guard status == errSecSuccess, let result else { throw Failure.keychain(status) }
        return result
    }

    private static var item: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "io.github.idealstarry.concertino.update-signing",
         kSecAttrAccount as String: "YuzYoi/Concertino Ed25519 v1",
         kSecAttrSynchronizable as String: false]
    }

    private static func create() throws -> String {
        var attributes = item
        attributes[kSecUseKeychain as String] = try login()
        attributes[kSecAttrLabel as String] = "Concertino release signing"
        let key = Key()
        attributes[kSecValueData as String] = key.rawRepresentation
        // An atomic add rejects duplicates. Never update or delete an existing key.
        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecSuccess else { throw Failure.keychain(status) }
        return key.publicKey.rawRepresentation.base64EncodedString()
    }

    private static func load() throws -> Key {
        var query = item
        query[kSecMatchSearchList as String] = [try login()]
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else { throw Failure.keychain(status) }
        guard let bytes = result as? Data, let key = try? Key(rawRepresentation: bytes)
        else { throw Failure.invalidKey }
        return key
    }

    // Hash the exact bytes read from one open file. Reject links, devices,
    // truncation and concurrent writes before requesting keychain access.
    private static func read(_ path: String, limit: Int = .max, consume: (Data) -> Void) throws -> Int {
        let fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw Failure.invalidFile }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var before = stat(), after = stat()
        guard fstat(fd, &before) == 0, before.st_mode & S_IFMT == S_IFREG,
              let size = Int(exactly: before.st_size), size > 0, size <= limit else { throw Failure.invalidFile }
        var count = 0
        while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty {
            guard chunk.count <= size - count else { throw Failure.invalidFile }
            consume(chunk)
            count += chunk.count
        }
        guard count == size, lstat(path, &after) == 0, before.st_dev == after.st_dev,
              before.st_ino == after.st_ino, before.st_size == after.st_size,
              before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
              before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec else { throw Failure.invalidFile }
        return size
    }

    private static func sign(_ tag: String, _ commit: String, _ plist: String, _ dmg: String) throws -> String {
        var info = Data(), hash = SHA256()
        _ = try read(plist, limit: 1_048_576) { info.append($0) }
        let size = try read(dmg) { hash.update(data: $0) }
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        let name = URL(fileURLWithPath: dmg).lastPathComponent
        guard let payload = UpdateSignature(tag: tag, commit: commit, info: info, name: name, size: size, digest: digest)
        else { throw Failure.invalidRelease }
        let key = try load()
        guard key.publicKey.rawRepresentation.base64EncodedString() == payload.publicKey else { throw Failure.wrongKey }
        let signature = try key.signature(for: payload.message)
        guard key.publicKey.isValidSignature(signature, for: payload.message) else { throw Failure.invalidKey }
        return signature.base64EncodedString()
    }

    private static func run(_ args: [String]) throws -> String {
        if args == ["create"] { return try create() }
        if args == ["public-key"] { return try load().publicKey.rawRepresentation.base64EncodedString() }
        guard args.count == 5, args[0] == "sign" else { throw Failure.usage }
        return try sign(args[1], args[2], args[3], args[4])
    }

    static func main() {
        do {
            print(try run(Array(CommandLine.arguments.dropFirst())))
        } catch {
            // Do not print underlying Security, CryptoKit or file data.
            let message = (error as? Failure)?.message ?? "Unable to prepare the release signature."
            FileHandle.standardError.write(Data((message + "\n").utf8))
            exit(EXIT_FAILURE)
        }
    }
}
