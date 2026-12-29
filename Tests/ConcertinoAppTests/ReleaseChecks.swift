import Foundation
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

func checkUpdates() async throws {
    try await SessionNavigationChecks.checkDailyUpdates()
    try checkUpdateSignature()
    try await checkPublicInstaller()
    try expect(AppUpdate.validCommit(String(repeating: "a", count: 40)) &&
               !AppUpdate.validCommit("alpha") && !AppUpdate.validCommit(String(repeating: "-", count: 40)),
               "Only a pinned commit can start an installation")
    var info: [String: Any] = [
        "CFBundleShortVersionString": "0.1.0", "CFBundleVersion": "52",
        "ConcertinoReleaseNotes": ["0.1.0": ["First", "Second"], "0.1.0-alpha.52": ["Old"], "0.2.0": ["New"]]
    ]
    func release() -> AppRelease? { AppRelease(info: info) }
    for flag in [false, true] {
        info["ConcertinoPublicUpdates"] = flag
        for build in ["52", "53"] {
            info["CFBundleVersion"] = build
            try expect(release()?.label(in: .english) == "Version 0.1.0" &&
                       release()?.label(in: .simplifiedChinese) == "版本 0.1.0" &&
                       release()?.label(in: .traditionalChinese) == "版本 0.1.0" &&
                       release()?.label(in: .japanese) == "バージョン 0.1.0" &&
                       release()?.notes.map(\.id) == ["First", "Second"] && release()?.buildNumber == Int(build),
                       "Every installation shows the release version and keeps the build internal")
        }
    }
    for value in ["0", "52.1", "-1", "052", "1000000000", ""] {
        info["CFBundleVersion"] = value
        try expect(release() == nil, "An invalid build must not enable updates")
    }
    info["CFBundleVersion"] = "53"
    info["CFBundleShortVersionString"] = "0.2.0"
    try expect(release()?.label(in: .english) == "Version 0.2.0" && release()?.notes.map(\.id) == ["New"],
               "Show only this version’s notes")
    info["ConcertinoPrerelease"] = "alpha.1"
    try expect(release() == nil, "A development bundle may not opt in to public distribution")
    info["ConcertinoPublicUpdates"] = false
    info["ConcertinoReleaseNotes"] = ["0.2.0-alpha.1": ["Alpha"], "0.2.0": ["Stable"]]
    try expect(release()?.label(in: .english) == "Version 0.2.0-alpha.1" && release()?.notes.map(\.id) == ["Alpha"] &&
               release()?.components == [0, 2, 0] && release()?.isPrerelease == true, "Preserve the development label and notes")
    for suffix in ["", "alpha.01", "alpha.0", "alpha.-1", "alpha.1x", "alpha.9999999999", "beta.1"] {
        info["ConcertinoPrerelease"] = suffix
        try expect(release() == nil, "Unexpected development suffix accepted")
    }
    info.removeValue(forKey: "ConcertinoPrerelease")
    info["CFBundleShortVersionString"] = "0.2.1"
    info["ConcertinoReleaseNotes"] = ["0.2.1": ["", " A ", "A", "B", "   "]]
    try expect(release()?.notes.map(\.id) == ["A", "B"], "Avoid duplicate rows and empty note keys")
    info["ConcertinoReleaseNotes"] = ["0.2.1": "Unstructured text"]
    try expect(release()?.notes.isEmpty == true, "Keep the entry even without notes")

    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()
    let plist = try Data(contentsOf: root.appendingPathComponent("Resources/Info.plist"))
    let package = try PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any]
    guard let package, let bundled = AppRelease(info: package), !bundled.notes.isEmpty,
          let releases = package["ConcertinoReleaseNotes"] as? [String: Any],
          let keys = releases[bundled.version] as? [String], keys == bundled.notes.map(\.id) else {
        throw AppCheckFailure("Include ordered, distinct What’s New entries for this version in Info.plist")
    }
    let services = package["NSBonjourServices"] as? [String] ?? []
    try expect(!services.contains("_concertino._tcp"),
               "The paused phone service must not be advertised by the Mac app")
    for language in AppLanguage.allCases {
        for note in bundled.notes {
            for key in [note.titleKey, note.detailKey] {
                let value = language.text(key)
                try expect(value != key && !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                           !value.contains(where: \.isNewline),
                           "Use a localized title and a single description per change in " + language.rawValue)
            }
        }
    }

    func check(_ tag: String = "0.1.0", name: String = "v0.1.0",
               status: Int = 200, draft: Bool = false, preview: Bool = false) -> ReleaseCheck {
        let data = try! JSONSerialization.data(withJSONObject: [
            "name": name, "tag_name": tag, "draft": draft, "prerelease": preview,
            "html_url": "https://example.invalid/"
        ])
        return ReleaseCheck.result(status: status, data: data, version: "0.1.0")
    }
    try expect(check() == .current && check("v0.1.0", name: "") == .current
               && check(name: "Concertino 0.1.0 (Build 99)") == .current,
               "Titles and local build numbers must not trigger an update for the same tag")
    try expect(check("v0.10.0", name: "v0.10.0") == .available(version: "0.10.0")
               && check("0.1.1") == .available(version: "0.1.1") && check("0.0.100") == .current,
               "Compare numeric versions with or without the v prefix")
    try expect(check(status: 404) == .noPublicRelease && check(status: 429) == .rateLimited
               && check(status: 403) == .failed && check(status: 500) == .failed
               && check(preview: true) == .failed && check(draft: true) == .failed
               && ReleaseCheck.result(status: 200, data: Data(), version: "0.1.0") == .failed,
               "Private, malformed, unavailable and prerelease responses must not claim the app is up to date")
    for tag in ["", "v1.0", "1.0.0-beta", "0.2..1", "0.-2.0", "https://example.invalid/1.0.0", "01.0.0"] {
        try expect(check(tag) == .failed, "Unexpected release tag format accepted")
    }
    try expect(ReleaseCheck.page.absoluteString == "https://github.com/YuzYoi/Concertino/releases/latest",
               "The upgrade destination must stay on the official releases page")

    try await checkPublicUpdates()
    try checkMihomoUpdates()
}

