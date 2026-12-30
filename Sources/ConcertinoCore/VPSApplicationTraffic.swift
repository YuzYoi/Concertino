import Darwin
import Foundation

/// The two endpoints of the application's connection to the local proxy (or a TUN destination).
struct VPSClientSocket: Hashable {
    let source: VPSPeer
    let destination: VPSPeer
}

public struct VPSApplicationRate: Identifiable, Equatable, Sendable {
    public let bundlePath: String
    public var id: String { bundlePath }
    public let rate: VPSByteRate

    public init(bundlePath: String, rate: VPSByteRate) {
        self.bundlePath = bundlePath
        self.rate = rate
    }

    public static func matching(_ routes: Set<String>, in applications: [String: [String: VPSByteRate]]) -> [Self] {
        var totals: [String: VPSByteRate] = [:]
        for name in routes {
            for (path, rate) in applications[name] ?? [:] {
                totals[path, default: VPSByteRate()].upload += rate.upload
                totals[path, default: VPSByteRate()].download += rate.download
            }
        }
        return totals.map { VPSApplicationRate(bundlePath: $0.key, rate: $0.value) }
            .sorted { $0.bundlePath < $1.bundlePath }
    }
}

public struct VPSApplicationSnapshot: Sendable {
    // Controllers can encode endpoint ports either as JSON strings or integers.
    // A missing or unusable port only disables the socket ownership fallback.
    private struct Port: Decodable {
        let number: UInt16?

        init(from decoder: Decoder) throws {
            let field = try decoder.singleValueContainer()
            if let raw = try? field.decode(String.self) { number = UInt16(raw) }
            else { number = try? field.decode(UInt16.self) }
        }
    }

    // Unknown controller extensions in optional display fields must not
    // suppress the other connections or the per-application rates.
    private struct DetailText: Decodable {
        let value: String?
        init(from decoder: Decoder) throws {
            value = try? decoder.singleValueContainer().decode(String.self)
        }
    }

    private struct Metadata: Decodable {
        let network: String?
        let type: String?
        let processPath: String?
        let host, sniffHost, process: DetailText?
        let sourceIP, inboundIP, destinationIP: String?
        let sourcePort, inboundPort, destinationPort: Port?

        var clientSocket: VPSClientSocket? {
            guard network?.lowercased() == "tcp", let ip = sourceIP.flatMap(VPSDiagnostics.numericAddress),
                  let port = sourcePort?.number, port != 0 else { return nil }
            let tun = type?.lowercased() == "tun"
            guard let remote = (tun ? destinationIP : inboundIP).flatMap(VPSDiagnostics.numericAddress),
                  let remotePort = (tun ? destinationPort : inboundPort)?.number, remotePort != 0 else { return nil }
            return VPSClientSocket(source: VPSPeer(address: ip, port: port),
                                   destination: VPSPeer(address: remote, port: remotePort))
        }
    }

    private struct Entry: Decodable {
        let id: String
        let chains: [String]
        let metadata: Metadata
        let upload, download: UInt64
        let start: StartTime?
        let rule, rulePayload: DetailText?

        var ruleMatch: MihomoRuleMatch? {
            // Only an absent or empty payload is valid for a catch-all.
            guard rulePayload == nil || rulePayload?.value != nil else { return nil }
            return MihomoRuleMatch.read(type: rule?.value, payload: rulePayload?.value, chains: chains)
        }
    }

    private struct StartTime: Decodable {
        let date: Date?

