import Foundation
import Network

public enum IPFamily: String, CaseIterable, Sendable {
    case v4 = "IPv4", v6 = "IPv6"

    public func accepts(_ address: String) -> Bool {
        self == .v4 ? IPv4Address(address) != nil : IPv6Address(address) != nil
    }
}

public struct ExitAddress: Decodable, Sendable {
    public let ip: String
    public let city: String?
    public let country: String?
    public let country_code: String?
    public let isp: String?
    public let asn: Int?
    public let organization: String?
}

public struct Ping0Exit: Sendable {
    public let ip: String
    public let location: String?
    public let asn: String?
    public let organization: String?

    public func matches(_ other: String, family: IPFamily) -> Bool {
        // IPv6 permits several equivalent textual representations.
        family == .v4 ? IPv4Address(ip) == IPv4Address(other) : IPv6Address(ip) == IPv6Address(other)
    }

    // /geo is a four-line plain text response, sometimes served with a text/html MIME type.
    init?(data: Data, family: IPFamily) {
        guard data.count < 4096, let text = String(data: data, encoding: .utf8) else { return nil }
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard lines.count >= 4, family.accepts(lines[0]), !lines.prefix(4).contains(where: { $0.contains("<") }) else { return nil }
        func field(_ value: String) -> String? { value.isEmpty || value == "-" ? nil : value }
        ip = lines[0]
        location = field(lines[1])
        asn = field(lines[2])
        organization = field(lines[3])
    }
}

public struct NetworkSite: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let url: URL

    fileprivate init(_ id: String, _ name: String, host: String, path: String = "/robots.txt") {
        self.id = id
        self.name = name
        self.url = URL(string: "https://" + host + path)!
    }
}

public struct HTTPReading: Sendable {
    public let milliseconds: Int
    public let status: Int

    public enum Signal { case fast, moderate, slow, httpError }

    public var successfulMilliseconds: Int? {
        (200..<400).contains(status) ? milliseconds : nil
    }

    public var signal: Signal {
        guard successfulMilliseconds != nil else { return .httpError }
        switch milliseconds {
        case ..<300: return .fast
        case ..<1000: return .moderate
        default: return .slow
        }
    }
}

public enum NetworkDiagnostics {
    public static let sites = [
        NetworkSite("google", "Google", host: "www.google.com"),
        NetworkSite("youtube", "YouTube", host: "www.youtube.com"),
        NetworkSite("bilibili", "Bilibili", host: "www.bilibili.com"),
        NetworkSite("github", "GitHub", host: "github.com"),
        NetworkSite("cloudflare", "Cloudflare", host: "www.cloudflare.com"),
        NetworkSite("chatgpt", "ChatGPT", host: "chatgpt.com"),
        NetworkSite("muse", "Muse", host: "muse.ai"),
        NetworkSite("gemini", "Gemini", host: "gemini.google.com", path: "/generate_204"),
        NetworkSite("x", "X", host: "x.com"),
        NetworkSite("facebook", "Facebook", host: "www.facebook.com"),
        NetworkSite("threads", "Threads", host: "www.threads.com")
    ]

