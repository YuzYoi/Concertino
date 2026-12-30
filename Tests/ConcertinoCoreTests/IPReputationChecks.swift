import Foundation
#if !CONCERTINO_PORTABLE_TEST
import XCTest
@testable import ConcertinoCore
#endif

enum IPReputationChecks {
    static func recovery() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [IPReputationFixture.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        IPReputationFixture.reset()
        let service = IPQualityService(reputationClock: { IPReputationFixture.now })

        func verify(at seconds: Int, listings: Int?, requests: Int) async throws {
            IPReputationFixture.setOffset(seconds)
            let reading = await service.lookup(ip: "203.0.113.8", using: session)
            guard reading.risk.listings == listings,
                  IPReputationFixture.requests == requests else {
                throw Failure("At +\(seconds)s expected \(String(describing: listings)) IPsum listings "
                    + "after \(requests) requests, got \(String(describing: reading.risk.listings)) "
                    + "after \(IPReputationFixture.requests) requests")
            }
        }

        // The first feed is stale. The next request succeeds after a short cooldown.
        try await verify(at: 0, listings: nil, requests: 1)
        try await verify(at: 59, listings: nil, requests: 1)
        try await verify(at: 60, listings: 2, requests: 2)
        try await verify(at: 119, listings: 2, requests: 2)

        // Recheck when the publication's validity ends, even though its download is recent.
        try await verify(at: 121, listings: nil, requests: 3)
        try await verify(at: 180, listings: nil, requests: 3)
        try await verify(at: 181, listings: 3, requests: 4)
        try await verify(at: 182, listings: 3, requests: 4)

        try await verify(at: 4 * 86400, listings: nil, requests: 5)
        let exits: Set<String> = ["203.0.113.8", "203.0.113.9"]
        await service.prepareManualRefresh(for: exits)
        for ip in exits { _ = await service.lookup(ip: ip, using: session) }
        guard IPReputationFixture.requests == 6 else {
            throw Failure("A click can retry an unavailable IPsum feed only once across all exits")
        }
        try await verify(at: 4 * 86400 + 1, listings: nil, requests: 6)

        try await dropCacheExpiry()
        try await dropCancellation()
        try await cancellation()
        try await cloudRetry()
    }

