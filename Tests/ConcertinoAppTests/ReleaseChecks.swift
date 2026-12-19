import Foundation
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

func checkUpdates() throws {
    let suite = "Concertino.UpdateChecks." + UUID().uuidString
    let prefs = UserDefaults(suiteName: suite)!
    defer { prefs.removePersistentDomain(forName: suite) }
    try expect(UpdateChannel.load(prefs, checkout: true) == .beta &&
               UpdateChannel.load(prefs, checkout: false) == .stable, "Source builds follow alpha by default")
    prefs.set("stable", forKey: UpdateChannel.key)
    try expect(UpdateChannel.load(prefs, checkout: true) == .stable, "Respect a saved Stable choice")
    prefs.set("bogus", forKey: UpdateChannel.key)
    try expect(UpdateChannel.load(prefs, checkout: true) == .beta, "Ignore corrupt channel names")
    try expect(AppUpdate.validCommit(String(repeating: "a", count: 40)) &&
               !AppUpdate.validCommit("alpha") && !AppUpdate.validCommit(String(repeating: "-", count: 40)),
               "Only a pinned commit can start an installation")
    var info: [String: Any] = [
        "CFBundleShortVersionString": "0.1.0", "CFBundleVersion": "52",
        "ConcertinoReleaseNotes": ["0.1.0": ["Old"], "0.1.0-alpha.52": ["First", "Second"], "0.2.0": ["New"]]
    ]
    func release() -> AppRelease? { AppRelease(info: info) }
    try expect(release()?.publicUpdates == false && release()?.label(in: .english) == "Version 0.1.0-alpha.52" &&
               release()?.notes.map(\.id) == ["First", "Second"], "Show ordered entries for this exact alpha offline")
    info["CFBundleVersion"] = "53"
    try expect(release()?.label(in: .english) == "Version 0.1.0-alpha.53" &&
               release()?.label(in: .simplifiedChinese) == "版本 0.1.0-alpha.53" &&
               release()?.label(in: .traditionalChinese) == "版本 0.1.0-alpha.53" &&
               release()?.label(in: .japanese) == "バージョン 0.1.0-alpha.53" &&
               release()?.notes.isEmpty == true && release()?.publicUpdates == false,
               "Increasing the build cannot reuse an older alpha’s notes or remove the menu")
    for value in ["0", "52.1", "-1", "052", ""] {
        info["CFBundleVersion"] = value
        try expect(release() == nil, "An invalid build must not enable updates")
    }
    info["CFBundleVersion"] = "53"
    info["ConcertinoPublicUpdates"] = true
    try expect(release()?.publicUpdates == false && release()?.label(in: .english) == "Version 0.1.0-alpha.53",
               "Publishing the repository alone does not change the baseline")
    info["CFBundleShortVersionString"] = "0.2.0"
    info["ConcertinoPublicUpdates"] = false
    try expect(release()?.publicUpdates == false, "A local version bump cannot enable public updates")
    info["ConcertinoPublicUpdates"] = true
    try expect(release()?.publicUpdates == true && release()?.label(in: .english) == "Version 0.2.0" &&
               release()?.notes.map(\.id) == ["New"],
               "Show only this public version’s notes")
    info["CFBundleShortVersionString"] = "0.2.1"
    info["ConcertinoReleaseNotes"] = ["0.2.1": ["", " A ", "A", "B", "   "]]
    try expect(release()?.notes.map(\.id) == ["A", "B"], "Avoid duplicate rows and empty note keys")
    info["ConcertinoReleaseNotes"] = ["0.2.1": "Unstructured text"]
    try expect(release()?.publicUpdates == true && release()?.notes.isEmpty == true, "Keep the entry even without notes")

    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()
    let plist = try Data(contentsOf: root.appendingPathComponent("Resources/Info.plist"))
    let package = try PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any]
    guard let package, let bundled = AppRelease(info: package), !bundled.notes.isEmpty,
          let releases = package["ConcertinoReleaseNotes"] as? [String: Any],
          let keys = releases[bundled.version] as? [String], keys == bundled.notes.map(\.id) else {
        throw AppCheckFailure("Include ordered, distinct What’s New entries for this version in Info.plist")
    }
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
    try expect(ReleaseCheck.page.absoluteString == "https://github.com/idealstarry/Concertino/releases/latest",
               "The upgrade destination must stay on the official releases page")

    try checkMihomoUpdates()
}

private func checkMihomoUpdates() throws {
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
