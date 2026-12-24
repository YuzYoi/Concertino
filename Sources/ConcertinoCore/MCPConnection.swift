import CryptoKit
import Darwin
import Foundation

/// Each initialized stdio transport owns one exclusively locked file for its lifetime.
public final class MCPConnection {
    public enum Activity: Equatable, Sendable {
        case inactive, current, otherBuild, mixed
    }

    private let descriptor: Int32
    private let marker: URL

    /// Bump only when MCP tool schemas, stdio framing, or worker contracts change incompatibly.
    /// Avoids invalidating running Codex/Antigravity MCP transports on UI-only app rebuilds.
    // Older transports cannot present or advance an in-chat Ensemble.
    public static let protocolVersion = "concertino-mcp-protocol-2026-12-24-v4"

    private static let currentBuild: String? = buildIdentifier(for: protocolVersion)
    // v3 already verifies callers, scoped projects and review consent. Keep
    // those workflows available during a rolling update, but never claim it
    // supports the in-chat Ensemble or control tools introduced in v4.
    static let projectBuild = buildIdentifier(for: "concertino-mcp-protocol-2026-12-14-v3")
    private static func buildIdentifier(for version: String) -> String {
        let hash = Array(SHA256.hash(data: Data(version.utf8)))
        var bytes = Array(hash.prefix(16))
        bytes[6] = (bytes[6] & 0x0f) | 0x50
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        let tuple: uuid_t = (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        )
        return UUID(uuid: tuple).uuidString
    }

    private static let executablePath: String = {
        let executable = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
        return executable.resolvingSymlinksInPath().standardizedFileURL.path
    }()
    private static let installation = digest(executablePath)
    private static let knownLegacyKeys = NSCache<NSString, NSNumber>()
    private static var markerRoot: URL { SessionLinks.supportDirectory.appendingPathComponent("MCPConnections") }

    private static func digest(_ identity: String) -> String {
        SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func directory(_ agent: Agent) -> URL {
        markerRoot.appendingPathComponent("v2/\(installation)/\(agent.rawValue)", isDirectory: true)
    }

    public init?(_ agent: Agent) {
        guard let build = Self.currentBuild else { return nil }
        let directory = Self.directory(agent)
        guard (try? FileManager.default.createDirectory(at: directory,
                 withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])) != nil else { return nil }
        let marker = directory.appendingPathComponent("\(build).\(UUID().uuidString)")
        let fd = open(marker.path, O_RDWR | O_CREAT | O_EXCL | O_EXLOCK | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return nil }
        descriptor = fd
        self.marker = marker
    }

    deinit {
        unlink(marker.path)
        close(descriptor)
    }

    public static func activity(_ agent: Agent, projectToolsOnly: Bool = false) -> Activity {
        guard let currentBuild else { return .inactive }
        let active = activity(in: directory(agent), currentBuild: currentBuild, projectToolsOnly: projectToolsOnly)
        guard active == .current || active == .inactive, legacyTransportIsLive(agent) else { return active }
        return active == .current ? .mixed : .otherBuild
    }

    static func activity(in hostDirectory: URL, currentBuild: String, projectToolsOnly: Bool = false) -> Activity {
        guard let current = UUID(uuidString: currentBuild),
              let files = try? FileManager.default.contentsOfDirectory(at: hostDirectory,
                  includingPropertiesForKeys: nil, options: .skipsHiddenFiles) else { return .inactive }
        var hasCurrent = false
        var hasOther = false
        let staleBefore = Date().addingTimeInterval(-60)
        for file in files {
            let parts = file.lastPathComponent.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count == 2, let build = UUID(uuidString: String(parts[0])),
                  UUID(uuidString: String(parts[1])) != nil else { continue }
            guard isHeld(file) else {
                pruneStaleMarker(file, olderThan: staleBefore)
                continue
            }
            if build == current || (projectToolsOnly && build.uuidString == projectBuild) {
                hasCurrent = true
            } else { hasOther = true }
            if hasCurrent && hasOther { return .mixed }
        }
        if hasCurrent { return .current }
        return hasOther ? .otherBuild : .inactive
    }

    private static func pruneStaleMarker(_ file: URL, olderThan cutoff: Date) {
        let fd = open(file.path, O_RDWR | O_EXLOCK | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { return }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return }
        let modified = Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec))
        if modified < cutoff { unlink(file.path) }
    }

    // Older releases keyed a shared lease by the installation path and the loaded build UUID.
    // The binary on disk can already have changed. Match the kernel-reported UUID of a process
    // holding the old file so a second installation sharing the same support directory is excluded.
    private static func legacyTransportIsLive(_ agent: Agent) -> Bool {
        guard let directories = try? FileManager.default.contentsOfDirectory(at: markerRoot,
            includingPropertiesForKeys: nil, options: .skipsHiddenFiles) else { return false }
        for directory in directories {
            let key = directory.lastPathComponent
            guard key.utf8.count == 64, key.allSatisfy(\.isHexDigit) else { continue }
            let file = directory.appendingPathComponent(agent.rawValue)
            guard isHeld(file, lockType: F_RDLCK) else { continue }
            if key == installation || knownLegacyKeys.object(forKey: key as NSString) != nil { return true }
            let count = proc_listpidspath(UInt32(PROC_UID_ONLY), getuid(), file.path, 0, nil, 0)
            guard count > 0 else { continue }
            var pids = [pid_t](repeating: 0, count: Int(count) / MemoryLayout<pid_t>.stride + 8)
            let bytes = pids.withUnsafeMutableBytes {
                proc_listpidspath(UInt32(PROC_UID_ONLY), getuid(), file.path, 0, $0.baseAddress, Int32($0.count))
            }
            for pid in pids.prefix(Int(max(bytes, 0)) / MemoryLayout<pid_t>.stride) where pid != getpid() {
                var usage = rusage_info_v0()
                let result = withUnsafeMutablePointer(to: &usage) { pointer in
                    pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                        proc_pid_rusage(pid, RUSAGE_INFO_V0, $0)
                    }
                }
                if result == 0, digest(executablePath + "\n" + UUID(uuid: usage.ri_uuid).uuidString) == key {
                    // Cache only the immutable attribution. Recheck the live lock on every poll.
                    knownLegacyKeys.setObject(true, forKey: key as NSString)
                    return true
                }
            }
        }
        return false
    }

    private static func isHeld(_ file: URL, lockType: Int32 = F_WRLCK) -> Bool {
        let fd = open(file.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return false }
        // On Darwin, F_GETLK reports BSD shared/exclusive locks without acquiring a
        // lock of our own. Two Settings readers cannot make one another look connected.
        var query = flock(l_start: 0, l_len: 0, l_pid: 0, l_type: Int16(F_WRLCK), l_whence: Int16(SEEK_SET))
        return fcntl(fd, F_GETLK, &query) == 0 && query.l_type == Int16(lockType)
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
