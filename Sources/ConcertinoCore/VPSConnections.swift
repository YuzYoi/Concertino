import Darwin
import Foundation
import Network

public struct VPSServerRoute: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case anytls, vless
        public var title: String { self == .anytls ? "AnyTLS" : "VLESS" }
    }
    public let kind: Kind
    public let port: UInt16
}

public struct VPSPeer: Hashable, Sendable {
    public let address: String
    public let port: UInt16

    public init(address: String, port: UInt16) {
        self.address = address
        self.port = port
    }
}

public struct VPSActivity: OptionSet, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let connected: Self = []
    public static let sending = Self(rawValue: 1)
    public static let receiving = Self(rawValue: 2)
}

public struct VPSByteRate: Equatable, Sendable {
    public init() {}
    public var upload: Double = 0
    public var download: Double = 0

    public static func formatted(_ bytesPerSecond: Double, locale: Locale) -> String {
        let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...1)).locale(locale)
        if bytesPerSecond > 0 && bytesPerSecond < 1 { return "<" + 1.0.formatted(format) + " B/s" }
        if bytesPerSecond < 1000 { return bytesPerSecond.formatted(format) + " B/s" }
        return (bytesPerSecond / 1000).formatted(format) + " KB/s"
    }

    public var activity: VPSActivity {
        var activity = VPSActivity.connected
        if upload > 0 { activity.insert(.sending) }
        if download > 0 { activity.insert(.receiving) }
        return activity
    }
}

public struct VPSRoutePort: Hashable, Sendable {
    public let serverID: String
    public let kind: String
    public let port: UInt16
    public init(serverID: String, kind: String, port: UInt16) {
        self.serverID = serverID
        self.kind = kind
        self.port = port
    }
}

public struct VPSRouteSpeed: Equatable, Sendable {
    public let route: VPSRoutePort
    public let rate: VPSByteRate

    public static func current(rates: [VPSPeer: VPSByteRate], routes: [VPSPeer: Set<VPSRoutePort>]) -> Self? {
        let connected = rates.filter { routes[$0.key]?.isEmpty == false }
        let moving = connected.filter { !$0.value.activity.isEmpty }
        let candidates = moving.isEmpty ? connected : moving
        let matches = Set(candidates.keys.flatMap { routes[$0] ?? [] })
        guard matches.count == 1, let route = matches.first else { return nil }
        var total = VPSByteRate()
        for rate in candidates.values {
            total.upload += rate.upload
            total.download += rate.download
        }
        return Self(route: route, rate: total)
    }
}

public struct VPSSocketSnapshot: Sendable {
    private struct Socket: Hashable {
        let peer: VPSPeer
        let local: String
    }
    private struct Counters { let received: UInt64; let sent: UInt64 }
    private var sockets: [Socket: Counters] = [:]

    private(set) var owners: [VPSClientSocket: Int32] = [:]

    private static func endpoint(_ text: Substring) -> VPSPeer? {
        guard let split = text.lastIndex(where: { $0 == ":" || $0 == "." }),
              let port = UInt16(text[text.index(after: split)...]),
              let address = VPSDiagnostics.numericAddress(String(text[..<split]).trimmingCharacters(in: CharacterSet(charactersIn: "[]"))) else { return nil }
        return VPSPeer(address: address, port: port)
    }

    private let sampledAt: TimeInterval

    init?(table: String, addresses: Set<String>, sampledAt: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard table.hasPrefix(",state,bytes_in,bytes_out,") else { return nil }
        self.sampledAt = sampledAt
        var pid: Int32?
        for line in table.split(separator: "\n").dropFirst() {
            let fields = line.split(separator: ",", maxSplits: 4, omittingEmptySubsequences: false)
            guard let label = fields.first else { continue }
            guard label.hasPrefix("tcp4 ") || label.hasPrefix("tcp6 ") else {
                pid = label.split(separator: ".").last.flatMap { Int32($0) }
                continue
            }
            guard fields.count >= 4, fields[1] == "Established", let arrow = label.range(of: "<->"),
                  let peer = Self.endpoint(label[arrow.upperBound...]) else { continue }
            let local = label[..<arrow.lowerBound]
            if let pid, let source = Self.endpoint(local.dropFirst(5)) {
                let pair = VPSClientSocket(source: source, destination: peer)
                owners[pair] = owners[pair].map { $0 == pid ? pid : -1 } ?? pid
            }
            guard addresses.contains(peer.address), let received = UInt64(fields[2]), let sent = UInt64(fields[3]) else { continue }
            sockets[Socket(peer: peer, local: String(local))] = Counters(received: received, sent: sent)
        }
    }

