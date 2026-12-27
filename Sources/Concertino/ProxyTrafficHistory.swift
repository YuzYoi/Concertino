import ConcertinoCore
import Foundation

extension ProxyProfile {
    // Renaming, updating nodes or changing modes keeps the same subscription.
    // Replacing its URL starts a new meter without storing that URL in history.
    var trafficScope: String { RouteHistory.digest([id.uuidString, subscription?.absoluteString ?? ""]) }
}

/// A trace belongs to the selected controller. Daily totals span the traffic
/// observed by Concertino across profiles, never the provider's billing cycle.
struct ProxyTrafficHistory: Sendable {
    enum Route: CaseIterable { case all, proxy, direct }

    struct Sample: Codable, Sendable {
        let start, date: Date
        let download, upload: Double
        var split: TrafficSplit?

        var rate: VPSByteRate {
            var value = VPSByteRate()
            value.download = download
            value.upload = upload
            return value
        }
    }

    struct Volume: Codable, Equatable, Sendable {
        var download: UInt64 = 0
        var upload: UInt64 = 0
        private(set) var profiles: [String: UInt64]?
        // Older archives only contain totals per profile. A missing download
        // count is an unknown split, never an implicit zero.
        private(set) var profileDownloads: [String: UInt64]?
        // Keep legacy profile totals separate. Old days have no route
        // attribution and must never seed a subscription's proxy meter.
        private(set) var split: TrafficSplit?
        private(set) var byProfile: [String: TrafficSplit]?
        var bytes: UInt64 { download + min(.max - download, upload) }

        func proxyTraffic(for profile: String) -> ProfileTraffic? {
            guard let counts = byProfile?[profile], let split,
                  counts.proxyDown <= split.proxyDown, counts.proxyUp <= split.proxyUp,
                  split.fits(download: download, upload: upload) else { return nil }
            return ProfileTraffic(bytes: counts.proxyDown + min(.max - counts.proxyDown, counts.proxyUp),
                                  download: counts.proxyDown)
        }

        mutating func attribute(_ counts: TrafficSplit, profile: String?) {
            if split == nil { split = TrafficSplit() }
            split?.add(counts)
            if let profile {
                if byProfile == nil { byProfile = [:] }
                byProfile?[profile, default: TrafficSplit()].add(counts)
            }
        }

        func traffic(for profile: String) -> ProfileTraffic? {
            guard let total = profiles?[profile] else { return nil }
            let soleSource = profiles?.count == 1 && total == bytes
            let down = profileDownloads?[profile] ?? (soleSource ? download : nil)
            return ProfileTraffic(bytes: total, download: down.flatMap { $0 <= total ? $0 : nil })
        }

        mutating func add(_ other: Volume, profile: String? = nil) {
            // Preserve an unambiguous legacy split before adding a second
            // profile or an unscoped controller to the same day.
            if profileDownloads == nil, profiles?.count == 1, let (key, total) = profiles?.first, total == bytes {
                profileDownloads = [key: download]
            }
            download += min(UInt64.max - download, other.download)
            upload += min(UInt64.max - upload, other.upload)
            if let profile {
                if profiles == nil { profiles = [:] }
                let prior = profiles?[profile] ?? 0
                profiles?[profile] = prior + min(.max - prior, other.bytes)
                if prior == 0 || profileDownloads?[profile] != nil {
                    if profileDownloads == nil { profileDownloads = [:] }
                    let down = profileDownloads?[profile] ?? 0
                    profileDownloads?[profile] = down + min(.max - down, other.download)
                }
            }
        }
    }

    struct ProfileTraffic: Equatable, Sendable {
        let bytes: UInt64
        let download: UInt64?
        var upload: UInt64? { download.map { bytes - $0 } }

        static func sum(_ values: [Self?]) -> Self? {
            let readings = values.compactMap { $0 }
            guard !readings.isEmpty else { return nil }
            func total(_ numbers: [UInt64]) -> UInt64 {
                numbers.reduce(0) { $0 + min(.max - $0, $1) }
            }
            let downloads = readings.compactMap(\.download)
            return Self(bytes: total(readings.map(\.bytes)),
                        download: downloads.count == readings.count ? total(downloads) : nil)
        }
    }

    struct Archive: Codable, Sendable {
        var source: String?
        var samples: [Sample] = []
        var days: [Date: Volume] = [:]
        var isEmpty: Bool { samples.isEmpty && days.isEmpty }
    }

