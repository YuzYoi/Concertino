import Darwin
import Foundation
import SystemConfiguration

/// A small launchd job, built without the UI, profile store or subscription code.
/// Setup runs only in an administrator-approved, digest-checked private copy.
@main private enum ConcertinoTUN {
    static func main() throws {
        let args = CommandLine.arguments
        guard getuid() == 0, geteuid() == 0, args.count == 4, let uid = uid_t(args[2]),
              let registration = TunnelRegistration(uid: uid, client: args[3]) else { exit(EX_NOPERM) }
        _ = umask(0o077)
        switch args[1] {
        case "serve":
            guard getppid() == 1, args == registration.arguments else { exit(EX_NOPERM) }
            TunnelDaemon.serve(registration)
        case "install", "remove":
            guard registration.isConsoleUser else { exit(EX_NOPERM) }
            try Setup(registration: registration).apply(install: args[1] == "install")
        default: exit(EX_USAGE)
        }
    }
}

private extension TunnelRegistration {
    var isConsoleUser: Bool {
        var active = uid_t.max
        return SCDynamicStoreCopyConsoleUser(nil, &active, nil) != nil && active == uid
    }

    /// Block replacement while a bridge is live, and concurrent setup requests.
    func lock() throws -> FileHandle {
        let fd = open("/private/var/run/" + label + ".lock",
                      O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var s = stat()
        guard fstat(fd, &s) == 0, s.st_uid == 0, s.st_mode & S_IFMT == S_IFREG, s.st_nlink == 1,
              flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw CocoaError(.fileWriteNoPermission) }
        return handle
    }
}

private struct Setup {
    let registration: TunnelRegistration

