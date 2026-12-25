import CryptoKit
import Darwin
import Foundation
import Security

/// The GUI can request an update only for itself. A separate process keeps the
/// relay alive across the swap and independently verifies the requested commit.
enum PublicInstaller {
    struct Candidate: Sendable {
        let directory: URL
        let app: URL
        let info: Data
    }

    struct Release: Sendable {
        let url: URL
        let size: Int
        let digest: String
        let info: Data
    }

    private struct Asset: Decodable {
        let name: String
        let size: Int
        let state: String
        let digest: String?
        let browser_download_url: String
    }
    private struct Assets: Decodable { let assets: [Asset] }
    private struct ObjectID: Decodable { let type: String; let sha: String }
    private struct Ref: Decodable { let ref: String; let object: ObjectID }
    private struct Tag: Decodable { let tag: String; let object: ObjectID; let message: String }

    static let supported = canInstall(at: Bundle.main.bundleURL)

    /// A mounted image, a translocated app or a copy owned by another account
    /// must use the release page. Never elevate permissions or change ownership.
    static func canInstall(at app: URL) -> Bool {
        let fm = FileManager.default
        let directories = [URL(fileURLWithPath: "/Applications"), fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications")]
        guard getuid() == geteuid(), getuid() != 0,
              directories.contains(where: { $0.appendingPathComponent("Concertino.app").path == app.path }),
              app.resolvingSymlinksInPath().path == app.path,
              fm.isWritableFile(atPath: app.path) else { return false }
        for url in [app, app.appendingPathComponent("Contents")] {
            var s = stat()
            guard lstat(url.path, &s) == 0, s.st_mode & S_IFMT == S_IFDIR,
                  s.st_uid == getuid(), s.st_mode & 0o022 == 0, access(url.path, W_OK | X_OK) == 0 else { return false }
        }
        return validSignature(of: app)
    }

    static func validSignature(of app: URL) -> Bool {
        var code: SecStaticCode?
        var info: CFDictionary?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckNestedCode | kSecCSCheckAllArchitectures), nil) == errSecSuccess,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let fields = info as? [String: Any],
              fields[kSecCodeInfoIdentifier as String] as? String == "io.github.idealstarry.concertino",
              fields[kSecCodeInfoTeamIdentifier as String] == nil,
              let flags = fields[kSecCodeInfoFlags as String] as? NSNumber,
              flags.uint32Value & SecCodeSignatureFlags.adhoc.rawValue != 0 else { return false }
        return true
    }

    static func start(commit: String, allowReconnect: Bool = false) async -> AppUpdate {
        guard AppUpdate.validCommit(commit), supported, let executable = Bundle.main.executableURL else {
            return AppUpdate(status: .stopped)
        }
        return await Task.detached(priority: .utility) {
            let worker = Process()
            worker.executableURL = executable
            worker.arguments = ["--apply-release", String(getpid()), commit] + (allowReconnect ? ["--reconnect"] : [])
            worker.currentDirectoryURL = FileManager.default.temporaryDirectory
            worker.standardInput = FileHandle.nullDevice
            worker.standardOutput = FileHandle.nullDevice
            worker.standardError = FileHandle.nullDevice
            do { try worker.run() } catch { return AppUpdate(status: .stopped) }
            worker.waitUntilExit()
            // A successful install terminates the calling app before this point.
            switch worker.terminationStatus {
            case 2: return AppUpdate(status: .changed)
            case 3: return AppUpdate(status: .buildFailed)
            default: return AppUpdate(status: .stopped)
            }
        }.value
    }

    static func verifiedRelease(commit: String) async throws -> Release {
        guard let installed = AppRelease.current,
              let key = Bundle.main.infoDictionary?["ConcertinoUpdatePublicKey"] as? String else {
            throw AppUpdate.Status.buildFailed
        }
        return try await AppUpdate.withClient { fetch in
            try await verifiedRelease(commit: commit, installed: installed, publicKey: key, fetch: fetch)
        }
    }

    /// The public key comes from the running copy. Never trust a replacement key
    /// in the offered package. The annotated tag binds both source and DMG.
    static func verifiedRelease(commit: String, installed: AppRelease, publicKey: String,
                                fetch: AppUpdate.Fetch) async throws -> Release {
        guard AppUpdate.validCommit(commit) else { throw AppUpdate.Status.changed }
        let decoder = JSONDecoder()
        let latest = try await AppUpdate.read("releases/latest", fetch: fetch)
        guard let tag = ReleaseCheck.publishedTag(in: latest) else { throw AppUpdate.Status.changed }
        let ref = try decoder.decode(Ref.self, from: await AppUpdate.read("git/ref/tags/" + tag, fetch: fetch))
        guard ref.ref == "refs/tags/" + tag, ref.object.type == "tag", AppUpdate.validCommit(ref.object.sha)
        else { throw AppUpdate.Status.changed }
        let annotated = try decoder.decode(Tag.self, from: await AppUpdate.read("git/tags/" + ref.object.sha, fetch: fetch))
        guard annotated.tag == tag, annotated.object.type == "commit", annotated.object.sha == commit
        else { throw AppUpdate.Status.changed }
        let info = try await AppUpdate.read("contents/Resources/Info.plist?ref=" + commit,
                                            format: "application/vnd.github.raw+json", fetch: fetch)
        guard let plist = try PropertyListSerialization.propertyList(from: info, format: nil) as? [String: Any],
              let revision = AppRelease(info: plist), !revision.isPrerelease,
              ReleaseCheck.components(tag) == revision.components,
              !revision.components.lexicographicallyPrecedes(installed.components),
              revision.buildNumber > installed.buildNumber else { throw AppUpdate.Status.changed }
        let name = "Concertino-\(revision.version)-arm64.dmg"
        let files = try decoder.decode(Assets.self, from: latest).assets.filter { $0.name == name }
        let prefix = "Concertino-Update-Signature: "
        let lines = annotated.message.split(whereSeparator: \.isNewline)
        let destination = "https://github.com/\(ReleaseCheck.repository)/releases/download/\(tag)/\(name)"
        guard files.count == 1, let file = files.first, file.state == "uploaded",
              (1...134_217_728).contains(file.size), file.browser_download_url == destination,
              let url = URL(string: destination), let digest = file.digest, digest.hasPrefix("sha256:"),
              lines.filter({ $0.hasPrefix(prefix) }).count == 1,
              let last = lines.last, last.hasPrefix(prefix) else { throw AppUpdate.Status.buildFailed }
        let hash = String(digest.dropFirst(7))
        guard UpdateSignature.verify(publicKey: publicKey, signature: String(last.dropFirst(prefix.count)),
                                     tag: tag, commit: commit, info: info, name: name, size: file.size, digest: hash)
        else { throw AppUpdate.Status.buildFailed }
        return Release(url: url, size: file.size, digest: hash, info: info)
    }

    /// Start mounting only after authenticating both the release record and
    /// the exact bytes on disk. Keep the old app serving until staging is done.
    static func prepare(installed: URL, commit: String) async throws -> Candidate {
        guard canInstall(at: installed) else { throw AppUpdate.Status.stopped }
        let release = try await verifiedRelease(commit: commit)
        try Task.checkCancellation()
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let image = scratch.appendingPathComponent("Concertino.dmg")
        // rmdir cannot cross a mount if hdiutil is interrupted or a volume remains busy.
        defer { try? fm.removeItem(at: image); rmdir(scratch.path) }
        try await download(release, to: image)
        try Task.checkCancellation()
        return try stage(image: image, release: release, installed: installed)
    }

    private final class AssetTransfer: NSObject, URLSessionDownloadDelegate {
        let release: Release
        let destination: URL
        let result: AsyncStream<Bool>.Continuation

        init(_ release: Release, to destination: URL, result: AsyncStream<Bool>.Continuation) {
            self.release = release
            self.destination = destination
            self.result = result
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                        totalBytesExpectedToWrite: Int64) {
            if totalBytesWritten > release.size || totalBytesExpectedToWrite > release.size {
                downloadTask.cancel()
            }
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didFinishDownloadingTo location: URL) {
            var st = stat()
            guard let http = downloadTask.response as? HTTPURLResponse, http.statusCode == 200,
                  http.url == release.url || PublicInstaller.assetHost(http.url),
                  http.expectedContentLength == -1 || http.expectedContentLength == release.size,
                  lstat(location.path, &st) == 0, st.st_mode & S_IFMT == S_IFREG,
                  st.st_size == release.size, st.st_uid == getuid() else { return }
            // URLSession removes its temporary file when this callback returns.
            do {
                try FileManager.default.moveItem(at: location, to: destination)
                result.yield(true)
            } catch { result.yield(false) }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            result.finish()
        }

        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            let allowed = response.url == task.originalRequest?.url && response.url?.host == "github.com"
                && PublicInstaller.assetHost(request.url)
            completionHandler(allowed ? request : nil)
        }
    }

    static func assetHost(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https", url.host == "release-assets.githubusercontent.com",
              url.user == nil, url.password == nil, url.port == nil, url.fragment == nil else { return false }
        return true
    }

    static func download(_ release: Release, to destination: URL) async throws {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 300
        let (results, completion) = AsyncStream<Bool>.makeStream()
        let transfer = AssetTransfer(release, to: destination, result: completion)
        let session = URLSession(configuration: config, delegate: transfer, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: release.url)
        request.setValue("Concertino", forHTTPHeaderField: "User-Agent")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        // Explicit download tasks deliver progress to the delegate, so even
        // a response without a length header is cancelled as soon as it exceeds the limit.
        try Task.checkCancellation()
        session.downloadTask(with: request).resume()
        var result = results.makeAsyncIterator()
        let saved = await result.next()
        try Task.checkCancellation()
        guard saved == true else { throw AppUpdate.Status.buildFailed }
    }

    static func verify(image: URL, release: Release) throws {
        let fd = open(image.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw AppUpdate.Status.buildFailed }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG,
              st.st_size == release.size else { throw AppUpdate.Status.buildFailed }
        var hash = SHA256()
        var remaining = release.size
        while remaining > 0 {
            try Task.checkCancellation()
            try autoreleasepool {
                guard let part = try handle.read(upToCount: min(remaining, 1_048_576)), !part.isEmpty
                else { throw AppUpdate.Status.buildFailed }
                remaining -= part.count
                hash.update(data: part)
            }
        }
        guard try handle.read(upToCount: 1)?.isEmpty != false,
              hash.finalize().map({ String(format: "%02x", $0) }).joined() == release.digest
        else { throw AppUpdate.Status.buildFailed }
    }

    private static func diskImage(_ arguments: [String]) throws {
        let command = Process()
        command.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        command.arguments = arguments
        command.standardInput = FileHandle.nullDevice
        command.standardOutput = FileHandle.nullDevice
        command.standardError = FileHandle.nullDevice
        try command.run()
        command.waitUntilExit()
        guard command.terminationReason == .exit, command.terminationStatus == 0
        else { throw AppUpdate.Status.buildFailed }
    }

    static func stage(image: URL, release: Release, installed: URL) throws -> Candidate {
        try verify(image: image, release: release)
        let fm = FileManager.default
        let mount = image.deletingLastPathComponent().appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: mount, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { rmdir(mount.path) }
        try diskImage(["attach", "-quiet", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", mount.path, image.path])
        var mounted = true
        defer { if mounted { try? diskImage(["detach", "-quiet", mount.path]) } }
        let source = mount.appendingPathComponent("Concertino.app", isDirectory: true)
        guard source.resolvingSymlinksInPath().path == source.path else { throw AppUpdate.Status.buildFailed }
        let dir = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: installed,
                             create: true).resolvingSymlinksInPath()
        var ready = false
        defer { if !ready { try? fm.removeItem(at: dir) } }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        let copy = dir.appendingPathComponent("Concertino.app", isDirectory: true)
        try fm.copyItem(at: source, to: copy)
        try diskImage(["detach", "-quiet", mount.path])
        mounted = false
        try Task.checkCancellation()
        guard validSignature(of: copy), copy.resolvingSymlinksInPath().path == copy.path,
              try Data(contentsOf: copy.appendingPathComponent("Contents/Info.plist")) == release.info
        else { throw AppUpdate.Status.buildFailed }
        ready = true
        return Candidate(directory: dir, app: copy, info: release.info)
    }
}
