import Foundation

/// Durations from a single transaction. Missing stages are unknown, not free.
public struct RequestPhases: Sendable {
    public let dns, connection, tls, firstByte: Int?
    public let reused, proxied: Bool?
    public let transport: String?

    init(dns: Int? = nil, connection: Int? = nil, tls: Int? = nil, firstByte: Int? = nil,
         reused: Bool? = nil, proxied: Bool? = nil, transport: String? = nil) {
        self.dns = dns
        self.connection = connection
        self.tls = tls
        self.firstByte = firstByte
        self.reused = reused
        self.proxied = proxied
        self.transport = transport
    }

    init(_ metrics: URLSessionTaskTransactionMetrics?) {
        func elapsed(_ from: Date?, _ to: Date?) -> Int? {
            guard let from, let to else { return nil }
            let seconds = to.timeIntervalSince(from)
            guard (0...120).contains(seconds) else { return nil }
            return Int((seconds * 1000).rounded())
        }
        // connectEnd can include the TLS handshake. Never count the same interval twice.
        let tlsStart = metrics?.secureConnectionStartDate
        self.init(dns: elapsed(metrics?.domainLookupStartDate, metrics?.domainLookupEndDate),
                  connection: elapsed(metrics?.connectStartDate, tlsStart ?? metrics?.connectEndDate),
                  tls: elapsed(tlsStart, metrics?.secureConnectionEndDate),
                  firstByte: elapsed(metrics?.requestEndDate, metrics?.responseStartDate),
                  reused: metrics?.isReusedConnection, proxied: metrics?.isProxyConnection,
                  transport: metrics?.networkProtocolName)
    }
}

public enum SiteFailure: String, Sendable {
    case lookup = "DNS failed"
    case connection = "Connection failed"
    case timeout = "Timed out"
    case tls = "TLS failed"
    case offline = "Offline"
    case lost = "Disconnected"
    case other = "Failed"

    init(_ error: Error) {
        switch (error as? URLError)?.code {
        case .cannotFindHost, .dnsLookupFailed: self = .lookup
        case .cannotConnectToHost: self = .connection
        case .timedOut: self = .timeout
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid,
             .clientCertificateRejected, .clientCertificateRequired: self = .tls
        case .notConnectedToInternet, .dataNotAllowed: self = .offline
        case .networkConnectionLost: self = .lost
        default: self = .other
        }
    }
}

public struct SiteReport: Sendable {
    public let samples: [HTTPReading]
    public let firstPhases: RequestPhases
    public let failure: SiteFailure?

    init(samples: [HTTPReading], firstPhases: RequestPhases = RequestPhases(), failure: SiteFailure? = nil) {
        self.samples = samples
        self.firstPhases = firstPhases
        self.failure = failure
    }

    public var first: Int? { samples.first?.successfulMilliseconds }

    /// Keep the historical three-request median, including the original error precedence.
    public var reading: HTTPReading? {
        guard failure == nil else { return nil }
        if let error = samples.first(where: { $0.successfulMilliseconds == nil }) { return error }
        guard samples.count == 4 else { return nil }
        return samples.dropFirst().sorted { $0.milliseconds < $1.milliseconds }[1]
    }

    /// Mean absolute successive difference of the three follow-ups, not packet jitter.
    public var variation: Int? {
        guard reading?.successfulMilliseconds != nil else { return nil }
        let x = samples.dropFirst().map(\.milliseconds)
        return (abs(x[1] - x[0]) + abs(x[2] - x[1]) + 1) / 2
    }

    public enum Stage: String, Sendable { case dns = "DNS", connect = "Connect", tls = "TLS", wait = "First byte" }

    /// Only highlight a stage when it actually explains most of a slow sample.
    public var dominantStage: Stage? {
        guard let first, first >= 200, firstPhases.reused != true else { return nil }
        let stages: [(Stage, Int?)] = [(.dns, firstPhases.dns), (.connect, firstPhases.connection),
                                        (.tls, firstPhases.tls), (.wait, firstPhases.firstByte)]
        return stages.first { _, value in
            guard let value else { return false }
            return value > first / 2 && value <= first
        }?.0
    }

    public enum Finding: Sendable { case failed, slow, variable, firstRequest, normal }
    public var finding: Finding {
        guard let first, let follow = reading?.successfulMilliseconds else { return .failed }
        if follow >= 1000 { return .slow }
        if let variation, variation >= 100, variation > follow / 2 { return .variable }
        if first - follow >= 150 && first > 2 * follow { return .firstRequest }
        return .normal
    }
}

/// A shared symptom across distinct test sites in one completed round.
/// A fast HTTP rejection is a site response, not a transport failure.
public enum SiteDiagnosis: Equatable, Sendable {
    case dns, tls, offline, interrupted, variable, slow
    case setup(SiteReport.Stage)

    public static func shared(in reports: [String: SiteReport]) -> Self? {
        let minimum = max(3, (reports.count + 1) / 2)
        guard reports.count >= minimum else { return nil }
        let sites = reports.values
        func frequent(_ test: (SiteReport) -> Bool) -> Bool {
            sites.filter(test).count >= minimum
        }
        if frequent({ $0.failure == .offline }) { return .offline }
        if frequent({ $0.failure == .lookup }) { return .dns }
        if frequent({ $0.failure == .tls }) { return .tls }
        if frequent({ $0.failure == .lost || $0.failure == .connection || $0.failure == .timeout }) { return .interrupted }
        if frequent({ $0.finding == .variable }) { return .variable }
        if frequent({ $0.finding == .slow }) { return .slow }
        for stage in [SiteReport.Stage.dns, .connect, .tls, .wait] {
            if frequent({ $0.finding == .firstRequest && $0.dominantStage == stage }) { return .setup(stage) }
        }
        return nil
    }
}

/// Never follow a redirect into a login page. Each delegate belongs to exactly one request.
final class ProbeDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var last: URLSessionTaskTransactionMetrics?
    var metrics: URLSessionTaskTransactionMetrics? { lock.withLock { last } }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        lock.withLock { last = metrics.transactionMetrics.last }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

extension NetworkDiagnostics {
    static func milliseconds(since start: ContinuousClock.Instant) -> Int {
        let duration = (ContinuousClock.now - start).components
        return Int((Double(duration.seconds) * 1000 + Double(duration.attoseconds) / 1e15).rounded())
    }

    public static func siteReport(_ url: URL, using session: URLSession) async -> SiteReport {
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        var samples: [HTTPReading] = []
        var first = RequestPhases()
        for attempt in 0...3 {
            let delegate = ProbeDelegate()
            do {
                try Task.checkCancellation()
                let start = ContinuousClock.now
                let (_, response) = try await session.data(for: request, delegate: delegate)
                let ms = milliseconds(since: start)
                try Task.checkCancellation()
                guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                if attempt == 0 { first = RequestPhases(delegate.metrics) }
                let reading = HTTPReading(milliseconds: ms, status: http.statusCode)
                samples.append(reading)
                if reading.successfulMilliseconds == nil { break }
            } catch {
                if attempt == 0 { first = RequestPhases(delegate.metrics) }
                return SiteReport(samples: samples, firstPhases: first, failure: SiteFailure(error))
            }
        }
        return SiteReport(samples: samples, firstPhases: first)
    }
}
