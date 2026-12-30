import Foundation
import Darwin
import ConcertinoCore

/// Owns only the child we launched and the socket inside our private directory.
/// Neither start nor a profile change has permission to change system routing.
actor MihomoRuntime {
    let files: MihomoFiles
    private var child: pid_t?
    private var lock: Int32 = -1
    private var live: MihomoController?
    private var active: Data?
    private var port: Int?
    private(set) var managedPort: Int?

    static func ownedListener(_ result: String, worker: pid_t) -> Bool {
        let lines = result.split(separator: "\n")
        return worker > 1 && lines.count >= 3 && lines.first?.first == "p" &&
            lines.filter({ $0.first == "p" }).count == 1 && lines[1] == "R\(worker)" && lines[2].first == "f"
    }

    private func verifyListener(_ port: Int) throws {
        guard let child, (1024...65535).contains(port), LocalProxyHandoff().listening(port) else { throw ProxyFailure.port }
        // The GUI owns a worker, which in turn owns the core. A successful
        // connection alone could be to another app that won a bind race.
        let rows = try LocalProxyHandoff.run("/usr/sbin/lsof",
            ["-nP", "-a", "-sTCP:LISTEN", "-iTCP@127.0.0.1:\(port)", "-FpR"])
        guard Self.ownedListener(rows, worker: child) else { throw ProxyFailure.port }
    }

    init(files: MihomoFiles) { self.files = files }

    var running: Bool {
        guard let child else { return false }
        var status: Int32 = 0
        let outcome = waitpid(child, &status, WNOHANG)
        if outcome == 0 || (outcome < 0 && errno == EINTR) { return true }
        self.child = nil
        return false
    }
    var pid: Int32? { running ? child : nil }
    var controller: MihomoController? { running ? live : nil }

    static func portFree(_ port: Int) -> Bool {
        guard (1024...65535).contains(port) else { return false }
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        var enabled: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &enabled, socklen_t(MemoryLayout<Int32>.size))
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.stride)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = UInt16(port).bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.stride)) == 0
            }
        }
    }

    func check(_ profile: ProxyProfile, port: Int, bridge: TunnelBridge? = nil, extraPort: Int? = nil) async throws -> Data {
        let data = try profile.render(port: port, socket: files.socket, bridge: bridge, extraPort: extraPort)
        let file = files.root.appendingPathComponent(UUID().uuidString + ".json")
        try files.write(data, to: file)
        defer { unlink(file.path) }
        guard MihomoFiles.trusted(files.binary) else { throw ProxyFailure.binary }
        let args = ["-t", "-d", files.root.path, "-f", file.path]
        guard await VPSDiagnostics.run(files.binary.path, args, timeout: 25, capture: false)?.0 == 0
        else { throw ProxyFailure.test }
        return data
    }

    // Never remove an endpoint just because there is a file at this path.
    // Both its owner and its inode must still match after the refused connection.
    static func clearStaleSocket(_ path: String) throws {
        var info = stat()
        if lstat(path, &info) < 0, errno == ENOENT { return }
        guard info.st_mode & S_IFMT == S_IFSOCK, info.st_uid == getuid() else { throw ProxyFailure.port }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ProxyFailure.port }
        defer { close(fd) }
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw ProxyFailure.port }
        var address = sockaddr_un()
        let length = socklen_t(MemoryLayout<sockaddr_un>.size)
        address.sun_len = UInt8(length)
        address.sun_family = sa_family_t(AF_UNIX)
        guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else { throw ProxyFailure.port }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, length) }
        }
        var now = stat()
        guard result < 0, errno == ECONNREFUSED, lstat(path, &now) == 0, info.st_dev == now.st_dev,
              info.st_ino == now.st_ino, unlink(path) == 0 else { throw ProxyFailure.port }
    }

    enum Lease: String {
        case app = "core.lock"
        case worker = "worker.lock"
    }

    /// The app and its worker have separate lifetimes after a crash. A
    /// read-only probe must also work with versions predating the worker lock.
    static func claim(_ lease: Lease, in files: MihomoFiles, create: Bool = true) throws -> Int32 {
        let flags = O_WRONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK
        let fd = open(files.root.appendingPathComponent(lease.rawValue).path,
                      create ? flags | O_CREAT : flags, 0o600)
        if !create, fd < 0, errno == ENOENT { return -1 }
        guard fd >= 0 else { throw ProxyFailure.save }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
              info.st_nlink == 1, info.st_mode & 0o077 == 0 else {
            close(fd)
            throw ProxyFailure.changed
        }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let busy = errno == EWOULDBLOCK
            close(fd)
            throw busy ? ProxyFailure.port : ProxyFailure.changed
        }
        return fd
    }

    private func acquire() throws {
        guard lock < 0 else { throw ProxyFailure.port }
        let fd = try Self.claim(.app, in: files)
        do {
            let worker = try Self.claim(.worker, in: files, create: false)
            defer { if worker >= 0 { close(worker) } }
            try Self.clearStaleSocket(files.socket)
            lock = fd
        } catch { close(fd); throw error }
    }

    // This unprivileged worker owns the actual core. The kernel wakes it on
    // GUI exit, even after a crash. The worker is never a login item.
    static func runWorker(_ arguments: [String]) -> Bool {
        guard arguments.first == "--network-worker" else { return false }
        guard arguments.count == 3, let owner = pid_t(arguments[1]), owner > 1, getppid() == owner,
              getuid() != 0, geteuid() == getuid(), arguments[2].hasPrefix("/") else { return true }
        let files = MihomoFiles(root: URL(fileURLWithPath: arguments[2], isDirectory: true))
        guard FileManager.default.fileExists(atPath: files.config.path),
              (try? files.prepare()) != nil, let worker = try? claim(.worker, in: files) else { return true }
        // Hold through owner-exit cleanup and waitpid, including the interval
        // before the new child binds its first port.
        defer { close(worker) }
        guard getppid() == owner, MihomoFiles.trusted(files.binary) else { return true }
        let queue = kqueue()
        guard queue >= 0 else { return true }
        defer { close(queue) }
        signal(SIGTERM, SIG_IGN)
        var changes = [
            kevent(ident: UInt(owner), filter: Int16(EVFILT_PROC), flags: UInt16(EV_ADD | EV_ONESHOT),
                   fflags: UInt32(NOTE_EXIT), data: 0, udata: nil),
            kevent(ident: UInt(SIGTERM), filter: Int16(EVFILT_SIGNAL), flags: UInt16(EV_ADD),
                   fflags: 0, data: 0, udata: nil)
        ]
        guard kevent(queue, &changes, 2, nil, 0, nil) == 0, getppid() == owner,
              let pid = try? spawn([files.binary.path, "-d", files.root.path, "-f", files.config.path], files: files)
        else { return true }
        var childExit = kevent(ident: UInt(pid), filter: Int16(EVFILT_PROC), flags: UInt16(EV_ADD | EV_ONESHOT),
                               fflags: UInt32(NOTE_EXIT), data: 0, udata: nil)
        if kevent(queue, &childExit, 1, nil, 0, nil) == 0 {
            var event = kevent()
            while kevent(queue, nil, 0, &event, 1, nil) < 0 && errno == EINTR {}
            // If the app itself crashed, hand an active loopback proxy back
            // before closing the listener. Never prompt or change other setups.
            let lostOwner = event.filter == Int16(EVFILT_PROC) && event.ident == UInt(owner) &&
                files.root.standardizedFileURL == MihomoFiles.shared.root.standardizedFileURL
            if lostOwner, let record = try? SystemProxy.receipt(files) {
                if record.localPort != nil { try? SystemProxy.restore(files) }
                else if record.standby == nil { SystemProxy.releaseOnOwnerExit(files, record: record) }
            }
        }
        func alive() -> Bool {
            var result: pid_t
            repeat { result = waitpid(pid, nil, WNOHANG) } while result < 0 && errno == EINTR
            return result == 0
        }
        if alive() {
            kill(pid, SIGTERM)
            for _ in 0..<40 {
                if !alive() { return true }
                usleep(50_000)
            }
            kill(pid, SIGKILL)
            while waitpid(pid, nil, 0) < 0 && errno == EINTR {}
        }
        return true
    }

    private func launch() throws {
        guard !running, let app = Bundle.main.executableURL else { throw ProxyFailure.start }
        child = try Self.spawn([app.path, "--network-worker", String(getpid()), files.root.path], files: files)
    }

    private static func spawn(_ command: [String], files: MihomoFiles) throws -> pid_t {
        do { return try CoreProcess.spawn(command, directory: files.root) }
        catch { throw ProxyFailure.start }
    }

    private func ready(for profile: ProxyProfile, port: Int) async throws -> MihomoController {
        for _ in 0..<80 {
            guard running else { break }
            if let api = MihomoController.local(configured: files.socket),
               let state = try? await api.state(), state.port == port, state.mode == profile.mode.rawValue,
               !state.allowLAN, state.tun?.enable != true, !Self.portFree(port) {
                let groups = try await api.groups()
                let available = ManagedSelectors(profile, groups: groups)
                for group in groups {
                    guard let members = available.group(named: group.name)?.proxies else { continue }
                    let name = profile.selected[group.name] ?? (group.name == "GLOBAL" && profile.mode == .global
                        ? profile.manual.first?.name ?? profile.nodes.first : nil)
                    if let name, members.contains(name), name != group.selected {
                        try await api.choose(name, in: group)
                        let after = try await api.groups()
                        guard after.contains(where: {
                            $0.name == group.name && $0.selected == name && $0.options.contains(name)
                        }) else {
                            throw ProxyFailure.changed
                        }
                    }
                }
                return api
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw ProxyFailure.start
    }

    /// A successful API response alone is insufficient. Read back the mode,
    /// local listener and selected groups before committing the new library.
    func apply(_ value: ProxyLibrary, previous: ProxyLibrary, bridge: TunnelBridge? = nil,
               persist: Bool = true) async throws {
        guard let profile = value.current else { throw ProxyFailure.missingProfile }
        var extraPort: Int?
        if let alias = value.additionalPort {
            // An optional local address must never displace another app or
            // prevent the primary system proxy from starting.
            if (running && managedPort == alias) || Self.portFree(alias) { extraPort = alias }
        }
        let data = try await check(profile, port: value.port, bridge: bridge, extraPort: extraPort)
        try Task.checkCancellation()
        guard (running && port == value.port) || Self.portFree(value.port) else { throw ProxyFailure.port }
        let old = active
        let oldPort = port
        let reloading = running
        guard !reloading || live?.isCurrent == true else { throw ProxyFailure.changed }
        if !reloading { try acquire() }
        do {
            try files.write(data, to: files.config)
            if reloading, let live { try await live.reload(files.config) }
            else { try launch() }
            live = try await ready(for: profile, port: value.port)
            if !reloading { try verifyListener(value.port) }
            if let extraPort { try verifyListener(extraPort) }
            if persist { try files.save(value) }
            active = data
            managedPort = extraPort
            port = value.port
        } catch {
            if reloading, let old, let oldPort, let last = previous.current {
                do {
                    try files.write(old, to: files.config)
                    guard let api = MihomoController.local(configured: files.socket) else {
                        throw ProxyFailure.start
                    }
                    try await api.reload(files.config)
                    live = try await ready(for: last, port: oldPort)
                    if let managedPort { try verifyListener(managedPort) }
                    active = old
                    port = oldPort
                } catch { throw ProxyFailure.restore }
            } else { await stop() }
            throw (error as? ProxyFailure) ?? ProxyFailure.start
        }
    }

    /// Recover an exited worker using only a known local core and unchanged
    /// on-disk settings. A deliberate stop has already released the lock.
    func recover(_ library: ProxyLibrary, receipt: SystemProxy.Receipt?) async throws {
        guard !running, lock >= 0, library.port == port, library.current != nil,
              try files.load() == library, try SystemProxy.receipt(files) == receipt,
              !FileManager.default.fileExists(atPath: files.pending.path), MihomoFiles.trusted(files.binary),
              Self.portFree(library.port), receipt?.standby == nil else { throw ProxyFailure.changed }
        await stop()
        try await apply(library, previous: library, persist: false)
        guard running, live?.isCurrent == true else { throw ProxyFailure.start }
    }

    /// Validate before touching the working listener. Never release macOS
    /// ownership during the change. A failed candidate gets one recovery on
    /// the original binary and the original ports, without re-saving profiles.
    func restart(_ library: ProxyLibrary, update: MihomoFiles?, expected: String, target: MihomoRelease = .bundled,
                 probe: @Sendable (Int) async -> Bool) async throws {
        let priorPort = managedPort
        guard running, live?.isCurrent == true, library.current != nil,
              MihomoFiles.fingerprint(files.binary) == expected else { throw ProxyFailure.changed }
        if let update {
            try files.beginUpdate(update, replacing: expected, target: target)
        }
        await stop()
        do {
            try await apply(library, previous: library, persist: false)
            guard priorPort == managedPort else { throw ProxyFailure.changed }
            if update != nil {
                guard await probe(library.port), running, live?.isCurrent == true else {
                    throw ProxyFailure.connectivity
                }
                if let managedPort, !(await probe(managedPort)) {
                    throw ProxyFailure.connectivity
                }
                try files.finishUpdate(target: target)
            }
        } catch {
            await stop()
            if update != nil { try files.recoverPendingUpdate() }
            guard MihomoFiles.fingerprint(files.binary) == expected else { throw ProxyFailure.binary }
            try await apply(library, previous: library, persist: false)
            guard priorPort == managedPort, running, live?.isCurrent == true else { throw ProxyFailure.restore }
            if update != nil { throw ProxyFailure.updateRolledBack }
        }
        guard live != nil, running, active != nil, port == library.port, managedPort == priorPort else { throw ProxyFailure.start }
    }

    func choose(_ route: String, group: String, library: ProxyLibrary) async throws {
        guard let api = controller,
              let options = try await api.groups().first(where: { $0.name == group }),
              options.options.contains(route) else { throw ProxyFailure.changed }
        do {
            try await api.choose(route, in: options)
            guard try await api.groups().contains(where: {
                $0.name == group && $0.selected == route && $0.options.contains(route)
            }) else {
                throw ProxyFailure.changed
            }
            try files.save(library)
        } catch {
            if let now = try? await api.groups().first(where: { $0.name == group }), now.selected == route {
                try? await api.choose(options.selected, in: now)
            }
            throw ProxyFailure.changed
        }
    }

    func stop() async {
        // Startup can throw inside a cancelled batch test. Let the worker
        // reap its core before closing the lock even on that error path.
        await Task { await stopWorker() }.value
    }

    private func stopWorker() async {
        let owned = lock >= 0
        if running, let mine = child {
            kill(mine, SIGTERM)
            for _ in 0..<60 {
                guard running else { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
            if running, child == mine {
                kill(mine, SIGKILL)
                while waitpid(mine, nil, 0) < 0 && errno == EINTR {}
            }
        }
        if owned {
            try? Self.clearStaleSocket(files.socket)
            unlink(files.config.path)
            close(lock)
            lock = -1
        }
        child = nil
        live = nil
        active = nil
        managedPort = nil
        port = nil
    }
}
