import Foundation

/// An in-memory pair of counter readings. Decode no app, destination or rule
/// fields. A connection must still belong to the same concrete outbound.
public struct RouteTraffic: Sendable {
    private struct Entry: Decodable {
        let id: String
        let chains: [String]
        let upload, download: UInt64
    }
    private struct Response: Decodable {
        let connections: [Entry]?
    }
    private struct Counters: Sendable {
        let route: String
        let upload, download: UInt64
    }
    private let values: [String: Counters]
    private let time: TimeInterval
    private let group: String

    init(data: Data, group: String, time: TimeInterval = ProcessInfo.processInfo.systemUptime) throws {
        self.group = group
        self.time = time
        var values = [String: Counters]()
        var seen = Set<String>()
        for item in try JSONDecoder().decode(Response.self, from: data).connections ?? [] {
            guard !item.id.isEmpty, seen.insert(item.id).inserted else { values[item.id] = nil; continue }
            guard let route = item.chains.first, item.chains.dropFirst().contains(group) else { continue }
            values[item.id] = Counters(route: route, upload: item.upload, download: item.download)
        }
        self.values = values
    }

    public func rates(since previous: Self) -> [String: VPSByteRate] {
        let elapsed = time - previous.time
        guard group == previous.group, (1...45).contains(elapsed) else { return [:] }
        var sums = [String: VPSByteRate]()
        for (id, item) in values {
            guard let old = previous.values[id], item.route == old.route,
                  item.upload >= old.upload, item.download >= old.download else { continue }
            sums[item.route, default: VPSByteRate()].upload += Double(item.upload - old.upload) / elapsed
            sums[item.route, default: VPSByteRate()].download += Double(item.download - old.download) / elapsed
        }
        return sums
    }
}
