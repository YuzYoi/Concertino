import Darwin
import Foundation

/// Only the selected local Unix socket is contacted. The route advisor's catalog
/// excludes automatic groups, direct connections and reject/pass actions.
public struct MihomoController: RouteController, Equatable {
    private let path: String
    private let socket: Identity

    public var isCurrent: Bool { Identity(path) == socket }

    public struct TrafficReading: Sendable {
        public let rate: VPSByteRate
        public let totals: VPSApplicationSnapshot.Totals?
        public internal(set) var routes: TrafficSplit?
    }

    static func trafficReading(_ line: String, date: Date = Date(),
                               uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) -> TrafficReading? {
        struct Sample: Decodable {
            let up, down: UInt64
            let upTotal, downTotal: UInt64?

            // Some compatible controllers only implement rates. A malformed
            // optional counter must not break the live menu or invent bytes.
            private enum Key: CodingKey { case up, down, upTotal, downTotal }
            init(from decoder: Decoder) throws {
                let values = try decoder.container(keyedBy: Key.self)
                up = try values.decode(UInt64.self, forKey: .up)
                down = try values.decode(UInt64.self, forKey: .down)
                upTotal = try? values.decode(UInt64.self, forKey: .upTotal)
                downTotal = try? values.decode(UInt64.self, forKey: .downTotal)
            }
        }
        guard line.utf8.count <= 1024,
              let sample = try? JSONDecoder().decode(Sample.self, from: Data(line.utf8)) else { return nil }
        var rate = VPSByteRate()
        rate.download = Double(sample.down)
        rate.upload = Double(sample.up)
        var totals: VPSApplicationSnapshot.Totals?
        if let upload = sample.upTotal, let download = sample.downTotal {
            totals = .init(upload: upload, download: download, uptime: uptime, date: date)
        }
        return TrafficReading(rate: rate, totals: totals)
    }

    static func trafficRate(_ line: String) -> VPSByteRate? { trafficReading(line)?.rate }

    public func observeTraffic(_ receive: @Sendable (VPSByteRate) async -> Void) async {
        await observeTrafficReadings { await receive($0.rate) }
    }

    /// Reuse the meter's in-memory classification only for the original socket.
    public struct Outbounds: Sendable {
        let controller: MihomoController
        let kinds: [String: MihomoConnection.Kind]

        func kinds(for path: String) -> [String: MihomoConnection.Kind] {
            controller.path == path && controller.isCurrent ? kinds : [:]
        }
    }

    /// Use the controller's actual outbound types. A selector or a direct
    /// outbound renamed by the subscription is not a paid proxy.
    public func observeRoutes(nodes: Set<String>?, since: Date? = nil,
                              onCatalog: (@Sendable (Outbounds) async -> Void)? = nil,
                              _ receive: @Sendable (TrafficReading) async -> Void) async -> Bool {
        guard let data = try? await request("/proxies"),
              var meter = try? RouteMeter(catalog: data, nodes: nodes, since: since), isCurrent, !Task.isCancelled else { return false }
        await onCatalog?(Outbounds(controller: self, kinds: meter.leaves))
        guard !Task.isCancelled else { return false }
        var received = false
        let stream = AsyncStream<RouteMeter.Frame>.makeStream(bufferingPolicy: .bufferingNewest(1))
        defer { stream.continuation.finish() }
        RouteMeter.start(socket: path, into: stream.continuation)
        for await sample in stream.stream {
            guard isCurrent, !Task.isCancelled, let reading = meter.read(sample) else { break }
            received = true
            await receive(reading)
        }
        return received
    }

