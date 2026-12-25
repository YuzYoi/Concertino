import Foundation
import Darwin
import CryptoKit
import Security

/// Compiled into the app and the standalone TUN helper. No profile data,
/// arbitrary configuration, file paths or commands cross this interface.
@objc(ConcertinoTunnelControl) protocol TunnelControl {
    func ping(reply: @escaping (Bool) -> Void)
    func check(_ core: FileHandle, proof: Data, reply: @escaping (Bool) -> Void)
    func start(_ core: FileHandle, proof: Data, lease: FileHandle, device: Int, port: Int, dns: Int,
               worker: Int32, reply: @escaping (Bool) -> Void)
}

enum VerifiedMihomo {
    static let version = "v1.19.35"
    #if arch(arm64)
    static let architecture = "arm64"
    static let archiveDigest = "82964a173f0c8741e22cf361dd9b78da1e8840c02ec0a1af6b5aa849a684aed7"
    static let official = "059cdc6ea7b10b4fdbf61be6541160a833a095f53ba1618aec3363a8c37c0f05"
    // Also recognize previously verified installations for offline use and recovery.
    static let builds = [official: version,
                         "1242e5816e0a6d07459fe1f26d0c6ded8ed4b464cf120b818b9ef39c55f913c5": "v1.19.35"]
    #else
    static let architecture = "amd64-compatible"
    static let archiveDigest = "59d6ff6d2e9d38ea5716e430edb400c3492eafb4e9e3eda6b3d933dd5f6f6147"
    static let official = "fd30b232d11f0e3c7e5ac049bbf26bf84d9aeecca5de528eb739a84e2ddb18ed"
    static let builds = [official: version]
    #endif
}

struct TunnelParameters: Equatable, Sendable {
    let device: String
    let port: Int
    let dnsPort: Int

    var index: Int? {
        guard let n = Int(device.dropFirst(4)), (20...198).contains(n), device == "utun\(n)",
              (1024...65535).contains(port), (17898...17998).contains(dnsPort), port != dnsPort else { return nil }
        return n
    }

    func configuration() throws -> Data? {
        guard index != nil else { return nil }
        let tun: [String: Any] = ["enable": true, "device": device, "stack": "gvisor", "mtu": 1500,
                                  "auto-route": true, "auto-detect-interface": true,
                                  "dns-hijack": ["any:53", "tcp://any:53"]]
        let peer: [String: Any] = ["name": "Local", "type": "socks5", "server": "127.0.0.1",
                                   "port": port, "udp": true, "interface-name": "lo0"]
        let dns: [String: Any] = ["enable": true, "enhanced-mode": "fake-ip",
                                  "nameserver": ["127.0.0.1:\(dnsPort)"]]
        // macOS may already have an address cached when TUN starts. Preserve the
        // requested host in the SOCKS handoff for public TLS/QUIC connections that
        // arrived with only an IP. Do not reinterpret LAN or link-local endpoints.
        let securePorts = ["ports": [443, 8443]]
        let sniffer: [String: Any] = [
            "enable": true, "parse-pure-ip": true, "force-dns-mapping": false, "override-destination": true,
            "sniff": ["TLS": securePorts, "QUIC": securePorts],
            "skip-dst-address": ["0.0.0.0/8", "10.0.0.0/8", "100.64.0.0/10", "127.0.0.0/8",
                                 "169.254.0.0/16", "172.16.0.0/12", "192.168.0.0/16", "224.0.0.0/4",
                                 "::/128", "::1/128", "fc00::/7", "fe80::/10", "ff00::/8"]
        ]
        let config: [String: Any] = ["mode": "rule", "tun": tun, "ipv6": true, "dns": dns, "log-level": "silent",
                                     "sniffer": sniffer,
                                     "proxies": [peer], "rules": ["MATCH,Local"], "allow-lan": false]
        return try JSONSerialization.data(withJSONObject: config, options: [.sortedKeys, .withoutEscapingSlashes])
    }
}

/// The per-account job is reachable only in the system bootstrap domain.
/// Neither a bundle ID by itself nor an arbitrary user-chosen path is a trust anchor.
struct TunnelRegistration: Equatable, Sendable {
    static let appID = "io.github.idealstarry.concertino"
    static let helperID = appID + ".tun"
    static let helperName = "ConcertinoTUN"
    let uid: uid_t
    let client: String

