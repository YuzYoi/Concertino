import AppKit
import Darwin
import Foundation
import Security
import SystemConfiguration
import ConcertinoCore

/// Direct HTTP and SOCKS probes check the listener. A separate request with
/// no proxy override checks which endpoint a new macOS client actually uses.
final class SystemRouteProbe: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var port: Int?

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        guard metrics.transactionMetrics.count == 1, let hop = metrics.transactionMetrics.first,
              hop.isProxyConnection, hop.remoteAddress == "127.0.0.1" || hop.remoteAddress == "::1"
        else { return }
        lock.withLock { port = hop.remotePort }
    }

    static func verify(port: Int) async throws {
        for host in ["www.gstatic.com", "cp.cloudflare.com"] {
            try Task.checkCancellation()
            let config = URLSessionConfiguration.ephemeral
            config.urlCache = nil
            config.httpCookieStorage = nil
            config.urlCredentialStorage = nil
            config.timeoutIntervalForResource = 6
            let probe = SystemRouteProbe()
            let client = URLSession(configuration: config, delegate: probe, delegateQueue: nil)
            defer { client.invalidateAndCancel() }
            let url = URL(string: "https://\(host)/generate_204")!
            if let (_, response) = try? await client.data(from: url),
               (response as? HTTPURLResponse)?.statusCode == 204,
               probe.lock.withLock({ probe.port == port }) { return }
        }
        throw ProxyFailure.connectivity
    }
}

/// The installed app can only service a request from the running copy of
/// itself. The separate development launcher retains the checkout workflow.
#if CONCERTINO_LOCAL_RELAUNCH
@main
#endif
@MainActor
struct RelaunchConcertino {
    static let files = MihomoFiles.shared
    static let bundleID = "io.github.idealstarry.concertino"
    static let fm = FileManager.default

    struct ReleaseRequest: Equatable {
        let parent: pid_t
        let commit: String
        let allowReconnect: Bool

        init?(_ args: [String], parentPID: pid_t, uid: uid_t, effectiveUID: uid_t) {
            guard args.count == 3 || (args.count == 4 && args.last == "--reconnect"),
                  args[0] == "--apply-release", parentPID > 1,
                  args[1] == String(parentPID), uid != 0, uid == effectiveUID,
                  AppUpdate.validCommit(args[2]) else { return nil }
            parent = parentPID
            commit = args[2]
            allowReconnect = args.count == 4
        }
    }

    enum WorkerFailure: Int32, Error {
        case releaseChanged = 2, verification = 3, stopped = 4

        static func preparing(_ error: Error) -> Self {
            if error as? AppUpdate.Status == .changed || error as? ProxyFailure == .changed { return .releaseChanged }
            if error as? AppUpdate.Status == .stopped || error is CancellationError { return .stopped }
            return .verification
        }
    }