    /// A local read-only stream. Unlike /connections this contains no site,
    /// IP or application names and doesn't require polling the process list.
    public func observeTrafficReadings(_ receive: @Sendable (TrafficReading) async -> Void) async {
        guard !Task.isCancelled, isCurrent else { return }
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.arguments = ["--disable", "--silent", "--fail", "--no-buffer", "--noproxy", "*",
                             "--connect-timeout", "2", "--speed-limit", "1", "--speed-time", "5",
                             "--max-filesize", "1048576", "--unix-socket", path, "--url", "http://localhost/traffic"]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardOutput = pipe
        do { try process.run() } catch { return }
        await withTaskCancellationHandler {
            defer {
                if process.isRunning { process.terminate() }
                try? pipe.fileHandleForReading.close()
            }
            do {
                for try await line in pipe.fileHandleForReading.bytes.lines {
                    guard !Task.isCancelled, isCurrent, let reading = Self.trafficReading(line) else { break }
                    await receive(reading)
                }
            } catch { return }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }

    private struct Identity: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
        init?(_ path: String) {
            var info = stat()
            guard path.hasPrefix("/"), !path.utf8.contains(0), lstat(path, &info) == 0,
                  info.st_mode & S_IFMT == S_IFSOCK, info.st_uid == getuid() || info.st_uid == 0 else { return nil }
            device = info.st_dev
            inode = info.st_ino
        }
    }

    public static func local(configured: String?) -> Self? {
        let paths = VPSDiagnostics.controllerPaths(configured: configured)
        for path in paths {
            if let identity = Identity(path) { return Self(path: path, socket: identity) }
        }
        return nil
    }

    private struct Proxy: Decodable {
        let type: String
        let now: String?
        let all: [String]?
        let hidden: Bool?
    }

    private static func valid(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 600 && name != "." && name != ".." &&
            name.rangeOfCharacter(from: .controlCharacters) == nil &&
            !name.contains("/") && !name.contains("\\")
    }

    static func catalog(_ data: Data, global: Bool = false) throws -> [RouteSelector] {
        struct Catalog: Decodable { let proxies: [String: Proxy] }
        let proxies = try JSONDecoder().decode(Catalog.self, from: data).proxies
        let excluded: Set<String> = ["direct", "reject", "rejectdrop", "reject-drop", "pass", "dns", "compatible",
                                     "selector", "urltest", "fallback", "loadbalance", "relay", "global"]
        return proxies.compactMap { name, item -> RouteSelector? in
            // In global mode only an explicitly chosen manual group can
            // affect traffic. A direct leaf selection is the user's choice.
            guard !global || proxies["GLOBAL"]?.now == name,
                  item.type == "Selector", item.hidden != true, name != "GLOBAL", valid(name),
                  let selected = item.now, let members = item.all else { return nil }
            var names = Set<String>()
            let routes = members.filter { member in
                guard let leaf = proxies[member], leaf.all == nil, leaf.hidden != true, !leaf.type.isEmpty,
                      !excluded.contains(leaf.type.lowercased()), !excluded.contains(member.lowercased()),
                      valid(member) else { return false }
                return names.insert(member).inserted
            }
            guard routes.count > 1, routes.contains(selected) else { return nil }
            return RouteSelector(name: name, selected: selected, routes: routes)
        }.sorted { $0.name < $1.name }
    }

    private enum Failure: Error { case invalid, unavailable, timeout }
    private static func encoded(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_.~"))) ?? ""
    }

    private func request(_ endpoint: String, body: Data? = nil) async throws -> Data {
        guard Identity(path) == socket, !Task.isCancelled else { throw Failure.unavailable }
        var args = ["--disable", "--silent", "--globoff", "--noproxy", "*", "--max-time", "5",
                    "--max-filesize", "8388608", "--unix-socket", path, "--write-out", "\n%{http_code}"]
        if let body {
            args += ["--request", "PUT", "--header", "Content-Type: application/json", "--data-binary", String(decoding: body, as: UTF8.self)]
        }
        args += ["--url", "http://localhost" + endpoint]
        guard let (status, response) = await VPSDiagnostics.run("/usr/bin/curl", args, timeout: 6),
              Identity(path) == socket else { throw Failure.unavailable }
        return try Self.response(status: status, output: response, writing: body != nil)
    }

