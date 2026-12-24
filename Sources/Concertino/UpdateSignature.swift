import CryptoKit
import Foundation

/// Shared by the app and the offline release signer. The only trust anchor
/// is the key bundled in the installed app, never a key supplied by GitHub.
struct UpdateSignature {
    let message: Data
    let publicKey: String

    static func verify(publicKey: String, signature: String, tag: String, commit: String,
                       info: Data, name: String, size: Int, digest: String) -> Bool {
        guard let raw = decode(publicKey, length: 32),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw),
              let signed = decode(signature, length: 64),
              let payload = Self(tag: tag, commit: commit, info: info, name: name, size: size, digest: digest),
              payload.publicKey == publicKey else { return false }
        return key.isValidSignature(signed, for: payload.message)
    }

    init?(tag: String, commit: String, info: Data, name: String, size: Int, digest: String) {
        let bundle = "io.github.idealstarry.concertino"
        guard size > 0, Self.hex(commit, length: 40), Self.hex(digest, length: 64),
              (1...1_048_576).contains(info.count),
              let plist = try? PropertyListSerialization.propertyList(from: info, format: nil) as? [String: Any],
              plist["CFBundleIdentifier"] as? String == bundle, plist["ConcertinoPrerelease"] == nil,
              let key = plist["ConcertinoUpdatePublicKey"] as? String, Self.decode(key, length: 32) != nil,
              let version = plist["CFBundleShortVersionString"] as? String,
              version.utf8.count <= 29, tag == version || tag == "v" + version,
              name == "Concertino-\(version)-arm64.dmg",
              let build = plist["CFBundleVersion"] as? String, Self.number(build), build != "0"
        else { return nil }
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts.allSatisfy({ Self.number(String($0)) }) else { return nil }

        // Every variable field is canonical ASCII without line breaks. Preserve
        // the exact tag spelling and hash the source plist without reserializing.
        publicKey = key
        let infoHash = SHA256.hash(data: info).map { String(format: "%02x", $0) }.joined()
        let lines = [
            "Concertino-Update-v1", "repository=YuzYoi/Concertino", "bundle=" + bundle,
            "tag=" + tag, "build=" + build, "commit=" + commit, "name=" + name,
            "size=" + String(size), "sha256=" + digest, "info-sha256=" + infoHash
        ]
        message = Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    private static func number(_ value: String) -> Bool {
        guard value.utf8.count <= 9, let n = Int(value) else { return false }
        return n >= 0 && String(n) == value
    }

    private static func hex(_ value: String, length: Int) -> Bool {
        value.utf8.count == length && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static func decode(_ text: String, length: Int) -> Data? {
        guard text.utf8.count == (length + 2) / 3 * 4,
              let raw = Data(base64Encoded: text), raw.count == length,
              raw.base64EncodedString() == text else { return nil }
        return raw
    }
}
