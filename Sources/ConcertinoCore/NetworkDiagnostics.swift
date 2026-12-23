import Darwin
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
        NetworkSite("claude", "Claude", host: "claude.ai"),
        NetworkSite("x", "X", host: "x.com"),
        NetworkSite("facebook", "Facebook", host: "www.facebook.com"),
        NetworkSite("threads", "Threads", host: "www.threads.com"),
        NetworkSite("microsoft", "Microsoft", host: "www.microsoft.com"),
        NetworkSite("apple", "Apple", host: "apple.com")
    ]

    public static func session() -> URLSession {
        URLSession(configuration: probeConfiguration())
    }

    public static func probeConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 7
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.httpAdditionalHeaders = ["User-Agent": "Concertino/1.0"]
        return configuration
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

    public static func responseTime(_ url: URL, using session: URLSession) async -> HTTPReading? {
        await siteReport(url, using: session).reading
    }
}

public enum VPSTestTarget {
    public static let host = "speed.cloudflare.com"
    static let downloadURL = "https://" + host + "/__down?bytes=" + String(VPSDiagnostics.bytes)
    static let uploadURL = "https://" + host + "/__up"
}

public struct VPSEndpoint: Codable, Identifiable, Equatable, Sendable {
    public let name: String
    public let host: String
    public let port: UInt16?
    public let user: String?
    public var id: String {
        let address = host.contains(":") ? "[\(host)]" : host
        return (user.map { $0 + "@" } ?? "") + address + (port.map { ":\($0)" } ?? "")
    }

    public init(name: String = "", host: String, port: UInt16? = nil, user: String = "") throws {
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let login = user.trimmingCharacters(in: .whitespacesAndNewlines)
        guard label.count <= 100, port != 0, login.utf8.count <= 64,
              login.utf8.allSatisfy({ Self.alphanumeric($0) || [45, 95, 46].contains($0) }),
              !login.hasPrefix("-"), let address = Self.normalizedHost(host, allowSSHAlias: true) else { throw Validation.invalidEndpoint }
        self.name = label.isEmpty ? address : label
        self.host = address
        self.user = login.isEmpty ? nil : login
        self.port = port
    }

    public enum Validation: Error { case invalidEndpoint }

    fileprivate static func normalizedHost(_ host: String, allowSSHAlias: Bool = false) -> String? {
        var address = host.trimmingCharacters(in: .whitespacesAndNewlines)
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
        // OpenSSH matches Host patterns against the original spelling, including dotted aliases.
        return allowSSHAlias ? address : address.lowercased()
    }

    fileprivate static func alphanumeric(_ c: UInt8) -> Bool {
        (65...90).contains(c) || (97...122).contains(c) || (48...57).contains(c)
    }

    private enum CodingKeys: String, CodingKey { case name, host, port, user }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(name: fields.decode(String.self, forKey: .name), host: fields.decode(String.self, forKey: .host),
                      port: fields.decodeIfPresent(UInt16.self, forKey: .port),
                      user: fields.decodeIfPresent(String.self, forKey: .user) ?? "")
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
    public var routeLookupIncomplete: Bool?
    public var measuredPingLoss: Double? {
        if let ping { return ping.loss }
        return pingLoss.flatMap { (0...100).contains($0) ? $0 : nil }
    }
    public var routePlan: VPSRoutePlan {
        routeLookupFailed == true ? .unavailable : VPSRoutePlan(routes: routes ?? [], incomplete: routeLookupIncomplete == true)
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
    public var unavailable: Bool?
    public var id: String { name }
}

public struct VPSPing: Codable, Sendable {
    public let received: Int
    public let sent: Int
    public var loss: Double { 100 * Double(sent - received) / Double(sent) }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        sent = try fields.decode(Int.self, forKey: .sent)
        received = try fields.decode(Int.self, forKey: .received)
        guard sent > 0, (0...sent).contains(received) else {
            throw DecodingError.dataCorruptedError(forKey: .received, in: fields,
                                                    debugDescription: "Invalid ping packet counts")
        }
    }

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

public struct VPSRouteProfileRevision: Equatable, Sendable {
    fileprivate let profile: URL
    fileprivate let stamp: FileStamp?
    fileprivate let providers: [URL: FileStamp?]?
    public let controllerSocket: String?
}

public enum VPSRoutePlan: Sendable {
    case ssh
    case proxy([VPSRouteReading], incomplete: Bool = false)
    case unavailable

