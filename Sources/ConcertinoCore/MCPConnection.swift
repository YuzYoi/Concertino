import CryptoKit
import Darwin
import Foundation
import MachO

/// A shared lock belongs to the MCP transport. The kernel releases it on EOF or process exit,
/// including a crash, and each concurrently connected client holds its own descriptor.
public final class MCPConnection {
    private let descriptor: Int32

    private static let installation: String? = {
        // Read the loaded image. A transport can finish its handshake after an
        // update has already put a different executable at the same path.
        guard let header = _dyld_get_image_header(0) else { return nil }
        var address: UnsafeMutableRawPointer? = UnsafeMutableRawPointer(mutating: header)
        var image = image_offset()
        backtrace_image_offsets(&address, &image, 1)
        guard withUnsafeBytes(of: image.uuid, { $0.contains(where: { $0 != 0 }) }) else { return nil }
        let path = Bundle.main.executableURL?.resolvingSymlinksInPath().path ?? CommandLine.arguments[0]
        let identity = path + "\n" + UUID(uuid: image.uuid).uuidString
        return SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
    }()

    private static func file(_ agent: Agent) -> URL? {
        installation.map { SessionLinks.supportDirectory.appendingPathComponent("MCPConnections/\($0)/\(agent.rawValue)") }
    }

    public init?(_ agent: Agent) {
        guard let url = Self.file(agent) else { return nil }
        guard (try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                 withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])) != nil else { return nil }
        let fd = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return nil }
        guard flock(fd, LOCK_SH) == 0 else { close(fd); return nil }
        descriptor = fd
    }

    deinit { close(descriptor) }

    public static func isLive(_ agent: Agent) -> Bool {
        guard let url = file(agent) else { return false }
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        return flock(fd, LOCK_EX | LOCK_NB) != 0 && errno == EWOULDBLOCK
    }

    public static func client(named name: String?) -> Agent? {
        let name = name?.lowercased() ?? ""
        if name == "codex" || name.hasPrefix("codex-") || name.hasPrefix("codex_") { return .codex }
        if name.contains("antigravity") { return .antigravity }
        // Older registrations have no explicit client argument. Some hosts also report
        // a generic library name in clientInfo, but launch the server directly.
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidpath(getppid(), &buffer, UInt32(buffer.count)) > 0 else { return nil }
        let parent = URL(fileURLWithPath: String(cString: buffer))
        if parent.lastPathComponent == "codex" { return .codex }
        if parent.path.contains("/Antigravity.app/Contents/") { return .antigravity }
        return nil
    }
}