private func checkMihomoUpdates() throws {
    try checkMihomoCatalog()
    let latest = ReleaseCheck.available(version: "1.20.0")
    func status(_ local: String?, _ upstream: ReleaseCheck? = .current) -> MihomoUpdate {
        .resolve(installed: local, supported: "v1.19.35", upstream: upstream)
    }

    for hash in MihomoFiles.allowed where MihomoFiles.builds[hash] == MihomoFiles.version {
        try expect(MihomoUpdate.resolve(fingerprint: hash) == .current &&
                   MihomoUpdate.resolve(fingerprint: hash, upstream: .current) == .current,
                   "A different fingerprint at the same verified version must not offer a reinstall")
    }
    try expect(MihomoUpdate.resolve(fingerprint: MihomoFiles.official) == .current &&
               MihomoUpdate.resolve(fingerprint: nil, upstream: .current) == .unverified &&
               MihomoUpdate.resolve(fingerprint: "unknown", upstream: latest) == .unverified,
               "Upstream release metadata cannot authorize an unknown or missing core")
    try expect(status("1.19.35") == .current && status("v1.19.35", latest) == .upstreamOnly("1.20.0"),
               "An unsupported upstream version is informational only")
    for local in ["v1.9.99", "1.19.9", "v1.19.34"] {
        try expect(status(local, nil) == .upgrade && status(local) == .upgrade && status(local, latest) == .upgrade,
                   "A verified older core can advance to the tested version even when upstream has moved on")
    }
    for local in ["1.19.36", "v1.20.0", "2.0.0"] {
        try expect(status(local) == .newerInstalled && status(local, latest) == .newerInstalled,
                   "Never offer a downgrade")
    }
    for local in ["", "v1.19", "1.19.34-rc1", "v1.019.1"] {
        try expect(status(local) == .unverified, "Malformed versions cannot authorize a core replacement")
    }
    try expect(MihomoUpdate.resolve(installed: "1.0.0", supported: "v2.0.0-beta", upstream: .current) == .unverified,
               "An unrecognized target cannot authorize a core replacement")
    for local in ["1.19.34", "1.19.35"] {
        try expect(status(local, .rateLimited) == .rateLimited && status(local, .failed) == .failed &&
                   status(local, .noPublicRelease) == .failed,
                   "Failed release checks must not present a successful check or an installation")
    }
}