    init(routes: [VPSRouteReading], incomplete: Bool = false) {
        self = routes.isEmpty ? (incomplete ? .unavailable : .ssh) : .proxy(routes, incomplete: incomplete)
    }

    public var needsRetry: Bool {
        switch self {
        case .unavailable: true
        case .proxy(_, let incomplete): incomplete
        case .ssh: false
        }
    }
}

public enum VPSDiagnostics {
    private final class ProbeCancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false

        var isCancelled: Bool { lock.withLock { cancelled } }
        func cancel() { lock.withLock { cancelled = true } }
    }

    private static let maxProbeOutputBytes = 16 * 1024 * 1024

    // Ignore stdout on background SSH masters so their lifetime cannot hold our read pipe open.
    public static func run(_ path: String, _ arguments: [String], timeout: TimeInterval, capture: Bool = true,
                    timeoutSignal: Int32 = SIGTERM,
                    onLine: (@Sendable (Data) -> Bool)? = nil) async -> (Int32, String)? {
        let result = await execute(path, arguments, timeout: timeout, capture: capture,
                                   timeoutSignal: timeoutSignal, onLine: onLine, prefixLimit: nil)
        return result.map { ($0.status, $0.text) }
    }

    /// Stop a read-only producer once we have a complete preview. A line
    /// callback alone cannot bound the memory used by a single huge line.
    public static func readPrefix(_ path: String, _ arguments: [String], timeout: TimeInterval,
                                  bytes: Int) async -> (status: Int32, text: String, truncated: Bool)? {
        guard (1...maxProbeOutputBytes).contains(bytes) else { return nil }
        return await execute(path, arguments, timeout: timeout, capture: true,
                             timeoutSignal: SIGTERM, onLine: nil, prefixLimit: bytes)
    }