    static func response(status: Int32, output: String, writing: Bool) throws -> Data {
        if status == 28 { throw Failure.timeout }
        guard status == 0, let split = output.lastIndex(of: "\n") else { throw Failure.unavailable }
        let code = output[output.index(after: split)...]
        if code == "504" || code == "408" { throw Failure.timeout }
        guard code == (writing ? "204" : "200") else { throw Failure.unavailable }
        return Data(output[..<split].utf8)
    }

    public func selectors() async throws -> [RouteSelector] {
        let mode = try await state().mode
        guard mode == "rule" || mode == "global" else { return [] }
        let data = try await request("/proxies")
        return try Self.catalog(data, global: mode == "global")
    }

    public func routeTraffic(in group: String) async throws -> RouteTraffic {
        try RouteTraffic(data: await request("/connections"), group: group)
    }

    public enum Delay: Equatable, Sendable {
        case milliseconds(Int), timeout, error
    }

    static func reading(_ response: () async throws -> Data) async -> Delay {
        struct Reading: Decodable { let delay: Int }
        do {
            let result = try await JSONDecoder().decode(Reading.self, from: response())
            return (1...3500).contains(result.delay) ? .milliseconds(result.delay) : .error
        } catch Failure.timeout { return .timeout }
        catch { return .error }
    }

    public func measure(route: String, target: RouteTarget) async -> Delay {
        guard Self.valid(route) else { return .error }
        let test = target.probe
        let endpoint = "/proxies/" + Self.encoded(route) + "/delay?timeout=3500&expected=\(test.expected)&url=" + Self.encoded(test.url)
        return await Self.reading { try await request(endpoint) }
    }

    public func delay(route: String, target: RouteTarget) async -> Int? {
        guard case .milliseconds(let delay) = await measure(route: route, target: target) else { return nil }
        return delay
    }

    public func select(_ route: String, in group: String) async throws {
        guard Self.valid(route), Self.valid(group), group != "GLOBAL" else { throw Failure.invalid }
        _ = try await request("/proxies/" + Self.encoded(group), body: JSONEncoder().encode(["name": route]))
    }
}

// Managed sessions use the same inode-checked transport, but expose the complete
// selector catalog. The diagnostic advisor intentionally sees leaf nodes only.
extension MihomoController {
    public struct Group: Equatable, Sendable, Identifiable {
        public let name: String
        public let selected: String
        public let options: [String]
        public var id: String { name }
    }

    public struct State: Decodable, Sendable {
        public let mode: String
        public let port: Int
        public let allowLAN: Bool
        public let tun: Tunnel?
        public struct Tunnel: Decodable, Sendable { public let enable: Bool }
        enum CodingKeys: String, CodingKey {
            case mode, tun
            case port = "mixed-port"
            case allowLAN = "allow-lan"
        }
    }

    public func state() async throws -> State {
        try JSONDecoder().decode(State.self, from: await request("/configs"))
    }

    public func rules() async throws -> [MihomoRule] {
        try MihomoRule.decode(await request("/rules"))
    }

    public func groups() async throws -> [Group] {
        struct Response: Decodable { var proxies: [String: Proxy] }
        let items = try JSONDecoder().decode(Response.self, from: await request("/proxies")).proxies
        return items.compactMap { name, item in
            guard item.type == "Selector", item.hidden != true, Self.valid(name),
                  let current = item.now, let options = item.all else { return nil }
            return Group(name: name, selected: current, options: options)
        }.sorted { $0.name < $1.name }
    }

    public func choose(_ name: String, in group: Group) async throws {
        guard group.options.contains(name), Self.valid(group.name) else { throw Failure.invalid }
        _ = try await request("/proxies/" + Self.encoded(group.name), body: JSONEncoder().encode(["name": name]))
    }

    public func reload(_ file: URL) async throws {
        guard file.isFileURL else { throw Failure.invalid }
        _ = try await request("/configs?force=true", body: JSONEncoder().encode(["path": file.path]))
    }
}