    public static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 7
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.httpAdditionalHeaders = ["User-Agent": "Concertino/1.0"]
        return URLSession(configuration: configuration)
    }

    public static func address(_ family: IPFamily, using session: URLSession) async -> (ExitAddress, String)? {
        let version = family == .v4 ? "4" : "6"
        let primary = "https://api-ipv" + version + ".ip.sb/geoip"
        let backup = family == .v4 ? "https://api.ipify.org?format=json" : "https://api6.ipify.org?format=json"
        for (source, endpoint) in [("IP.SB", primary), ("ipify", backup)] {
            guard !Task.isCancelled else { return nil }
            guard let (data, response) = try? await session.data(from: URL(string: endpoint)!),
                  let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status),
                  let reading = try? JSONDecoder().decode(ExitAddress.self, from: data),
                  family.accepts(reading.ip) else { continue }
            return (reading, source)
        }
        return nil
    }

    public static func ping0(_ family: IPFamily, using session: URLSession) async -> Ping0Exit? {
        let host = family == .v4 ? "ipv4.ping0.cc" : "ipv6.ping0.cc"
        guard let (data, response) = try? await session.data(from: URL(string: "https://" + host + "/geo")!),
              let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) else { return nil }
        return Ping0Exit(data: data, family: family)
    }

    private final class FirstResponse: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    public static func responseTime(_ url: URL, using session: URLSession) async -> HTTPReading? {
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let delegate = FirstResponse()
        let clock = ContinuousClock()
        var samples: [HTTPReading] = []
        for attempt in 0...3 {
            guard !Task.isCancelled else { return nil }
            let start = clock.now
            guard let (_, response) = try? await session.data(for: request, delegate: delegate),
                  let http = response as? HTTPURLResponse, !Task.isCancelled else { return nil }
            let duration = (clock.now - start).components
            let ms = Double(duration.seconds) * 1000 + Double(duration.attoseconds) / 1e15
            let reading = HTTPReading(milliseconds: Int(ms.rounded()), status: http.statusCode)
            guard reading.successfulMilliseconds != nil else { return reading }
            // The first request warms the connection. Only the next three count towards the median.
            if attempt > 0 { samples.append(reading) }
        }
        return samples.sorted { $0.milliseconds < $1.milliseconds }[1]
    }
}

public struct VPSTestTarget: Codable, Equatable, Sendable {
    public static let standard = VPSTestTarget(base: URL(string: "https://speed.cloudflare.com")!)
    private let base: URL
    public var address: String { String(base.absoluteString.dropFirst("https://".count)) }
    public var host: String { base.host! }
    var forwardingAddress: String {
        let name = host.contains(":") && !host.hasPrefix("[") ? "[" + host + "]" : host
        return name + ":" + String(base.port ?? 443)
    }
    var downloadURL: String { base.appendingPathComponent("__down").absoluteString + "?bytes=" + String(VPSDiagnostics.bytes) }
    var uploadURL: String { base.appendingPathComponent("__up").absoluteString }

    private init(base: URL) { self.base = base }

    public init(_ input: String) throws {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let absolute = value.contains("://") ? value : "https://" + value
        guard !value.isEmpty, var parts = URLComponents(string: absolute), parts.scheme?.lowercased() == "https",
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil, parts.query == nil,
              parts.fragment == nil, (1...65535).contains(parts.port ?? 443),
              !absolute.contains("%"), !absolute.contains("\\"),
              parts.path.utf8.allSatisfy({ VPSEndpoint.alphanumeric($0) || [45, 46, 47, 95, 126].contains($0) }),
              !parts.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
              VPSEndpoint.normalizedHost(host) != nil else { throw VPSEndpoint.Validation.invalidTarget }
        parts.scheme = "https"
        parts.host = host.lowercased()
        if parts.port == 443 { parts.port = nil }
        while parts.path.hasSuffix("/") { parts.path.removeLast() }
        guard let url = parts.url else { throw VPSEndpoint.Validation.invalidTarget }
        base = url
    }

    public init(from decoder: Decoder) throws {
        try self.init(decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: Encoder) throws {
        var field = encoder.singleValueContainer()
        try field.encode(address)
    }
}

public struct VPSEndpoint: Codable, Identifiable, Equatable, Sendable {
    public let name: String
    public let host: String
    public let port: UInt16?
    public let user: String?
    public let testTarget: VPSTestTarget
    public var id: String {
        let address = host.contains(":") ? "[\(host)]" : host
        return (user.map { $0 + "@" } ?? "") + address + (port.map { ":\($0)" } ?? "")
    }

    public init(name: String = "", host: String, port: UInt16? = nil, user: String = "", testTarget: VPSTestTarget = .standard) throws {
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let login = user.trimmingCharacters(in: .whitespacesAndNewlines)
        guard label.count <= 100, port != 0, login.utf8.count <= 64,
              login.utf8.allSatisfy({ Self.alphanumeric($0) || [45, 95, 46].contains($0) }),
              !login.hasPrefix("-"), let address = Self.normalizedHost(host, allowSSHAlias: true) else { throw Validation.invalidEndpoint }
        self.name = label.isEmpty ? address : label
        self.host = address
        self.user = login.isEmpty ? nil : login
        self.port = port
        self.testTarget = testTarget
    }

