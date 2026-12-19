import Foundation
import SystemConfiguration

/// A handoff between two already running local listeners only needs to
/// change port numbers. Never disable a proxy between the two endpoints.
struct LocalProxyHandoff {
    struct Snapshot {
        let name: String
        let settings: [String: Any]

        func port(_ kind: String) -> Int? {
            guard settings[kind + "Enable"] as? Int == 1,
                  settings[kind + "Proxy"] as? String == "127.0.0.1",
                  let port = settings[kind + "Port"] as? Int, (1024...65535).contains(port)
            else { return nil }
            return port
        }

        var commonPort: Int? {
            guard let port = port("HTTP"), SystemProxy.matches(settings, port: port) else { return nil }
            return port
        }

        func references(_ endpoint: Int) -> Bool {
            SystemProxy.protocols.contains { port($0) == endpoint }
        }
    }

    var read: (String) throws -> Snapshot = snapshot
    var change: (String, String, Int, Int) throws -> Void = setPort
    var primary: () -> String? = { SystemProxy.primary()?.id }
    var listening: (Int) -> Bool = isListening

    /// During an update the old app can quit without a settings transaction
    /// only once both the stored service and the live route have moved.
    func hasMoved(from receipt: SystemProxy.Receipt, live: [String: Any]) -> Bool {
        guard receipt.standby == nil, receipt.localPort == nil, primary() == receipt.service,
              let port = try? read(receipt.service).commonPort, port != receipt.port,
              SystemProxy.matches(live, port: port), listening(port) else { return false }
        return true
    }

    private static func isListening(_ port: Int) -> Bool {
        guard (1024...65535).contains(port) else { return false }
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.stride)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = UInt16(port).bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { return false }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.stride))
            }
        }
        if result == 0 { return true }
        var pollFD = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        guard errno == EINPROGRESS, poll(&pollFD, 1, 500) > 0 else { return false }
        var error: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        return getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &length) == 0 && error == 0
    }

    private static func snapshot(_ id: String) throws -> Snapshot {
        guard let preferences = SCPreferencesCreate(nil, "Concertino" as CFString, nil),
              let set = SCNetworkSetCopyCurrent(preferences),
              let services = SCNetworkSetCopyServices(set) as? [SCNetworkService],
              let service = services.first(where: { SCNetworkServiceGetServiceID($0) as String? == id }),
              let name = SCNetworkServiceGetName(service) as String?, !name.isEmpty, !name.hasPrefix("-"),
              services.filter({ SCNetworkServiceGetName($0) as String? == name }).count == 1,
              let proto = SCNetworkServiceCopyProtocol(service, kSCNetworkProtocolTypeProxies),
              SCNetworkProtocolGetEnabled(proto),
              let settings = SCNetworkProtocolGetConfiguration(proto) as? [String: Any]
        else { throw ProxyFailure.changed }
        return Snapshot(name: name, settings: settings)
    }

    static func run(_ path: String, _ arguments: [String]) throws -> String {
        let tool = Process(), pipe = Pipe()
        tool.executableURL = URL(fileURLWithPath: path)
        tool.arguments = arguments
        tool.environment = ["LC_ALL": "C", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        tool.standardInput = FileHandle.nullDevice
        tool.standardOutput = pipe
        tool.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        tool.terminationHandler = { _ in done.signal() }
        try tool.run()
        guard done.wait(timeout: .now() + 5) == .success else {
            if tool.isRunning { tool.terminate() }
            throw ProxyFailure.authorization
        }
        guard tool.terminationStatus == 0 else { throw ProxyFailure.authorization }
        return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    }

    private static func setPort(_ kind: String, _ name: String, _ expected: Int, _ port: Int) throws {
        let flag: String
        switch kind {
        case "HTTP": flag = "webproxy"
        case "HTTPS": flag = "securewebproxy"
        case "SOCKS": flag = "socksfirewallproxy"
        default: throw ProxyFailure.changed
        }
        // Do not change authenticated proxies, stale endpoints or a service
        // that another client has just edited.
        let current = try run("/usr/sbin/networksetup", ["-get" + flag, name]).split(separator: "\n").map(String.init)
        guard current == ["Enabled: Yes", "Server: 127.0.0.1", "Port: \(expected)", "Authenticated Proxy Enabled: 0"]
        else { throw ProxyFailure.changed }
        _ = try run("/usr/sbin/networksetup", ["-set" + flag, name, "127.0.0.1", String(port), "off"])
    }

    func transfer(_ receipt: SystemProxy.Receipt, restoring: Bool) throws {
        guard let previous = receipt.localPort, (1024...65535).contains(previous), previous != receipt.port,
              (1024...65535).contains(receipt.port), receipt.enabled else { throw ProxyFailure.restore }
        let source = restoring ? receipt.port : previous
        let target = restoring ? previous : receipt.port
        for kind in SystemProxy.protocols {
            let current = try read(receipt.service)
            if restoring && current.port(kind) != source { continue }
            guard restoring || (primary() == receipt.service && current.port(kind) == source &&
                !SystemProxy.automatic.contains(where: { current.settings[$0] as? Int == 1 }))
            else { throw ProxyFailure.changed }
            guard listening(target) else { throw ProxyFailure.restore }
            try change(kind, current.name, source, target)
            guard try read(receipt.service).port(kind) == target else { throw ProxyFailure.authorization }
        }
        let result = try read(receipt.service)
        if restoring {
            guard !SystemProxy.protocols.contains(where: { result.port($0) == source }) else { throw ProxyFailure.restore }
        } else if result.commonPort != target || primary() != receipt.service || !listening(target) {
            throw ProxyFailure.changed
        }
    }
}
