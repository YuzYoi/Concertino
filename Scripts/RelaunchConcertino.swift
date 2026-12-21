import AppKit
import Darwin
import Foundation
import Security
import SystemConfiguration
import ConcertinoCore

/// Direct HTTP and SOCKS probes check the listener. A separate request with
/// no proxy override checks which endpoint a new macOS client actually uses.
private final class SystemRouteProbe: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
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

/// Local development only. Run from the checkout, independently of both
/// menu apps. No remote commands, login item or authorization dialog.
#if !CONCERTINO_PORTABLE_TEST
@main
#endif
@MainActor
struct RelaunchConcertino {
    static let files = MihomoFiles.shared
    static let bundleID = "io.github.idealstarry.concertino"
    static let fm = FileManager.default
    static let root = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
    static var installed = root.appendingPathComponent("build/Concertino.app")
    static var requestingPID: pid_t?
    static let staged = root.appendingPathComponent(".build/local-update/Concertino.app")

    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        if MihomoRuntime.runWorker(args) { return }
        if args.count == 3, args[0] == "--install-from-menu", let pid = pid_t(args[1]), pid > 1 {
            let target = URL(fileURLWithPath: args[2]).standardizedFileURL
            let build = target.deletingLastPathComponent()
            guard target.lastPathComponent == "Concertino.app", build.lastPathComponent == "build",
                  fm.fileExists(atPath: build.deletingLastPathComponent().appendingPathComponent(".git").path)
            else { exit(64) }
            installed = target
            requestingPID = pid
        } else if args != ["--check"] && args != ["--install"] { exit(64) }
        _ = umask(0o077)
        signal(SIGHUP, SIG_IGN)
        signal(SIGPIPE, SIG_IGN)
        setbuf(stdout, nil)
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task {
            do { try await run(install: args != ["--check"]); exit(0) }
            catch {
                // A probe can fail after the replacement has started. The core
                // updater's “unchanged” message would be misleading here.
                if case ProxyFailure.connectivity = error {
                    print("Update stopped: Could not verify connectivity through the proxy.")
                } else {
                    print("Update stopped:", (error as? ProxyFailure)?.message ?? "Local verification failed.")
                }
                exit(1)
            }
        }
        app.run()
    }

    @MainActor struct Package: Equatable {
        let build: Int
        let version: [Int]
        let digest: String
        let info: Data
        let team: String?

        static func signingTeam(_ url: URL) throws -> String? {
            var code: SecStaticCode?, info: CFDictionary?
            guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
                  SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
                  let fields = info as? [String: Any] else { throw ProxyFailure.invalid }
            guard let team = fields[kSecCodeInfoTeamIdentifier as String] as? String else { return nil }
            var rule: SecRequirement?
            guard team.utf8.count == 10, let registration = TunnelRegistration(uid: getuid(), client: team),
                  SecRequirementCreateWithString(registration.requirement as CFString, [], &rule) == errSecSuccess,
                  SecStaticCodeCheckValidity(code, [], rule) == errSecSuccess else { throw ProxyFailure.invalid }
            return team
        }
        static func read(_ url: URL) throws -> Self {
            for directory in [url.deletingLastPathComponent(), url, url.appendingPathComponent("Contents")] {
                var s = stat()
                guard lstat(directory.path, &s) == 0, s.st_mode & S_IFMT == S_IFDIR,
                      s.st_uid == getuid(), s.st_mode & 0o022 == 0 else { throw ProxyFailure.invalid }
            }
            let data = try Data(contentsOf: url.appendingPathComponent("Contents/Info.plist"))
            let executable = url.appendingPathComponent("Contents/MacOS/Concertino")
            guard let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  info["CFBundleIdentifier"] as? String == bundleID, info["CFBundleExecutable"] as? String == "Concertino",
                  let release = AppRelease(info: info),
                  info["ConcertinoReleaseDate"] is Date else { throw ProxyFailure.invalid }
            _ = try LocalProxyHandoff.run("/usr/bin/codesign", ["--verify", "--strict", "--deep", url.path])
            return Self(build: release.buildNumber, version: release.components,
                        digest: MihomoFiles.digest(try Data(contentsOf: executable)), info: data,
                        team: try signingTeam(url))
        }
    }

    static func apps() -> [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).filter {
            $0.activationPolicy != .prohibited && !$0.isTerminated
        }
    }

    static func swap() throws {
        let a = installed.appendingPathComponent("Contents"), b = staged.appendingPathComponent("Contents")
        guard renameatx_np(AT_FDCWD, a.path, AT_FDCWD, b.path, UInt32(RENAME_SWAP)) == 0
        else { throw ProxyFailure.save }
    }

    /// Subscribe before requesting quit. AppKit can lag behind the process
    /// exit event. No polling of an NSRunningApplication cache gates launch.
    static func quit(_ old: NSRunningApplication, handback: UpdateRelay.Handback) async throws {
        let queue = kqueue()
        guard queue >= 0 else { throw ProxyFailure.start }
        defer { close(queue) }
        var event = kevent(ident: UInt(old.processIdentifier), filter: Int16(EVFILT_PROC),
                           flags: UInt16(EV_ADD | EV_ONESHOT), fflags: UInt32(NOTE_EXIT), data: 0, udata: nil)
        guard kevent(queue, &event, 1, nil, 0, nil) == 0, !old.isTerminated, old.terminate()
        else { throw ProxyFailure.changed }
        handback.requestedQuit(of: old.processIdentifier)
        let end = ContinuousClock.now.advanced(by: .seconds(18))
        var timeout = timespec()
        repeat {
            let count = kevent(queue, nil, 0, &event, 1, &timeout)
            if count == 1 && event.fflags & UInt32(NOTE_EXIT) != 0 { return }
            if count < 0 && errno != EINTR { throw ProxyFailure.changed }
            try await Task.sleep(for: .milliseconds(15))
        } while ContinuousClock.now < end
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

        func open(_ url: URL, relay: UpdateRelay? = nil) async throws -> NSRunningApplication {
            let options = NSWorkspace.OpenConfiguration()
            options.activates = false
            options.addsToRecentItems = false
            options.createsNewApplicationInstance = true
            if let relay { options.environment = [UpdateRelay.key: relay.argument] }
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
            guard let result, result.bundleURL?.standardizedFileURL == url.standardizedFileURL,
                  !result.isTerminated else { throw ProxyFailure.start }
            return result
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
                    request: { try await quit(app, handback: handback) },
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
            // Recovery hands back the same temporary listener as a normal
            // update. Give clients time to finish on it in both paths.
            await drain()
            try confirm(library.port)
            guard !app.isTerminated, ProxyBackground.listenerOwner(library.port) == app.processIdentifier
            else { throw ProxyFailure.changed }
        }

        /// Allow clients that cached the temporary proxy to drain recent
        /// TCP requests. Do not leave a second core behind indefinitely.
        func drain() async {
            let end = ContinuousClock.now.advanced(by: .seconds(25))
            repeat {
                try? await Task.sleep(for: .seconds(2))
                let connections = try? LocalProxyHandoff.run("/usr/sbin/lsof",
                    ["-nP", "-a", "-sTCP:ESTABLISHED", "-iTCP@127.0.0.1:\(relay.port)", "-Fp"])
                if connections?.isEmpty != false { return }
            } while ContinuousClock.now < end
        }

        var referenced: Bool {
            guard let snapshot = try? local.read(service.id) else { return true }
            guard let live = SCDynamicStoreCopyProxies(nil) as? [String: Any] else { return true }
            let current = LocalProxyHandoff.Snapshot(name: "", settings: live)
            return snapshot.references(relay.port) || current.references(relay.port)
        }
    }

    static func replace(old: NSRunningApplication, before: Package, next: Package, route: Route) async throws {
        var exchanged = false
        var newApp: NSRunningApplication?
        let originalPID = old.processIdentifier
        let launch = Launch()
        func verifyReplacement(_ app: NSRunningApplication) throws {
            guard !app.isTerminated, app.processIdentifier != originalPID,
                  try Package.read(installed) == next, try Package.read(staged) == before,
                  apps().map(\.processIdentifier) == [app.processIdentifier],
                  try files.load() == route.library else { throw ProxyFailure.changed }
        }
        do {
            _ = NSWorkspace.shared
            try await route.redirect()
            print("Temporary listener verified. Requesting normal quit.")
            guard apps().map(\.processIdentifier) == [originalPID],
                  try Package.read(staged) == next, try Package.read(installed) == before,
                  try files.load() == route.library else { throw ProxyFailure.changed }
            let start = ContinuousClock.now
            guard try await route.retire(old) else { throw ProxyFailure.changed }
            let exited = ContinuousClock.now
            // No remote call, network probe or Launch Services lookup between
            // exit and dispatching the launch of the already verified binary.
            try swap()
            exchanged = true
            let app = try await launch.open(installed, relay: route.relay)
            newApp = app
            print("Replacement started", exited.duration(to: .now), "after exit")
            try await waitUntilServing(app, library: route.library)
            try verifyReplacement(app)
            try await route.returnService(to: app)
            print("Running build", next.build, "on original ports. Verified both protocols in", start.duration(to: .now))
        } catch {
            // A timed-out system writer can still finish after its caller
            // exits. Leave both listeners in place without a second request.
            guard !route.handback.attempted, (error as? ProxyFailure) != .authorization else { throw error }
            print("Rechecking local service before recovery.")
            // A failed transfer is not a failed launch. Never kill a working
            // GUI or overwrite a concurrent edit simply to attempt rollback.
            if let app = apps().first, ProxyBackground.listenerOwner(route.library.port) == app.processIdentifier {
                if let newApp {
                    guard newApp.processIdentifier == app.processIdentifier else { throw ProxyFailure.changed }
                    try verifyReplacement(newApp)
                }
                try await health(route.library, owner: app.processIdentifier)
                try await route.returnService(to: app)
                // A transient probe failure can clear on recheck. Only the
                // exact replacement can turn that failure into a success.
                if let failure = error as? ProxyFailure, failure == .connectivity || failure == .start, let newApp,
                   newApp.processIdentifier == app.processIdentifier {
                    try verifyReplacement(newApp)
                    print("Running build", next.build, "on original ports. Both protocols verified on retry.")
                    return
                }
            } else if route.referenced {
                if let newApp, !newApp.isTerminated {
                    _ = try await route.retire(newApp)
                }
                try await waitForRemoval(of: newApp?.processIdentifier ?? originalPID) { apps().map(\.processIdentifier) }
                guard apps().isEmpty, try files.load() == route.library else { throw ProxyFailure.changed }
                if exchanged {
                    guard try Package.read(installed) == next, try Package.read(staged) == before else { throw ProxyFailure.changed }
                    try swap()
                }
                try await recoverPrevious(route: route, before: before)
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

    static func recoverPrevious(route: Route, before: Package) async throws {
        // A worker finishing an in-flight service request can outlive the GUI.
        // The temporary listener stays available throughout the wait.
        try await waitForHealth(running: { apps().isEmpty }, timeout: .seconds(40)) {
            guard try runtimeReleased(in: files, library: route.library) else { throw ProxyFailure.start }
        }
        guard apps().isEmpty, try Package.read(installed) == before, try files.load() == route.library,
              try !fm.contentsOfDirectory(atPath: files.root.path).contains(where: { $0.hasPrefix("tun-") }),
              ProxyBackground.listenerOwner(route.relay.port) == getpid() else { throw ProxyFailure.changed }
        try route.confirm(route.relay.port)
        try route.receipt()
        // Pre-72 clients reject a relay without login resumption. As with
        // pre-47 clients, hold the exit receipt only while the old core boots.
        let legacy = route.library.needsLegacyLaunch(build: before.build, service: route.service.id)
        if legacy {
            guard !fm.fileExists(atPath: files.config.path), unlink(files.receipt.path) == 0
            else { throw ProxyFailure.changed }
        }
        defer { if legacy { try? route.receipt() } }
        let app = try await Launch().open(installed, relay: route.relay)
        if legacy {
            for _ in 0..<250 {
                if fm.fileExists(atPath: files.config.path) || app.isTerminated { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            try route.receipt()
        }
        try await waitUntilServing(app, library: route.library)
        guard apps().map(\.processIdentifier) == [app.processIdentifier],
              try Package.read(installed) == before, try files.load() == route.library
        else { throw ProxyFailure.changed }
        try await route.returnService(to: app)
        print("Prior build reopened on its original ports.")
    }

    /// A user who has stopped Concertino's core can update without first
    /// turning on the proxy. Never take this path for an active listener.
    static func replaceIdle(old: NSRunningApplication, before: Package, next: Package,
                            library: ProxyLibrary) async throws {
        let local = LocalProxyHandoff()
        guard try runtimeReleased(in: files, library: library),
              !local.listening(library.port),
              library.additionalPort.map({ !local.listening($0) }) ?? true,
              let settings = SCDynamicStoreCopyProxies(nil) as? [String: Any],
              let service = SystemProxy.primary() else { throw ProxyFailure.changed }
        let saved = try local.read(service.id)
        let live = LocalProxyHandoff.Snapshot(name: "", settings: settings)
        for kind in SystemProxy.protocols {
            for snapshot in [saved, live] {
                if let p = snapshot.port(kind), p == library.port || p == library.additionalPort {
                    throw ProxyFailure.changed
                }
            }
        }
        guard try Package.read(installed) == before, try Package.read(staged) == next,
              try files.load() == library, try SystemProxy.receipt(files) == nil,
              try runtimeReleased(in: files, library: library) else { throw ProxyFailure.changed }
        try await quit(old, handback: UpdateRelay.Handback())
        var exchanged = false
        do {
            try swap()
            exchanged = true
            _ = try await Launch().open(installed)
        } catch {
            if apps().isEmpty {
                if exchanged { try swap() }
                _ = try await Launch().open(installed)
            }
            throw error
        }
    }

    static func run(install: Bool) async throws {
        let local = LocalProxyHandoff()
        let before = try Package.read(installed), next = try Package.read(staged)
        var source = stat(), destination = stat()
        guard stat(staged.path, &source) == 0, stat(installed.path, &destination) == 0,
              source.st_dev == destination.st_dev, source.st_ino != destination.st_ino
        else { throw ProxyFailure.save }
        // A console build must not silently replace an Apple-signed app with
        // an ad hoc build. Menu installs always require a matching team.
        guard (before.team == nil && requestingPID == nil) ||
              (before.team != nil && before.team == next.team) else { throw ProxyFailure.invalid }
        try files.prepare()
        let library = try files.load()
        let flag = files.root.appendingPathComponent("relaunch.lock")
        let fd = open(flag.path, O_WRONLY | O_CLOEXEC | O_CREAT | O_NOFOLLOW | O_NONBLOCK, 0o600)
        guard fd >= 0 else { throw ProxyFailure.save }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0, ProxyBackground.consoleUser, next.build > before.build,
              !next.version.lexicographicallyPrecedes(before.version),
              try next.info == Data(contentsOf: root.appendingPathComponent("Resources/Info.plist")),
              !fm.fileExists(atPath: files.pending.path), !fm.fileExists(atPath: files.resume.path),
              try !fm.contentsOfDirectory(atPath: files.root.path).contains(where: { $0.hasPrefix("tun-") }),
              let old = apps().first, apps().count == 1, old.bundleURL?.standardizedFileURL == installed.standardizedFileURL,
              requestingPID == nil || old.processIdentifier == requestingPID,
              old.isFinishedLaunching else { throw ProxyFailure.changed }
        if requestingPID != nil, try SystemProxy.receipt(files) == nil {
            try await replaceIdle(old: old, before: before, next: next, library: library)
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
                // The first write is made only after both listeners have passed.
                attempted = true
                try await replace(old: old, before: before, next: next, route: route)
            }
        } catch {
            if attempted && route.referenced {
                print("Keeping the proxy online on port", relay.port, "while it is referenced. No further settings writes.")
                // Observe only. A timed-out writer may still be waiting for
                // macOS, even if its command-line process has already exited.
                while route.referenced { try? await Task.sleep(for: .seconds(3)) }
                await route.drain()
            }
            if attempted {
                do {
                    if try route.protectExitReceipt(in: files, verifyOwner: {
                        try route.confirm(library.port)
                        guard let app = apps().first, apps().count == 1,
                              app.bundleURL?.standardizedFileURL == installed.standardizedFileURL,
                              app.isFinishedLaunching, !app.isTerminated,
                              ProxyBackground.listenerOwner(port) == relay.owner,
                              ProxyBackground.listenerOwner(library.port) == app.processIdentifier,
                              [before, next].contains(try Package.read(installed))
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
            await runtime.stop()
            throw error
        }
        await runtime.stop()
    }
}