    public enum Validation: Error { case invalidEndpoint, invalidTarget }

    fileprivate static func normalizedHost(_ host: String, allowSSHAlias: Bool = false) -> String? {
        var address = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if address.hasPrefix("["), address.hasSuffix("]") { address = String(address.dropFirst().dropLast()) }
        if let address6 = IPv6Address(address) {
            address = String(describing: address6)
        } else {
            let labels = address.split(separator: ".", omittingEmptySubsequences: false)
            guard address.utf8.count <= 253, labels.allSatisfy({ part in
                (1...63).contains(part.count) && part.first != "-" && part.last != "-" &&
                    part.utf8.allSatisfy { Self.alphanumeric($0) || $0 == 45 || (allowSSHAlias && $0 == 95) }
            }) else { return nil }
        }
        return address
    }

    fileprivate static func alphanumeric(_ c: UInt8) -> Bool {
        (65...90).contains(c) || (97...122).contains(c) || (48...57).contains(c)
    }

    private enum CodingKeys: String, CodingKey { case name, host, port, user, testTarget }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(name: fields.decode(String.self, forKey: .name), host: fields.decode(String.self, forKey: .host),
                      port: fields.decodeIfPresent(UInt16.self, forKey: .port),
                      user: fields.decodeIfPresent(String.self, forKey: .user) ?? "",
                      testTarget: fields.decodeIfPresent(VPSTestTarget.self, forKey: .testTarget) ?? .standard)
    }

    var sshDestination: [String] {
        var args: [String] = []
        if let user { args += ["-l", user] }
        if let port { args += ["-p", String(port)] }
        return args + ["--", host]
    }
}

public struct VPSSample: Identifiable, Codable, Sendable {
    public let id: Date
    public let pingLoss: Double?
    public let tcpMilliseconds: [Double]
    public let downloadMbps: [Double]?
    public let uploadMbps: [Double]?
    public let transferIssue: String?
    public var testTarget: String?
    public var ping: VPSPing?
    public var downloadTimeouts: Int?
    public var uploadTimeouts: Int?
    public var routes: [VPSRouteReading]?
    public var routeLookupFailed: Bool?
    public var routePlan: VPSRoutePlan {
        routeLookupFailed == true ? .unavailable : VPSRoutePlan(routes: routes ?? [])
    }
    public static let attempts = 4

    public static func median(_ values: [Double]) -> Double? {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return nil }
        return (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) / 2
    }
}

public struct VPSRouteReading: Identifiable, Codable, Sendable {
    public let name: String
    public let kind: String
    public let port: UInt16
    public var downloads: [Double]?
    public var uploads: [Double]?
    public var downloadTimeouts: Int?
    public var uploadTimeouts: Int?
    public let attempts: Int?
    public var id: String { name }
}

public struct VPSPing: Codable, Sendable {
    public let received: Int
    public let sent: Int
    public var loss: Double { 100 * Double(sent - received) / Double(sent) }

    init?(summary: String) {
        let pattern = #/(\d+) (?:packets? )?transmitted,\s*(\d+) (?:packets? )?received/#
        guard let match = summary.firstMatch(of: pattern),
              let sent = Int(match.1), sent > 0,
              let received = Int(match.2), (0...sent).contains(received) else { return nil }
        self.sent = sent
        self.received = received
    }
}

public struct VPSTransferFlow: Decodable, Equatable, Sendable {
    public enum Direction: String, Decodable, Sendable { case upload, download }
    public let route: String?
    public let direction: Direction
}

public struct VPSRouteProbe: Sendable {
    public let script: URL
    public let engine: URL
    public let profile: URL
    public init(script: URL, engine: URL, profile: URL) {
        self.script = script
        self.engine = engine
        self.profile = profile
    }
}

public enum VPSRoutePlan: Sendable {
    case ssh
    case proxy([VPSRouteReading])
    case unavailable

    init(routes: [VPSRouteReading]) {
        self = routes.isEmpty ? .ssh : .proxy(routes)
    }
}

