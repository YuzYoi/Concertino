import CryptoKit
import Darwin
import Foundation
import Security

/// Build once with Sources/Concertino/UpdateSignature.swift and keep this
/// executable in a private, stable location outside the build tree.
///
/// For independent core updates also compile with -D CONCERTINO_MIHOMO_SIGNER
/// and Sources/Concertino/MihomoManifest.swift. After isolated compatibility
/// and rollback tests, run sign-mihomo <official release JSON> <asset directory>
/// with both original Darwin .gz files. Verify the output before publishing
/// docs/mihomo.json on main. No app release, new key or core upload is needed.
///
/// Price catalogs use -D CONCERTINO_PRICES_SIGNER and
/// Sources/ConcertinoCore/APIPriceCatalog.swift, in addition to UpdateSignature.swift.
/// Run from the checkout root. Start with Sources/ConcertinoCore/api-prices.json
/// or the previous envelope's catalog. Keep the old rates, append new rates with
/// "from": "YYYY-MM-DD" (UTC), bump revision and published, then run:
///   SignUpdate check-prices <draft.json>    # no Keychain access
///   SignUpdate sign-prices <draft.json> > <new-file-outside-repo>
///   SignUpdate verify-prices <new-file-outside-repo>
/// After verification publish only the new envelope at docs/api-prices.json.
/// Never redirect into the previous envelope, which is checked for continuity.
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

    #if CONCERTINO_MIHOMO_SIGNER
    // Offline. Supply the downloaded official GitHub release metadata and
    // the directory with both verified archives. Never sign a caller-supplied
    // executable digest. Compute it from each authenticated gzip stream.
    private static func signCore(_ metadata: String, directory: String) throws -> String {
        struct Upstream: Decodable {
            struct Asset: Decodable {
                let name: String
                let size: Int
                let digest: String?
                let browser_download_url: String
            }
            let tag_name: String
            let draft, prerelease: Bool
            let assets: [Asset]
        }
        var bytes = Data()
        _ = try read(metadata, limit: 2_000_000) { bytes.append($0) }
        let release = try JSONDecoder().decode(Upstream.self, from: bytes)
        let tag = release.tag_name
        guard !release.draft, !release.prerelease, tag.first == "v",
              tag.utf8.count <= 30, tag.dropFirst().utf8.allSatisfy({ (48...57).contains($0) || $0 == 46 })
        else { throw Failure.invalidRelease }
        func asset(_ arch: String) throws -> MihomoManifest.Asset {
            let name = "mihomo-darwin-\(arch)-\(tag).gz"
            let options = release.assets.filter { $0.name == name }
            guard options.count == 1, let official = options.first,
                  official.browser_download_url == "https://github.com/MetaCubeX/mihomo/releases/download/\(tag)/\(name)"
            else { throw Failure.invalidRelease }
            var archive = Data()
            let file = URL(fileURLWithPath: directory).appendingPathComponent(name)
            let size = try read(file.path, limit: 32_000_000) { archive.append($0) }
            let hash = SHA256.hash(data: archive).map { String(format: "%02x", $0) }.joined()
            guard size == official.size, official.digest == "sha256:" + hash else { throw Failure.invalidRelease }
            let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: scratch) }
            let gz = scratch.appendingPathComponent("core.gz")
            try archive.write(to: gz, options: .withoutOverwriting)
            let gzip = Process()
            gzip.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
            gzip.arguments = ["-d", gz.path]
            gzip.environment = [:]
            try gzip.run()
            gzip.waitUntilExit()
            guard gzip.terminationStatus == 0 else { throw Failure.invalidFile }
            var digest = SHA256()
            _ = try read(gz.deletingPathExtension().path, limit: 99_999_999) { digest.update(data: $0) }
            return MihomoManifest.Asset(size: size, archive: hash,
                executable: digest.finalize().map { String(format: "%02x", $0) }.joined())
        }
        let core = try MihomoManifest.Release(version: tag, arm64: asset("arm64"), amd64: asset("amd64-compatible"))
        guard let message = core.message else { throw Failure.invalidRelease }
        let key = try load()
        guard key.publicKey.rawRepresentation.base64EncodedString() == MihomoManifest.publicKey else { throw Failure.wrongKey }
        let signature = try key.signature(for: message).base64EncodedString()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(MihomoManifest.Envelope(release: core, signature: signature))
        guard MihomoManifest(data) != nil else { throw Failure.invalidRelease }
        return String(decoding: data, as: UTF8.self)
    }
    #endif

    #if CONCERTINO_PRICES_SIGNER
    private static func prices(_ command: String, path: String) throws -> String {
        func bytes(_ file: String) throws -> Data {
            var data = Data()
            _ = try read(file, limit: APIPriceCatalog.limit) { data.append($0) }
            return data
        }
        let info = try bytes("Resources/Info.plist")
        guard let plist = try PropertyListSerialization.propertyList(from: info, format: nil) as? [String: Any],
              let pinned = plist["ConcertinoUpdatePublicKey"] as? String else { throw Failure.invalidFile }
        let decoder = JSONDecoder()
        let seed = try decoder.decode(APIPriceCatalog.Document.self, from: bytes("Sources/ConcertinoCore/api-prices.json"))
        guard var previous = APIPriceCatalog(seed) else { throw Failure.invalidFile }
        let prior = "docs/api-prices.json"
        if FileManager.default.fileExists(atPath: prior) {
            guard let live = try APIPriceCatalog(signed: bytes(prior), publicKey: pinned),
                  live.edition == previous.edition || live.supersedes(previous) else { throw Failure.invalidRelease }
            previous = live
        }
        let input = try bytes(path)
        if command == "verify-prices" {
            guard let verified = APIPriceCatalog(signed: input, publicKey: pinned),
                  verified.edition == previous.edition || verified.supersedes(previous) else { throw Failure.invalidRelease }
            return "Verified API price revision " + String(verified.edition.revision)
        }
        let document = try decoder.decode(APIPriceCatalog.Document.self, from: input)
        guard let candidate = APIPriceCatalog(document),
              candidate.edition == previous.edition || candidate.supersedes(previous)
        else { throw Failure.invalidRelease }
        if command == "check-prices" {
            return "Validated revision " + String(document.revision) + " (" + String(document.models.count) + " models)"
        }
        let message = try APIPriceCatalog.message(document)
        let key = try load()
        guard key.publicKey.rawRepresentation.base64EncodedString() == pinned else { throw Failure.wrongKey }
        let signature = try key.signature(for: message).base64EncodedString()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(APIPriceCatalog.Envelope(catalog: document, signature: signature))
        guard data.count < APIPriceCatalog.limit,
              APIPriceCatalog(signed: data, publicKey: pinned)?.edition == candidate.edition
        else { throw Failure.invalidRelease }
        return String(decoding: data, as: UTF8.self)
    }
    #endif

    private static func run(_ args: [String]) throws -> String {
        #if CONCERTINO_PRICES_SIGNER
        if args.count == 2, ["check-prices", "sign-prices", "verify-prices"].contains(args[0]) {
            return try prices(args[0], path: args[1])
        }
        #endif
        #if CONCERTINO_MIHOMO_SIGNER
        if args.count == 3, args[0] == "sign-mihomo" { return try signCore(args[1], directory: args[2]) }
        #endif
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