        init(from decoder: Decoder) throws {
            guard let text = try? decoder.singleValueContainer().decode(String.self) else { date = nil; return }
            date = (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text))
                ?? (try? Date.ISO8601FormatStyle().parse(text))
        }
    }

    private struct Response: Decodable {
        let connections: [Entry]
        let uploadTotal, downloadTotal: UInt64?
        private enum CodingKeys: String, CodingKey { case connections, uploadTotal, downloadTotal }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            // Mihomo can encode its empty list as null. A missing key is an invalid response.
            connections = try fields.decode([Entry]?.self, forKey: .connections) ?? []
            // Partial controller implementations must not break the connections list.
            uploadTotal = try? fields.decode(UInt64.self, forKey: .uploadTotal)
            downloadTotal = try? fields.decode(UInt64.self, forKey: .downloadTotal)
        }
    }
    private struct Connection: Sendable {
        let route, bundle: String
        let upload, download: UInt64
        let startedAt: Date?
    }
    private let connections: [String: Connection]
    private let observedIDs: Set<String>
    public var count: Int { observedIDs.count }
    /// Controller-wide totals include short-lived and direct connections that
    /// aren't in the per-application table by the time we read it.
    public struct Totals: Sendable {
        public let upload, download: UInt64
        public let uptime: TimeInterval
        public let date: Date
    }
    public let totals: Totals?
    /// Only the visible Connections sheet asks for destinations.
    public let details: [MihomoConnection]?
    /// Current connections only. Does not retain their destinations or IDs.
    public let ruleMatches: [MihomoRuleMatch: Int]
    private let time: TimeInterval
    private let requestStartedAt: Date
    private let sampledAt: Date

    static func applicationBundle(for path: String) -> String? {
        guard path.hasPrefix("/"), !path.hasPrefix("/System/Library/"),
              !path.hasPrefix("/Library/Apple/"), !path.hasPrefix("/System/Volumes/Preboot/Cryptexes/OS/System/Library/"),
              let end = path.range(of: ".app/")?.upperBound else { return nil }
        let binary = (path as NSString).lastPathComponent.lowercased()
        guard !binary.hasSuffix("-mihomo"), !["mihomo", "clash", "clash-meta", "sing-box"].contains(binary) else { return nil }
        // A Chrome Helper.app nested in Google Chrome.app belongs to the outer, user-facing app.
        return String(path[..<path.index(before: end)])
    }

    static func processPath(_ pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }

    init?(data: Data, sockets: VPSSocketSnapshot?, time: TimeInterval = ProcessInfo.processInfo.systemUptime,
          requestStartedAt: Date? = nil, sampledAt: Date = Date(),
          includeDetails: Bool = false, includeRuleMatches: Bool = false,
          kinds: [String: MihomoConnection.Kind] = [:],
          resolve: (Int32) -> String? = Self.processPath) {
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else { return nil }
        var result: [String: Connection] = [:]
        var paths: [Int32: String] = [:]
        var seen = Set<String>()
        var rows: [MihomoConnection] = []
        var matches: [MihomoRuleMatch: Int] = [:]
        for entry in response.connections {
            // Mihomo reports the concrete outbound first, followed by its selection groups.
            guard !entry.id.isEmpty, seen.insert(entry.id).inserted else { continue }
            if includeRuleMatches, let match = entry.ruleMatch {
                matches[match, default: 0] += 1
            }
            let route = MihomoConnection.routeName(entry.chains.first)
            let kind = MihomoConnection.kind(of: route, in: kinds)
            guard kind == .proxy || includeDetails else { continue }
            var path = entry.metadata.processPath ?? ""
            if path.isEmpty, let socket = entry.metadata.clientSocket, let pid = sockets?.owners[socket], pid > 0 {
                if paths[pid] == nil { paths[pid] = resolve(pid) ?? "" }
                path = paths[pid] ?? ""
            }
            let bundle = Self.applicationBundle(for: path)
            if includeDetails {
                let info = entry.metadata
                let ip = info.destinationIP.flatMap(VPSDiagnostics.numericAddress)
                let host = MihomoConnection.host(info.host?.value) ?? MihomoConnection.host(info.sniffHost?.value)
                let port = info.destinationPort?.number
                rows.append(MihomoConnection(
                    id: entry.id, destination: host ?? ip, address: ip, port: port == 0 ? nil : port,
                    network: MihomoConnection.text(info.network)?.uppercased(),
                    application: MihomoConnection.process(bundle: bundle, path: path, name: info.process?.value),
                    route: route, rule: MihomoConnection.text(entry.rule?.value),
                    ruleValue: MihomoConnection.payload(entry.rulePayload?.value), startedAt: entry.start?.date,
                    upload: entry.upload, download: entry.download, kind: kind))
            }
            guard kind == .proxy, let route, let bundle else { continue }
            result[entry.id] = Connection(route: route, bundle: bundle, upload: entry.upload, download: entry.download,
                                          startedAt: entry.start?.date)
        }
        self.time = time
        if let upload = response.uploadTotal, let download = response.downloadTotal {
            totals = Totals(upload: upload, download: download, uptime: time, date: sampledAt)
        } else {
            totals = nil
        }
        self.requestStartedAt = requestStartedAt ?? sampledAt
        self.sampledAt = sampledAt
        self.connections = result
        self.observedIDs = seen
        self.ruleMatches = matches
        self.details = includeDetails ? rows.sorted {
            if $0.startedAt == $1.startedAt { return $0.id < $1.id }
            return ($0.startedAt ?? .distantPast) > ($1.startedAt ?? .distantPast)
        } : nil
    }

    private func byteDelta(for id: String, connection: Connection, since previous: Self) -> (upload: UInt64, download: UInt64) {
        if let old = previous.connections[id] {
            guard old.route == connection.route, old.bundle == connection.bundle else { return (0, 0) }
            return (connection.upload - min(connection.upload, old.upload), connection.download - min(connection.download, old.download))
        }
        // A previously unidentifiable or direct connection may only now have an app or VPS route.
        guard !previous.observedIDs.contains(id), let start = connection.startedAt,
              start > previous.requestStartedAt, start <= sampledAt else { return (0, 0) }
        return (connection.upload, connection.download)
    }

    /// Membership does not require retaining a previous connection snapshot or
    /// estimating per-app rates. Direct and unidentified connections stay out.
    public var applicationsByRoute: [String: Set<String>] {
        connections.values.reduce(into: [:]) { paths, connection in
            paths[connection.route, default: []].insert(connection.bundle)
        }
    }

    public func rates(since previous: Self?) -> [String: [String: VPSByteRate]] {
        var result: [String: [String: VPSByteRate]] = [:]
        let interval = previous.map { time - $0.time } ?? 0
        for (id, current) in connections {
            var rate = result[current.route]?[current.bundle] ?? VPSByteRate()
            if let previous, interval > 0 {
                let bytes = byteDelta(for: id, connection: current, since: previous)
                rate.upload += Double(bytes.upload) / interval
                rate.download += Double(bytes.download) / interval
            }
            result[current.route, default: [:]][current.bundle] = rate
        }
        return result
    }
}