    public func activity(since previous: Self?) -> [VPSPeer: VPSActivity] {
        rates(since: previous).mapValues(\.activity)
    }

    public func rates(since previous: Self?) -> [VPSPeer: VPSByteRate] {
        var result: [VPSPeer: VPSByteRate] = [:]
        let interval = previous.map { sampledAt - $0.sampledAt } ?? 0
        for (socket, now) in sockets {
            var rate = result[socket.peer] ?? VPSByteRate()
            if let previous, interval > 0 {
                let old = previous.sockets[socket] ?? Counters(received: 0, sent: 0)
                if now.received > old.received { rate.download += Double(now.received - old.received) / interval }
                if now.sent > old.sent { rate.upload += Double(now.sent - old.sent) / interval }
            }
            result[socket.peer] = rate
        }
        return result
    }
}

public enum VPSServerReadError: Error {
    case hostKey, ssh, python, configuration
}

extension VPSDiagnostics {
    static func numericAddress(_ host: String) -> String? {
        if let ip = IPv4Address(host) { return String(describing: ip) }
        if let ip = IPv6Address(host) {
            // Dual-stack sockets can report the same IPv4 peer in mapped IPv6 form.
            if ip.isIPv4Mapped, let ipv4 = IPv4Address(ip.rawValue.suffix(4)) {
                return String(describing: ipv4)
            }
            return String(describing: ip)
        }
        return nil
    }

    public static func peerAddresses(for target: VPSEndpoint) async -> Set<String> {
        let settings = await run("/usr/bin/ssh", ["-G"] + target.sshDestination, timeout: 4)
        return await resolvedAddresses(destination(settings?.1 ?? "", for: target).host)
    }

    static func resolvedAddresses(_ host: String) async -> Set<String> {
        guard !Task.isCancelled else { return [] }
        if let ip = numericAddress(host) { return [ip] }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                var info: UnsafeMutablePointer<addrinfo>?
                var hints = addrinfo()
                hints.ai_socktype = SOCK_STREAM
                guard getaddrinfo(host, nil, &hints, &info) == 0, let first = info else {
                    continuation.resume(returning: [])
                    return
                }
                defer { freeaddrinfo(first) }
                var result: Set<String> = []
                var entry: UnsafeMutablePointer<addrinfo>? = first
                while let current = entry {
                    let record = current.pointee
                    var output = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    if getnameinfo(record.ai_addr, record.ai_addrlen, &output, socklen_t(output.count), nil, 0, NI_NUMERICHOST) == 0,
                       let ip = numericAddress(String(cString: output)) { result.insert(ip) }
                    entry = record.ai_next
                }
                continuation.resume(returning: result)
            }
        }
    }

    public static func connections(to addresses: Set<String>) async -> VPSSocketSnapshot? {
        guard let (code, table) = await run("/usr/bin/nettop", ["-L", "1", "-x", "-n", "-m", "tcp",
                                                              "-J", "state,bytes_in,bytes_out"], timeout: 4),
              code == 0 else { return nil }
        return VPSSocketSnapshot(table: table, addresses: addresses)
    }

    public static func serverRoutes(for target: VPSEndpoint, script: URL) async throws -> [VPSServerRoute] {
        let options = ["-T", "-S", "none", "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=yes",
                       "-o", "UpdateHostKeys=no", "-o", "PermitLocalCommand=no", "-o", "ClearAllForwardings=yes",
                       "-o", "ForwardAgent=no", "-o", "ForwardX11=no", "-o", "LogLevel=ERROR", "-o", "RemoteCommand=none",
                       "-o", "ConnectTimeout=5", "-o", "ConnectionAttempts=1"]
        guard let (code, output) = await run("/usr/bin/ssh", options + target.sshDestination + ["python3 -"],
                                             timeout: 12, input: script, includeErrors: true) else { throw VPSServerReadError.ssh }
        if code == 255 {
            if output.contains("Host key verification failed") || output.contains("REMOTE HOST IDENTIFICATION HAS CHANGED") {
                throw VPSServerReadError.hostKey
            }
            throw VPSServerReadError.ssh
        }
        if code == 127 { throw VPSServerReadError.python }
        guard code == 0,
              let rows = try? JSONDecoder().decode([VPSServerRoute].self, from: Data(output.utf8)),
              rows.allSatisfy({ $0.port > 0 }) else { throw VPSServerReadError.configuration }
        return rows
    }
}
