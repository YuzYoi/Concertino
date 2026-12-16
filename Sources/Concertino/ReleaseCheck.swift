import Foundation

/// All packages derive the same version from the numeric macOS bundle keys.
/// Checking GitHub remains an explicit opt-in for a future public version.
struct AppRelease {
    static let current = AppRelease(info: Bundle.main.infoDictionary ?? [:])
    let version: String
    let canCheckForUpdates: Bool
    let notes: [Note]

    func label(in language: AppLanguage) -> String { language.text("Version %@", version) }

    struct Note: Identifiable, Equatable {
        let id: String
        var titleKey: String { id + ".title" }
        var detailKey: String { id + ".detail" }
    }

    init?(info: [String: Any]) {
        guard let base = info["CFBundleShortVersionString"] as? String,
              !base.hasPrefix("v"), let parts = ReleaseCheck.components(base) else { return nil }
        canCheckForUpdates = info["ConcertinoPublicUpdates"] as? Bool == true &&
            [0, 1, 0].lexicographicallyPrecedes(parts)
        if canCheckForUpdates {
            version = base
        } else {
            guard let build = info["CFBundleVersion"] as? String,
                  let number = Int(build), number > 0, String(number) == build else { return nil }
            version = base + "-alpha." + build
        }
        let releases = info["ConcertinoReleaseNotes"] as? [String: Any]
        let ids = releases?[version] as? [String] ?? []
        var seen = Set<String>()
        notes = ids.compactMap { value in
            let id = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, seen.insert(id).inserted else { return nil }
            return Note(id: id)
        }
    }
}

/// A user-initiated check of the public release. No GitHub account or background agent.
enum ReleaseCheck: Equatable {
    case available(version: String)
    case current, noPublicRelease, rateLimited, failed

    static let page = URL(string: "https://github.com/idealstarry/Concertino/releases/latest")!
    static let endpoint = URL(string: "https://api.github.com/repos/idealstarry/Concertino/releases/latest")!

    private struct Release: Decodable {
        let tag_name: String
        let draft: Bool
        let prerelease: Bool
    }

    fileprivate static func components(_ tag: String) -> [Int]? {
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { Int($0) }
        guard numbers.count == 3, numbers.allSatisfy({ $0 >= 0 }),
              numbers.map(String.init).joined(separator: ".") == version else { return nil }
        return numbers
    }

    static func result(status: Int, data: Data, version: String) -> Self {
        switch status {
        case 404: return .noPublicRelease
        case 429: return .rateLimited
        case 200: break
        default: return .failed
        }
        guard let release = try? JSONDecoder().decode(Release.self, from: data),
              !release.draft, !release.prerelease,
              let local = components(version), let remote = components(release.tag_name) else { return .failed }
        // CFBundleVersion identifies a local build. A release is identified by its version tag.
        guard local.lexicographicallyPrecedes(remote) else { return .current }
        return .available(version: remote.map(String.init).joined(separator: "."))
    }

    static func checkApp() async -> Self {
        guard let release = AppRelease.current, release.canCheckForUpdates else { return .noPublicRelease }
        return await check(version: release.version, at: endpoint)
    }

    static func checkMihomo() async -> Self {
        await check(version: MihomoFiles.version, at: URL(string: "https://api.github.com/repos/MetaCubeX/mihomo/releases/latest")!)
    }

    private static func check(version: String, at endpoint: URL) async -> Self {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: endpoint)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Concertino", forHTTPHeaderField: "User-Agent")
        request.setValue("2026-03-10", forHTTPHeaderField: "X-GitHub-Api-Version")
        do {
            let (data, response) = try await session.data(for: request)
            guard let response = response as? HTTPURLResponse, response.url == endpoint else { return .failed }
            if response.statusCode == 403, response.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0" {
                return .rateLimited
            }
            return result(status: response.statusCode, data: data, version: version)
        } catch {
            return .failed
        }
    }
}

/// The local fingerprint identifies a trusted build. Only the version tested
/// with this Concertino release can be an upgrade target. GitHub supplies news.
enum MihomoUpdate: Equatable {
    case current, upgrade, newerInstalled, unverified
    case upstreamOnly(String)
    case rateLimited, failed

    static func resolve(fingerprint: String?, upstream: ReleaseCheck? = nil) -> Self {
        resolve(installed: fingerprint.flatMap { MihomoFiles.builds[$0] },
                supported: MihomoFiles.version, upstream: upstream)
    }

    static func resolve(installed: String?, supported: String, upstream: ReleaseCheck?) -> Self {
        guard let installed, let local = ReleaseCheck.components(installed),
              let target = ReleaseCheck.components(supported) else { return .unverified }
        if target.lexicographicallyPrecedes(local) { return .newerInstalled }
        switch upstream {
        case .rateLimited: return .rateLimited
        case .noPublicRelease, .failed: return .failed
        case .current, .available, nil: break
        }
        if local.lexicographicallyPrecedes(target) { return .upgrade }
        if case .available(let version) = upstream { return .upstreamOnly(version) }
        return .current
    }
}