private func checkMihomoCatalog() throws {
    let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    let data = try Data(contentsOf: source.appendingPathComponent("docs/mihomo.json"))
    guard let signed = MihomoRelease(data) else {
        throw AppCheckFailure("The published Mihomo catalog must have a valid signature")
    }
    let seed = MihomoRelease.legacy
    let tag = String(signed.version.dropFirst())
    let available = ReleaseCheck.available(version: tag)
    let catalog = MihomoCatalog.resolve(data, upstream: available, seed: seed)
    try expect(catalog.target == signed && catalog.upstream == .current && signed.newer(than: seed.version),
               "A signed catalog must advance an older app without changing its built-in pin")
    let asset = "mihomo-darwin-\(VerifiedMihomo.architecture)-\(signed.version).gz"
    try expect(signed.url.absoluteString == "https://github.com/MetaCubeX/mihomo/releases/download/\(signed.version)/\(asset)",
               "Only the official native asset may be downloaded")
    try expect(MihomoCatalog.resolve(nil, upstream: available, seed: seed).target == seed &&
               MihomoCatalog.resolve(nil, upstream: available, seed: signed).target == signed,
               "A release announcement alone must never override the signed snapshot")
    try expect(MihomoCatalog.resolve(data, upstream: .rateLimited, seed: seed).target == signed &&
               MihomoCatalog.resolve(data, upstream: .rateLimited, seed: seed).upstream == .current,
               "A valid independent catalog still works when the news API has reached its limit")
    let latest = ReleaseCheck.available(version: "999999999.0.0")
    let news = MihomoCatalog.resolve(data, upstream: latest, seed: seed)
    try expect(news.upstream == latest && news.target == signed &&
               MihomoUpdate.resolve(installed: seed.version, supported: signed.version, upstream: news.upstream) == .upgrade &&
               MihomoUpdate.resolve(installed: signed.version, supported: seed.version, upstream: .current) == .newerInstalled,
               "Newer announcements and stale catalogs must not change the approved upgrade path")
    let envelope = try JSONDecoder().decode(MihomoManifest.Envelope.self, from: data)
    let release = envelope.release
    let swapped = MihomoManifest.Release(version: signed.version, arm64: release.amd64, amd64: release.arm64)
    let replaced = MihomoManifest.Release(version: "v999999999.0.0", arm64: release.arm64, amd64: release.amd64)
    let invalid: [Data] = [
        try JSONEncoder().encode(MihomoManifest.Envelope(release: swapped, signature: envelope.signature)),
        try JSONEncoder().encode(MihomoManifest.Envelope(release: replaced, signature: envelope.signature)),
        try JSONEncoder().encode(MihomoManifest.Envelope(release: release, signature: "")),
        data + Data(repeating: 32, count: MihomoManifest.limit), Data(), Data(data.dropLast(20))
    ]
    for bytes in invalid {
        let result = MihomoCatalog.resolve(bytes, upstream: available, seed: seed)
        try expect(result.upstream == .failed && result.target == seed && MihomoRelease(bytes) == nil,
                   "Reject unsigned, altered, truncated and oversized catalogs before offering any update")
    }
}