    private static func cloudRetry() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CloudRangeFixture.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let clouds = CloudHostingRanges()
        for (provider, ip) in [("Amazon EC2", "198.51.100.8"), ("Google Cloud", "203.0.113.8")] {
            let (events, started) = AsyncStream<Void>.makeStream()
            CloudRangeFixture.reset { started.yield(()) }
            defer { CloudRangeFixture.reset() }
            let owner = Task {
                defer { started.finish() }
                return await clouds.ranges(provider, session: session)
            }
            for await _ in events { break }
            let retry = await clouds.retryNow(provider, session: session, cancelling: owner)
            let cancelled = await owner.value
            let cached = await clouds.ranges(provider, session: session)
            guard let address = IPPrefix(ip + "/32")?.network, cancelled.isEmpty,
                  retry.count == 1, retry.first?.contains(address) == true,
                  cached.count == 1, cached.first?.contains(address) == true, CloudRangeFixture.requests == 2 else {
                throw Failure("A cancelled \(provider) lookup must not supply or cache an empty result for its retry")
            }
        }
    }

    private static func cancellation() async throws {
        // Cancel from inside the consumer so the assertion never depends on
        // the machine's parsing speed or the size of the fixture.
        let stopped = await Task {
            var count = 0
            let complete = parseIPFeedLines("first\n\nsecond\nthird\n", separator: "\n") { _ in
                count += 1
                if count == 2 { withUnsafeCurrentTask { $0?.cancel() } }
                return true
            }
            return !complete && count == 2
        }.value
        guard stopped else { throw Failure("Cancelled feed parsing consumed more rows or reported success") }

        let (events, signal) = AsyncStream<Void>.makeStream()
        IPReputationFixture.reset(holdFirst: { signal.yield(()) })
        defer { IPReputationFixture.reset() }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [IPReputationFixture.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let service = IPQualityService(reputationClock: { IPReputationFixture.now })
        let owner = Task {
            defer { signal.finish() }
            _ = await service.lookup(ip: "203.0.113.8", using: session)
        }
        for await _ in events { break }
        owner.cancel()
        let retry = await service.lookup(ip: "203.0.113.8", using: session)
        await owner.value
        let cached = await service.lookup(ip: "203.0.113.8", using: session)
        guard retry.risk.listings == 2, cached.risk.listings == 2, IPReputationFixture.requests == 2 else {
            throw Failure("Cancellation must allow immediate retry and cache only the completed feed")
        }
    }

    private static func dropCancellation() async throws {
        let (events, signal) = AsyncStream<Void>.makeStream()
        IPDropCacheFixture.reset(holdFirst: { signal.yield(()) })
        defer { IPDropCacheFixture.reset() }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [IPDropCacheFixture.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let service = IPQualityService(reputationClock: { IPDropCacheFixture.now })
        let ip = "203.0.113.8"
        let owner = Task {
            defer { signal.finish() }
            _ = await service.lookup(ip: ip, using: session)
        }
        for await _ in events { break }
        owner.cancel()
        let retry = await service.lookup(ip: ip, using: session)
        await owner.value
        let cached = await service.lookup(ip: ip, using: session)
        guard retry.risk.dropped == true, cached.risk.dropped == true,
              retry.risk.sourcesChecked == 3, IPDropCacheFixture.requests == 2 else {
            throw Failure("Retrying a cancelled DROP lookup must fetch and cache the new result")
        }
    }

    private static func dropCacheExpiry() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [IPDropCacheFixture.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        IPDropCacheFixture.reset()
        let service = IPQualityService(reputationClock: { IPDropCacheFixture.now })
        let ip = "203.0.113.8"
        let first = await service.lookup(ip: ip, using: session)
        guard first.risk.dropped == true, first.risk.sourcesChecked == 3, IPDropCacheFixture.requests == 1 else {
            throw Failure("The complete fixture must initially report a blocklisted range")
        }

        IPDropCacheFixture.setOffset(119)
        let cached = await service.lookup(ip: ip, using: session)
        guard cached.checkedAt == first.checkedAt, IPDropCacheFixture.requests == 1 else {
            throw Failure("The complete result should be reusable before DROP expires")
        }

        await service.prepareManualRefresh(for: [ip])
        let refreshed = await service.lookup(ip: ip, using: session)
        guard refreshed.checkedAt > first.checkedAt, refreshed.risk.dropped == true,
              IPDropCacheFixture.requests == 1 else {
            throw Failure("A click should renew per-IP evidence while reusing valid public feeds")
        }

        IPDropCacheFixture.setOffset(121)
        let expired = await service.lookup(ip: ip, using: session)
        guard expired.risk.dropped == nil, expired.risk.dropPublished == nil,
              expired.risk.sourcesChecked == 2, IPDropCacheFixture.requests == 2 else {
            throw Failure("An expired DROP result should be refreshed and omitted if the feed is unavailable")
        }

        let recovered = await service.lookup(ip: ip, using: session)
        guard recovered.risk.dropped == false, recovered.risk.sourcesChecked == 3, IPDropCacheFixture.requests == 3 else {
            throw Failure("Once a fresh DROP feed returns, restore its coverage")
        }
    }

    private struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }
}

private extension CloudHostingRanges {
    // Run both operations in one actor turn, before the cancelled owner can
    // clear the shared task. This does not rely on the URL loading queue's speed.
    func retryNow(_ provider: String, session: URLSession, cancelling owner: Task<[IPPrefix], Never>) async -> [IPPrefix] {
        owner.cancel()
        return await ranges(provider, session: session)
    }
}

