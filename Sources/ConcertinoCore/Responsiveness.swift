import Foundation

/// One user-initiated comparison. No traffic runs on a timer or on startup.
public struct Responsiveness: Sendable {
    public let measuredAt: Date
    public let ipv4, ipv6: Int?
    public let idle, downloading, uploading: Int?

    public enum Impact { case elevated, similar, inconclusive }
    public func impact(_ loaded: Int?) -> Impact {
        guard let idle, let loaded else { return .inconclusive }
        return loaded - idle >= 100 && Double(loaded) >= 1.5 * Double(idle) ? .elevated : .similar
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
        // One warm-up, followed by three unloaded samples on the same session.
        var samples: [Int] = []
        for index in 0...3 {
            try Task.checkCancellation()
            guard let time = await ping(timing) else { break }
            if index > 0 { samples.append(time.ms) }
        }
        let idle = samples.count == 3 ? samples.sorted()[1] : nil
        var down: Int?, up: Int?
        if idle != nil {
            down = await loaded(upload: false, timing: timing, configuration: configuration)
            try Task.checkCancellation()
            up = await loaded(upload: true, timing: timing, configuration: configuration)
        }
        try Task.checkCancellation()
        return Self(measuredAt: Date(), ipv4: addresses.0, ipv6: addresses.1, idle: idle,
                    downloading: down, uploading: up)
    }

    // These measure the two family-specific exit endpoints, not the user's LAN.
    private static func checkFamily(_ family: IPFamily, _ configuration: URLSessionConfiguration) async -> Int? {
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let host = family == .v4 ? "api.ipify.org" : "api6.ipify.org"
        let url = URL(string: "https://" + host + "?format=json")!
        var times: [Int] = []
        for _ in 0..<3 {
            let start = ContinuousClock.now
            guard !Task.isCancelled, let (data, response) = try? await session.data(from: url, delegate: ProbeDelegate()),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let address = try? JSONDecoder().decode(ExitAddress.self, from: data),
                  family.accepts(address.ip) else { return nil }
            times.append(NetworkDiagnostics.milliseconds(since: start))
        }
        return times.sorted()[1]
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

    private static func loaded(upload: Bool, timing: URLSession, configuration: URLSessionConfiguration) async -> Int? {
        guard !Task.isCancelled else { return nil }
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
                    guard let window else { return nil }
                    let overlapping = samples.filter { window.contains($0.start) && window.contains($0.end) }
                    return overlapMedian(overlapping.map(\.ms))
                case .sample(let result):
                    guard let result else { continue }
                    samples.append(result)
                    if samples.count < 30 && !Task.isCancelled { next() }
                }
            }
            return nil
        }
    }

    static func overlapMedian(_ samples: [Int]) -> Int? {
        guard samples.count >= 2 else { return nil }
        return VPSSample.median(samples.map(Double.init)).map { Int($0.rounded()) }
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
