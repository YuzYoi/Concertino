import CryptoKit
import Foundation
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

func checkUpdateSignature() throws {
    // Disposable, in-memory keys only. Never invoke the release tool or Keychain.
    let key = Curve25519.Signing.PrivateKey()
    let trusted = key.publicKey.rawRepresentation.base64EncodedString()
    let other = Curve25519.Signing.PrivateKey()
    let foreign = other.publicKey.rawRepresentation.base64EncodedString()
    let commit = String(repeating: "ab", count: 20)
    let name = "Concertino-0.1.0-arm64.dmg"
    let image = Data("sample image".utf8)
    func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    let digest = hash(image)
    var plist = [
        "CFBundleIdentifier": "io.github.idealstarry.concertino",
        "CFBundleShortVersionString": "0.1.0", "CFBundleVersion": "76",
        "ConcertinoUpdatePublicKey": trusted
    ]
    func serialize() throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    }
    let info = try serialize()
    guard let payload = UpdateSignature(tag: "0.1.0", commit: commit, info: info,
                                        name: name, size: image.count, digest: digest) else {
        throw AppCheckFailure("A valid release must have a signable payload")
    }
    let expected = """
    Concertino-Update-v1
    repository=YuzYoi/Concertino
    bundle=io.github.idealstarry.concertino
    tag=0.1.0
    build=76
    commit=\(commit)
    name=Concertino-0.1.0-arm64.dmg
    size=12
    sha256=\(digest)
    info-sha256=\(hash(info))

    """
    try expect(payload.message == Data(expected.utf8), "Keep the v1 message byte-for-byte stable")
    let signature = try key.signature(for: payload.message).base64EncodedString()
    func valid(key: String? = nil, signed: String? = nil, tag: String = "0.1.0", revision: String? = nil,
               metadata: Data? = nil, asset: String? = nil, size: Int? = nil, checksum: String? = nil) -> Bool {
        UpdateSignature.verify(publicKey: key ?? trusted, signature: signed ?? signature, tag: tag,
                               commit: revision ?? commit, info: metadata ?? info, name: asset ?? name,
                               size: size ?? image.count, digest: checksum ?? digest)
    }
    try expect(valid(), "The installed public key verifies the signed release")
    try expect(!valid(key: foreign) && !valid(key: trusted + "\n") && !valid(key: "") &&
               !valid(signed: signature + "\n") && !valid(signed: "invalid") &&
               !valid(signed: Data(repeating: 0, count: 64).base64EncodedString()),
               "Reject unknown keys and malformed or incorrect signatures")
    try expect(!valid(tag: "v0.1.0") && !valid(tag: "0.1.1") &&
               !valid(revision: String(repeating: "c", count: 40)) &&
               !valid(asset: "Concertino-0.1.0-x86_64.dmg") && !valid(size: image.count + 1) &&
               !valid(checksum: hash(Data("other image!".utf8))) && !valid(metadata: info + Data("\n".utf8)),
               "A signature covers the exact tag, commit, image and unmodified plist")
    func rejects(_ field: String, _ value: String?) throws -> Bool {
        let saved = plist[field]
        defer { plist[field] = saved }
        plist[field] = value
        return UpdateSignature(tag: "0.1.0", commit: commit, info: try serialize(),
                               name: name, size: image.count, digest: digest) == nil
    }
    for build in ["0", "-1", "076", "1.0", "1000000000", "76\nname=other"] {
        try expect(try rejects("CFBundleVersion", build), "Only canonical positive builds can be signed")
    }
    try expect(try rejects("ConcertinoPrerelease", "alpha.1"), "Development builds must remain outside signed releases")
    try expect(try rejects("CFBundleIdentifier", "other") && rejects("CFBundleShortVersionString", "0.1.1") &&
               rejects("ConcertinoUpdatePublicKey", nil) && rejects("ConcertinoUpdatePublicKey", trusted + " "),
               "Require the release bundle ID, matching version and canonical key")
    try expect(UpdateSignature(tag: "0.1.0", commit: commit.uppercased(), info: info,
                               name: name, size: 1, digest: digest) == nil &&
               UpdateSignature(tag: "0.1.0", commit: commit, info: info,
                               name: name, size: 1, digest: digest.uppercased()) == nil &&
               UpdateSignature(tag: "0.1.0", commit: commit, info: info,
                               name: name, size: 0, digest: digest) == nil,
               "Reject noncanonical hex and empty images before signing")
    plist["CFBundleVersion"] = "77"
    try expect(!valid(metadata: try serialize()), "A signature cannot be reused for a newer same-tag build")
    plist["ConcertinoUpdatePublicKey"] = foreign
    let replacement = try serialize()
    guard let changed = UpdateSignature(tag: "0.1.0", commit: commit, info: replacement,
                                        name: name, size: image.count, digest: digest) else {
        throw AppCheckFailure("A different release key can construct a well-formed payload")
    }
    let swapped = try other.signature(for: changed.message).base64EncodedString()
    let oldSigner = try key.signature(for: changed.message).base64EncodedString()
    try expect(!valid(signed: swapped, metadata: replacement) && !valid(signed: oldSigner, metadata: replacement),
               "A remote plist must not substitute an update key, even if the installed key signed the payload")
}
