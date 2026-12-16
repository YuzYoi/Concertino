import Foundation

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

    private static func components(_ tag: String) -> [Int]? {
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

    static func check(version: String) async -> Self { await check(version: version, at: endpoint) }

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
