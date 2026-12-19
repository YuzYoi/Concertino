import Foundation

/// One user-initiated comparison. No traffic runs on a timer or on startup.
public struct Responsiveness: Sendable {
    public let measuredAt: Date
    public let ipv4, ipv6: Int?
    /// For in-memory comparison with the IP page when all IPv4 samples agree.
    public let observedIPv4: String?
    public let idle: Int?
    public let download, upload: Measurement

    public enum Impact: Sendable { case elevated, similar, unstable, inconclusive }

    public struct Measurement: Sendable {
        public let milliseconds: Int?
        public let impact: Impact

        init(before: [Int], during: [Int], after: [Int]) {
            let pre = LatencySeries(before), busy = LatencySeries(during), post = LatencySeries(after)
            milliseconds = busy.sorted.count >= 2 ? busy.median : nil
            guard pre.sorted.count >= 3, post.sorted.count >= 3, pre.failures + post.failures + busy.failures == 0,
                  let first = pre.median, let last = post.median, let center = milliseconds else {
                impact = .inconclusive
                return
            }
            // Require recovery. A change that persists at idle could be unrelated to the transfer.
            let base = max(first, last)
            let noise = 3 * max(pre.deviation ?? 0, post.deviation ?? 0)
            guard abs(last - first) <= max(40, base / 4), noise <= max(100, base / 2) else {
                impact = .unstable
                return
            }
            // Match both the absolute and the proportional threshold. In particular
            // an even pair with only one spike must not pass just because its mean did.
            let threshold = base + max(100, (base + 1) / 2)
            let raised = busy.sorted.filter { $0 >= threshold }.count
            if center >= threshold, raised * 3 >= busy.sorted.count * 2 {
                impact = .elevated
            } else if raised * 3 >= busy.sorted.count || center >= threshold {
                impact = .unstable
            } else {
                impact = .similar
            }
        }
    }

    init(measuredAt: Date, ipv4: Int?, ipv6: Int?, observedIPv4: String? = nil,
         before: [Int], downloading: [Int], between: [Int], uploading: [Int], after: [Int]) {
        self.measuredAt = measuredAt
        self.ipv4 = ipv4
        self.ipv6 = ipv6
        self.observedIPv4 = observedIPv4
        idle = before.count >= 3 ? LatencySeries(before).median : nil
        download = Measurement(before: before, during: downloading, after: between)
        upload = Measurement(before: between, during: uploading, after: after)
    }

    private static let base = "https://" + VPSTestTarget.host
    private static let empty = URL(string: base + "/__down?bytes=0")!
    private static let bytes = 8 * 1024 * 1024

    public static func check(configuration: URLSessionConfiguration = NetworkDiagnostics.probeConfiguration()) async throws -> Self {
        async let v4 = checkFamily(.v4, configuration)
        async let v6 = checkFamily(.v6, configuration)
        let addresses = await (v4, v6)
        try Task.checkCancellation()

        let timing = URLSession(configuration: configuration)
        defer { timing.invalidateAndCancel() }
        // Bracket each direction with unloaded checks on the same connection.
        // The middle set doubles as the baseline for upload.
        let warm = await ping(timing)
        let before = warm == nil ? [] : try await baseline(5, session: timing)
        var down = [Int](), up = [Int](), between = [Int](), after = [Int]()
        if before.count == 5 {
            down = await loaded(upload: false, timing: timing, configuration: configuration)
            between = try await baseline(3, session: timing)
            if between.count == 3 {
                up = await loaded(upload: true, timing: timing, configuration: configuration)
                after = try await baseline(3, session: timing)
            }
        }
        try Task.checkCancellation()
        return Self(measuredAt: Date(), ipv4: addresses.0?.milliseconds, ipv6: addresses.1?.milliseconds,
                    observedIPv4: addresses.0?.address,
                    before: before, downloading: down, between: between, uploading: up, after: after)
    }