    private func launchctl(_ arguments: [String]) throws -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    private func previous(_ url: URL) throws -> Data? {
        var info = stat()
        let parent = url.deletingLastPathComponent().path
        guard lstat(parent, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == 0, info.st_mode & 0o022 == 0 else { throw CocoaError(.fileWriteNoPermission) }
        if lstat(url.path, &info) != 0 {
            if errno == ENOENT { return nil }
            throw CocoaError(.fileReadNoPermission)
        }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == 0, info.st_mode & 0o022 == 0,
              info.st_nlink == 1, info.st_size < 10_000_000 else { throw CocoaError(.fileWriteNoPermission) }
        return try Data(contentsOf: url)
    }

    private func replace(_ url: URL, _ data: Data?, mode: mode_t) throws {
        if let data {
            try data.write(to: url, options: .atomic)
            guard chown(url.path, 0, 0) == 0, chmod(url.path, mode) == 0 else { throw CocoaError(.fileWriteNoPermission) }
        } else if unlink(url.path) != 0, errno != ENOENT { throw CocoaError(.fileWriteNoPermission) }
    }

    func apply(install: Bool) throws {
        let lock = try registration.lock()
        defer { try? lock.close() }
        let binary = URL(fileURLWithPath: registration.executable)
        let plist = URL(fileURLWithPath: registration.plist)
        let domain = "system/" + registration.label
        if install {
            try FileManager.default.createDirectory(at: binary.deletingLastPathComponent(),
                withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        }
        let oldBinary = try previous(binary), oldPlist = try previous(plist)
        let source = URL(fileURLWithPath: CommandLine.arguments[0])
        guard let payload = try previous(source), !payload.isEmpty else { throw CocoaError(.executableNotLoadable) }
        let active = try launchctl(["print", domain])
        if active {
            guard oldPlist != nil, try launchctl(["bootout", domain]) else { throw CocoaError(.fileWriteUnknown) }
        }
        do {
            try replace(binary, install ? payload : nil, mode: 0o755)
            try replace(plist, install ? registration.manifest() : nil, mode: 0o644)
            if install, try !launchctl(["bootstrap", "system", plist.path]) { throw CocoaError(.fileWriteUnknown) }
        } catch {
            try replace(binary, oldBinary, mode: 0o755)
            try replace(plist, oldPlist, mode: 0o644)
            if active { _ = try launchctl(["bootstrap", "system", plist.path]) }
            throw error
        }
    }
}

private final class TunnelDaemon: NSObject, NSXPCListenerDelegate, TunnelControl, @unchecked Sendable {
    let registration: TunnelRegistration
    private let queue = DispatchQueue(label: "ConcertinoTUN.session")
    private let idleSlot = DispatchSemaphore(value: 1)
    private var idle: DispatchWorkItem?

    init(_ registration: TunnelRegistration) { self.registration = registration }

    static func serve(_ registration: TunnelRegistration) -> Never {
        let listener = NSXPCListener(machServiceName: registration.label)
        let daemon = TunnelDaemon(registration)
        listener.delegate = daemon
        daemon.queue.async { daemon.scheduleExit() }
        listener.resume()
        withExtendedLifetime((listener, daemon)) { dispatchMain() }
    }

    /// Only the registration persists. Never run a relay at boot or login.
    private func scheduleExit() {
        idle?.cancel()
        let stop = DispatchWorkItem { exit(EXIT_SUCCESS) }
        idle = stop
        queue.asyncAfter(deadline: .now() + 20, execute: stop)
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard connection.effectiveUserIdentifier == registration.uid, connection.processIdentifier > 1,
              registration.isConsoleUser else { return false }
        connection.setCodeSigningRequirement(registration.requirement)
        connection.exportedInterface = NSXPCInterface(with: TunnelControl.self)
        connection.exportedObject = self
        connection.activate()
        return true
    }

    private var client: pid_t? {
        guard let connection = NSXPCConnection.current(), connection.effectiveUserIdentifier == registration.uid,
              connection.processIdentifier > 1, registration.isConsoleUser else { return nil }
        return connection.processIdentifier
    }

    func ping(reply: @escaping (Bool) -> Void) {
        reply(client != nil)
    }

    func check(_ core: FileHandle, proof: Data, reply: @escaping (Bool) -> Void) {
        guard client != nil, proof.count <= MihomoManifest.limit,
              idleSlot.wait(timeout: .now()) == .success else { return reply(false) }
        queue.async {
            self.run(core, proof: proof, params: .init(device: "utun20", port: 17897, dnsPort: 17898), session: nil, reply: reply)
        }
    }

    private struct Session {
        let peer: TunnelPeer
        let lease: FileHandle
    }

    func start(_ core: FileHandle, proof: Data, lease: FileHandle, device: Int, port: Int, dns: Int,
               worker: Int32, reply: @escaping (Bool) -> Void) {
        guard let client, proof.count <= MihomoManifest.limit,
              idleSlot.wait(timeout: .now()) == .success else { return reply(false) }
        let peer = TunnelPeer(uid: registration.uid, client: client, worker: worker)
        let params = TunnelParameters(device: "utun\(device)", port: port, dnsPort: dns)
        queue.async {
            self.run(core, proof: proof, params: params, session: Session(peer: peer, lease: lease), reply: reply)
        }
    }

    /// A check tests the same verified copy and generated configuration with
    /// Mihomo -t. Only a live, owner-bound lease can start a network interface.
    private func run(_ core: FileHandle, proof: Data, params: TunnelParameters, session: Session?, reply: (Bool) -> Void) {
        idle?.cancel()
        defer { idleSlot.signal(); scheduleExit() }
        do {
            let lock = try registration.lock()
            defer { try? lock.close() }
            guard let config = try params.configuration(), registration.isConsoleUser else { return reply(false) }
            var name = Array("/private/var/run/concertino.tun.XXXXXXXX".utf8CString)
            guard mkdtemp(&name) != nil else { return reply(false) }
            let dir = URL(fileURLWithPath: String(cString: name), isDirectory: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let binary = dir.appendingPathComponent("core"), file = dir.appendingPathComponent("bridge.json")
            try TunnelFiles.copyCore(core, proof: proof, uid: registration.uid, to: binary)
            try config.write(to: file, options: .withoutOverwriting)
            let args = [binary.path, "-d", dir.path, "-f", file.path]
            let test = try CoreProcess.spawn(args + ["-t"], directory: dir, isolated: true)
            guard Self.passed(test) else { return reply(false) }
            guard let session else { return reply(true) }
            let peer = session.peer
            guard let engine = peer.core(for: params), if_nametoindex(params.device) == 0,
                  TunnelFiles.valid(session.lease, uid: registration.uid, lease: true),
                  registration.isConsoleUser else { return reply(false) }
            let child = try CoreProcess.spawn(args, directory: dir, isolated: true)
            reply(true)
            while Self.running(child) {
                guard TunnelFiles.valid(session.lease, uid: registration.uid, lease: true),
                      peer.owns(peer.worker, parent: peer.client), peer.owns(engine, parent: peer.worker),
                      registration.isConsoleUser else { Self.stop(child); break }
                usleep(250_000)
            }
        } catch { reply(false) }
    }

    private static func running(_ pid: pid_t) -> Bool {
        var result: pid_t
        repeat { result = waitpid(pid, nil, WNOHANG) } while result < 0 && errno == EINTR
        return result == 0
    }

    private static func passed(_ pid: pid_t) -> Bool {
        for _ in 0..<100 {
            var status: Int32 = 0
            let result = waitpid(pid, &status, WNOHANG)
            if result == pid { return status == 0 }
            if result < 0 && errno != EINTR { return false }
            usleep(50_000)
        }
        stop(pid)
        return false
    }

    private static func stop(_ pid: pid_t) {
        guard running(pid) else { return }
        kill(pid, SIGTERM)
        for _ in 0..<40 {
            if !running(pid) { return }
            usleep(50_000)
        }
        kill(pid, SIGKILL)
        while waitpid(pid, nil, 0) < 0 && errno == EINTR {}
    }
}
