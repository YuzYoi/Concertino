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
    }

    private struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }
}

private final class IPReputationFixture: URLProtocol {
    private static let lock = NSLock()
    private static let start = Date(timeIntervalSince1970: 1_800_000_000)
    private static var offset: Int = 0
    private static var attempts: Int = 0

    static var now: Date { lock.withLock { start.addingTimeInterval(Double(offset)) } }
    static var requests: Int { lock.withLock { attempts } }

    static func reset() {
        lock.withLock {
            offset = 0
            attempts = 0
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
