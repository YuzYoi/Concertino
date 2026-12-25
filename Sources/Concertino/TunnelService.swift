import Foundation
import Darwin
import Security
import ServiceManagement
import os
import ConcertinoCore

/// Administrative authorization is confined to explicit installation, repair
/// and removal. A normal TUN switch can only call the fixed XPC protocol.
enum TunnelService {
    enum State: Equatable, Sendable {
        case absent, installed, update, disabled
        var present: Bool { self != .absent }
    }

    private static let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/" + TunnelRegistration.helperName)
    private static let registration = TunnelRegistration.current()

    private static func sealedHelper() -> Data? {
        var file: SecStaticCode?, rule: SecRequirement?
        let flags = SecCSFlags(rawValue: kSecCSCheckNestedCode | kSecCSStrictValidate)
        guard let exact = ProxyBackground.requirement,
              SecRequirementCreateWithString(exact as CFString, [], &rule) == errSecSuccess, let rule,
              SecStaticCodeCreateWithPath(Bundle.main.bundleURL as CFURL, [], &file) == errSecSuccess, let file,
              SecStaticCodeCheckValidity(file, flags, rule) == errSecSuccess,
              let payload = try? Data(contentsOf: helper), !payload.isEmpty, payload.count < 10_000_000,
              SecStaticCodeCheckValidity(file, flags, rule) == errSecSuccess else { return nil }
        return payload
    }

