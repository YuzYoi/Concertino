import Foundation
import Security

/// Every installation follows the latest published release. Checking never downloads a package.
struct AppUpdate: Decodable, Equatable, Sendable {
    enum Status: String, Decodable, Error {
        case current, ahead, available, noPublicRelease, rateLimited, failed
        case preparing, changed, signing, buildFailed, stopped
    }
    let status: Status
    var version: String?
    var commit: String?

    /// Only offer a source rebuild for an Apple Development signed checkout.
    /// The installer separately verifies that the exact private key is available.
    static let supportsLocalInstall: Bool = {
        let app = Bundle.main.bundleURL
        let build = app.deletingLastPathComponent()
        guard app.lastPathComponent == "Concertino.app", build.lastPathComponent == "build",
              FileManager.default.fileExists(atPath: build.deletingLastPathComponent().appendingPathComponent(".git").path)
        else { return false }
        var code: SecCode?, rule: SecRequirement?
        let requirement = #"anchor apple generic and identifier "io.github.idealstarry.concertino" and certificate leaf[subject.CN] = "Apple Development:"*"#
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(requirement as CFString, [], &rule) == errSecSuccess, let rule
        else { return false }
        return SecCodeCheckValidity(code, [], rule) == errSecSuccess
    }()

    static func check() async -> Self {
        guard let installed = AppRelease.current else { return Self(status: .failed) }
        return await check(installed: installed)
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    typealias Fetch = (URLRequest) async throws -> (Data, HTTPURLResponse)

    static func withClient<T>(limit: Int = 1_048_576, _ operation: (Fetch) async throws -> T) async rethrows -> T {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        let session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        return try await operation { request in
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else { throw Status.failed }
            guard http.statusCode == 200 else { return (Data(), http) }
            var data = Data()
            for try await byte in bytes {
                guard data.count < limit else { throw Status.failed }
                data.append(byte)
            }
            return (data, http)
        }
    }

    static func read(_ path: String, format: String = "application/vnd.github+json",
                     fetch: Fetch) async throws -> Data {
        try Task.checkCancellation()
        guard let url = URL(string: path, relativeTo: ReleaseCheck.api)?.absoluteURL else { throw Status.failed }
        var request = URLRequest(url: url)
        request.setValue("Concertino", forHTTPHeaderField: "User-Agent")
        request.setValue(format, forHTTPHeaderField: "Accept")
        request.setValue("2026-03-10", forHTTPHeaderField: "X-GitHub-Api-Version")
        let (data, response) = try await fetch(request)
        guard response.url == url, data.count <= 1_048_576 else { throw Status.failed }
        switch response.statusCode {
        case 200: return data
        case 404 where path == "releases/latest": throw Status.noPublicRelease
        case 429: throw Status.rateLimited
        case 403 where response.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0":
            throw Status.rateLimited
        default: throw Status.failed
        }
    }

    static func check(installed: AppRelease) async -> Self {
        await withClient { fetch in await check(installed: installed, fetch: fetch) }
    }

    static func check(installed: AppRelease, fetch: Fetch) async -> Self {
        do {
            let release = try await read("releases/latest", fetch: fetch)
            guard let ref = ReleaseCheck.publishedTag(in: release) else { throw Status.failed }
            // Read metadata at the resolved commit so the local installer can verify the exact same revision.
            let revision = try await read("commits/" + ref, format: "application/vnd.github.sha", fetch: fetch)
            let commit = String(decoding: revision, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard validCommit(commit) else { throw Status.failed }
            let data = try await read("contents/Resources/Info.plist?ref=" + commit,
                                      format: "application/vnd.github.raw+json", fetch: fetch)
            guard let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  info["CFBundleIdentifier"] as? String == "io.github.idealstarry.concertino",
                  let remote = AppRelease(info: info), !remote.isPrerelease,
                  ReleaseCheck.components(ref) == remote.components else { throw Status.failed }

            // A new build can replace the same version, but an older release can never be an upgrade.
            let status: Status
            if remote.components.lexicographicallyPrecedes(installed.components) {
                status = .ahead
            } else if remote.buildNumber > installed.buildNumber {
                status = .available
            } else if remote.components != installed.components {
                throw Status.failed
            } else {
                status = remote.buildNumber == installed.buildNumber ? .current : .ahead
            }
            return Self(status: status, version: remote.version, commit: commit)
        } catch let status as Status {
            return Self(status: status)
        } catch {
            return Self(status: .failed)
        }
    }

    static func install(commit: String, allowReconnect: Bool = false) async -> Self {
        guard validCommit(commit) else { return Self(status: .stopped) }
        guard supportsLocalInstall else { return await PublicInstaller.start(commit: commit, allowReconnect: allowReconnect) }
        // Authenticate the release revision before allowing the checkout to build any code.
        do {
            _ = try await PublicInstaller.verifiedRelease(commit: commit)
        } catch let status as Status {
            return Self(status: status)
        } catch {
            return Self(status: .buildFailed)
        }
        let arguments = ["install", commit, String(ProcessInfo.processInfo.processIdentifier)] +
            (allowReconnect ? ["--reconnect"] : [])
        let failed = Self(status: .stopped)
        guard let script = AppResources.bundle.url(forResource: "AppUpdates", withExtension: "py", subdirectory: "Probe")
        else { return failed }
        // The helper has bounded fetches and returns one small status object, never credentials.
        // Once a relay owns traffic, its lifetime is independent of this process and dialog.
        return await Task.detached(priority: .utility) {
            let command = Process(), pipe = Pipe()
            command.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            command.arguments = ["-I", "-B", script.path] + arguments
            command.currentDirectoryURL = FileManager.default.temporaryDirectory
            command.standardInput = FileHandle.nullDevice
            command.standardOutput = pipe
            command.standardError = FileHandle.nullDevice
            do {
                try command.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                command.waitUntilExit()
                guard command.terminationStatus == 0, data.count <= 1024 else { return failed }
                let reply = try JSONDecoder().decode(Self.self, from: data)
                switch reply.status {
                case .changed, .buildFailed, .stopped, .signing, .rateLimited, .failed:
                    return Self(status: reply.status)
                default:
                    return failed
                }
            } catch { return failed }
        }.value
    }

    static func validCommit(_ value: String) -> Bool {
        value.utf8.count == 40 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}