    init?(uid: uid_t, client: String) {
        guard uid >= 501, uid < Int32.max, Self.validHash(client) || Self.validTeam(client) else { return nil }
        self.uid = uid
        self.client = client
    }

    private static func validHash(_ value: String) -> Bool {
        value.utf8.count == 40 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static func validTeam(_ value: String) -> Bool {
        value.utf8.count == 10 && value.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) }
    }

    var requirement: String {
        let identifier = "identifier \"\(Self.appID)\" and "
        if Self.validHash(client) { return identifier + "cdhash H\"\(client)\"" }
        return identifier + "anchor apple generic and certificate leaf[subject.OU] = \"\(client)\""
    }

    var label: String { Self.helperID + ".\(uid)" }
    var executable: String { "/Library/PrivilegedHelperTools/" + label }
    var plist: String { "/Library/LaunchDaemons/" + label + ".plist" }
    var arguments: [String] { [executable, "serve", String(uid), client] }

    func manifest() throws -> Data {
        let contents: [String: Any] = [
            "Label": label, "ProgramArguments": arguments, "AssociatedBundleIdentifiers": [Self.appID],
            "MachServices": [label: true], "ProcessType": "Standard", "ExitTimeOut": 5
        ]
        return try PropertyListSerialization.data(fromPropertyList: contents, format: .xml, options: 0)
    }

    static func hash(of file: SecStaticCode, identifier: String) -> String? {
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(file, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let fields = info as? [String: Any], fields[kSecCodeInfoIdentifier as String] as? String == identifier,
              let data = fields[kSecCodeInfoUnique as String] as? Data, data.count == 20 else { return nil }
        return data.map { String(format: "%02x", $0) }.joined()
    }

    static func matches(_ code: SecCode, _ source: String) -> Bool {
        var rule: SecRequirement?
        guard SecRequirementCreateWithString(source as CFString, [], &rule) == errSecSuccess, let rule else { return false }
        return SecCodeCheckValidity(code, [], rule) == errSecSuccess
    }

    static func current() -> Self? {
        var code: SecCode?, file: SecStaticCode?, info: CFDictionary?
        guard getuid() == geteuid(),
              SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &file) == errSecSuccess, let file,
              let hash = hash(of: file, identifier: appID),
              let exact = Self(uid: getuid(), client: hash), matches(code, exact.requirement) else { return nil }
        if SecCodeCopySigningInformation(file, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
           let team = (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String,
           validTeam(team), let stable = Self(uid: getuid(), client: team), matches(code, stable.requirement) {
            return stable
        }
        return exact
    }
}

enum TunnelFiles {
    static func valid(_ handle: FileHandle, uid: uid_t, lease: Bool) -> Bool {
        let fd = handle.fileDescriptor
        var s = stat()
        guard fd >= 0, fstat(fd, &s) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_uid == uid,
              s.st_nlink == 1, s.st_mode & 0o022 == 0, fcntl(fd, F_GETFL) & O_ACCMODE == O_RDONLY else { return false }
        return lease ? s.st_size == 0 && s.st_mode & 0o077 == 0 : (1..<100_000_000).contains(s.st_size)
    }

    /// Validate bytes *after* copying. Never execute the client's path or read
    /// a profile, controller address, shell fragment or DNS server from IPC.
    static func copyCore(_ handle: FileHandle, proof: Data = Data(), uid: uid_t, to executable: URL) throws {
        guard valid(handle, uid: uid, lease: false) else { throw CocoaError(.fileReadNoPermission) }
        let fd = open(executable.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        let copy = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var hasher = SHA256(), total = 0
        while let data = try handle.read(upToCount: 512 * 1024), !data.isEmpty {
            total += data.count
            guard total < 100_000_000 else { throw CocoaError(.fileReadTooLarge) }
            hasher.update(data: data)
            try copy.write(contentsOf: data)
        }
        let fingerprint = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        // Verify the exact root-owned copy, never a path or hash asserted by the client.
        let accepted = proof.isEmpty ? VerifiedMihomo.builds[fingerprint] != nil
                                     : MihomoManifest(proof)?.asset.executable == fingerprint
        guard accepted, fchmod(fd, 0o700) == 0 else {
            throw CocoaError(.executableNotLoadable)
        }
        try copy.close()
    }
}

/// A GUI owns a worker, which owns a single unprivileged Mihomo child.
/// Both the mixed listener and the DNS listener must belong to that child.
struct TunnelPeer: Sendable {
    let uid: uid_t
    let client: pid_t
    let worker: pid_t

    func owns(_ pid: pid_t, parent: pid_t) -> Bool {
        var record = proc_bsdinfo()
        let length = Int32(MemoryLayout<proc_bsdinfo>.size)
        return pid > 1 && parent > 1 && proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &record, length) == length &&
            record.pbi_uid == uid && record.pbi_ruid == uid && record.pbi_ppid == parent
    }

    func core(for params: TunnelParameters) -> pid_t? {
        guard params.index != nil, owns(worker, parent: client) else { return nil }
        var children = [pid_t](repeating: 0, count: 8)
        let count = children.withUnsafeMutableBytes { proc_listchildpids(worker, $0.baseAddress, Int32($0.count)) }
        guard count == 1, let pid = children.first, owns(pid, parent: worker) else { return nil }
        let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard (1..<4_194_304).contains(needed) else { return nil }
        let stride = MemoryLayout<proc_fdinfo>.stride
        var fds = [proc_fdinfo](repeating: .init(), count: Int(needed) / stride + 32)
        let bytes = fds.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
        guard bytes > 0 else { return nil }
        var neededPorts: Set<Int> = [params.port, params.dnsPort]
        for fd in fds.prefix(Int(bytes) / stride) where fd.proc_fdtype == PROX_FDTYPE_SOCKET {
            var socket = socket_fdinfo()
            let length = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &socket, length) == length,
                  socket.psi.soi_kind == SOCKINFO_TCP, socket.psi.soi_family == AF_INET else { continue }
            let tcp = socket.psi.soi_proto.pri_tcp
            guard tcp.tcpsi_state == TSI_S_LISTEN,
                  tcp.tcpsi_ini.insi_laddr.ina_46.i46a_addr4.s_addr == inet_addr("127.0.0.1") else { continue }
            neededPorts.remove(Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: tcp.tcpsi_ini.insi_lport))))
            if neededPorts.isEmpty { return pid }
        }
        return nil
    }
}