    private static func baseline(_ count: Int, session: URLSession) async throws -> [Int] {
        var samples: [Int] = []
        for _ in 0..<count {
            try Task.checkCancellation()
            guard let time = await ping(session) else { return [] }
            samples.append(time.ms)
        }
        return samples
    }

    // These measure the two family-specific exit endpoints, not the user's LAN.
    private static func checkFamily(_ family: IPFamily, _ configuration: URLSessionConfiguration) async
        -> (milliseconds: Int, address: String?)? {
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let host = family == .v4 ? "api.ipify.org" : "api6.ipify.org"
        let url = URL(string: "https://" + host + "?format=json")!
        var times: [Int] = []
        var exits: Set<String> = []
        for _ in 0..<3 {
            let start = ContinuousClock.now
            guard !Task.isCancelled, let (data, response) = try? await session.data(from: url, delegate: ProbeDelegate()),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let address = try? JSONDecoder().decode(ExitAddress.self, from: data),
                  family.accepts(address.ip) else { return nil }
            times.append(NetworkDiagnostics.milliseconds(since: start))
            if family == .v4 { exits.insert(address.ip) }
        }
        return (times.sorted()[1], exits.count == 1 ? exits.first : nil)
    }

    private struct Ping: Sendable {
        let start, end: Date
        let ms: Int
    }

    private static func ping(_ session: URLSession) async -> Ping? {
        let start = ContinuousClock.now
        let sent = Date()
        guard let (data, response) = try? await session.data(from: empty, delegate: ProbeDelegate()),
              let status = (response as? HTTPURLResponse)?.statusCode,
              (200..<300).contains(status), data.isEmpty else { return nil }
        return Ping(start: sent, end: Date(), ms: NetworkDiagnostics.milliseconds(since: start))
    }

    private enum Event: Sendable {
        case transfer(ClosedRange<Date>?)
        case sample(Ping?)
    }

    private static func loaded(upload: Bool, timing: URLSession, configuration: URLSessionConfiguration) async -> [Int] {
        guard !Task.isCancelled else { return [] }
        return await withTaskGroup(of: Event.self) { group in
            group.addTask { .transfer(await transfer(upload: upload, configuration: configuration)) }
            var samples: [Ping] = []
            func next() {
                group.addTask {
                    do { try await Task.sleep(for: .milliseconds(45)) } catch { return .sample(nil) }
                    return .sample(await ping(timing))
                }
            }
            next()
            while let event = await group.next() {
                switch event {
                case .transfer(let window):
                    group.cancelAll()
                    guard let window else { return [] }
                    let overlapping = samples.filter { window.contains($0.start) && window.contains($0.end) }
                    return overlapping.map(\.ms)
                case .sample(let result):
                    guard let result else { group.cancelAll(); return [] }
                    samples.append(result)
                    if samples.count < 30 && !Task.isCancelled { next() }
                }
            }
            return []
        }
    }

    private static func transfer(upload: Bool, configuration: URLSessionConfiguration) async -> ClosedRange<Date>? {
        let transferConfig = configuration.copy() as! URLSessionConfiguration
        transferConfig.timeoutIntervalForResource = 35
        let session = URLSession(configuration: transferConfig)
        defer { session.invalidateAndCancel() }
        let delegate = ProbeDelegate()
        let url = URL(string: base + (upload ? "/__up" : "/__down?bytes=\(bytes)"))!
        var request = URLRequest(url: url)
        do {
            let response: URLResponse
            if upload {
                request.httpMethod = "POST"
                request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
                (_, response) = try await session.upload(for: request, from: Data(count: bytes), delegate: delegate)
            } else {
                let (data, result) = try await session.data(for: request, delegate: delegate)
                guard data.count == bytes else { return nil }
                response = result
            }
            guard let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status),
                  let m = delegate.metrics else { return nil }
            let start = upload ? m.requestStartDate : m.responseStartDate
            let end = upload ? m.requestEndDate : m.responseEndDate
            guard let start, let end, end > start else { return nil }
            return start...end
        } catch { return nil }
    }
}