    private static func execute(_ path: String, _ arguments: [String], timeout: TimeInterval, capture: Bool,
                                timeoutSignal: Int32, onLine: (@Sendable (Data) -> Bool)?,
                                prefixLimit: Int?) async -> (status: Int32, text: String, truncated: Bool)? {
        let cancellation = ProbeCancellation()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    guard !cancellation.isCancelled else { continuation.resume(returning: nil); return }
                    let process = Process(), pipe = Pipe()
                    process.executableURL = URL(fileURLWithPath: path)
                    process.arguments = arguments
                    var environment = ProcessInfo.processInfo.environment
                    environment["LC_ALL"] = "C"
                    environment["SSH_ASKPASS_REQUIRE"] = "never"
                    process.environment = environment
                    process.standardInput = FileHandle.nullDevice
                    process.standardOutput = capture ? pipe : FileHandle.nullDevice
                    process.standardError = FileHandle.nullDevice
                    let fd = pipe.fileHandleForReading.fileDescriptor
                    if capture {
                        let flags = fcntl(fd, F_GETFL)
                        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else {
                            continuation.resume(returning: nil)
                            return
                        }
                    }
                    do { try process.run() } catch { continuation.resume(returning: nil); return }
                    let output = readProbeOutput(process, fd: fd, capturesOutput: capture, timeout: timeout,
                                                 timeoutSignal: timeoutSignal, cancellation: cancellation,
                                                 onLine: onLine, prefixLimit: prefixLimit)
                    continuation.resume(returning: cancellation.isCancelled ? nil :
                        (process.terminationStatus, output.text, output.truncated))
                }
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    private static func readProbeOutput(_ process: Process, fd: Int32, capturesOutput: Bool, timeout: TimeInterval, timeoutSignal: Int32,
                                        cancellation: ProbeCancellation, onLine: (@Sendable (Data) -> Bool)?,
                                        prefixLimit: Int?) -> (text: String, truncated: Bool) {
        func signal(_ value: Int32) {
            guard process.isRunning else { return }
            let pid = process.processIdentifier
            guard pid > 0 else { return }
            // Signal descendants only when this child owns its process group.
            let destination = getpgid(pid) == pid ? -pid : pid
            kill(destination, value)
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(timeout))
        var terminateAfter: ContinuousClock.Instant?
        var output = Data(), pending = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        var eof = !capturesOutput
        var truncated = false
        while process.isRunning || !eof {
            let now = ContinuousClock.now
            let cancelled = cancellation.isCancelled
            if terminateAfter == nil, now >= deadline || cancelled {
                signal(cancelled ? SIGTERM : timeoutSignal)
                terminateAfter = now.advanced(by: .milliseconds(500))
            }
            if let terminateAfter, now >= terminateAfter {
                signal(SIGKILL)
                break
            }
            if eof {
                Thread.sleep(forTimeInterval: 0.04)
                continue
            }
            var event = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&event, 1, 50)
            if ready < 0, errno != EINTR { eof = true }
            guard ready > 0 else { continue }
            let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if count == 0 || (count < 0 && errno != EAGAIN && errno != EINTR) { eof = true }
            guard count > 0 else { continue }
            if let prefixLimit, count > prefixLimit - output.count {
                output.append(contentsOf: buffer.prefix(prefixLimit - output.count))
                truncated = terminateAfter == nil
                if terminateAfter == nil {
                    signal(SIGTERM)
                    terminateAfter = now.advanced(by: .milliseconds(500))
                }
                eof = true
            } else if let onLine {
                pending.append(contentsOf: buffer.prefix(count))
                while let end = pending.firstIndex(of: 10) {
                    let line = Data(pending[..<end])
                    pending.removeSubrange(...end)
                    if !cancelled, !onLine(line), output.count + line.count + 1 <= maxProbeOutputBytes {
                        output.append(line); output.append(10)
                    }
                }
                if pending.count > maxProbeOutputBytes { pending.removeAll(keepingCapacity: false); eof = true }
            } else if output.count + count <= maxProbeOutputBytes {
                output.append(contentsOf: buffer.prefix(count))
            } else {
                eof = true
            }
        }
        process.waitUntilExit()
        output.append(pending)
        return (String(decoding: output, as: UTF8.self), truncated)
    }

    private static func ping(_ host: String) async -> VPSPing? {
        let peers = await resolvedAddresses(host)
        let ipv6 = !peers.isEmpty && peers.allSatisfy { IPv6Address($0) != nil }
        let arguments = ["-n", "-q", "-c", "25", "-i", "0.3"] + (ipv6 ? [] : ["-W", "1000"]) + [host]
        // ping and ping6 print their partial statistics when interrupted.
        let result = await run(ipv6 ? "/sbin/ping6" : "/sbin/ping", arguments, timeout: 20, timeoutSignal: SIGINT)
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

    private static func transfer(socket: String, uploading file: URL? = nil) async -> TransferResult {
        var args = ["--disable", "--silent", "--globoff", "--proto", "=https", "--noproxy", "*",
                    "--unix-socket", socket, "--connect-timeout", "5", "--max-time", "15", "--max-filesize", String(bytes),
                    "--output", "/dev/null"]
        if let file {
            args += ["--data-binary", "@" + file.path, "--header", "Content-Type: application/octet-stream",
                     "--write-out", "%{http_code} %{size_upload} %{time_total}"]
        } else {
            args += ["--write-out", "%{http_code} %{size_download} %{time_total}"]
        }
        args += ["--url", file == nil ? VPSTestTarget.downloadURL : VPSTestTarget.uploadURL]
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
        do {
            var payload = Data(count: bytes)
            let filled = payload.withUnsafeMutableBytes { raw in
                guard let base = raw.baseAddress else { return false }
                arc4random_buf(base, bytes)
                return true
            }
            guard filled else { throw CocoaError(.fileWriteUnknown) }
            try payload.write(to: file)
        } catch { return Transfers(issue: "Could not prepare the transfer test.") }
        let control = dir.appendingPathComponent("control").path
        let socket = dir.appendingPathComponent("https").path
        let ssh = "/usr/bin/ssh"
        let login = ["-f", "-N", "-T", "-M", "-S", control, "-o", "ControlPersist=30s",
                     "-o", "Compression=no", "-o", "ForwardX11=no",
                     "-o", "ClearAllForwardings=yes", "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=yes",
                     "-o", "UpdateHostKeys=no", "-o", "PermitLocalCommand=no", "-o", "ForwardAgent=no",
                     "-o", "ConnectionAttempts=1", "-o", "ConnectTimeout=5", "-o", "RemoteCommand=none"]
        let mux = ["-F", "/dev/null", "-S", control, "-O"]
        let destination = ["--", target.host]
        func closeMaster() async {
            let command = mux + ["exit"] + destination
            _ = await Task.detached(priority: .utility) { await run(ssh, command, timeout: 3) }.value
        }
        guard await run(ssh, config + login + target.sshDestination, timeout: 10, capture: false)?.0 == 0 else {
            if FileManager.default.fileExists(atPath: control) { await closeMaster() }
            return Transfers(issue: "SSH unavailable. Verify this server is trusted and your SSH key can sign in.")
        }
        // Control operations use only our private master, never an existing multiplexed session.
        let forward = mux + ["forward", "-L", socket + ":" + (VPSTestTarget.host + ":443")] + destination
        var result = Transfers()
        if await run(ssh, forward, timeout: 5)?.0 == 0 {
            result.downloads = []; result.uploads = []
            for _ in 0..<VPSSample.attempts {
                guard !Task.isCancelled else { break }
                onFlow(VPSTransferFlow(route: nil, direction: .download))
                switch await transfer(socket: socket) {
                case .success(let rate): result.downloads?.append(rate)
                case .timeout: result.downloadTimeouts += 1
                case .failed: break
                }
                guard !Task.isCancelled else { break }
                onFlow(VPSTransferFlow(route: nil, direction: .upload))
                switch await transfer(socket: socket, uploading: file) {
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
        await closeMaster()
        return result
    }

    private static func measureRoutes(host: String, probe: VPSRouteProbe, timeout: TimeInterval,
                                      onFlow: @escaping @Sendable (VPSTransferFlow?) -> Void) async -> [VPSRouteReading]? {
        let args = [probe.script.path, "measure", probe.profile.path, probe.engine.path, VPSTestTarget.downloadURL, VPSTestTarget.uploadURL, host]
        let result = await run("/usr/bin/ruby", args, timeout: timeout, onLine: { line in
            guard let flow = try? JSONDecoder().decode(VPSTransferFlow.self, from: line) else { return false }
            onFlow(flow)
            return true
        })
        onFlow(nil)
        guard let (code, output) = result, code == 0,
              let rows = try? JSONDecoder().decode([VPSRouteReading].self, from: Data(output.utf8)) else { return nil }
        return rows.sorted { ($0.kind, $0.name) < ($1.kind, $1.name) }
    }

    public static func routePlan(host: String, probe: VPSRouteProbe) async -> VPSRoutePlan {
        struct Discovery: Decodable {
            let routes: [VPSRouteReading]
            let incomplete: Bool
        }
        let args = [probe.script.path, "discover", probe.profile.path, host]
        guard let (code, output) = await run("/usr/bin/ruby", args, timeout: 5), code == 0,
              let report = try? JSONDecoder().decode(Discovery.self, from: Data(output.utf8)) else { return .unavailable }
        let rows = report.routes.sorted { ($0.kind, $0.name) < ($1.kind, $1.name) }
        return VPSRoutePlan(routes: rows, incomplete: report.incomplete)
    }

    public static func routes(_ target: VPSEndpoint, probe: VPSRouteProbe) async -> VPSRoutePlan {
        await routes(target, probe: probe, sshConfiguration: nil)
    }

    static func routes(_ target: VPSEndpoint, probe: VPSRouteProbe, sshConfiguration: URL?) async -> VPSRoutePlan {
        let config = sshConfiguration.map { ["-F", $0.path] } ?? []
        let host = await resolvedHost(target, config: config)
        return await routePlan(host: host, probe: probe)
    }

    static func resolvedHost(_ target: VPSEndpoint, config: [String]) async -> String {
        let settings = await run("/usr/bin/ssh", config + ["-G"] + target.sshDestination, timeout: 4)
        // An SSH alias may have unrelated DNS. Match proxies against the effective destination.
        return destination(settings?.1 ?? "", for: target).host
    }

    public static func routeProfileRevision(_ probe: VPSRouteProbe, after previous: VPSRouteProfileRevision?) async -> VPSRouteProfileRevision {
        struct ProfileInfo: Decodable {
            let providers: [String]
            let controller: String?
        }
        let stamp = FileStamp(probe.profile)
        let files: [URL]?
        var controller: String?
        if let previous, previous.profile == probe.profile, previous.stamp == stamp, let providers = previous.providers {
            files = Array(providers.keys)
            controller = previous.controllerSocket
        } else if stamp == nil {
            files = []
        } else if let (code, output) = await run("/usr/bin/ruby", [probe.script.path, "profile-info", probe.profile.path], timeout: 5),
                  code == 0, let info = try? JSONDecoder().decode(ProfileInfo.self, from: Data(output.utf8)) {
            files = info.providers.map { URL(fileURLWithPath: $0) }
            controller = info.controller
        } else {
            files = nil
        }
        let providers = files.map { Dictionary(uniqueKeysWithValues: Set($0).map { ($0, FileStamp($0)) }) }
        return VPSRouteProfileRevision(profile: probe.profile, stamp: stamp, providers: providers, controllerSocket: controller)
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
        let host = await resolvedHost(target, config: config)
        // Measure ICMP loss before transfer saturation so bufferbloat cannot skew packet loss.
        let packets = await ping(host)
        await onPing(packets)
        if let probe {
            let plan = await routePlan(host: host, probe: probe)
            await onRoutes(plan)
            switch plan {
            case .unavailable:
                return VPSSample(id: date, pingLoss: packets?.loss, tcpMilliseconds: [], downloadMbps: nil, uploadMbps: nil,
                                 transferIssue: nil, testTarget: VPSTestTarget.host, ping: packets, routeLookupFailed: true)
            case .proxy(let paths, let incomplete):
                let readings = await measureRoutes(host: host, probe: probe, timeout: Double(paths.count * VPSSample.attempts * 32 + 20), onFlow: onFlow)
                let hasMeasurements = readings?.contains { !($0.downloads ?? []).isEmpty || !($0.uploads ?? []).isEmpty } == true
                return VPSSample(id: date, pingLoss: packets?.loss, tcpMilliseconds: [], downloadMbps: nil, uploadMbps: nil,
                                 transferIssue: hasMeasurements ? nil : "The configured proxy routes could not be tested.",
                                 testTarget: VPSTestTarget.host, ping: packets, routes: readings?.isEmpty == false ? readings : paths,
                                 routeLookupIncomplete: incomplete ? true : nil)
            case .ssh:
                break
            }
        } else {
            await onRoutes(.ssh)
        }
        let rates = await measureTransfers(target, config: config, onFlow: onFlow)
        return VPSSample(id: date, pingLoss: packets?.loss, tcpMilliseconds: [], downloadMbps: rates.downloads,
                         uploadMbps: rates.uploads, transferIssue: rates.issue, testTarget: VPSTestTarget.host, ping: packets,
                         downloadTimeouts: rates.downloadTimeouts, uploadTimeouts: rates.uploadTimeouts)
    }
}