    private static func helperHash(_ url: URL) -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, [], nil) == errSecSuccess else { return nil }
        return TunnelRegistration.hash(of: code, identifier: TunnelRegistration.helperID)
    }

    private static let expected = helperHash(helper)

    static func state() -> State {
        guard let registration else { return .absent }
        let plist = URL(fileURLWithPath: registration.plist)
        let binary = URL(fileURLWithPath: registration.executable)
        let fm = FileManager.default
        guard fm.fileExists(atPath: plist.path) || fm.fileExists(atPath: binary.path) else { return .absent }
        if SMAppService.statusForLegacyPlist(at: plist) == .requiresApproval { return .disabled }
        for url in [plist, binary] {
            var s = stat()
            guard lstat(url.path, &s) == 0, s.st_mode & S_IFMT == S_IFREG,
                  s.st_uid == 0, s.st_mode & 0o022 == 0, s.st_nlink == 1 else { return .update }
        }
        guard let data = try? Data(contentsOf: plist),
              let manifest = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              manifest["ProgramArguments"] as? [String] == registration.arguments,
              let expected, helperHash(binary) == expected else { return .update }
        return .installed
    }

    /// The only privileged shell operation stages a known copy in a private
    /// root directory. Use the digest of the sealed bytes, never a digest
    /// supplied by the staged file. No user configuration is interpreted.
    static func setupCommand(registration: TunnelRegistration, staging: URL, payload: Data, install: Bool) -> String {
        let path = "'" + staging.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let script = """
        set -eu
        umask 077
        dir=$(/usr/bin/mktemp -d /private/var/run/concertino.install.XXXXXXXX)
        trap '/bin/rm -rf "$dir"' EXIT
        cd "$dir"
        /bin/cat \(path) > setup
        actual=$(/usr/bin/shasum -a 256 setup | /usr/bin/awk '{print $1}')
        test "$actual" = "\(MihomoFiles.digest(payload))"
        /bin/chmod 700 setup
        "$dir/setup" \(install ? "install" : "remove") \(registration.uid) \(registration.client)
        """
        return "/usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/sh -c '" +
            script.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func stage(_ staging: URL) throws -> Data {
        guard let payload = sealedHelper(), let expected else { throw ProxyFailure.tunnelService }
        try payload.write(to: staging, options: .withoutOverwriting)
        guard helperHash(staging) == expected else { throw ProxyFailure.tunnelService }
        return payload
    }

    // Settings and the menu can initiate setup independently. Never queue a
    // second authorization behind one the user may be about to cancel.
    private static let settingUp = OSAllocatedUnfairLock(initialState: false)

    static func set(_ enabled: Bool, repair: Bool = false) async throws {
        let acquired = settingUp.withLock { active in
            guard !active else { return false }
            active = true
            return true
        }
        guard acquired else { throw ProxyFailure.tunnelSetup }
        defer { settingUp.withLock { $0 = false } }
        guard let registration, ProxyBackground.consoleUser else { throw ProxyFailure.authorization }
        let current = state()
        if !enabled && !current.present { return }
        if enabled && current == .installed && !repair && ping() { return }
        if enabled && current == .disabled { throw ProxyFailure.tunnelApproval }
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: staging) }
        let payload = try stage(staging)
        let command = setupCommand(registration: registration, staging: staging, payload: payload, install: enabled)
        let result = await VPSDiagnostics.run("/usr/bin/osascript", [
            "-e", "on run argv", "-e", "do shell script (item 1 of argv) with administrator privileges",
            "-e", "end run", command
        ], timeout: 180, capture: false)
        guard result?.0 == 0 else { throw ProxyFailure.tunnelSetup }
        if enabled {
            for _ in 0..<4 {
                if state() == .installed, ping() { return }
                try await Task.sleep(for: .milliseconds(350))
            }
            throw state() == .disabled ? ProxyFailure.tunnelApproval : ProxyFailure.tunnelService
        }
        guard state() == .absent else { throw ProxyFailure.tunnelService }
    }

    private final class Answer: @unchecked Sendable {
        private let lock = NSLock()
        private var answer: Bool?
        private let received = DispatchSemaphore(value: 0)
        func accept(_ value: Bool) {
            lock.withLock {
                if answer == nil { answer = value; received.signal() }
            }
        }
        func wait(_ seconds: Int) -> Bool {
            received.wait(timeout: .now() + .seconds(seconds)) == .success && lock.withLock { answer == true }
        }
    }

    /// Only called away from the main actor. Timeout and rejection are final
    /// for this attempt. Neither can trigger setup or a second writer.
    private static func request(seconds: Int,
        _ body: (TunnelControl, @escaping (Bool) -> Void) -> Void) -> Bool {
        guard let registration, let expected, ProxyBackground.consoleUser, state() == .installed else { return false }
        let reply = Answer()
        let connection = NSXPCConnection(machServiceName: registration.label, options: .privileged)
        connection.setCodeSigningRequirement("identifier \"\(TunnelRegistration.helperID)\" and cdhash H\"\(expected)\"")
        connection.remoteObjectInterface = NSXPCInterface(with: TunnelControl.self)
        connection.interruptionHandler = { reply.accept(false) }
        connection.invalidationHandler = { reply.accept(false) }
        connection.activate()
        defer { connection.invalidate() }
        guard let remote = connection.remoteObjectProxyWithErrorHandler({ _ in reply.accept(false) }) as? TunnelControl
        else { return false }
        body(remote, reply.accept)
        return reply.wait(seconds)
    }

    static func ping() -> Bool { request(seconds: 5) { $0.ping(reply: $1) } }

    static func requireConnection() async throws {
        if !ping() {
            throw state() == .disabled ? ProxyFailure.tunnelApproval : ProxyFailure.tunnelService
        }
    }

    private static func openFile(_ url: URL, lease: Bool) throws -> FileHandle {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw ProxyFailure.tunnel }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard TunnelFiles.valid(file, uid: getuid(), lease: lease) else { throw ProxyFailure.tunnel }
        return file
    }

    static func checkCore() -> Bool {
        guard let core = try? openFile(MihomoFiles.shared.binary, lease: false),
              let installed = MihomoFiles.installed(MihomoFiles.shared.binary) else { return false }
        return request(seconds: 10) { $0.check(core, proof: installed.proof ?? Data(), reply: $1) }
    }

    static func start(_ bridge: TunnelBridge, files: MihomoFiles, worker: pid_t) throws {
        guard files.root == MihomoFiles.shared.root, let index = bridge.parameters.index else { throw ProxyFailure.tunnel }
        guard let installed = MihomoFiles.installed(files.binary) else { throw ProxyFailure.binary }
        let core = try openFile(files.binary, lease: false), lease = try openFile(bridge.lease, lease: true)
        guard request(seconds: 12, { remote, answer in
            remote.start(core, proof: installed.proof ?? Data(), lease: lease, device: index, port: bridge.port, dns: bridge.dnsPort,
                         worker: worker, reply: answer)
        }) else { throw ProxyFailure.tunnel }
    }

    /// Local setup and a read-only health check. Neither endpoint starts TUN.
    static func handle(_ args: [String]) -> Bool {
        if args == ["--check-tun-package"] {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let valid = registration != nil && (try? stage(url)) != nil
            try? FileManager.default.removeItem(at: url)
            guard valid, MihomoRelease.bundled.proof != nil,
                  Bundle.main.object(forInfoDictionaryKey: "ConcertinoUpdatePublicKey") as? String == MihomoManifest.publicKey
            else { exit(EXIT_FAILURE) }
            print("Verified the signed app and its bundled TUN helper.")
            return true
        }
        let install = args == ["--enable-tun-service"]
        guard install || args == ["--tun-service-status"] else { return false }
        Task.detached {
            if install {
                do { try await set(true) }
                catch { print("TUN setup:", (error as? ProxyFailure)?.message ?? "Failed") }
            }
            let current = state()
            let reachable = ping()
            let verified = reachable && checkCore()
            print("TUN service:", current, "connected:", reachable, "core check:", verified)
            exit(verified ? EXIT_SUCCESS : EXIT_FAILURE)
        }
        dispatchMain()
    }
}