    static let duration: TimeInterval = 5 * 60
    private(set) var archive = Archive()
    private(set) var totals: VPSApplicationSnapshot.Totals?
    private(set) var live: VPSByteRate?
    private var lastUptime: TimeInterval?
    private var keepingDays = true
    private var profile: String?
    var samples: [Sample] { archive.samples }
    var days: [Date: Volume] { archive.days }

    init() {}

    init(restoring saved: Archive, now: Date, calendar: Calendar = .current) {
        archive.source = saved.source
        let cutoff = now.addingTimeInterval(-Self.duration)
        for point in saved.samples.suffix(600) {
            guard point.date > cutoff, point.date <= now, point.start < point.date,
                  point.date.timeIntervalSince(point.start) <= 8,
                  point.start >= (archive.samples.last?.date ?? .distantPast),
                  (0...Double(UInt64.max)).contains(point.upload),
                  (0...Double(UInt64.max)).contains(point.download) else { continue }
            archive.samples.append(point)
        }
        for day in TokenActivity.lastSevenDays(through: now, calendar: calendar) {
            archive.days[day] = saved.days[day]
        }
    }

    mutating func select(_ source: String, profile: String? = nil) {
        disconnect()
        self.profile = profile
        if archive.source != source {
            archive.samples.removeAll()
            archive.source = source
        }
    }

    mutating func disconnect() {
        live = nil
        totals = nil
        lastUptime = nil
    }

    mutating func setHistorySaving(_ enabled: Bool) {
        guard enabled != keepingDays else { return }
        // While saving is off the curve is live only. None of those samples
        // may be copied to disk if the user opts back in a minute later.
        archive.samples.removeAll()
        archive.days.removeAll()
        keepingDays = enabled
        totals = nil
        lastUptime = nil
    }

    mutating func prune(at now: Date, calendar: Calendar = .current) {
        trimSamples(at: now)
        if samples.isEmpty { disconnect() }
        let keep = TokenActivity.lastSevenDays(through: now, calendar: calendar)
        if archive.days.keys.contains(where: { !keep.contains($0) }) {
            archive.days = archive.days.filter { keep.contains($0.key) }
        }
    }

    private mutating func trimSamples(at now: Date) {
        if let last = archive.samples.last, last.date > now { archive.samples.removeAll() }
        let cutoff = now.addingTimeInterval(-Self.duration)
        let expired = archive.samples.prefix(while: { $0.date <= cutoff }).count
        let remove = max(expired, archive.samples.count - 600)
        if remove > 0 { archive.samples.removeFirst(remove) }
    }

    /// A new controller, reset or reconnect establishes a baseline. In
    /// particular, never charge a pre-existing lifetime counter to today.
    private mutating func count(_ next: VPSApplicationSnapshot.Totals, calendar: Calendar,
                                split: TrafficSplit? = nil) -> Bool {
        defer { totals = next }
        guard let previous = totals, next.date > previous.date, next.uptime > previous.uptime,
              next.upload >= previous.upload, next.download >= previous.download else { return false }
        guard keepingDays else { return true }
        let day = calendar.startOfDay(for: next.date)
        if archive.days[day] == nil { prune(at: next.date, calendar: calendar) }
        let delta = Volume(download: next.download - previous.download, upload: next.upload - previous.upload)
        archive.days[day, default: Volume()].add(delta, profile: profile)
        if let split, split.fits(download: delta.download, upload: delta.upload) {
            archive.days[day]?.attribute(split, profile: profile)
        }
        return true
    }

    mutating func record(_ reading: MihomoController.TrafficReading, now: Date = Date(),
                         uptime: TimeInterval = ProcessInfo.processInfo.systemUptime, calendar: Calendar = .current) {
        let time = reading.totals?.date ?? now
        let tick = reading.totals?.uptime ?? uptime
        if let next = reading.totals, let totals, next.uptime <= totals.uptime { return }
        let continuous = reading.totals.map { count($0, calendar: calendar, split: reading.routes) } ?? true
        append(reading.rate, at: time, uptime: tick, continuous: continuous, interval: 1,
               split: continuous ? reading.routes : nil)
    }