public enum VPSDiagnostics {
    // Ignore stdout on background SSH masters so their lifetime cannot hold our read pipe open.
    static func run(_ path: String, _ arguments: [String], timeout: TimeInterval, capture: Bool = true, input: URL? = nil, includeErrors: Bool = false,
                    onLine: (@Sendable (Data) -> Bool)? = nil) async -> (Int32, String)? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let process = Process(), pipe = Pipe()
                process.executableURL = URL(fileURLWithPath: path)
                process.arguments = arguments
                var environment = ProcessInfo.processInfo.environment
                environment["LC_ALL"] = "C"
                environment["SSH_ASKPASS_REQUIRE"] = "never"
                process.environment = environment
                let inputFile: FileHandle?
                do { inputFile = try input.map { try FileHandle(forReadingFrom: $0) } }
                catch { continuation.resume(returning: nil); return }
                defer { try? inputFile?.close() }
                process.standardInput = inputFile ?? FileHandle.nullDevice
                if capture { process.standardOutput = pipe } else { process.standardOutput = FileHandle.nullDevice }
                if includeErrors { process.standardError = pipe } else { process.standardError = FileHandle.nullDevice }
                do { try process.run() } catch { continuation.resume(returning: nil); return }
                let deadline = DispatchWorkItem { if process.isRunning { process.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: deadline)
                var data = Data()
                if let onLine {
                    var pending = Data()
                    while true {
                        let chunk = pipe.fileHandleForReading.availableData
                        if chunk.isEmpty { break }
                        pending.append(chunk)
                        while let end = pending.firstIndex(of: 10) {
                            let line = Data(pending[..<end])
                            pending.removeSubrange(...end)
                            if !onLine(line) { data.append(line); data.append(10) }
                        }
                    }
                    data.append(pending)
                } else if capture {
                    data = pipe.fileHandleForReading.readDataToEndOfFile()
                }
                process.waitUntilExit()
                deadline.cancel()
                continuation.resume(returning: (process.terminationStatus, String(decoding: data, as: UTF8.self)))
            }
        }
    }

    private static func ping(_ host: String) async -> VPSPing? {
        let ipv6 = IPv6Address(host) != nil
        let arguments = ["-n", "-q", "-c", "25", "-i", "0.3"] + (ipv6 ? [] : ["-W", "1000"]) + [host]
        let result = await run(ipv6 ? "/sbin/ping6" : "/sbin/ping", arguments, timeout: 20)
        return result.flatMap { VPSPing(summary: $0.1) }
    }

    static let bytes = 4 * 1024 * 1024

    static func transferRate(status: Int32, report: String) -> Double? {
        let fields = report.split(whereSeparator: \.isWhitespace)
        guard status == 0, fields.count == 3, let code = Int(fields[0]), (200..<300).contains(code),
              let count = Double(fields[1]), count == Double(bytes),
              let elapsed = Double(fields[2]), elapsed.isFinite, elapsed > 0 else { return nil }
        return count * 8 / elapsed / 1_000_000
    }

    private enum TransferResult { case success(Double), timeout, failed }

    private static func transfer(socket: String, target: VPSTestTarget, uploading file: URL? = nil) async -> TransferResult {
        var args = ["--disable", "--silent", "--globoff", "--proto", "=https", "--noproxy", "*",
                    "--unix-socket", socket, "--connect-timeout", "5", "--max-time", "15", "--max-filesize", String(bytes),
                    "--output", "/dev/null"]
        if let file {
            args += ["--data-binary", "@" + file.path, "--header", "Content-Type: application/octet-stream",
                     "--write-out", "%{http_code} %{size_upload} %{time_total}"]
        } else {
            args += ["--write-out", "%{http_code} %{size_download} %{time_total}"]
        }
        args += ["--url", file == nil ? target.downloadURL : target.uploadURL]
        guard let result = await run("/usr/bin/curl", args, timeout: 17) else { return .failed }
        if result.0 == 28 { return .timeout }
        return transferRate(status: result.0, report: result.1).map(TransferResult.success) ?? .failed
    }

    // Resolve HostName and Port the same way as the user's existing OpenSSH login.
    static func destination(_ settings: String, for target: VPSEndpoint) -> (host: String, port: UInt16) {
        var host = target.host, port = target.port ?? 22
        for line in settings.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 1)
            guard parts.count == 2 else { continue }
            if parts[0] == "hostname", let address = VPSEndpoint.normalizedHost(String(parts[1])) { host = address }
            if parts[0] == "port", let number = UInt16(parts[1]), number > 0 { port = number }
        }
        return (host, port)
    }

    private struct Transfers {
        var downloads: [Double]?
        var uploads: [Double]?
        var downloadTimeouts = 0
        var uploadTimeouts = 0
        var issue: String?
    }

    private static func measureTransfers(_ target: VPSEndpoint, config: [String],
                                         onFlow: @Sendable (VPSTransferFlow?) -> Void) async -> Transfers {
        // sockaddr_un has a short path limit on macOS. Only this user can access either socket.
        let dir = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("concertino-" + UUID().uuidString)
        let file = dir.appendingPathComponent("payload")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        } catch { return Transfers(issue: "Could not prepare the transfer test.") }
        defer { try? FileManager.default.removeItem(at: dir) }
        do { try Data(repeating: 0, count: bytes).write(to: file) }
        catch { return Transfers(issue: "Could not prepare the transfer test.") }
        let control = dir.appendingPathComponent("control").path
        let socket = dir.appendingPathComponent("https").path
        let ssh = "/usr/bin/ssh"
        let login = ["-f", "-N", "-T", "-M", "-S", control, "-o", "ControlPersist=30s",
                     "-o", "ClearAllForwardings=yes", "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=yes",
                     "-o", "UpdateHostKeys=no", "-o", "PermitLocalCommand=no", "-o", "ForwardAgent=no",
                     "-o", "ConnectionAttempts=1", "-o", "ConnectTimeout=5", "-o", "RemoteCommand=none"]
        guard await run(ssh, config + login + target.sshDestination, timeout: 10, capture: false)?.0 == 0 else {
            return Transfers(issue: "SSH unavailable. Verify this server is trusted and your SSH key can sign in.")
        }
        // Control operations use only our private master, never an existing multiplexed session.
        let mux = ["-F", "/dev/null", "-S", control, "-O"]
        let destination = ["--", target.host]
        let forward = mux + ["forward", "-L", socket + ":" + target.testTarget.forwardingAddress] + destination
        var result = Transfers()
        if await run(ssh, forward, timeout: 5)?.0 == 0 {
            result.downloads = []; result.uploads = []
            for _ in 0..<VPSSample.attempts {
                onFlow(VPSTransferFlow(route: nil, direction: .download))
                switch await transfer(socket: socket, target: target.testTarget) {
                case .success(let rate): result.downloads?.append(rate)
                case .timeout: result.downloadTimeouts += 1
                case .failed: break
                }
                onFlow(VPSTransferFlow(route: nil, direction: .upload))
                switch await transfer(socket: socket, target: target.testTarget, uploading: file) {
                case .success(let rate): result.uploads?.append(rate)
                case .timeout: result.uploadTimeouts += 1
                case .failed: break
                }
            }
            onFlow(nil)
            if result.downloads?.isEmpty == true, result.uploads?.isEmpty == true {
                result.issue = "No transfer to the test target completed through this server."
            }
        } else { result.issue = "SSH forwarding is unavailable on this server." }
        _ = await run(ssh, mux + ["exit"] + destination, timeout: 3)
        return result
    }

    private static func probeRoutes(_ mode: String, target: VPSTestTarget, hosts: [String], probe: VPSRouteProbe, timeout: TimeInterval,
                                    onFlow: (@Sendable (VPSTransferFlow?) -> Void)? = nil) async -> [VPSRouteReading]? {
        let args = [probe.script.path, mode, probe.profile.path, probe.engine.path, target.downloadURL, target.uploadURL] + hosts
        let result = await run("/usr/bin/ruby", args, timeout: timeout, onLine: { line in
            guard let flow = try? JSONDecoder().decode(VPSTransferFlow.self, from: line) else { return false }
            onFlow?(flow)
            return true
        })
        onFlow?(nil)
        guard let (code, output) = result, code == 0,
              let rows = try? JSONDecoder().decode([VPSRouteReading].self, from: Data(output.utf8)) else { return nil }
        return rows.sorted { ($0.kind, $0.name) < ($1.kind, $1.name) }
    }

    private static func routePlan(_ target: VPSEndpoint, hosts: [String], probe: VPSRouteProbe) async -> VPSRoutePlan {
        guard let routes = await probeRoutes("list", target: target.testTarget, hosts: hosts, probe: probe, timeout: 5) else {
            return .unavailable
        }
        return VPSRoutePlan(routes: routes)
    }

    public static func routes(_ target: VPSEndpoint, probe: VPSRouteProbe) async -> VPSRoutePlan {
        let settings = await run("/usr/bin/ssh", ["-G"] + target.sshDestination, timeout: 4)
        let resolved = destination(settings?.1 ?? "", for: target)
        return await routePlan(target, hosts: [target.host, resolved.host], probe: probe)
    }

    public static func test(_ target: VPSEndpoint, probe: VPSRouteProbe? = nil,
                            onRoutes: @escaping @Sendable (VPSRoutePlan) async -> Void = { _ in },
                            onFlow: @escaping @Sendable (VPSTransferFlow?) -> Void = { _ in },
                            onPing: @escaping @Sendable (VPSPing?) async -> Void = { _ in }) async -> VPSSample {
        await test(target, sshConfiguration: nil, probe: probe, onRoutes: onRoutes, onFlow: onFlow, onPing: onPing)
    }

    static func test(_ target: VPSEndpoint, sshConfiguration: URL?, probe: VPSRouteProbe? = nil,
                     onRoutes: @escaping @Sendable (VPSRoutePlan) async -> Void = { _ in },
                     onFlow: @escaping @Sendable (VPSTransferFlow?) -> Void = { _ in },
                            onPing: @escaping @Sendable (VPSPing?) async -> Void = { _ in }) async -> VPSSample {
        let config = sshConfiguration.map { ["-F", $0.path] } ?? []
        let date = Date()
        let settings = await run("/usr/bin/ssh", config + ["-G"] + target.sshDestination, timeout: 4)
        let resolved = destination(settings?.1 ?? "", for: target)
        async let pingReading: VPSPing? = {
            let value = await ping(resolved.host)
            await onPing(value)
            return value
        }()
        let hosts = [target.host, resolved.host]
        if let probe {
            let plan = await routePlan(target, hosts: hosts, probe: probe)
            await onRoutes(plan)
            switch plan {
            case .unavailable:
                let packets = await pingReading
                return VPSSample(id: date, pingLoss: packets?.loss, tcpMilliseconds: [], downloadMbps: nil, uploadMbps: nil,
                                 transferIssue: nil, testTarget: target.testTarget.address, ping: packets, routeLookupFailed: true)
            case .proxy(let paths):
                let readings = await probeRoutes("measure", target: target.testTarget, hosts: hosts, probe: probe, timeout: Double(paths.count * VPSSample.attempts * 32 + 20), onFlow: onFlow)
                let hasMeasurements = readings?.contains { !($0.downloads ?? []).isEmpty || !($0.uploads ?? []).isEmpty } == true
                let packets = await pingReading
                return VPSSample(id: date, pingLoss: packets?.loss, tcpMilliseconds: [], downloadMbps: nil, uploadMbps: nil,
                                 transferIssue: hasMeasurements ? nil : "The configured proxy routes could not be tested.",
                                 testTarget: target.testTarget.address, ping: packets, routes: readings?.isEmpty == false ? readings : paths)
            case .ssh:
                break
            }
        } else {
            await onRoutes(.ssh)
        }
        let rates = await measureTransfers(target, config: config, onFlow: onFlow)
        let packets = await pingReading
        return VPSSample(id: date, pingLoss: packets?.loss, tcpMilliseconds: [], downloadMbps: rates.downloads,
                         uploadMbps: rates.uploads, transferIssue: rates.issue, testTarget: target.testTarget.address, ping: packets,
                         downloadTimeouts: rates.downloadTimeouts, uploadTimeouts: rates.uploadTimeouts)
    }
}
