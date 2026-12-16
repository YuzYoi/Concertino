import Foundation
import Security
import ServiceManagement
import SystemConfiguration

@objc private protocol ProxyAgentProtocol {
    func perform(_ action: Int, receipt: String, reply: @escaping (Int) -> Void)
}

/// Both the login item and the on-demand LaunchAgent run as the user.
/// No privileged daemon, password, authorization token or TUN right is stored.
enum ProxyBackground {
    typealias Action = BackgroundProxyChange.Action
    typealias Result = BackgroundProxyChange.Result
    static let label = "io.github.idealstarry.concertino.proxy"
    enum Item: CaseIterable {
        case login, proxy
        var service: SMAppService {
            self == .login ? .mainApp : .agent(plistName: label + ".plist")
        }
        var status: SMAppService.Status { service.status }

        func set(_ enabled: Bool) throws {
            let registration = service
            if enabled {
                if registration.status == .notRegistered || registration.status == .notFound {
                    try registration.register()
                }
            } else if registration.status == .enabled || registration.status == .requiresApproval {
                try registration.unregister()
            }
        }
    }

    static var consoleUser: Bool {
        var uid = uid_t.max
        return getuid() != 0 && getuid() == geteuid() &&
            SCDynamicStoreCopyConsoleUser(nil, &uid, nil) != nil && uid == getuid()
    }

    /// A bundle identifier alone is forgeable, especially in ad hoc builds.
    /// The app and agent are the very same signed Mach-O, even across updates.
    static var requirement: String? {
        var code: SecCode?
        var file: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &file) == errSecSuccess, let file,
              SecCodeCopySigningInformation(file, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let fields = info as? [String: Any],
              fields[kSecCodeInfoIdentifier as String] as? String == "io.github.idealstarry.concertino",
              let hash = fields[kSecCodeInfoUnique as String] as? Data, hash.count == 20 else { return nil }
        let digest = hash.map { String(format: "%02x", $0) }.joined()
        let source = "identifier \"io.github.idealstarry.concertino\" and cdhash H\"\(digest)\""
        var rule: SecRequirement?
        guard SecRequirementCreateWithString(source as CFString, [], &rule) == errSecSuccess, let rule,
              SecCodeCheckValidity(code, [], rule) == errSecSuccess else { return nil }
        return source
    }

    static func listenerOwner(_ port: Int) -> pid_t? {
        guard (1024...65535).contains(port),
              let rows = try? LocalProxyHandoff.run("/usr/sbin/lsof",
                ["-nP", "-a", "-sTCP:LISTEN", "-iTCP@127.0.0.1:\(port)", "-FpRufn"]) else { return nil }
        let fields = rows.split(separator: "\n")
        guard fields.count == 5, fields[0].first == "p", fields[1].first == "R",
              let worker = pid_t(fields[1].dropFirst()), worker > 1, fields[2] == "u\(getuid())",
              fields[3].first == "f", fields[4] == "n127.0.0.1:\(port)" else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(worker, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_uid == getuid(), info.pbi_ppid > 1 else { return nil }
        return pid_t(exactly: info.pbi_ppid)
    }

    private final class Reply: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Result?
        private let ready = DispatchSemaphore(value: 0)
        func finish(_ result: Result) {
            lock.withLock {
                guard value == nil else { return }
                value = result
                ready.signal()
            }
        }
        func wait(seconds: Int) -> Result {
            guard ready.wait(timeout: .now() + .seconds(seconds)) == .success else { return .uncertain }
            return lock.withLock { value ?? .uncertain }
        }
    }

    /// Always called off the UI thread. A timeout is ambiguous and cannot
    /// trigger another writer or removal of a recovery receipt.
    static func request(_ action: Action, record: SystemProxy.Receipt? = nil) -> Result {
        guard consoleUser, Item.proxy.status == .enabled, let requirement else { return .unavailable }
        let token: String
        if action == .ping {
            token = ""
        } else {
            guard let record, BackgroundProxyChange.eligible(record),
                  let data = try? Data(contentsOf: MihomoFiles.shared.receipt),
                  (try? PropertyListDecoder().decode(SystemProxy.Receipt.self, from: data)) == record else { return .changed }
            token = MihomoFiles.digest(data)
        }
        let connection = NSXPCConnection(machServiceName: label, options: [])
        let result = Reply()
        connection.setCodeSigningRequirement(requirement)
        connection.remoteObjectInterface = NSXPCInterface(with: ProxyAgentProtocol.self)
        connection.activate()
        defer { connection.invalidate() }
        let object = connection.remoteObjectProxyWithErrorHandler { _ in result.finish(.uncertain) }
        guard let remote = object as? ProxyAgentProtocol else { return .unavailable }
        remote.perform(action.rawValue, receipt: token) { value in result.finish(Result(rawValue: value) ?? .uncertain) }
        return result.wait(seconds: action == .ping ? 4 : 30)
    }

