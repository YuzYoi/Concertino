import Foundation

/// Only attributed byte counts leave the sampler. The difference from the
/// controller totals includes connections that closed between observations.
public struct TrafficSplit: Codable, Sendable, Equatable {
    public private(set) var proxyDown: UInt64 = 0
    public private(set) var proxyUp: UInt64 = 0
    public private(set) var directDown: UInt64 = 0
    public private(set) var directUp: UInt64 = 0

    public init() {}

    mutating func add(_ kind: MihomoConnection.Kind, down: UInt64, up: UInt64) {
        switch kind {
        case .proxy:
            proxyDown += min(down, .max - proxyDown)
            proxyUp += min(up, .max - proxyUp)
        case .direct:
            directDown += min(down, .max - directDown)
            directUp += min(up, .max - directUp)
        case .other: break
        }
    }

    public mutating func add(_ other: Self) {
        add(.proxy, down: other.proxyDown, up: other.proxyUp)
        add(.direct, down: other.directDown, up: other.directUp)
    }

    public func fits(download: UInt64, upload: UInt64) -> Bool {
        proxyDown <= download && directDown <= download - proxyDown &&
        proxyUp <= upload && directUp <= upload - proxyUp
    }
}

/// Match by connection identity, not by the current mode, selected group,
/// process, destination or rule. Never decode or persist connection metadata.
struct RouteMeter {
    private struct Leaf: Decodable {
        let type: String
        let all: [String]?
    }
    private struct Catalog: Decodable { let proxies: [String: Leaf] }
    private let leaves: [String: MihomoConnection.Kind]

    private let since: Date?
    private var excluded = Set<String>()

    init(catalog: Data, nodes: Set<String>?, since: Date? = nil) throws {
        self.since = since
        let catalog = try JSONDecoder().decode(Catalog.self, from: catalog)
        var kinds: [String: MihomoConnection.Kind] = ["DIRECT": .direct]
        for (name, item) in catalog.proxies where item.all == nil && MihomoConnection.kind(of: name) == .proxy {
            switch item.type.lowercased() {
            case "direct": kinds[name] = .direct
            case "", "reject", "rejectdrop", "reject-drop", "pass", "dns", "compatible",
                 "selector", "urltest", "fallback", "loadbalance", "relay", "global": continue
            default:
                if nodes?.contains(name) != false { kinds[name] = .proxy }
            }
        }
        leaves = kinds
    }

    private struct Entry: Decodable {
        let id: String
        let start: String?
        let chains: [String]?
        let download, upload: UInt64
    }

    private struct Snapshot: Decodable {
        let downloadTotal, uploadTotal: UInt64
        let connections: [Entry]?
    }

    struct Frame: Sendable {
        let data: Data
        var date = Date()
        var uptime = ProcessInfo.processInfo.systemUptime
    }

    private var previous: VPSApplicationSnapshot.Totals?
    private var entries: [String: Entry] = [:]

    mutating func read(_ frame: Frame) -> MihomoController.TrafficReading? {
        guard let snapshot = try? JSONDecoder().decode(Snapshot.self, from: frame.data) else { return nil }
        let totals = VPSApplicationSnapshot.Totals(upload: snapshot.uploadTotal, download: snapshot.downloadTotal,
                                                  uptime: frame.uptime, date: frame.date)
        var reading = MihomoController.TrafficReading(rate: VPSByteRate(), totals: totals)
        var current: [String: Entry] = [:]
        for entry in snapshot.connections ?? [] where !entry.id.isEmpty {
            current[entry.id] = entry
        }
        func started(_ item: Entry) -> Date? {
            guard let text = item.start else { return nil }
            return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text))
                ?? (try? Date.ISO8601FormatStyle().parse(text))
        }
        // A connection still open after a profile switch can use a node
        // with the very same display name. It belongs to the older scope.
        if let since {
            excluded = excluded.filter { current[$0] != nil }
            for (id, item) in current where entries[id] == nil && (started(item) ?? .distantPast) < since {
                excluded.insert(id)
            }
        }
        defer { entries = current; previous = totals }
        guard let previous, totals.download >= previous.download, totals.upload >= previous.upload else { return reading }
        let dt = frame.uptime - previous.uptime
        guard (0.25...8).contains(dt), abs(frame.date.timeIntervalSince(previous.date) - dt) < 1 else { return reading }
        let down = totals.download - previous.download, up = totals.upload - previous.upload
        var rate = VPSByteRate()
        rate.download = Double(down) / dt
        rate.upload = Double(up) / dt
        reading = .init(rate: rate, totals: totals)
        var split = TrafficSplit()
        for (id, item) in current {
            guard !excluded.contains(id), let leaf = item.chains?.first, let kind = leaves[leaf] else { continue }
            if let old = entries[id] {
                guard old.start == item.start, old.chains?.first == leaf,
                      item.download >= old.download, item.upload >= old.upload else { continue }
                split.add(kind, down: item.download - old.download, up: item.upload - old.upload)
            } else if let start = started(item), start > previous.date, start <= frame.date {
                split.add(kind, down: item.download, up: item.upload)
            }
        }
        // A controller snapshot is not atomic. Never attribute more than
        // the whole tick, or assign unknown bytes by subtracting DIRECT.
        if split.fits(download: down, upload: up) { reading.routes = split }
        return reading
    }

    /// Mihomo sends one unmasked text frame per tick. Use one local stream
    /// instead of launching a process or reading the process list every tick.
    static func start(socket: String, into continuation: AsyncStream<Frame>.Continuation) {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        let key = Data((0..<16).map { _ in UInt8.random(in: .min ... .max) }).base64EncodedString()
        process.arguments = ["--disable", "--silent", "--fail", "--no-buffer", "--noproxy", "*",
                             "--unix-socket", socket, "--connect-timeout", "2", "--speed-limit", "1",
                             "--speed-time", "5", "--http1.1", "-H", "Connection: Upgrade",
                             "-H", "Upgrade: websocket", "-H", "Sec-WebSocket-Version: 13",
                             "-H", "Sec-WebSocket-Key: " + key, "--url", "http://localhost/connections?interval=1000"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { continuation.finish(); return }
        continuation.onTermination = { _ in if process.isRunning { process.terminate() } }
        DispatchQueue.global(qos: .utility).async {
            let handle = pipe.fileHandleForReading
            defer {
                try? handle.close()
                continuation.finish()
            }
            while let payload = try? nextFrame(handle) {
                if case .terminated = continuation.yield(Frame(data: payload)) { return }
            }
        }
    }

    static func nextFrame(_ handle: FileHandle) throws -> Data? {
        func read(_ count: Int) throws -> Data? {
            var data = Data()
            while data.count < count {
                guard let chunk = try handle.read(upToCount: count - data.count), !chunk.isEmpty else { return nil }
                data.append(chunk)
            }
            return data
        }
        guard let header = try read(2), header[0] == 0x81, header[1] < 128 else { return nil }
        var size = UInt64(header[1])
        if size >= 126 {
            guard let extended = try read(size == 126 ? 2 : 8) else { return nil }
            size = extended.reduce(0) { ($0 << 8) | UInt64($1) }
        }
        guard size > 0, size <= 8 * 1024 * 1024 else { return nil }
        return try read(Int(size))
    }
}
