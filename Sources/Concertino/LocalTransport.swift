import CryptoKit
import Darwin
import Foundation
import Security

/// A private, versioned local socket for the installed executable. The app
/// owns the directory lock for the entire listener lifetime. Both peers
/// check the kernel's UID and the running executable's code identity.
enum LocalTransport {
    typealias Failure = LocalCommand.Failure
    static var directory: String {
        let identity = Bundle.main.bundleURL.resolvingSymlinksInPath().path + "\0" +
            FileManager.default.homeDirectoryForCurrentUser.path
        let key = SHA256.hash(data: Data(identity.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        return "/private/tmp/concertino-\(getuid())-\(key)"
    }
    static let unavailable = Failure("The running Concertino app is unavailable. Use this installation’s CLI or a local query.")
    static let invalid = Failure("Invalid Concertino control message.")
    static let timeout = Failure("Control request not confirmed. Check the current state before trying again.")
    static let maxRequest = 32_768
    static let maxReply = 512_000

    static func secure(_ path: String, kind: mode_t) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_uid == getuid() && info.st_mode & S_IFMT == kind &&
            info.st_mode & 0o077 == 0
    }

    static func address(_ path: String, body: (UnsafePointer<sockaddr>, socklen_t) -> Int32) throws {
        var address = sockaddr_un()
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        address.sun_len = UInt8(size)
        address.sun_family = sa_family_t(AF_UNIX)
        guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path), !path.utf8.contains(0) else { throw invalid }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, size) }
        }
        guard result == 0 else { throw unavailable }
    }

    private static func codeID(_ code: SecCode) -> Data? {
        var file: SecStaticCode?
        let flags = SecCSFlags(rawValue: 0)
        var info: CFDictionary?
        guard SecCodeCheckValidity(code, flags, nil) == errSecSuccess,
              SecCodeCopyStaticCode(code, flags, &file) == errSecSuccess, let file,
              SecCodeCopySigningInformation(file, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let values = info as? [String: Any] else { return nil }
        return values[kSecCodeInfoUnique as String] as? Data
    }
    private static let ownCode: Data? = {
        var code: SecCode?
        guard SecCodeCopySelf(SecCSFlags(rawValue: 0), &code) == errSecSuccess, let code else { return nil }
        return codeID(code)
    }()

    static func checkPeer(_ fd: Int32) throws {
        // The kernel's audit token identifies this connection's process
        // instance even if it exits and its numeric PID is reused.
        var uid = uid_t.max, gid = gid_t.max
        var token = audit_token_t()
        var size = socklen_t(MemoryLayout.size(ofValue: token))
        guard getpeereid(fd, &uid, &gid) == 0, uid == getuid(),
              getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &size) == 0,
              size == MemoryLayout.size(ofValue: token) else { throw unavailable }
        var code: SecCode?
        let attributes = [kSecGuestAttributeAudit as String: withUnsafeBytes(of: token) { Data($0) }] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, SecCSFlags(rawValue: 0), &code) == errSecSuccess,
              let code, let ownCode, let other = codeID(code), ownCode == other else { throw unavailable }
    }

    static func configure(_ fd: Int32, seconds: Int) throws {
        var enabled: Int32 = 1
        var interval = timeval(tv_sec: seconds, tv_usec: 0)
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) != -1,
              setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size)) == 0,
              setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &interval, socklen_t(MemoryLayout<timeval>.size)) == 0,
              setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &interval, socklen_t(MemoryLayout<timeval>.size)) == 0
        else { throw unavailable }
    }

    static func send(_ data: Data, over fd: Int32) throws {
        guard !data.isEmpty, data.count <= maxReply else { throw invalid }
        var size = UInt32(data.count).bigEndian
        var packet = withUnsafeBytes(of: &size) { Data($0) }
        packet.append(data)
        try packet.withUnsafeBytes { buffer in
            var n = 0
            while n < buffer.count {
                let count = Darwin.send(fd, buffer.baseAddress!.advanced(by: n), buffer.count - n, 0)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw timeout }
                n += count
            }
        }
    }

    static func read(_ fd: Int32, max: Int, seconds: Int) throws -> Data {
        let deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
        func readBytes(_ count: Int) throws -> Data {
            var data = Data(count: count)
            try data.withUnsafeMutableBytes { raw in
                var n = 0
                while n < count {
                    guard ContinuousClock.now < deadline else { throw timeout }
                    let chunk = recv(fd, raw.baseAddress!.advanced(by: n), count - n, 0)
                    if chunk < 0 && errno == EINTR { continue }
                    guard chunk > 0 else { throw timeout }
                    n += chunk
                }
            }
            return data
        }
        let length = try readBytes(4).reduce(0) { ($0 << 8) + Int($1) }
        guard length > 0, length <= max else { throw invalid }
        return try readBytes(length)
    }

    static func call(_ command: LocalCommand, origin: String, directory: String = directory) throws -> Data {
        let path = directory + "/control-v1"
        guard secure(directory, kind: S_IFDIR), secure(path, kind: S_IFSOCK) else { throw unavailable }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw unavailable }
        defer { close(fd) }
        let seconds = command.action.needsApproval ? 175 : 15
        try configure(fd, seconds: seconds)
        try address(path) { Darwin.connect(fd, $0, $1) }
        try checkPeer(fd)
        let request = try LocalCommand.encode(["origin": origin, "command": command.arguments])
        guard request.count <= maxRequest else { throw invalid }
        try send(request, over: fd)
        let bytes = try read(fd, max: maxReply, seconds: seconds)
        guard let object = try JSONSerialization.jsonObject(with: bytes) as? LocalCommand.Object else { throw invalid }
        if let message = object["error"] as? String { throw Failure(message) }
        return bytes
    }
}

