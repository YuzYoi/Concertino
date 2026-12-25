import CryptoKit
import Foundation

/// One signed compatibility decision for both macOS architectures. The
/// privileged helper verifies the same bytes, without consulting the network,
/// the user's profiles or a public key supplied by the calling process.
struct MihomoManifest: Sendable {
    static let limit = 4096
    static let publicKey = "pfHbBJwmAuphn1gy7TN21GX430JnrGEYCyyCVsubGRU="

    struct Asset: Codable, Sendable {
        let size: Int
        let archive: String
        let executable: String

        var valid: Bool {
            (1...32_000_000).contains(size) && [archive, executable].allSatisfy {
                $0.utf8.count == 64 && $0.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
            }
        }
    }

    struct Release: Codable, Sendable {
        let version: String
        let arm64: Asset
        let amd64: Asset

        var message: Data? {
            let parts = version.dropFirst().split(separator: ".", omittingEmptySubsequences: false)
            guard version.first == "v", parts.count == 3, parts.allSatisfy({
                guard (1...9).contains($0.utf8.count), let n = UInt32($0) else { return false }
                return String(n) == $0
            }), arm64.valid, amd64.valid, arm64.executable != amd64.executable else { return nil }
            let lines = [
                "Concertino-Mihomo-v1", "MetaCubeX/mihomo", version,
                "darwin-arm64", String(arm64.size), arm64.archive, arm64.executable,
                "darwin-amd64-compatible", String(amd64.size), amd64.archive, amd64.executable
            ]
            return Data((lines.joined(separator: "\n") + "\n").utf8)
        }

        var native: Asset {
            #if arch(arm64)
            arm64
            #else
            amd64
            #endif
        }
    }

    struct Envelope: Codable {
        let release: Release
        let signature: String
    }

    let version: String
    let asset: Asset
    let proof: Data

    init?(_ data: Data) {
        guard (1...Self.limit).contains(data.count),
              let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
              let message = envelope.release.message,
              let bytes = Data(base64Encoded: Self.publicKey),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: bytes),
              let signature = Data(base64Encoded: envelope.signature), signature.count == 64,
              signature.base64EncodedString() == envelope.signature,
              key.isValidSignature(signature, for: message) else { return nil }
        version = envelope.release.version
        asset = envelope.release.native
        proof = data
    }
}