    /// Local, explicit setup for a headless installation. No URL handler or
    /// profile import can request registration. Status queries are read-only.
    static func handle(_ arguments: [String]) -> Bool {
        if arguments == ["--proxy-agent"] {
            guard getppid() == 1, getuid() != 0, getuid() == geteuid(), let requirement else { return true }
            ProxyAgent.serve(requirement)
        }
        let install = arguments == ["--enable-proxy-background"]
        guard install || arguments == ["--proxy-service-status"] else { return false }
        if install, consoleUser, requirement != nil {
            for item in Item.allCases {
                do { try item.set(true) }
                catch { print(item, (error as NSError).domain, (error as NSError).code) }
            }
        }
        print("Signed", requirement != nil, "console", consoleUser)
        for item in Item.allCases { print(item, item.status.rawValue) }
        let connected = request(.ping) == .success
        print("Proxy agent connected", connected)
        if install, connected, let record = try? SystemProxy.receipt(.shared),
           BackgroundProxyChange.eligible(record), let live = SCDynamicStoreCopyProxies(nil) as? [String: Any],
           SystemProxy.matches(live, port: record.port) {
            print("Current proxy verified", request(.verify, record: record) == .success)
        }
        return true
    }
}

private final class ProxyAgent: NSObject, NSXPCListenerDelegate, ProxyAgentProtocol, @unchecked Sendable {
    private let requirement: String
    private let writes = NSLock()
    private var generation = 0

    // launchd keeps the registration. Release the process after a short
    // idle period so an app upgrade never keeps an old agent alive all day.
    private func scheduleIdleExit() {
        let ticket = writes.withLock { generation += 1; return generation }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 25) { [self] in
            writes.withLock { if ticket == generation { exit(EXIT_SUCCESS) } }
        }
    }

    init(_ requirement: String) { self.requirement = requirement }

    static func serve(_ requirement: String) -> Never {
        let listener = NSXPCListener(machServiceName: ProxyBackground.label)
        let agent = ProxyAgent(requirement)
        agent.scheduleIdleExit()
        listener.delegate = agent
        listener.resume()
        withExtendedLifetime((listener, agent)) { dispatchMain() }
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard connection.effectiveUserIdentifier == getuid(), connection.processIdentifier > 1 else { return false }
        scheduleIdleExit()
        connection.setCodeSigningRequirement(requirement)
        connection.exportedInterface = NSXPCInterface(with: ProxyAgentProtocol.self)
        connection.exportedObject = self
        connection.activate()
        return true
    }

    func perform(_ action: Int, receipt token: String, reply: @escaping (Int) -> Void) {
        guard let connection = NSXPCConnection.current(), connection.effectiveUserIdentifier == getuid(),
              let operation = BackgroundProxyChange.Action(rawValue: action), ProxyBackground.consoleUser else {
            return reply(BackgroundProxyChange.Result.unavailable.rawValue)
        }
        if operation == .ping { return reply(BackgroundProxyChange.Result.success.rawValue) }
        let client = connection.processIdentifier
        let result: BackgroundProxyChange.Result = writes.withLock {
            let url = MihomoFiles.shared.receipt
            var status = stat()
            guard token.utf8.count == 64, lstat(url.path, &status) == 0, status.st_mode & S_IFMT == S_IFREG,
                  status.st_mode & 0o077 == 0, status.st_uid == getuid(), status.st_size <= 8192,
                  let data = try? Data(contentsOf: url), MihomoFiles.digest(data) == token,
                  let record = try? PropertyListDecoder().decode(SystemProxy.Receipt.self, from: data),
                  ProxyBackground.consoleUser else { return .changed }
            return BackgroundProxyChange(owns: { port in
                guard let owner = ProxyBackground.listenerOwner(port) else { return false }
                if owner == client { return true }
                // The setup command may only confirm already-enabled flags of a
                // signed running GUI. It cannot enable a new endpoint.
                guard operation == .verify else { return false }
                var code: SecCode?, rule: SecRequirement?
                let query = [kSecGuestAttributePid as String: NSNumber(value: owner)] as CFDictionary
                return SecCodeCopyGuestWithAttributes(nil, query, [], &code) == errSecSuccess &&
                    SecRequirementCreateWithString(self.requirement as CFString, [], &rule) == errSecSuccess &&
                    code.map { SecCodeCheckValidity($0, [], rule) == errSecSuccess } == true
            }).perform(operation, record: record)
        }
        scheduleIdleExit()
        reply(result.rawValue)
    }
}