private final class CloudRangeFixture: URLProtocol {
    private static let lock = NSLock()
    private static var attempts = 0
    private static var started: (@Sendable () -> Void)?
    static var requests: Int { lock.withLock { attempts } }
    static func reset(_ signal: (@Sendable () -> Void)? = nil) {
        lock.withLock { attempts = 0; started = signal }
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let signal = Self.lock.withLock {
            Self.attempts += 1
            return Self.attempts == 1 ? Self.started : nil
        }
        if let signal { signal(); return }
        let url = request.url!
        let body = url.host == "ip-ranges.amazonaws.com"
            ? #"{"prefixes":[{"service":"EC2","ip_prefix":"198.51.100.0/24"},{"service":"S3","ip_prefix":"192.0.2.0/24"}]}"#
            : #"{"prefixes":[{"service":"Google Cloud","ipv4Prefix":"203.0.113.0/24"},{"service":"Google Cloud","ipv6Prefix":"2001:db8::/32"}]}"#
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private final class IPDropCacheFixture: URLProtocol {
    private static let lock = NSLock()
    private static let start = Date(timeIntervalSince1970: 1_800_000_000)
    private static var offset = 0
    private static var attempts = 0
    private static var holdFirst: (@Sendable () -> Void)?

    static var now: Date { lock.withLock { start.addingTimeInterval(Double(offset)) } }
    static var requests: Int { lock.withLock { attempts } }

    static func reset(holdFirst: (@Sendable () -> Void)? = nil) {
        lock.withLock {
            offset = 0
            attempts = 0
            Self.holdFirst = holdFirst
        }
    }

    static func setOffset(_ seconds: Int) {
        lock.withLock { offset = seconds }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        guard let (code, body) = response(for: url) else { return }
        let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private func response(for url: URL) -> (Int, String)? {
        switch (url.host, url.path) {
        case ("ipinfo.io", _):
            return (200, #"{"ip":"203.0.113.8","country":"US","city":"Fixture","anycast":false}"#)
        case ("stat.ripe.net", let path) where path.contains("maxmind"):
            return (200, #"{"data":{"located_resources":[{"resource":"203.0.113.8/32","unknown_percentage":0,"locations":[{"country":"US","covered_percentage":100}]}]}}"#)
        case ("stat.ripe.net", let path) where path.contains("/rir/"):
            let today = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: "Z", with: "")
            return (200, #"{"data":{"latest":"\#(today)","rirs":[{"resource":"203.0.113.0/24","status":"allocated","last_time":"\#(today)","country":"US"}]}}"#)
        case ("stat.ripe.net", let path) where path.contains("network-info"):
            return (200, #"{"data":{"prefix":"203.0.113.0/24","asns":["64500"]}}"#)
        case ("stat.ripe.net", let path) where path.contains("rpki-validation"):
            return (200, #"{"data":{"prefix":"203.0.113.0/24","resource":"64500","status":"valid"}}"#)
        case ("rdap.org", _):
            return (200, #"{"objectClassName":"ip network","startAddress":"203.0.113.0","endAddress":"203.0.113.255","country":"US"}"#)
        case ("raw.githubusercontent.com", _):
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
            return (200, "# IPsum\n# Last update: \(formatter.string(from: Self.start))\n203.0.113.8\t1\n")
        case ("www.spamhaus.org", _):
            let (requestNumber, hold) = Self.lock.withLock {
                Self.attempts += 1
                return (Self.attempts, Self.holdFirst)
            }
            if requestNumber == 1, let hold {
                hold()
                return nil
            }
            let attempt = hold == nil ? requestNumber : requestNumber - 1
            if attempt == 2 { return (503, "") }
            let (range, published) = attempt == 1 ? ("203.0.113.0/24", Self.start.addingTimeInterval(-3 * 86400 + 120))
                : ("198.51.100.0/24", Self.now)
            return (200, #"{"cidr":"\#(range)"}"# + "\n" + #"{"type":"metadata","records":1,"timestamp":\#(published.timeIntervalSince1970)}"#)
        case ("isc.sans.edu", _):
            return (200, #"{"ip":{"number":"203.0.113.8","count":0,"maxdate":null}}"#)
        default:
            return (503, "")
        }
    }
}

private final class IPReputationFixture: URLProtocol {
    private static let lock = NSLock()
    private static let start = Date(timeIntervalSince1970: 1_800_000_000)
    private static var offset: Int = 0
    private static var attempts: Int = 0
    private static var holdFirst: (@Sendable () -> Void)?

    static var now: Date { lock.withLock { start.addingTimeInterval(Double(offset)) } }
    static var requests: Int { lock.withLock { attempts } }

    static func reset(holdFirst: (@Sendable () -> Void)? = nil) {
        lock.withLock {
            offset = 0
            attempts = 0
            Self.holdFirst = holdFirst
        }
    }

    static func setOffset(_ seconds: Int) {
        lock.withLock { offset = seconds }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        let isFeed = url.host == "raw.githubusercontent.com" && url.lastPathComponent == "ipsum.txt"
        let response = HTTPURLResponse(url: url, statusCode: isFeed ? 200 : 503, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if isFeed {
            let attempt = Self.lock.withLock {
                Self.attempts += 1
                return Self.attempts
            }
            if attempt == 1, let hold = Self.lock.withLock({ Self.holdFirst }) {
                hold()
                return
            }
            let (date, hits): (Date, Int)
            switch attempt {
            case 2: (date, hits) = (Self.start.addingTimeInterval(-3 * 86400 + 120), 2)
            case 4: (date, hits) = (Self.start.addingTimeInterval(181), 3)
            default: (date, hits) = (Self.start.addingTimeInterval(-4 * 86400), 8)
            }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
            let feed = "# IPsum\n# Last update: \(formatter.string(from: date))\n203.0.113.8\t\(hits)\n"
            client?.urlProtocol(self, didLoad: Data(feed.utf8))
        }
        client?.urlProtocolDidFinishLoading(self)
    }
}

#if !CONCERTINO_PORTABLE_TEST
final class IPReputationTests: XCTestCase {
    func testRecovery() async throws { try await IPReputationChecks.recovery() }
}
#endif