/// No polling timer. Limit both accepted clients and incoming frame sizes.
/// Disk I/O, peer validation and sending replies always stay off MainActor.
final class LocalControlListener: @unchecked Sendable {
    typealias Handler = @MainActor @Sendable (LocalCommand, String, @escaping @Sendable () -> Bool) async throws -> Data
    private let source: DispatchSourceRead
    private let traffic = DispatchQueue(label: "io.github.idealstarry.concertino.control", qos: .utility)
    private let slots = DispatchSemaphore(value: 6)

    init(directory: String = LocalTransport.directory, handle: @escaping Handler) throws {
        let path = directory + "/control-v1"
        if mkdir(directory, 0o700) != 0 && errno != EEXIST { throw LocalTransport.unavailable }
        guard LocalTransport.secure(directory, kind: S_IFDIR) else { throw LocalTransport.unavailable }
        let lock = Darwin.open(directory, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard lock >= 0 else { throw LocalTransport.unavailable }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var committed = false, bound = false
        defer {
            if !committed {
                if fd >= 0 { close(fd) }
                if bound { unlink(path) }
                close(lock)
            }
        }
        guard fd >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0, fcntl(fd, F_SETFD, FD_CLOEXEC) != -1,
              fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw LocalTransport.unavailable }
        if LocalTransport.secure(path, kind: S_IFSOCK) { unlink(path) }
        try LocalTransport.address(path) { Darwin.bind(fd, $0, $1) }
        bound = true
        guard chmod(path, 0o600) == 0, listen(fd, 8) == 0 else { throw LocalTransport.unavailable }
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: traffic)
        source.setEventHandler { [slots] in
            for _ in 0..<12 {
                let client = accept(fd, nil, nil)
                if client < 0 { return }
                guard slots.wait(timeout: .now()) == .success else { close(client); continue }
                DispatchQueue.global(qos: .utility).async {
                    Self.serve(client, handle: handle) { close(client); slots.signal() }
                }
            }
        }
        source.setCancelHandler { close(fd); unlink(path); close(lock) }
        source.resume()
        committed = true
    }

    func stop() { source.cancel() }
    deinit { stop() }

    private static func serve(_ fd: Int32, handle: @escaping Handler, done: @escaping @Sendable () -> Void) {
        do {
            guard fcntl(fd, F_SETFL, 0) != -1 else { throw LocalTransport.unavailable }
            try LocalTransport.configure(fd, seconds: 3)
            try LocalTransport.checkPeer(fd)
            let data = try LocalTransport.read(fd, max: LocalTransport.maxRequest, seconds: 3)
            guard let frame = try JSONSerialization.jsonObject(with: data) as? LocalCommand.Object,
                  let name = frame["origin"] as? String, ["cli", "codex", "antigravity"].contains(name),
                  let args = frame["command"] as? LocalCommand.Object else { throw LocalTransport.invalid }
            let command = try LocalCommand(args)
            guard command.action.scope != .local || command.action == .usage else { throw LocalTransport.invalid }
            let connected: @Sendable () -> Bool = {
                var test: UInt8 = 0
                let n = recv(fd, &test, 1, MSG_PEEK | MSG_DONTWAIT)
                return n < 0 && (errno == EWOULDBLOCK || errno == EAGAIN)
            }
            Task.detached(priority: .userInitiated) {
                defer { done() }
                do {
                    let bytes = try await handle(command, name, connected)
                    try LocalTransport.send(bytes, over: fd)
                } catch {
                    let message = (error as? LocalCommand.Failure)?.message ?? "Concertino could not complete this action."
                    try? LocalTransport.send(LocalCommand.encode(["error": message]), over: fd)
                }
            }
        } catch { done() }
    }
}