/// Simulate the public endpoints without contacting GitHub.
private func checkPublicUpdates() async throws {
    let sha = String(repeating: "a", count: 40)
    let repo = "https://api.github.com/repos/YuzYoi/Concertino/"
    let identifier = "io.github.idealstarry.concertino"
    let installed = AppRelease(info: ["CFBundleShortVersionString": "0.1.0", "CFBundleVersion": "99"])!
    func probe(_ build: String = "100", base: String = "0.1.0", tag: String = "0.1.0",
               appID: String? = nil, commit: String? = nil, status: Int = 200, remaining: String = "5",
               failAt index: Int = 0, redirect: Bool = false, draft: Bool = false, preview: Bool = false,
               oversized: Bool = false) async throws -> AppUpdate {
        let release = try JSONSerialization.data(withJSONObject: [
            "tag_name": tag, "prerelease": preview, "draft": draft, "html_url": "https://example.invalid/"
        ])
        let package = try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": appID ?? identifier,
            "CFBundleShortVersionString": base, "CFBundleVersion": build
        ], format: .xml, options: 0)
        let steps: [(String, String, Data)] = [
            ("releases/latest", "application/vnd.github+json", release),
            ("commits/" + tag, "application/vnd.github.sha", Data((commit ?? sha).utf8)),
            ("contents/Resources/Info.plist?ref=" + sha, "application/vnd.github.raw+json", package)
        ]
        var calls = 0, validRequests = true
        let result = await AppUpdate.check(installed: installed) { request in
            guard calls < steps.count else { validRequests = false; throw AppUpdate.Status.failed }
            let (path, accept, data) = steps[calls]
            guard let url = request.url, url.absoluteString == repo + path,
                  request.value(forHTTPHeaderField: "Accept") == accept,
                  request.value(forHTTPHeaderField: "Authorization") == nil,
                  request.value(forHTTPHeaderField: "Cookie") == nil else {
                validRequests = false
                throw AppUpdate.Status.failed
            }
            let atTarget = calls == index
            calls += 1
            let response = HTTPURLResponse(
                url: redirect && atTarget ? URL(string: "https://example.invalid/")! : url,
                statusCode: atTarget ? status : 200, httpVersion: nil, headerFields: ["X-RateLimit-Remaining": remaining]
            )!
            return (oversized && atTarget ? Data(repeating: 32, count: 1_048_577) + data : data, response)
        }
        try expect(validRequests && calls > 0, "Only query the public release, its exact tag and pinned package")
        if status != 200 || redirect || oversized {
            try expect(calls == index + 1, "Stop after a failed request without retrying or asking for credentials")
        }
        if result.status == .available || result.status == .current || result.status == .ahead {
            try expect(calls == 3 && result.commit == sha && result.version == base, "All metadata must match")
        } else {
            try expect(result.commit == nil && result.version == nil, "Never surface an unverified installation target")
        }
        return result
    }

    try expect(try await probe().status == .available, "Detect new builds under the same release tag")
    try expect(try await probe("99").status == .current, "Same build")
    try expect(try await probe("9").status == .ahead, "Never downgrade to an older build")
    try expect(try await probe(base: "0.0.9", tag: "v0.0.9").status == .ahead, "A higher build cannot downgrade versions")
    try expect(try await probe(base: "0.10.0", tag: "v0.10.0").status == .available, "Accept a newer release with a v prefix")
    try expect(try await probe("99", base: "0.2.0", tag: "0.2.0").status == .failed, "Reject reused builds")
    try expect(try await probe(base: "0.2.0").status == .failed, "Reject mismatched tags")
    try expect(try await probe("0100").status == .failed, "Reject invalid build numbers")
    try expect(try await probe(appID: "another.app").status == .failed, "Reject unrelated packages")
    try expect(try await probe(commit: "alpha").status == .failed, "Reject an unpinned commit")
    try expect(try await probe(draft: true).status == .failed, "Never use drafts")
    try expect(try await probe(preview: true).status == .failed, "Never use prereleases")
    try expect(try await probe(status: 404).status == .noPublicRelease, "No release yet")
    try expect(try await probe(status: 404, failAt: 2).status == .failed, "Missing metadata is a failed check")
    try expect(try await probe(status: 403, remaining: "0").status == .rateLimited, "Rate limit")
    try expect(try await probe(status: 429, failAt: 1).status == .rateLimited, "Rate limit at tag lookup")
    try expect(try await probe(status: 403).status == .failed, "Reject access failures")
    try expect(try await probe(redirect: true).status == .failed, "Reject unexpected redirects")
    try expect(try await probe(oversized: true).status == .failed, "Reject oversized payloads")
}