    #if !CONCERTINO_LOCAL_RELAUNCH
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        guard let request = ReleaseRequest(args, parentPID: getppid(), uid: getuid(), effectiveUID: geteuid())
        else { exit(WorkerFailure.stopped.rawValue) }
        serve(release: true) { try await apply(request) }
    }

    #else
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        if MihomoRuntime.runWorker(args) { return }
        let root = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
        var installed = root.appendingPathComponent("build/Concertino.app")
        var requester: pid_t?
        let reconnect = args.last == "--reconnect"
        let command = reconnect ? Array(args.dropLast()) : args
        if command.count == 3, command[0] == "--install-from-menu", let pid = pid_t(command[1]), pid > 1 {
            let target = URL(fileURLWithPath: command[2]).standardizedFileURL
            let build = target.deletingLastPathComponent()
            guard target.lastPathComponent == "Concertino.app", build.lastPathComponent == "build",
                  fm.fileExists(atPath: build.deletingLastPathComponent().appendingPathComponent(".git").path)
            else { exit(64) }
            installed = target
            requester = pid
        } else if args != ["--check"] && command != ["--install"] { exit(64) }
        serve(release: false) {
            let staged = root.appendingPathComponent(".build/local-update/Concertino.app")
            let lock = try claimUpdate()
            defer { close(lock) }
            let job = try Installation(installed: installed, staged: staged, origin: requester == nil ? .console : .menu,
                                       expectedInfo: Data(contentsOf: root.appendingPathComponent("Resources/Info.plist")))
            let old = try owner(of: job.installed, package: job.before, pid: requester)
            try await run(job, old: old, install: args != ["--check"], allowReconnect: reconnect)
        }
    }
    #endif

    private static func serve(release: Bool, _ operation: @escaping @MainActor () async throws -> Void) {
        _ = umask(0o077)
        signal(SIGHUP, SIG_IGN)
        signal(SIGPIPE, SIG_IGN)
        setbuf(stdout, nil)
        let app = NSApplication.shared
        guard app.setActivationPolicy(.prohibited) || app.activationPolicy() == .prohibited
        else { exit(release ? WorkerFailure.stopped.rawValue : 1) }
        Task {
            do { try await operation(); exit(0) }
            catch {
                if release { exit(((error as? WorkerFailure) ?? .stopped).rawValue) }
                if case UpdateConnections.Failure.inUse = error {
                    print("Update paused. The proxy still has open connections. Retry when idle or explicitly choose to reconnect.")
                } else if case UpdateConnections.Failure.unavailable = error {
                    print("Update paused. Could not verify the proxy's active connections.")
                } else if case ProxyFailure.connectivity = error {
                    print("Update stopped: Could not verify connectivity through the proxy.")
                } else {
                    print("Update stopped:", (error as? ProxyFailure)?.message ?? "Local verification failed.")
                }
                exit(1)
            }
        }
        app.run()
    }

    private static func claimUpdate() throws -> Int32 {
        guard ProxyBackground.consoleUser else { throw ProxyFailure.changed }
        try files.prepare()
        let flag = files.root.appendingPathComponent("relaunch.lock")
        let fd = open(flag.path, O_WRONLY | O_CLOEXEC | O_CREAT | O_NOFOLLOW | O_NONBLOCK, 0o600)
        guard fd >= 0 else { throw ProxyFailure.save }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
              info.st_nlink == 1, info.st_mode & 0o077 == 0, flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            throw ProxyFailure.changed
        }
        return fd
    }

    private static func apply(_ request: ReleaseRequest) async throws {
        let installed = Bundle.main.bundleURL.standardizedFileURL
        guard getppid() == request.parent, PublicInstaller.canInstall(at: installed) else { throw WorkerFailure.stopped }
        let before = try Package.read(installed, publicDestination: true)
        let old = try authenticate(request, installed: installed, before: before)
        let lock = try claimUpdate()
        defer { close(lock) }
        try requireCleanState()
        let candidate: PublicInstaller.Candidate
        do { candidate = try await PublicInstaller.prepare(installed: installed, commit: request.commit) }
        catch { throw WorkerFailure.preparing(error) }
        let staging = try Staging(directory: candidate.directory, app: candidate.app, installed: installed)
        var operation: Installation?
        defer { if operation?.state.canCleanUp != false { staging.cleanUp() } }
        _ = try authenticate(request, installed: installed, before: before)
        let job: Installation
        do {
            job = try Installation(installed: installed, staged: candidate.app, origin: .release,
                                   expectedInfo: candidate.info)
        } catch { throw WorkerFailure.verification }
        operation = job
        guard before == job.before else { throw WorkerFailure.stopped }
        try await run(job, old: old, install: true, allowReconnect: request.allowReconnect)
    }

    /// No path, URL, package or code requirement is supplied by the caller.
    private static func authenticate(_ request: ReleaseRequest, installed: URL, before: Package) throws -> NSRunningApplication {
        var worker: SecCode?
        guard getppid() == request.parent, before.signer == .adHoc, ProxyBackground.consoleUser,
              Bundle.main.executableURL?.standardizedFileURL.path == installed.appendingPathComponent("Contents/MacOS/Concertino").path,
              SecCodeCopySelf([], &worker) == errSecSuccess, let worker,
              verifies(worker, package: before) else { throw ProxyFailure.changed }
        return try owner(of: installed, package: before, pid: request.parent)
    }

    static func apps() -> [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).filter {
            $0.processIdentifier != getpid() && $0.activationPolicy != .prohibited && !$0.isTerminated
        }
    }

    private static func verifies(_ code: SecCode, package: Package) -> Bool {
        guard let requirement = TunnelRegistration(uid: getuid(), client: package.cdhash) else { return false }
        return TunnelRegistration.matches(code, requirement.requirement)
    }

    private static func owner(of url: URL, package: Package, pid: pid_t?) throws -> NSRunningApplication {
        let active = apps()
        guard active.count == 1, let app = active.first, app.isFinishedLaunching,
              app.processIdentifier > 1, pid == nil || app.processIdentifier == pid,
              app.bundleURL?.standardizedFileURL.path == url.standardizedFileURL.path,
              app.executableURL?.standardizedFileURL.path == url.appendingPathComponent("Contents/MacOS/Concertino").standardizedFileURL.path
        else { throw ProxyFailure.changed }
        let process = app.processIdentifier
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        var code: SecCode?
        let attributes = [kSecGuestAttributePid as String: NSNumber(value: process)] as CFDictionary
        guard proc_pidinfo(process, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_uid == getuid(), info.pbi_ruid == getuid(),
              SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code,
              verifies(code, package: package), !app.isTerminated else { throw ProxyFailure.changed }
        return app
    }

    enum Origin { case console, menu, release }
    enum Signer: Equatable {
        case adHoc, team(String)

        init?(flags: UInt32, team: String?) {
            if flags & SecCodeSignatureFlags.adhoc.rawValue != 0 {
                guard team == nil else { return nil }
                self = .adHoc
            } else {
                guard let team, team.utf8.count == 10 else { return nil }
                self = .team(team)
            }
        }
    }

    struct Directory: Equatable {
        let device: dev_t
        let inode: ino_t

        init(_ url: URL, privateOnly: Bool = false) throws {
            var s = stat()
            guard lstat(url.path, &s) == 0, s.st_mode & S_IFMT == S_IFDIR, s.st_uid == getuid(),
                  s.st_mode & (privateOnly ? 0o077 : 0o022) == 0, access(url.path, W_OK | X_OK) == 0
            else { throw ProxyFailure.invalid }
            device = s.st_dev
            inode = s.st_ino
        }

        func openVerified(_ url: URL) throws -> Int32 {
            let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { throw ProxyFailure.changed }
            var s = stat()
            guard fstat(fd, &s) == 0, s.st_dev == device, s.st_ino == inode,
                  s.st_uid == getuid(), s.st_mode & 0o022 == 0 else {
                close(fd)
                throw ProxyFailure.changed
            }
            return fd
        }
    }

    /// Only the verified, private replacement directory can be removed. A
    /// different folder at the same path is never ours to clean up.
    struct Staging {
        let directory, app: URL
        let folder, bundle: Directory

        init(directory: URL, app: URL, installed: URL) throws {
            let path = directory.standardizedFileURL.path
            guard directory.isFileURL, app.isFileURL, directory.path == path,
                  app.path == directory.appendingPathComponent("Concertino.app").path,
                  !installed.path.hasPrefix(path + "/"), !path.hasPrefix(installed.path + "/"),
                  path != installed.path else { throw ProxyFailure.invalid }
            self.directory = directory
            self.app = app
            folder = try Directory(directory, privateOnly: true)
            bundle = try Directory(app)
            let target = try Directory(installed)
            guard folder.device == target.device, bundle.device == target.device,
                  folder != target, bundle != target else { throw ProxyFailure.invalid }
        }

        func cleanUp() {
            guard (try? Directory(directory, privateOnly: true)) == folder,
                  (try? Directory(app)) == bundle else { return }
            try? FileManager.default.removeItem(at: app)
            rmdir(directory.path)
        }
    }

    @MainActor struct Package: Equatable {
        let build: Int
        let version: [Int]
        let digest: String
        let info: Data
        let cdhash: String
        let signer: Signer

        static func signature(_ url: URL) throws -> (Signer, String) {
            var code: SecStaticCode?, info: CFDictionary?
            let strict = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckNestedCode | kSecCSCheckAllArchitectures)
            guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
                  SecStaticCodeCheckValidity(code, strict, nil) == errSecSuccess,
                  let hash = TunnelRegistration.hash(of: code, identifier: bundleID),
                  SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
                  let fields = info as? [String: Any], let flags = fields[kSecCodeInfoFlags as String] as? NSNumber,
                  let signer = Signer(flags: flags.uint32Value, team: fields[kSecCodeInfoTeamIdentifier as String] as? String)
            else { throw ProxyFailure.invalid }
            guard case .team(let team) = signer else { return (signer, hash) }
            var rule: SecRequirement?
            guard let registration = TunnelRegistration(uid: getuid(), client: team),
                  SecRequirementCreateWithString(registration.requirement as CFString, [], &rule) == errSecSuccess,
                  let rule, SecStaticCodeCheckValidity(code, [], rule) == errSecSuccess else { throw ProxyFailure.invalid }
            return (signer, hash)
        }

        static func read(_ url: URL, publicDestination: Bool = false) throws -> Self {
            if publicDestination {
                // /Applications itself is generally owned by root and writable by admin.
                guard PublicInstaller.canInstall(at: url) else { throw ProxyFailure.invalid }
            } else { _ = try Directory(url.deletingLastPathComponent()) }
            _ = try Directory(url)
            _ = try Directory(url.appendingPathComponent("Contents"))
            let executable = url.appendingPathComponent("Contents/MacOS/Concertino")
            let data = try Data(contentsOf: url.appendingPathComponent("Contents/Info.plist"))
            guard let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  info["CFBundleIdentifier"] as? String == bundleID, info["CFBundleExecutable"] as? String == "Concertino",
                  let release = AppRelease(info: info), info["ConcertinoReleaseDate"] is Date
            else { throw ProxyFailure.invalid }
            let (signer, hash) = try signature(url)
            return Self(build: release.buildNumber, version: release.components,
                        digest: MihomoFiles.digest(try Data(contentsOf: executable)), info: data,
                        cdhash: hash, signer: signer)
        }

        func accepts(_ next: Package, from origin: Origin, expectedInfo: Data) -> Bool {
            guard next.build > build, !next.version.lexicographicallyPrecedes(version), next.info == expectedInfo else {
                return false
            }
            switch (origin, signer, next.signer) {
            case (.release, .adHoc, .adHoc): return true
            case (.release, _, _): return false
            case (.console, .adHoc, _): return true
            case (_, .team(let old), .team(let new)): return old == new
            default: return false
            }
        }
    }

    /// Keep the running app's outer bundle directory in place. The old
    /// Contents remain the rollback copy until the replacement is stable.
    @MainActor final class Installation {
        enum State {
            case prepared, swapped, rolledBack, ready, recovered
            var canCleanUp: Bool { self == .prepared || self == .ready || self == .recovered }
        }
        let installed, staged: URL
        let before, next: Package
        let origin: Origin
        private let originalRoot, candidateRoot: Directory
        private let originalContents, candidateContents: Directory
        private let inspect: @MainActor (URL, Bool) throws -> Package
        private(set) var state = State.prepared

        init(installed: URL, staged: URL, origin: Origin, expectedInfo: Data,
             inspect: @escaping @MainActor (URL, Bool) throws -> Package = {
                 try Package.read($0, publicDestination: $1)
             }) throws {
            self.installed = installed
            self.staged = staged
            self.origin = origin
            self.inspect = inspect
            originalRoot = try Directory(installed)
            candidateRoot = try Directory(staged)
            originalContents = try Directory(installed.appendingPathComponent("Contents"))
            candidateContents = try Directory(staged.appendingPathComponent("Contents"))
            guard originalRoot.device == candidateRoot.device, originalRoot != candidateRoot,
                  originalContents.device == originalRoot.device, candidateContents.device == candidateRoot.device,
                  originalContents != candidateContents else { throw ProxyFailure.save }
            before = try inspect(installed, origin == .release)
            next = try inspect(staged, false)
            guard before.accepts(next, from: origin, expectedInfo: expectedInfo) else { throw ProxyFailure.invalid }
        }

        func verify() throws {
            let replaced = state == .swapped || state == .ready
            guard try Directory(installed) == originalRoot, try Directory(staged) == candidateRoot,
                  try inspect(installed, origin == .release) == (replaced ? next : before),
                  try inspect(staged, false) == (replaced ? before : next),
                  try Directory(installed.appendingPathComponent("Contents")) == (replaced ? candidateContents : originalContents),
                  try Directory(staged.appendingPathComponent("Contents")) == (replaced ? originalContents : candidateContents)
            else { throw ProxyFailure.changed }
        }

        func exchange() throws {
            guard state == .prepared || state == .swapped else { throw ProxyFailure.changed }
            try verify()
            // Resolve both parents once. A concurrent rename must not redirect
            // the exchange into a different bundle between verification and swap.
            let destination = try originalRoot.openVerified(installed)
            defer { close(destination) }
            let source = try candidateRoot.openVerified(staged)
            defer { close(source) }
            guard renameatx_np(destination, "Contents", source, "Contents", UInt32(RENAME_SWAP)) == 0
            else { throw ProxyFailure.save }
            state = state == .prepared ? .swapped : .rolledBack
            try verify()
        }

        func confirm() throws {
            try verify()
            switch state {
            case .swapped: state = .ready
            case .rolledBack, .prepared: state = .recovered
            default: throw ProxyFailure.changed
            }
        }
    }

    /// Subscribe before requesting quit. AppKit can lag behind the process
    /// exit event. No polling of an NSRunningApplication cache gates launch.
    static func quit(_ old: NSRunningApplication, handback: UpdateRelay.Handback,
                     relayActive: Bool = false) async throws {
        let queue = kqueue()
        guard queue >= 0 else { throw ProxyFailure.start }
        defer { close(queue) }
        var event = kevent(ident: UInt(old.processIdentifier), filter: Int16(EVFILT_PROC),
                           flags: UInt16(EV_ADD | EV_ONESHOT), fflags: UInt32(NOTE_EXIT), data: 0, udata: nil)
        guard kevent(queue, &event, 1, nil, 0, nil) == 0, !old.isTerminated, old.terminate()
        else { throw ProxyFailure.changed }
        handback.requestedQuit(of: old.processIdentifier)
        let start = ContinuousClock.now
        var timeout = timespec()
        try await waitForQuit(relayActive: relayActive, elapsed: { start.duration(to: .now) }) {
            let count = kevent(queue, nil, 0, &event, 1, &timeout)
            if count < 0 && errno != EINTR { throw ProxyFailure.changed }
            return count == 1 && event.fflags & UInt32(NOTE_EXIT) != 0
        }
    }

    // With a verified relay handling new traffic, allow AppKit to finish
    // asynchronous network cleanup before falling back to the old build.
    static func waitForQuit(relayActive: Bool, elapsed: () -> Duration,
                            pause: () async throws -> Void = { try await Task.sleep(for: .milliseconds(15)) },
                            exited: () throws -> Bool) async throws {
        let limit = Duration.seconds(relayActive ? 90 : 18)
        repeat {
            if try exited() { return }
            try await pause()
        } while elapsed() < limit
        throw ProxyFailure.changed
    }

    /// A timeout does not cancel AppKit's .terminateLater. Keep the receipt
    /// out of reach of both the outgoing and the replacement app until their
    /// shutdown has finished. Never send a second quit or settings request.
    static func finishQuit(pid: pid_t, handback: UpdateRelay.Handback, request: () async throws -> Void,
                           terminated: () -> Bool, referenced: () -> Bool, restore: () throws -> Void,
                           pause: () async throws -> Void = { try await Task.sleep(for: .seconds(1)) }) async throws -> Bool {
        do { try await request() }
        catch {
            guard handback.quitting == pid else {
                try restore()
                throw error
            }
            print("Quit not confirmed. Keeping the relay active without further quit or settings requests.")
            while !terminated() && referenced() { try await pause() }
            guard terminated() else { throw error }
            try restore()
            guard referenced() else { throw error }
            return false
        }
        try restore()
        return true
    }

    /// After NOTE_EXIT, AppKit can still report the exiting PID briefly.
    /// Never wait through an unexpected app taking over the same bundle.
    static func waitForRemoval(of pid: pid_t, owners: () -> [pid_t]) async throws {
        try await waitForHealth(running: { true }, timeout: .seconds(2)) {
            let current = owners()
            if current == [pid] { throw ProxyFailure.start }
            if !current.isEmpty { throw ProxyFailure.changed }
        }
    }

    @MainActor final class Launch {
        var result: NSRunningApplication?
        var failed = false
        private var requested = false

        // Launch Services can complete after our timeout. In that case no
        // second launch or rollback is safe until the first one is resolved.
        var canRecover: Bool {
            !requested || (result?.isTerminated ?? failed)
        }

        func open(_ url: URL, relay: UpdateRelay? = nil) async throws -> NSRunningApplication {
            guard !requested else { throw ProxyFailure.changed }
            let options = NSWorkspace.OpenConfiguration()
            options.activates = false
            options.addsToRecentItems = false
            options.createsNewApplicationInstance = true
            if let relay { options.environment = [UpdateRelay.key: relay.argument] }
            requested = true
            NSWorkspace.shared.openApplication(at: url, configuration: options) { app, error in
                Task { @MainActor in
                    self.result = app
                    self.failed = app == nil || error != nil
                }
            }
            let end = ContinuousClock.now.advanced(by: .seconds(12))
            while result == nil && !failed && ContinuousClock.now < end {
                try await Task.sleep(for: .milliseconds(20))
            }
            guard !failed, let result, result.bundleURL?.standardizedFileURL.path == url.standardizedFileURL.path,
                  !result.isTerminated else { throw ProxyFailure.start }
            return result
        }
    }

    /// Opening a bundle is not a readiness signal. Even an idle GUI must
    /// finish launching and survive a short interval before retiring its backup.
    static func confirmLaunch(running: () -> Bool, ready: () -> Bool, verify: () throws -> Void,
                              settle: () async throws -> Void = { try await Task.sleep(for: .seconds(3)) }) async throws {
        try await waitForHealth(running: running) {
            guard ready() else { throw ProxyFailure.start }
        }
        try verify()
        try await settle()
        try Task.checkCancellation()
        guard running(), ready() else { throw ProxyFailure.start }
        try verify()
    }

    private static func confirmLaunch(_ app: NSRunningApplication, job: Installation, package: Package) async throws {
        try await confirmLaunch(running: { !app.isTerminated }, ready: { app.isFinishedLaunching }) {
            _ = try owner(of: job.installed, package: package, pid: app.processIdentifier)
        }
    }

    static func health(_ library: ProxyLibrary, owner: pid_t) async throws {
        func checkOwner() throws {
            guard try files.load() == library else { throw ProxyFailure.changed }
            guard ProxyBackground.listenerOwner(library.port) == owner,
                  library.additionalPort.map({ ProxyBackground.listenerOwner($0) == owner }) ?? true
            else { throw ProxyFailure.port }
        }
        try checkOwner()
        guard let profile = library.current else { throw ProxyFailure.missingProfile }
        guard let api = MihomoController.local(configured: files.socket),
              let state = try? await api.state(), let groups = try? await api.groups()
        else { throw ProxyFailure.start }
        guard api.isCurrent, state.port == library.port, !state.allowLAN, state.tun?.enable != true,
              state.mode == profile.mode.rawValue else { throw ProxyFailure.changed }
        // Mihomo binds its ports before MihomoRuntime.ready has restored the
        // user's selectors. Never test or hand back a different route.
        guard groups.allSatisfy({ profile.selected[$0.name] == nil || profile.selected[$0.name] == $0.selected })
        else { throw ProxyFailure.start }
        let reachable = await MihomoFiles.reachable(port: library.port)
        try Task.checkCancellation()
        try checkOwner()
        guard api.isCurrent else { throw ProxyFailure.changed }
        guard reachable else {
            print("The local listener is ready but its HTTP/SOCKS probe failed.")
            throw ProxyFailure.connectivity
        }
    }

    /// Retry only read-only checks. Launch, quit and system settings writes
    /// stay outside this loop, even when the network is temporarily offline.
    static func waitForHealth(running: () -> Bool, timeout: Duration = .seconds(15),
                              check: () async throws -> Void) async throws {
        let limit = ContinuousClock.now.advanced(by: timeout)
        var lastFailure = ProxyFailure.start
        var retriedNetwork = false
        while running(), ContinuousClock.now < limit {
            try Task.checkCancellation()
            do {
                try await check()
                try Task.checkCancellation()
                guard running() else { break }
                return
            } catch ProxyFailure.start {
                lastFailure = .start
                try await Task.sleep(for: .milliseconds(100))
            } catch ProxyFailure.connectivity where !retriedNetwork {
                lastFailure = .connectivity
                retriedNetwork = true
                try await Task.sleep(for: .seconds(1))
            }
        }
        throw running() ? lastFailure : ProxyFailure.start
    }

    static func waitUntilServing(_ app: NSRunningApplication, library: ProxyLibrary) async throws {
        let local = LocalProxyHandoff()
        try await waitForHealth(running: { !app.isTerminated }) {
            guard local.listening(library.port), library.additionalPort.map(local.listening) ?? true
            else { throw ProxyFailure.start }
            try await health(library, owner: app.processIdentifier)
        }
    }

    /// Hold a private local listener until the service has actually moved
    /// back. A failed or partial transfer must not strand a protocol.
    @MainActor struct Route {
        let service: SystemProxy.Service
        let library: ProxyLibrary
        let relay: UpdateRelay
        let transfer: SystemProxy.Receipt
        let saved: URL
        let original: [String: Any]
        let local = LocalProxyHandoff()
        let handback = UpdateRelay.Handback()

        func confirm(_ port: Int) throws {
            guard SystemProxy.primary() == service, try local.read(service.id).commonPort == port,
                  let live = SCDynamicStoreCopyProxies(nil) as? [String: Any],
                  SystemProxy.matches(live, port: port), local.listening(port) else { throw ProxyFailure.changed }
        }

        func waitFor(_ port: Int) async throws {
            for _ in 0..<60 {
                if (try? confirm(port)) != nil { return }
                try await Task.sleep(for: .milliseconds(50))
            }
            throw ProxyFailure.changed
        }

        func holdForQuit() throws {
            try confirm(relay.port)
            guard let live = SCDynamicStoreCopyProxies(nil) as? [String: Any],
                  try !fm.contentsOfDirectory(atPath: files.root.path).contains(where: { $0.hasPrefix("tun-") })
            else { throw ProxyFailure.changed }
            try relay.holdReceipt(files.receipt, backup: saved, live: live, local: local)
        }

        func receipt() throws {
            try relay.restoreReceipt(files.receipt, backup: saved)
        }

        func retire(_ app: NSRunningApplication) async throws -> Bool {
            try holdForQuit()
            do {
                return try await finishQuit(pid: app.processIdentifier, handback: handback,
                    request: { try await quit(app, handback: handback, relayActive: true) },
                    terminated: { app.isTerminated }, referenced: { referenced }, restore: receipt)
            } catch {
                // If the user moved away from the relay during a delayed quit,
                // the app may still read its receipt. Keep a private copy only.
                if !fm.fileExists(atPath: files.receipt.path) { preserveBackup() }
                throw error
            }
        }

        func preserveBackup() {
            let backup = files.root.appendingPathComponent("relaunch-" + UUID().uuidString + ".plist")
            if link(saved.path, backup.path) == 0 {
                print("Exit record changed. Kept a private backup for recovery.")
            }
        }

        /// If the app is switched back on during a stalled handoff, it can
        /// record the temporary listener as the proxy to restore on quit.
        /// Only replace that exact snapshot, never a different client's edit.
        func protectExitReceipt(in store: MihomoFiles, verifyOwner: () throws -> Void) throws -> Bool {
            guard let current = try SystemProxy.receipt(store),
                  current.port == library.port, current.service == service.id,
                  let prior = try PropertyListSerialization.propertyList(from: current.previous,
                        format: nil) as? [String: Any], SystemProxy.matches(prior, port: relay.port)
            else { return false }
            var temporary = original
            for kind in SystemProxy.protocols { temporary[kind + "Port"] = relay.port }
            let expected = try SystemProxy.capture(temporary, service: service.id, enabled: true, port: library.port)
            let bytes = try Data(contentsOf: saved)
            let old = try PropertyListDecoder().decode(SystemProxy.Receipt.self, from: bytes)
            guard relay.port != library.port, current.sameSettings(as: expected),
                  relay.receiptHash == MihomoFiles.digest(bytes), old.service == service.id,
                  old.port == library.port, BackgroundProxyChange.eligible(old)
            else { throw ProxyFailure.changed }
            try verifyOwner()
            guard try SystemProxy.receipt(store) == current else { throw ProxyFailure.changed }
            // Swap, don't truncate. If a competing write won, put it back.
            let other = store.root.appendingPathComponent("relaunch-" + UUID().uuidString + ".plist")
            guard link(saved.path, other.path) == 0 else { throw ProxyFailure.save }
            func exchange() throws {
                guard renameatx_np(AT_FDCWD, other.path, AT_FDCWD, store.receipt.path, UInt32(RENAME_SWAP)) == 0
                else { throw ProxyFailure.save }
            }
            try exchange()
            guard let moved = try? Data(contentsOf: other),
                  (try? PropertyListDecoder().decode(SystemProxy.Receipt.self, from: moved)) == current
            else {
                if try Data(contentsOf: store.receipt) == bytes { try exchange() }
                throw ProxyFailure.changed
            }
            try fm.removeItem(at: other)
            return true
        }

        func redirect() async throws {
            try confirm(library.port)
            guard try files.load() == library, try Data(contentsOf: files.receipt) == Data(contentsOf: saved),
                  ProxyBackground.listenerOwner(relay.port) == getpid(),
                  NSDictionary(dictionary: try local.read(service.id).settings).isEqual(to: original)
            else { throw ProxyFailure.changed }
            try local.transfer(transfer, restoring: false)
            try await waitFor(relay.port)
            guard ProxyBackground.listenerOwner(relay.port) == getpid(),
                  await MihomoFiles.reachable(port: relay.port) else { throw ProxyFailure.connectivity }
            try await SystemRouteProbe.verify(port: relay.port)
            try confirm(relay.port)
        }

        func returnService(to app: NSRunningApplication) async throws {
            guard !app.isTerminated, SystemProxy.primary() == service,
                  ProxyBackground.listenerOwner(library.port) == app.processIdentifier else { throw ProxyFailure.changed }
            try receipt()
            try handback.run(owner: app.processIdentifier) { try local.transfer(transfer, restoring: true) }
            try await waitFor(library.port)
            guard NSDictionary(dictionary: try local.read(service.id).settings).isEqual(to: original)
            else { throw ProxyFailure.changed }
            try confirm(library.port)
            guard !app.isTerminated, ProxyBackground.listenerOwner(library.port) == app.processIdentifier
            else { throw ProxyFailure.changed }
        }

        var ports: [Int] { [library.port, library.additionalPort].compactMap { $0 } }

        // Finish and verify the installation before waiting on clients.
        // This is also the last step on a failed or rolled-back handoff.
        func drain(_ runtime: MihomoRuntime) async {
            await UpdateConnections.drain(busy: {
                if referenced { return true }
                return try await UpdateConnections.inUse(relay.port)
            }, serving: {
                guard await runtime.running else { return false }
                if referenced { return true }
                return local.listening(library.port)
            })
        }

        var referenced: Bool {
            guard let snapshot = try? local.read(service.id) else { return true }
            guard let live = SCDynamicStoreCopyProxies(nil) as? [String: Any] else { return true }
            let current = LocalProxyHandoff.Snapshot(name: "", settings: live)
            return snapshot.references(relay.port) || current.references(relay.port)
        }
    }

    private static func checkOriginal(_ old: NSRunningApplication, job: Installation) throws {
        guard !old.isTerminated, job.origin != .release || getppid() == old.processIdentifier else {
            throw ProxyFailure.changed
        }
        try requireCleanState()
        try job.verify()
        _ = try owner(of: job.installed, package: job.before, pid: old.processIdentifier)
    }

    static func replace(old: NSRunningApplication, job: Installation, route: Route,
                        allowReconnect: Bool) async throws {
        let originalPID = old.processIdentifier
        let launch = Launch()
        func verifyReplacement(_ app: NSRunningApplication) throws {
            guard !app.isTerminated, app.processIdentifier != originalPID, job.state == .swapped,
                  try files.load() == route.library else { throw ProxyFailure.changed }
            try job.verify()
            _ = try owner(of: job.installed, package: job.next, pid: app.processIdentifier)
        }
        do {
            _ = NSWorkspace.shared
            try checkOriginal(old, job: job)
            try await route.redirect()
            try checkOriginal(old, job: job)
            // A connection can arrive between preflight and the route change.
            // On refusal the recovery path returns traffic to the original app.
            try await UpdateConnections.check(route.ports, allowReconnect: allowReconnect)
            print("Temporary listener verified. Requesting normal quit.")
            guard try files.load() == route.library else { throw ProxyFailure.changed }
            let start = ContinuousClock.now
            guard try await route.retire(old) else { throw ProxyFailure.changed }
            let exited = ContinuousClock.now
            try await waitForRemoval(of: originalPID) { apps().map(\.processIdentifier) }
            try requireCleanState()
            guard try files.load() == route.library else { throw ProxyFailure.changed }
            try job.exchange()
            let app = try await launch.open(job.installed, relay: route.relay)
            print("Replacement started", exited.duration(to: .now), "after exit")
            try await confirmLaunch(app, job: job, package: job.next)
            try await waitUntilServing(app, library: route.library)
            try verifyReplacement(app)
            try await route.returnService(to: app)
            try verifyReplacement(app)
            try job.confirm()
            print("Running build", job.next.build, "on original ports. Verified both protocols in", start.duration(to: .now))
        } catch {
            // A timed-out settings writer may still finish. Keep both listeners
            // available and never send its request a second time.
            guard !route.handback.attempted, (error as? ProxyFailure) != .authorization else { throw error }
            print("Rechecking local service before recovery.")
            if let app = apps().first, ProxyBackground.listenerOwner(route.library.port) == app.processIdentifier {
                if let replacement = launch.result {
                    guard replacement.processIdentifier == app.processIdentifier else { throw ProxyFailure.changed }
                    try verifyReplacement(replacement)
                } else {
                    guard app.processIdentifier == originalPID, job.state == .prepared else { throw ProxyFailure.changed }
                    try checkOriginal(old, job: job)
                }
                try await health(route.library, owner: app.processIdentifier)
                try await route.returnService(to: app)
                if let failure = error as? ProxyFailure, failure == .connectivity || failure == .start,
                   let replacement = launch.result {
                    try verifyReplacement(replacement)
                    try job.confirm()
                    print("Running build", job.next.build, "on original ports. Both protocols verified on retry.")
                    return
                }
            } else if route.referenced {
                if let replacement = launch.result, !replacement.isTerminated {
                    try verifyReplacement(replacement)
                    _ = try await route.retire(replacement)
                }
                guard launch.canRecover else { throw ProxyFailure.changed }
                try await waitForRemoval(of: launch.result?.processIdentifier ?? originalPID) { apps().map(\.processIdentifier) }
                guard apps().isEmpty, try files.load() == route.library else { throw ProxyFailure.changed }
                try await recoverPrevious(route: route, job: job)
            }
            throw error
        }
    }

    /// After a crash the worker reaps the core but cannot delete active.json
    /// on the GUI's behalf. Never remove a file or signal a process here.
    /// Only accept our exact, private render once the lock and ports are free.
    static func runtimeReleased(in store: MihomoFiles, library: ProxyLibrary,
                                portFree: (Int) -> Bool = MihomoRuntime.portFree) throws -> Bool {
        var held = [Int32]()
        defer { for fd in held { close(fd) } }
        do {
            for lease in [MihomoRuntime.Lease.app, .worker] {
                let fd = try MihomoRuntime.claim(lease, in: store, create: false)
                if fd >= 0 { held.append(fd) }
            }
        } catch ProxyFailure.port { return false }
        catch { throw ProxyFailure.changed }
        guard portFree(library.port), library.additionalPort.map(portFree) ?? true else { return false }
        let fd = open(store.config.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        if fd < 0, errno == ENOENT { return true }
        guard fd >= 0 else { throw ProxyFailure.changed }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid(), info.st_mode & 0o077 == 0, info.st_nlink == 1,
              let profile = library.current else { throw ProxyFailure.changed }
        let expected = try profile.render(port: library.port, socket: store.socket, extraPort: library.additionalPort)
        var now = stat()
        guard info.st_size == expected.count, try file.read(upToCount: expected.count + 1) == expected,
              lstat(store.config.path, &now) == 0, now.st_dev == info.st_dev, now.st_ino == info.st_ino,
              now.st_size == info.st_size, now.st_mode == info.st_mode, now.st_nlink == 1
        else { throw ProxyFailure.changed }
        return true
    }

    static func recoverPrevious(route: Route, job: Installation) async throws {
        let before = job.before
        // A worker finishing an in-flight service request can outlive the GUI.
        // The temporary listener stays available throughout the wait.
        try await waitForHealth(running: { apps().isEmpty }, timeout: .seconds(40)) {
            guard try runtimeReleased(in: files, library: route.library) else { throw ProxyFailure.start }
        }
        guard apps().isEmpty, try files.load() == route.library,
              try !fm.contentsOfDirectory(atPath: files.root.path).contains(where: { $0.hasPrefix("tun-") }),
              ProxyBackground.listenerOwner(route.relay.port) == getpid() else { throw ProxyFailure.changed }
        try requireCleanState()
        try route.confirm(route.relay.port)
        if job.state == .swapped { try job.exchange() }
        try job.verify()
        try route.receipt()
        // Pre-72 clients reject a relay without login resumption. As with
        // pre-47 clients, hold the exit receipt only while the old core boots.
        let legacy = route.library.needsLegacyLaunch(build: before.build, service: route.service.id)
        if legacy {
            guard !fm.fileExists(atPath: files.config.path), unlink(files.receipt.path) == 0
            else { throw ProxyFailure.changed }
        }
        defer { if legacy { try? route.receipt() } }
        let app = try await Launch().open(job.installed, relay: route.relay)
        if legacy {
            for _ in 0..<250 {
                if fm.fileExists(atPath: files.config.path) || app.isTerminated { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            try route.receipt()
        }
        try await confirmLaunch(app, job: job, package: before)
        try await waitUntilServing(app, library: route.library)
        try job.verify()
        guard try files.load() == route.library else { throw ProxyFailure.changed }
        _ = try owner(of: job.installed, package: before, pid: app.processIdentifier)
        try await route.returnService(to: app)
        try job.confirm()
        print("Prior build reopened on its original ports.")
    }

    static func requireCleanState(in store: MihomoFiles = .shared) throws {
        let names = try fm.contentsOfDirectory(atPath: store.root.path)
        guard !names.contains(store.pending.lastPathComponent), !names.contains(store.resume.lastPathComponent),
              !names.contains(where: { $0.hasPrefix("tun-") }) else { throw ProxyFailure.changed }
    }

    /// A never-configured user has no port or system route to hand over.
    /// Still reject any evidence of an active or interrupted managed runtime.
    static func unconfigured(_ library: ProxyLibrary, in store: MihomoFiles) throws -> Bool {
        guard library.current == nil else { return false }
        try requireCleanState(in: store)
        guard library.profiles.isEmpty, library.currentID == nil, library.additionalPort == nil,
              library.resumeService == nil, try SystemProxy.receipt(store) == nil,
              try runtimeReleased(in: store, library: library, portFree: { _ in true }) else { throw ProxyFailure.changed }
        return true
    }

    private static func checkIdle(_ library: ProxyLibrary) throws {
        try requireCleanState()
        guard try files.load() == library, try SystemProxy.receipt(files) == nil else { throw ProxyFailure.changed }
        if try unconfigured(library, in: files) { return }
        let local = LocalProxyHandoff()
        guard try runtimeReleased(in: files, library: library),
              !local.listening(library.port),
              library.additionalPort.map({ !local.listening($0) }) ?? true,
              let settings = SCDynamicStoreCopyProxies(nil) as? [String: Any],
              let service = SystemProxy.primary() else { throw ProxyFailure.changed }
        let saved = try local.read(service.id)
        let live = LocalProxyHandoff.Snapshot(name: "", settings: settings)
        for snapshot in [saved, live] {
            guard !snapshot.references(library.port),
                  library.additionalPort.map({ !snapshot.references($0) }) ?? true else { throw ProxyFailure.changed }
        }
    }

    /// The injectable operations also exercise rollback without opening an
    /// application, inspecting live processes or touching network settings.
    static func installIdle(_ job: Installation, isolated: () async throws -> Void,
                            start: (Package) async throws -> Void, safeToRecover: () -> Bool) async throws {
        do {
            try await isolated()
            try job.exchange()
            try await start(job.next)
            try job.confirm()
        } catch {
            guard safeToRecover() else { throw error }
            try await isolated()
            if job.state == .swapped { try job.exchange() }
            try job.verify()
            try await start(job.before)
            try job.confirm()
            throw error
        }
    }

    static func replaceIdle(old: NSRunningApplication, job: Installation, library: ProxyLibrary) async throws {
        try checkIdle(library)
        try checkOriginal(old, job: job)
        try await quit(old, handback: UpdateRelay.Handback())
        let launch = Launch()
        try await installIdle(job, isolated: {
            try await waitForRemoval(of: launch.result?.processIdentifier ?? old.processIdentifier) {
                apps().map(\.processIdentifier)
            }
            try checkIdle(library)
        }, start: { package in
            let attempt = package == job.next ? launch : Launch()
            let app = try await attempt.open(job.installed)
            try await confirmLaunch(app, job: job, package: package)
        }, safeToRecover: { launch.canRecover })
    }

    static func run(_ job: Installation, old: NSRunningApplication, install: Bool,
                    allowReconnect: Bool = false) async throws {
        try checkOriginal(old, job: job)
        let local = LocalProxyHandoff()
        let library = try files.load()
        let before = job.before, next = job.next
        if job.origin != .console, try SystemProxy.receipt(files) == nil {
            try await replaceIdle(old: old, job: job, library: library)
            return
        }
        guard let service = SystemProxy.primary(), let record = try SystemProxy.receipt(files),
              let live = SCDynamicStoreCopyProxies(nil) as? [String: Any],
              library.canTransfer(record, settings: live, service: service.id),
              !library.needsLegacyLaunch(build: next.build, service: service.id),
              let port = (37100...37200).first(where: { $0 != library.port && $0 != library.additionalPort &&
                  MihomoRuntime.portFree($0) }) else { throw ProxyFailure.changed }
        try await waitForHealth(running: { !old.isTerminated }) {
            try await health(library, owner: old.processIdentifier)
        }
        let original = try local.read(service.id)
        guard original.commonPort == library.port else { throw ProxyFailure.changed }
        try await SystemRouteProbe.verify(port: library.port)
        let bytes = try Data(contentsOf: files.receipt)
        guard try PropertyListDecoder().decode(SystemProxy.Receipt.self, from: bytes) == record else {
            throw ProxyFailure.changed
        }
        var transfer = try SystemProxy.capture(original.settings, service: service.id, enabled: true, port: port)
        transfer.localPort = library.port
        let scratch = MihomoFiles(root: files.root.appendingPathComponent(UUID().uuidString))
        try scratch.prepare()
        defer { try? fm.removeItem(at: scratch.root) }
        try scratch.restoreExecutable(from: files.binary)
        try scratch.seedGeoData(from: files.root)
        try scratch.write(bytes, to: scratch.receipt)
        let relay = UpdateRelay(port: port, owner: getpid(), receipt: bytes)
        let route = Route(service: service, library: library, relay: relay, transfer: transfer,
                          saved: scratch.receipt, original: original.settings)
        var copy = library
        copy.additionalPort = nil
        copy.resumeService = nil
        copy.port = port
        let runtime = MihomoRuntime(files: scratch)
        try await runtime.apply(copy, previous: copy, persist: false)
        var attempted = false
        do {
            guard ProxyBackground.listenerOwner(port) == getpid(), await MihomoFiles.reachable(port: port)
            else { throw ProxyFailure.connectivity }
            print("Preflight passed for builds", before.build, "and", next.build, "with an isolated HTTP and SOCKS listener.")
            if install {
                // Stay outside the handback path until a write is possible.
                // A busy preflight must not touch the receipt or network settings.
                try await UpdateConnections.check(route.ports, allowReconnect: allowReconnect,
                                                  attempts: allowReconnect ? 2 : 7)
                attempted = true
                try await replace(old: old, job: job, route: route, allowReconnect: allowReconnect)
            }
        } catch {
            if attempted && route.referenced {
                print("Keeping the proxy online on port", relay.port, "while it is referenced. No further settings writes.")
                // Observe only. A timed-out writer may still be waiting for
                // macOS, even if its command-line process has already exited.
                while route.referenced { try? await Task.sleep(for: .seconds(3)) }
            }
            if attempted {
                do {
                    if try route.protectExitReceipt(in: files, verifyOwner: {
                        try route.confirm(library.port)
                        guard let app = apps().first, apps().count == 1,
                              app.bundleURL?.standardizedFileURL.path == job.installed.standardizedFileURL.path,
                              app.isFinishedLaunching, !app.isTerminated,
                              ProxyBackground.listenerOwner(port) == relay.owner,
                              ProxyBackground.listenerOwner(library.port) == app.processIdentifier,
                              [before, next].contains(try Package.read(job.installed, publicDestination: job.origin == .release))
                        else { throw ProxyFailure.changed }
                    }) {
                        print("Restored the original exit record. No system proxy settings changed.")
                    }
                } catch {
                    // Preserve only the original private receipt, not the
                    // scratch profile, if a concurrent edit prevented repair.
                    route.preserveBackup()
                }
            }
            if attempted { await route.drain(runtime) }
            await runtime.stop()
            throw error
        }
        if attempted { await route.drain(runtime) }
        await runtime.stop()
    }
}
