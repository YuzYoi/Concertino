import Foundation
import Darwin
import CryptoKit
import ConcertinoCore

/// Everything that can contain a bearer URL, node credential or saved proxy
/// setting lives outside the app bundle in this user's private directory.
struct MihomoFiles: Sendable {
    static let shared = MihomoFiles(root: FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/io.github.idealstarry.concertino/Network", isDirectory: true))
    let root: URL
    var library: URL { root.appendingPathComponent("profiles.json") }
    var config: URL { root.appendingPathComponent("active.json") }
    var binary: URL { root.appendingPathComponent("mihomo") }
    var resume: URL { root.appendingPathComponent("resume.plist") }
    var receipt: URL { root.appendingPathComponent("system.plist") }
    var socket: String {
        let path = root.appendingPathComponent("m.sock").path
        guard path.utf8.count >= 104 else { return path }
        let key = Self.digest(Data(root.path.utf8)).prefix(10)
        return FileManager.default.temporaryDirectory.appendingPathComponent("c-\(key).sock").path
    }

    func prepare() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard lstat(root.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == getuid(), info.st_mode & 0o077 == 0 else { throw ProxyFailure.save }
    }

    /// A cancelled or superseded save must also discard the private staging file.
    private final class PendingFile: Sendable {
        let url: URL
        init(_ url: URL) { self.url = url }
        deinit { unlink(url.path) }

        func replace(_ destination: URL) throws {
            guard rename(url.path, destination.path) == 0 else { throw ProxyFailure.save }
        }
    }

    private func stage(_ data: Data, mode: mode_t = 0o600) throws -> PendingFile {
        try prepare()
        let temporary = root.appendingPathComponent(UUID().uuidString)
        let fd = open(temporary.path, O_EXCL | O_WRONLY | O_CREAT | O_NOFOLLOW | O_CLOEXEC, mode)
        guard fd >= 0 else { throw ProxyFailure.save }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        let pending = PendingFile(temporary)
        defer { try? file.close() }
        try file.write(contentsOf: data)
        try file.synchronize()
        return pending
    }

    func write(_ data: Data, to url: URL, mode: mode_t = 0o600) throws {
        try stage(data, mode: mode).replace(url)
    }

    private func libraryInfo() throws -> stat {
        try prepare()
        var info = stat()
        guard lstat(library.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid(), info.st_mode & 0o077 == 0 else { throw ProxyFailure.damaged }
        return info
    }

    /// Decode, encode and synchronize potentially large subscriptions off the main actor.
    /// The caller checks its in-memory copy before committing the file.
    func prepareUsageSave(_ next: ProxyLibrary, replacing previous: ProxyLibrary) async throws
        -> @Sendable () throws -> Void {
        let (saved, original) = try readLibrary()
        guard saved == previous else { throw ProxyFailure.changed }
        try Task.checkCancellation()
        let pending = try stage(JSONEncoder().encode(next))
        return {
            try Task.checkCancellation()
            let current = try libraryInfo()
            guard current.st_dev == original.st_dev, current.st_ino == original.st_ino,
                  current.st_size == original.st_size,
                  current.st_ctimespec.tv_sec == original.st_ctimespec.tv_sec,
                  current.st_ctimespec.tv_nsec == original.st_ctimespec.tv_nsec else { throw ProxyFailure.changed }
            try pending.replace(library)
        }
    }

    func load() throws -> ProxyLibrary {
        guard FileManager.default.fileExists(atPath: library.path) else { return ProxyLibrary() }
        return try readLibrary().0
    }

    private func readLibrary() throws -> (ProxyLibrary, stat) {
        let info = try libraryInfo()
        guard let data = try? Data(contentsOf: library),
              var value = try? JSONDecoder().decode(ProxyLibrary.self, from: data),
              Set(value.profiles.map(\.id)).count == value.profiles.count,
              value.profiles.isEmpty ? value.currentID == nil : value.current != nil,
              (1024...65535).contains(value.port) else { throw ProxyFailure.damaged }
        if let service = value.resumeService, UUID(uuidString: service) == nil { throw ProxyFailure.damaged }
        // Older libraries stored an explicitly enabled second listener alongside
        // external client state. Read only that local choice. Never carry ownership,
        // controller paths or any permission to resume a different system proxy.
        struct Previous: Decodable {
            struct Listener: Decodable {
                let port: Int
                let keepLocal: Bool?
                let resume: Bool
                let parked: Parked?
                struct Parked: Decodable {}
            }
            let existingProxy: Listener?
        }
        guard let previous = try? JSONDecoder().decode(Previous.self, from: data) else { throw ProxyFailure.damaged }
        if let old = previous.existingProxy {
            guard value.additionalPort == nil, old.parked == nil, !old.resume || value.resumeService == nil
            else { throw ProxyFailure.damaged }
            if old.keepLocal == true { value.additionalPort = old.port }
        }
        if let port = value.additionalPort {
            guard port != value.port, (1024...65535).contains(port) else { throw ProxyFailure.damaged }
        }
        do {
            for index in value.profiles.indices { try value.profiles[index].restoreGroupVisibility() }
        } catch { throw ProxyFailure.damaged }
        return (value, info)
    }

    func save(_ value: ProxyLibrary) throws {
        try write(JSONEncoder().encode(value), to: library)
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static let version = VerifiedMihomo.version
    static let architecture = VerifiedMihomo.architecture
    static let archiveDigest = VerifiedMihomo.archiveDigest
    static let official = VerifiedMihomo.official
    static let builds = VerifiedMihomo.builds
    static var allowed: [String] { builds.keys.sorted() }

    static func fingerprint(_ url: URL) -> String? {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size > 0, info.st_size < 100_000_000,
              let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        let hash = digest(data)
        return builds[hash] == nil ? nil : hash
    }

    static func trusted(_ url: URL) -> Bool { fingerprint(url) != nil }

    /// Check and recover local copies under the same lock as an update. Only
    /// an explicit user action may supply permission for a new download.
    func install(authorizeDownload: @MainActor @Sendable () throws -> Void = { throw ProxyFailure.coreRequired },
                 verifying: @MainActor @Sendable () -> Void = {}) async throws {
        let reservation = try reserveUpdate()
        defer { close(reservation) }
        try recoverPendingUpdate()
        if Self.trusted(binary) {
            if access(binary.path, X_OK) != 0 { try restoreExecutable(from: binary) }
            return
        }
        if Self.trusted(previous) {
            try restoreExecutable(from: previous)
            return
        }
        try Task.checkCancellation()
        try await authorizeDownload()
        try Task.checkCancellation()
        try await downloadOfficial(verifying: verifying)
    }

    /// Both the archive and the exact executable are pinned in the app.
    /// Release metadata can notify the user, never authorize an executable.
    func downloadOfficial(verifying: @MainActor @Sendable () -> Void = {}) async throws {
        try prepare()
        let file = "mihomo-darwin-\(Self.architecture)-\(Self.version).gz"
        let url = URL(string: "https://github.com/MetaCubeX/mihomo/releases/download/\(Self.version)/\(file)")!
        do {
            let session = Self.session(timeout: 600)
            defer { session.invalidateAndCancel() }
            let (download, response) = try await session.download(from: url)
            defer { try? FileManager.default.removeItem(at: download) }
            guard (response as? HTTPURLResponse)?.statusCode == 200, response.url?.scheme == "https",
                  try download.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0 <= 32_000_000 else { throw ProxyFailure.binary }
            try Task.checkCancellation()
            await verifying()
            try await installArchive(Data(contentsOf: download))
        } catch {
            try Task.checkCancellation()
            throw ProxyFailure.binary
        }
    }

    func installArchive(_ data: Data) async throws {
        try Task.checkCancellation()
        guard Self.digest(data) == Self.archiveDigest else { throw ProxyFailure.binary }
        let destination = root.appendingPathComponent(UUID().uuidString)
        let archive = destination.appendingPathExtension("gz")
        defer { unlink(archive.path); unlink(destination.path) }
        try write(data, to: archive)
        guard await VPSDiagnostics.run("/usr/bin/gzip", ["-d", archive.path], timeout: 30)?.0 == 0,
              Self.fingerprint(destination) == Self.official, chmod(destination.path, 0o700) == 0,
              !Task.isCancelled, rename(destination.path, binary.path) == 0 else { throw ProxyFailure.binary }
    }

    func seedGeoData(from source: URL) throws {
        for filename in ["Country.mmdb", "geoip.dat", "geosite.dat", "ASN.mmdb"] {
            let target = root.appendingPathComponent(filename)
            let file = source.appendingPathComponent(filename)
            var info = stat()
            guard !FileManager.default.fileExists(atPath: target.path), lstat(file.path, &info) == 0,
                  info.st_mode & S_IFMT == S_IFREG, info.st_size > 0, info.st_size < 100_000_000 else { continue }
            try write(Data(contentsOf: file), to: target)
        }
    }

    static func parse(_ input: URL, script: URL, name: String? = nil, url: URL? = nil) async throws -> ProxyProfile {
        let args = ["--disable-gems", script.path, "file", input.path]
        guard let (status, text) = await VPSDiagnostics.run("/usr/bin/ruby", args, timeout: 12),
              status == 0, !text.isEmpty else { throw ProxyFailure.invalid }
        do { return try ProxyProfile(imported: Data(text.utf8), name: name, url: url) }
        catch let error as ProxyFailure { throw error }
        catch { throw ProxyFailure.invalid }
    }

    private final class HTTPSOnly: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            guard let url = request.url, (try? ProxyProfile.subscriptionURL(url.absoluteString)) != nil else {
                completionHandler(nil)
                return
            }
            completionHandler(request)
        }
    }

    private static func session(timeout: TimeInterval) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 25
        config.timeoutIntervalForResource = timeout
        return URLSession(configuration: config, delegate: HTTPSOnly(), delegateQueue: nil)
    }

