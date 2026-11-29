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

public struct VPSSocketSnapshot: Sendable {
    private struct Socket: Hashable {
        let peer: VPSPeer
        let local: String
    }
    private struct Counters { let received: UInt64; let sent: UInt64 }
    private var sockets: [Socket: Counters] = [:]

    init?(table: String, addresses: Set<String>) {
        guard table.hasPrefix(",state,bytes_in,bytes_out,") else { return nil }
        for line in table.split(separator: "\n") where line.hasPrefix("tcp4 ") || line.hasPrefix("tcp6 ") {
            let fields = line.split(separator: ",", maxSplits: 4, omittingEmptySubsequences: false)
            guard fields.count >= 4, fields[1] == "Established",
                  let arrow = fields[0].range(of: "<->") else { continue }
            let remote = fields[0][arrow.upperBound...]
            guard let split = remote.lastIndex(where: { $0 == ":" || $0 == "." }),
                  let port = UInt16(remote[remote.index(after: split)...]),
                  let address = VPSDiagnostics.numericAddress(String(remote[..<split]).trimmingCharacters(in: CharacterSet(charactersIn: "[]"))),
                  addresses.contains(address), let received = UInt64(fields[2]), let sent = UInt64(fields[3]) else { continue }
            let peer = VPSPeer(address: address, port: port)
            sockets[Socket(peer: peer, local: String(fields[0][..<arrow.lowerBound]))] = Counters(received: received, sent: sent)
        }
    }

    public func activity(since previous: Self?) -> [VPSPeer: VPSActivity] {
        var result: [VPSPeer: VPSActivity] = [:]
        for (socket, now) in sockets {
            var activity: VPSActivity = .connected
            if let previous {
                let old = previous.sockets[socket]
                if now.received > (old?.received ?? 0) { activity.insert(.receiving) }
                if now.sent > (old?.sent ?? 0) { activity.insert(.sending) }
            }
            result[socket.peer, default: .connected].formUnion(activity)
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
        if let ip = IPv6Address(host) { return String(describing: ip) }
        return nil
    }

    public static func peerAddresses(for target: VPSEndpoint) async -> Set<String> {
        let settings = await run("/usr/bin/ssh", ["-G"] + target.sshDestination, timeout: 4)
        let host = destination(settings?.1 ?? "", for: target).host
        if let ip = numericAddress(host) { return [ip] }
        var info: UnsafeMutablePointer<addrinfo>?
        var hints = addrinfo()
        hints.ai_socktype = SOCK_STREAM
        guard getaddrinfo(host, nil, &hints, &info) == 0, let first = info else { return [] }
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
        return result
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
