import CryptoKit
import Foundation
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

func checkPublicInstaller() async throws {
    let key = Curve25519.Signing.PrivateKey()
    let trusted = key.publicKey.rawRepresentation.base64EncodedString()
    let tag = "0.1.0", commit = String(repeating: "1", count: 40), tagID = String(repeating: "2", count: 40)
    let name = "Concertino-0.1.0-arm64.dmg"
    let link = "https://github.com/YuzYoi/Concertino/releases/download/\(tag)/\(name)"
    let image = Data(repeating: 0x74, count: 1_048_593)
    let hash = SHA256.hash(data: image).map { String(format: "%02x", $0) }.joined()
    let info: [String: String] = [
        "CFBundleIdentifier": "io.github.idealstarry.concertino", "CFBundleVersion": "84",
        "CFBundleShortVersionString": tag, "ConcertinoUpdatePublicKey": trusted
    ]
    let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
    let payload = UpdateSignature(tag: tag, commit: commit, info: data, name: name, size: image.count, digest: hash)!
    let signature = try key.signature(for: payload.message).base64EncodedString()
    let line = "Concertino-Update-Signature: " + signature
    let tagNote = "Concertino v0.1.0\n\n" + line + "\n"
    let file: [String: Any] = ["name": name, "size": image.count, "state": "uploaded",
                               "digest": "sha256:" + hash, "browser_download_url": link]
    var prior = info
    prior["CFBundleVersion"] = "83"
    let installed = AppRelease(info: prior)!
    enum Fault: CaseIterable {
        case none, draft, prerelease, noAsset, duplicate, unfinished, wrongHost, wrongName, noDigest,
             staleDigest, oversized, lightweight, foreignRef, movedTag, staleCommit, unsigned, repeated,
             extraLine, wrongKey, tamperedInfo, sameBuild, oldBuild, oldVersion
    }

    for fault in Fault.allCases {
        var asset = file
        var message = tagNote
        switch fault {
        case .unfinished: asset["state"] = "new"
        case .wrongHost: asset["browser_download_url"] = link.replacingOccurrences(of: "github.com", with: "example.com")
        case .wrongName: asset["name"] = "other.dmg"
        case .noDigest: asset["digest"] = nil
        case .staleDigest: asset["digest"] = "sha256:" + String(repeating: "a", count: 64)
        case .oversized: asset["size"] = 134_217_729
        case .unsigned: message = "Concertino"
        case .repeated: message += line
        case .extraLine: message += "unrelated"
        default: break
        }
        let assets = fault == .noAsset ? [] : (fault == .duplicate ? [asset, asset] : [asset])
        let responses: [String: Data] = [
            "releases/latest": try JSONSerialization.data(withJSONObject: [
                "tag_name": tag, "draft": fault == .draft, "prerelease": fault == .prerelease, "assets": assets
            ]),
            "git/ref/tags/" + tag: try JSONSerialization.data(withJSONObject: [
                "ref": fault == .foreignRef ? "refs/heads/main" : "refs/tags/" + tag,
                "object": ["type": fault == .lightweight ? "commit" : "tag", "sha": tagID]
            ]),
            "git/tags/" + tagID: try JSONSerialization.data(withJSONObject: [
                "tag": fault == .movedTag ? "0.1.1" : tag, "message": message,
                "object": ["type": "commit", "sha": fault == .staleCommit ? tagID : commit]
            ]),
            "contents/Resources/Info.plist?ref=" + commit: fault == .tamperedInfo ? data + Data("\n".utf8) : data
        ]
        let verifier = fault == .wrongKey ? Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString() : trusted
        var local = installed
        if fault == .sameBuild { local = AppRelease(info: info)! }
        if fault == .oldBuild { local = AppRelease(info: ["CFBundleShortVersionString": tag, "CFBundleVersion": "85"])! }
        if fault == .oldVersion { local = AppRelease(info: ["CFBundleShortVersionString": "0.2.0", "CFBundleVersion": "83"])! }
        do {
            let release = try await PublicInstaller.verifiedRelease(commit: commit, installed: local, publicKey: verifier) { request in
                guard let url = request.url, url.absoluteString.hasPrefix(ReleaseCheck.api.absoluteString),
                      let bytes = responses[String(url.absoluteString.dropFirst(ReleaseCheck.api.absoluteString.count))],
                      request.value(forHTTPHeaderField: "Authorization") == nil else {
                    throw AppCheckFailure("The installer must use the public API at a pinned revision")
                }
                return (bytes, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            try expect(fault == .none && release.info == data && release.url.absoluteString == link &&
                       release.size == image.count && release.digest == hash,
                       "Accepted invalid release metadata: \(fault)")
            let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: scratch) }
            let url = scratch.appendingPathComponent(name)
            try image.write(to: url)
            try PublicInstaller.verify(image: url, release: release)
            for bad in [image.dropLast(), Data(repeating: 0x01, count: image.count), image + Data([0])] {
                try bad.write(to: url)
                do {
                    try PublicInstaller.verify(image: url, release: release)
                    throw AppCheckFailure("Rejected images must never reach the mount step")
                } catch AppUpdate.Status.buildFailed {}
            }
        } catch is AppUpdate.Status {
            try expect(fault != .none, "A valid signed update was rejected")
        }
    }
    try expect(PublicInstaller.assetHost(URL(string: "https://release-assets.githubusercontent.com/a?x=1")),
               "Allow the GitHub release asset origin")
    for url in ["http://release-assets.githubusercontent.com/x", "https://release-assets.githubusercontent.com.example.com",
                "https://user@release-assets.githubusercontent.com/", "https://release-assets.githubusercontent.com:8080/",
                "https://example.com/"] {
        try expect(!PublicInstaller.assetHost(URL(string: url)), "Reject redirects outside the official asset origin")
    }
    try expect(!PublicInstaller.canInstall(at: FileManager.default.temporaryDirectory.appendingPathComponent("Concertino.app")),
               "Only user-owned copies installed in Applications can self-update")
}