extension VPSDiagnostics {
    static func controllerPaths(configured: String?) -> [String] {
        guard let path = configured, path.hasPrefix("/"), !path.utf8.contains(0) else { return [] }
        return [path]
    }

    public static func applicationConnections(sockets: VPSSocketSnapshot?, controller: String? = nil,
                                              includeDetails: Bool = false, includeRuleMatches: Bool = false,
                                              outbounds: MihomoController.Outbounds? = nil) async -> VPSApplicationSnapshot? {
        let paths = controllerPaths(configured: controller)
        for path in paths where path.hasPrefix("/") && !path.utf8.contains(0) {
            guard (try? FileManager.default.attributesOfItem(atPath: path)[.type] as? FileAttributeType) == .typeSocket else { continue }
            // Rule counts are only meaningful for the same controller instance.
            let source = includeRuleMatches ? MihomoController.local(configured: path) : nil
            guard !includeRuleMatches || source != nil else { continue }
            let args = ["--disable", "--silent", "--fail", "--noproxy", "*", "--max-time", "2", "--max-filesize", "16777216",
                        "--unix-socket", path, "http://localhost/connections"]
            let requestedAt = Date()
            if let (code, body) = await run("/usr/bin/curl", args, timeout: 3), code == 0, source?.isCurrent != false,
               let snapshot = VPSApplicationSnapshot(data: Data(body.utf8), sockets: sockets, requestStartedAt: requestedAt,
                                                    includeDetails: includeDetails, includeRuleMatches: includeRuleMatches,
                                                    kinds: outbounds?.kinds(for: path) ?? [:]) { return snapshot }
        }
        return nil
    }
}