/// Only explicit arguments, a private working directory and standard system tools.
/// Child processes stay in the launchd job's group and inherit no XPC descriptors.
enum CoreProcess {
    private static func workingDirectory(_ actions: inout posix_spawn_file_actions_t?, path: String) -> Int32 {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            return posix_spawn_file_actions_addchdir(&actions, path)
        } else {
            return posix_spawn_file_actions_addchdir_np(&actions, path)
        }
        #else
        return posix_spawn_file_actions_addchdir_np(&actions, path)
        #endif
    }

    static func spawn(_ command: [String], directory: URL, isolated: Bool = false) throws -> pid_t {
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { throw CocoaError(.executableNotLoadable) }
        defer { posix_spawn_file_actions_destroy(&actions) }
        guard posix_spawnattr_init(&attributes) == 0 else { throw CocoaError(.executableNotLoadable) }
        defer { posix_spawnattr_destroy(&attributes) }
        var mask = sigset_t()
        sigemptyset(&mask)
        var defaults = sigset_t()
        sigemptyset(&defaults)
        sigaddset(&defaults, SIGTERM)
        let flags = POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF
        guard posix_spawnattr_setflags(&attributes, Int16(flags)) == 0,
              posix_spawnattr_setsigdefault(&attributes, &defaults) == 0,
              posix_spawnattr_setsigmask(&attributes, &mask) == 0,
              !isolated || workingDirectory(&actions, path: directory.path) == 0,
              posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0) == 0,
              posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0) == 0,
              posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0) == 0
        else { throw CocoaError(.executableNotLoadable) }
        var environment = ["HOME=" + directory.path, "PATH=/usr/bin:/bin:/usr/sbin:/sbin"]
        if isolated { environment.append("TMPDIR=" + directory.path) }
        var args = command.map { strdup($0) } + [nil]
        var env = environment.map { strdup($0) } + [nil]
        defer { for string in args + env { free(string) } }
        guard !args.dropLast().contains(nil), !env.dropLast().contains(nil) else { throw CocoaError(.executableNotLoadable) }
        var pid: pid_t = 0
        guard posix_spawn(&pid, command[0], &actions, &attributes, &args, &env) == 0, pid > 1
        else { throw CocoaError(.executableNotLoadable) }
        return pid
    }
}