    /// Older controllers may only expose counters on /connections. Reuse
    /// the foreground page's existing snapshot without polling it in the background.
    mutating func recordSnapshot(_ next: VPSApplicationSnapshot.Totals, ratesOnlyStream: Bool = false) {
        let previous = totals
        // An older foreground response must not rewind the shared counter
        // and cause its bytes to be counted twice on the next tick.
        if let previous, next.uptime <= previous.uptime { return }
        guard count(next, calendar: .current), let previous else {
            if !ratesOnlyStream { live = nil; lastUptime = nil }
            return
        }
        guard !ratesOnlyStream else { return }
        let elapsed = next.uptime - previous.uptime
        guard (0.5...8).contains(elapsed),
              abs(next.date.timeIntervalSince(previous.date) - elapsed) < 1 else {
            live = nil
            lastUptime = nil
            return
        }
        var rate = VPSByteRate()
        rate.upload = Double(next.upload - previous.upload) / elapsed
        rate.download = Double(next.download - previous.download) / elapsed
        append(rate, at: next.date, uptime: next.uptime, continuous: true, interval: elapsed)
    }

    private mutating func append(_ rate: VPSByteRate, at now: Date, uptime: TimeInterval,
                                 continuous: Bool, interval: TimeInterval, split: TrafficSplit? = nil) {
        trimSamples(at: now)
        let previous = archive.samples.last?.date
        let elapsed = lastUptime.map { uptime - $0 }
        live = rate
        var start = now.addingTimeInterval(-interval)
        if let previous {
            let gap = now.timeIntervalSince(previous)
            // A wake or buffered burst must not compress a backlog into a spike.
            guard gap >= 0.5 else { return }
            if continuous, let elapsed, abs(gap - elapsed) < 1, gap <= max(2.5, interval + 1) {
                start = previous
            } else {
                start = max(previous, start)
            }
        }
        lastUptime = uptime
        archive.samples.append(Sample(start: start, date: now, download: rate.download, upload: rate.upload, split: split))
    }

    /// Derive the displayed series without mutating the recorded samples.
    /// Missing attribution leaves a gap, whereas a measured idle tick is zero.
    func filtered(_ route: Route) -> Self {
        guard route != .all else { return self }
        func volume(_ counts: TrafficSplit) -> Volume {
            route == .proxy ? Volume(download: counts.proxyDown, upload: counts.proxyUp)
                            : Volume(download: counts.directDown, upload: counts.directUp)
        }
        var result = Self()
        result.archive.days = days.compactMapValues { day in
            guard let split = day.split, split.fits(download: day.download, upload: day.upload) else { return nil }
            return volume(split)
        }
        var sum = Volume()
        result.archive.samples = samples.compactMap { point in
            guard let split = point.split else { return nil }
            let value = volume(split)
            sum.add(value)
            let seconds = max(0.001, point.date.timeIntervalSince(point.start))
            return Sample(start: point.start, date: point.date,
                          download: Double(value.download) / seconds, upload: Double(value.upload) / seconds)
        }
        if live != nil, samples.last?.split != nil { result.live = result.samples.last?.rate }
        if !result.samples.isEmpty { result.recentVolume = sum }
        return result
    }

    private(set) var recentVolume: Volume?

    var ceiling: Double {
        let peak = samples.reduce(0.0) { max($0, $1.download, $1.upload) }
        guard peak > 0 else { return 1_000 }
        let step = pow(10.0, floor(log10(max(1, peak)))) / 2
        return ceil(peak / step) * step
    }

    /// Until the window fills, use the real observed interval across the
    /// full plot. Leave missing intervals empty rather than inventing zeros.
    var bounds: ClosedRange<Date>? {
        guard let first = samples.first, let last = samples.last else { return nil }
        return max(first.start, last.date.addingTimeInterval(-Self.duration))...last.date
    }

    func position(of date: Date) -> Double {
        guard let bounds else { return 0 }
        return min(1, max(0, date.timeIntervalSince(bounds.lowerBound) /
                          bounds.upperBound.timeIntervalSince(bounds.lowerBound)))
    }

    func nearest(to fraction: Double) -> Sample? {
        guard let bounds, (0...1).contains(fraction) else { return nil }
        let time = bounds.lowerBound.addingTimeInterval(fraction * bounds.upperBound.timeIntervalSince(bounds.lowerBound))
        guard let i = samples.firstIndex(where: { $0.date >= time }), samples[i].start <= time else { return nil }
        if i > 0, samples[i - 1].date == samples[i].start,
           time.timeIntervalSince(samples[i].start) < samples[i].date.timeIntervalSince(time) {
            return samples[i - 1]
        }
        return samples[i]
    }
}