    private static func subscriptionRequest(_ url: URL) throws -> URLRequest {
        var request = URLRequest(url: try ProxyProfile.subscriptionURL(url.absoluteString))
        // Subscription services use Clash.Meta to select the Mihomo YAML
        // representation. A bare Mihomo user agent can return a URI list.
        request.setValue("Clash.Meta/\(Self.version) (Mihomo; Concertino)", forHTTPHeaderField: "User-Agent")
        return request
    }

    /// Use the same GET as a profile update because some providers omit the
    /// usage header on HEAD. Cancel the body without saving or importing it.
    static func fetchUsage(_ url: URL) async throws -> ProxyQuota? {
        let request = try subscriptionRequest(url)
        let session = session(timeout: 15)
        defer { session.invalidateAndCancel() }
        do {
            let (_, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  http.url?.scheme == "https" else { throw ProxyFailure.download }
            return http.value(forHTTPHeaderField: "subscription-userinfo").map(ProxyQuota.init(header:))
        } catch { throw ProxyFailure.download }
    }

    func fetch(_ url: URL, name: String, script: URL) async throws -> ProxyProfile {
        let request = try Self.subscriptionRequest(url)
        let session = Self.session(timeout: 45)
        let file = root.appendingPathComponent(UUID().uuidString)
        defer { session.invalidateAndCancel(); unlink(file.path) }
        do {
            let (stream, result) = try await session.bytes(for: request)
            guard let http = result as? HTTPURLResponse, http.statusCode == 200,
                  http.url?.scheme == "https", http.expectedContentLength <= 12_582_912 else { throw ProxyFailure.download }
            var data = Data()
            for try await byte in stream {
                guard data.count < 12_582_912 else { throw ProxyFailure.download }
                data.append(byte)
            }
            try write(data, to: file)
            var profile = try await Self.parse(file, script: script, name: name, url: url)
            if let header = http.value(forHTTPHeaderField: "subscription-userinfo") {
                profile.quota = ProxyQuota(header: header)
            }
            return profile
        } catch let error as ProxyFailure { throw error }
        catch { throw ProxyFailure.download }
    }
}
