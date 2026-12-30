import Foundation
import Network

public struct IPRisk: Sendable {
    public let listings: Int?
    public let dropped: Bool?
    // nil means the query failed; a successful lookup can report no observations in 30 days.
    public var recentISCReport: Bool? = nil
    public var lastReported: String? = nil
    public var ipsumPublished: Date?
    public var dropPublished: Date?
    public var dropCopyright: String?

    public var sourcesChecked: Int {
        [listings != nil, dropped != nil, recentISCReport != nil].filter { $0 }.count
    }

    public var finding: String? {
        if dropped == true { return "Blocklisted range" }
        if let listings, listings > 0 { return listings == 1 ? "On 1 list" : "On %@ lists" }
        if recentISCReport == true { return "Recent reports" }
        if listings != nil, dropped != nil, recentISCReport != nil { return "No known flags" }
        return (listings != nil || dropped != nil || recentISCReport != nil) ? "Partial coverage" : nil
    }
}

public enum IPNetworkType: String, Sendable {
    case idc = "IDC"
    case isp = "ISP"
}

public struct IPRoute: Sendable {
    public enum Authorization: String, Sendable {
        case valid, invalidASN = "invalid_asn", invalidLength = "invalid_length", noRecord = "unknown"
    }
    public let prefix: String
    public let origins: [UInt32]
    public var authorizations: [UInt32: Authorization] = [:]
}

public struct IPQuality: Sendable {
    public var networkType: IPNetworkType?
    public var typeSource: String?
    public var registered: String?
    public var allocated: String?
    public var ipinfoCountry: String?
    public var maxmindCountry: String?
    public var englishCity: String?
    public var anycast = false
    public var route: IPRoute?
    public var allocationPrefix: String?
    public var registeredRange: String?
    public let checkedAt = Date()
    public var risk: IPRisk

    public enum Origin: String { case native = "Native IP", broadcast = "Broadcast IP", conflicting = "Inconclusive" }

    public var origin: Origin? {
        if anycast { return .conflicting }
        if let allocated, let registered, allocated != registered { return .conflicting }
        guard let ipinfoCountry, let maxmindCountry else { return nil }
        guard ipinfoCountry == maxmindCountry else { return .conflicting }
        guard let allocated, registered != nil else { return nil }
        return allocated == ipinfoCountry ? .native : .broadcast
    }

    public var originExplanation: String {
        if anycast { return "Anycast can serve this address from multiple locations." }
        if let allocated, let registered, allocated != registered { return "Allocation and network registration disagree." }
        if let ipinfoCountry, let maxmindCountry, ipinfoCountry != maxmindCountry { return "Geolocation sources disagree." }
        switch origin {
        case .native: return "Registration and both geolocation sources agree."
        case .broadcast: return "Both geolocation sources place the address outside its registered country."
        default: return "More registration or geolocation evidence is needed."
        }
    }
}

// A shared lookup borrows its creator's URLSession. Only the creator cancels
// the request. Other callers can wait without cancelling someone else's work.
private func ownedLookupResult<Value: Sendable>(_ task: Task<Value, Never>) async -> Value {
    await withTaskCancellationHandler {
        await task.value
    } onCancel: {
        task.cancel()
    }
}

private func retryAfter(_ response: HTTPURLResponse, now: Date) -> Date {
    let minimum = response.statusCode == 429 ? now.addingTimeInterval(300) : .distantPast
    guard let value = response.value(forHTTPHeaderField: "Retry-After") else { return minimum }
    if let seconds = UInt32(value) { return max(minimum, now.addingTimeInterval(TimeInterval(seconds))) }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
    return max(minimum, formatter.date(from: value) ?? .distantPast)
}

private func fetch(_ url: URL, with session: URLSession, limit: Int,
                   clock: @Sendable () -> Date = { Date() }) async -> (data: Data?, retryAt: Date) {
    guard !Task.isCancelled, let (data, response) = try? await session.data(from: url),
          let http = response as? HTTPURLResponse else { return (nil, .distantPast) }
    guard http.statusCode == 200 else { return (nil, retryAfter(http, now: clock())) }
    return (data.isEmpty || data.count > limit ? nil : data, .distantPast)
}

private func json<T: Decodable>(_ type: T.Type, _ url: URL, _ session: URLSession, limit: Int = 2_000_000) async -> T? {
    guard let data = await fetch(url, with: session, limit: limit).data else { return nil }
    return try? JSONDecoder().decode(type, from: data)
}

private func country(_ code: String?) -> String? {
    guard let code = code?.uppercased(), Locale.Region.isoRegions.contains(Locale.Region(code)),
          !["EU", "UN", "ZZ", "001"].contains(code), code.utf8.count == 2 else { return nil }
    return code
}

private struct RIPE<Payload: Decodable>: Decodable { let data: Payload }
private struct Location: Decodable {
    struct Match: Decodable {
        struct Place: Decodable { let country: String?; let covered_percentage: Double }
        let resource: String
        let unknown_percentage: Double
        let locations: [Place]
    }
    let located_resources: [Match]
}
private struct Registration: Decodable {
    struct Remark: Decodable { let title: String?; let description: [String]? }
    let objectClassName: String
    let startAddress: String
    let endAddress: String
    let country: String?
    let name: String?
    let remarks: [Remark]?
}

private func bytes(_ address: String) -> Data? {
    IPv4Address(address)?.rawValue ?? IPv6Address(address)?.rawValue
}

struct IPPrefix {
    let network: Data
    let length: Int

    init?(_ cidr: String) {
        let parts = cidr.split(separator: "/")
        guard parts.count == 2, let network = bytes(String(parts[0])), let length = Int(parts[1]),
              (0...network.count * 8).contains(length) else { return nil }
        self.network = network
        self.length = length
    }

    func contains(_ address: Data) -> Bool {
        guard network.count == address.count else { return false }
        let whole = length / 8, bits = length % 8
        guard network.prefix(whole) == address.prefix(whole) else { return false }
        return bits == 0 || (network[whole] ^ address[whole]) >> (8 - bits) == 0
    }
}

// Read only the next record so cancellation can stop a multi-megabyte feed
// before allocating or scanning the rest of its lines.
func parseIPFeedLines<Input: Collection>(_ input: Input, separator: Input.Element,
                                         consume: (Input.SubSequence) -> Bool) -> Bool where Input.Element: Equatable {
    var remaining = input[...]
    while !remaining.isEmpty {
        guard !Task.isCancelled else { return false }
        let end = remaining.firstIndex(of: separator) ?? remaining.endIndex
        if end != remaining.startIndex, !consume(remaining[..<end]) { return false }
        if end == remaining.endIndex { break }
        remaining = remaining[remaining.index(after: end)...]
    }
    return !Task.isCancelled
}

struct ReputationIndex {
    let counts: [String: Int]
    let published: Date

    init?(data: Data) {
        guard !Task.isCancelled, let text = String(data: data, encoding: .utf8), text.hasPrefix("# IPsum"),
              text.hasSuffix("\n") else { return nil }
        let datePrefix = "# Last update: "
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        var date: Date?
        var counts: [String: Int] = [:]
        let complete = parseIPFeedLines(text, separator: "\n") { line in
            if line.hasPrefix("#") {
                if line.hasPrefix(datePrefix) { date = formatter.date(from: String(line.dropFirst(datePrefix.count))) }
                return true
            }
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count == 2, let hits = Int(fields[1]), hits > 0 else { return false }
            let ip = String(fields[0])
            if IPv4Address(ip) != nil { counts[ip] = hits }
            else if IPv6Address(ip) == nil { return false }
            return true
        }
        guard complete, let date, !counts.isEmpty else { return nil }
        published = date
        self.counts = counts
    }
}

private struct DropIndex {
    private struct Record: Decodable {
        let cidr: String?
        let type: String?
        let records: Int?
        let timestamp: Double?
        let copyright: String?
    }
    let ranges: [IPPrefix]
    let published: Date
    let copyright: String?

    init?(data: Data) {
        let decoder = JSONDecoder()
        var ranges: [IPPrefix] = []
        var published: Date?
        var copyright: String?
        let complete = parseIPFeedLines(data, separator: 10) { line in
            guard published == nil, let row = try? decoder.decode(Record.self, from: line) else { return false }
            if let cidr = row.cidr, let range = IPPrefix(cidr), range.network.count == 4 {
                ranges.append(range)
            } else if row.type == "metadata", row.records == ranges.count, let stamp = row.timestamp {
                published = Date(timeIntervalSince1970: stamp)
                copyright = row.copyright
            } else { return false }
            return true
        }
        guard complete, let published, !ranges.isEmpty else { return nil }
        self.published = published
        self.copyright = copyright
        self.ranges = ranges
    }
}

private protocol CloudPrefixRow: Decodable {
    var cidr: String? { get }
}

// Positive matches only. An unpublished range says nothing about residential use.
actor CloudHostingRanges {
    private struct AWS: CloudPrefixRow {
        let ip_prefix: String
        let service: String
        var cidr: String? { service == "EC2" ? ip_prefix : nil }
    }
    private struct Google: CloudPrefixRow {
        let ipv4Prefix: String?
        let service: String
        var cidr: String? { service == "Google Cloud" ? ipv4Prefix : nil }
    }
    private struct Feed<Row: CloudPrefixRow>: Decodable {
        private enum Keys: CodingKey { case prefixes }
        var ranges: [IPPrefix] = []

        init(from decoder: Decoder) throws {
            let feed = try decoder.container(keyedBy: Keys.self)
            var rows = try feed.nestedUnkeyedContainer(forKey: .prefixes)
            while !rows.isAtEnd {
                try Task.checkCancellation()
                if let cidr = try rows.decode(Row.self).cidr, let prefix = IPPrefix(cidr) { ranges.append(prefix) }
            }
        }
    }
    private var cache: [String: (ranges: [IPPrefix], expires: Date, retryAt: Date)] = [:]
    private var inFlight: [String: Task<[IPPrefix], Never>] = [:]

    func retryFailures() {
        let now = Date()
        cache = cache.filter { !$0.value.ranges.isEmpty || $0.value.retryAt > now }
    }

    func ranges(_ provider: String, session: URLSession) async -> [IPPrefix] {
        guard !Task.isCancelled else { return [] }
        while let pending = inFlight[provider] {
            let ranges = await pending.value
            guard !Task.isCancelled else { return [] }
            // A cancelled owner's empty result cannot answer a new lookup.
            if !pending.isCancelled { return ranges }
        }
        if let entry = cache[provider], entry.expires > Date() { return entry.ranges }
        let task = Task<[IPPrefix], Never> {
            defer { inFlight[provider] = nil }
            let aws = provider == "Amazon EC2"
            let url = URL(string: aws ? "https://ip-ranges.amazonaws.com/ip-ranges.json"
                                      : "https://www.gstatic.com/ipranges/cloud.json")!
            let (data, retryAt) = await fetch(url, with: session, limit: aws ? 8_000_000 : 2_000_000)
            let ranges = data.flatMap { data in
                aws ? try? JSONDecoder().decode(Feed<AWS>.self, from: data).ranges
                    : try? JSONDecoder().decode(Feed<Google>.self, from: data).ranges
            } ?? []
            guard !Task.isCancelled else { return [] }
            let expires = Date().addingTimeInterval(ranges.isEmpty ? 300 : 86400)
            cache[provider] = (ranges, max(expires, retryAt), retryAt)
            return ranges
        }
        inFlight[provider] = task
        return await ownedLookupResult(task)
    }

    func match(_ address: Data, using session: URLSession) async -> String? {
        async let amazon = ranges("Amazon EC2", session: session)
        async let google = ranges("Google Cloud", session: session)
        let (aws, gcp) = await (amazon, google)
        if aws.contains(where: { $0.contains(address) }) { return "Amazon EC2" }
        if gcp.contains(where: { $0.contains(address) }) { return "Google Cloud" }
        return nil
    }
}

public actor IPQualityService {
    private static let reputationMaxAge: TimeInterval = 3 * 86400
    private let cloudRanges = CloudHostingRanges()
    private let reputationClock: @Sendable () -> Date
    private var reputation: ReputationIndex?
    private var reputationCheckAt = Date.distantPast
    private var reputationRetryAt: Date?
    private var reputationRefresh: Task<Void, Never>?
    private var drop: DropIndex?
    private var dropRefresh: Task<Void, Never>?
    private var dropRetryAt = Date.distantPast
    private var iscRetryAfter = Date.distantPast
    private var dropFetchedAt: Date?
    private var results: [String: (time: Date, quality: IPQuality)] = [:]
    public init() {
        reputationClock = { Date() }
    }

    init(reputationClock: @escaping @Sendable () -> Date) {
        self.reputationClock = reputationClock
    }

    // Called once per click, before checking any exits. Multiple exits share a
    // single retry of each failed feed and never bypass a server's Retry-After.
    public func prepareManualRefresh(for ips: Set<String>) async {
        guard !Task.isCancelled, !ips.isEmpty else { return }
        for ip in ips { results[ip] = nil }
        if let reputationRetryAt, reputationRetryAt <= reputationClock() { reputationCheckAt = .distantPast }
        await cloudRanges.retryFailures()
    }

    private func fresh(_ date: Date?, seconds: TimeInterval, now: Date = Date()) -> Bool {
        guard let date else { return false }
        return (-3600...seconds).contains(now.timeIntervalSince(date))
    }

    private func refreshReputation(using session: URLSession) async {
        while let pending = reputationRefresh {
            await pending.value
            // A new caller can arrive before the cancelled owner has drained.
            guard pending.isCancelled, !Task.isCancelled else { return }
        }
        guard reputationClock() >= reputationCheckAt, !Task.isCancelled else { return }
        let refresh = Task {
            defer { reputationRefresh = nil }
            let url = URL(string: "https://raw.githubusercontent.com/stamparm/ipsum/master/ipsum.txt")!
            let (data, retryAt) = await fetch(url, with: session, limit: 32_000_000, clock: reputationClock)
            let parsed: ReputationIndex?
            if let data {
                parsed = await ownedLookupResult(Task.detached(priority: .utility) { ReputationIndex(data: data) })
            } else {
                parsed = nil
            }
            guard !Task.isCancelled else { return }
            let now = reputationClock()
            guard let index = parsed,
                  fresh(index.published, seconds: Self.reputationMaxAge, now: now),
                  index.published >= (reputation?.published ?? .distantPast) else {
                reputationRetryAt = retryAt
                reputationCheckAt = max(now.addingTimeInterval(60), retryAt)
                return
            }
            reputation = index
            reputationRetryAt = nil
            reputationCheckAt = min(now.addingTimeInterval(86400),
                                    index.published.addingTimeInterval(Self.reputationMaxAge))
        }
        reputationRefresh = refresh
        await ownedLookupResult(refresh)
    }

    private func refreshDrop(using session: URLSession) async {
        while let pending = dropRefresh {
            await pending.value
            guard pending.isCancelled, !Task.isCancelled else { return }
        }
        let now = reputationClock()
        guard !Task.isCancelled, now >= dropRetryAt, !fresh(dropFetchedAt, seconds: 86400, now: now)
            || !fresh(drop?.published, seconds: Self.reputationMaxAge, now: now) else { return }
        let task = Task {
            defer { dropRefresh = nil }
            let url = URL(string: "https://www.spamhaus.org/drop/drop_v4.json")!
            let (data, retryAt) = await fetch(url, with: session, limit: 4_000_000, clock: reputationClock)
            guard !Task.isCancelled else { return }
            dropRetryAt = retryAt
            guard let data else { return }
            let index = await ownedLookupResult(Task.detached(priority: .utility) { DropIndex(data: data) })
            if !Task.isCancelled, let index, fresh(index.published, seconds: Self.reputationMaxAge, now: reputationClock()) {
                drop = index
                dropFetchedAt = reputationClock()
            }
        }
        dropRefresh = task
        await ownedLookupResult(task)
    }

    private func risk(_ ip: String, session: URLSession) async -> IPRisk {
        // Download the public lists as a whole. The feed maintainers never receive the lookup address.
        async let observed = iscReport(ip, session: session)
        await refreshReputation(using: session)
        guard !Task.isCancelled else { return IPRisk(listings: nil, dropped: nil) }
        await refreshDrop(using: session)
        let report = await observed
        let checkedAt = reputationClock()
        let counts = fresh(reputation?.published, seconds: Self.reputationMaxAge, now: checkedAt) ? reputation?.counts : nil
        let index = drop
        let dropped = fresh(index?.published, seconds: Self.reputationMaxAge, now: checkedAt) ? bytes(ip).flatMap { address in
            index?.ranges.contains { $0.contains(address) }
        } : nil
        return IPRisk(listings: counts.map { $0[ip, default: 0] }, dropped: dropped,
                      recentISCReport: report?.recent, lastReported: report?.date,
                      ipsumPublished: counts == nil ? nil : reputation?.published,
                      dropPublished: dropped == nil ? nil : index?.published,
                      dropCopyright: dropped == nil ? nil : index?.copyright)
    }

    private func iscReport(_ ip: String, session: URLSession) async -> (recent: Bool, date: String?)? {
        guard Date() >= iscRetryAfter, !Task.isCancelled else { return nil }
        var request = URLRequest(url: URL(string: "https://isc.sans.edu/api/ip/" + ip + "?json")!)
        request.setValue("Concertino (https://github.com/YuzYoi/Concertino)", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await session.data(for: request), let http = response as? HTTPURLResponse else { return nil }
        if http.statusCode != 200 {
            iscRetryAfter = max(iscRetryAfter, retryAfter(http, now: Date()))
            return nil
        }
        guard data.count <= 200_000 else { return nil }
        return Self.parseISC(data, ip: ip, now: Date())
    }

    static func parseISC(_ data: Data, ip: String, now: Date) -> (recent: Bool, date: String?)? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let row = json["ip"] as? [String: Any], row["number"] as? String == ip,
              let count = row["count"], let last = row["maxdate"] else { return nil }
        let parsedCount: Int?
        if count is NSNull {
            parsedCount = nil
        } else if let number = count as? NSNumber {
            guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            parsedCount = number.intValue
        } else if let text = count as? String {
            parsedCount = Int(text)
        } else {
            return nil
        }
        if last is NSNull, parsedCount == nil || parsedCount == 0 { return (false, nil) }
        guard let n = parsedCount, n > 0, let date = last as? String else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        guard let day = formatter.date(from: date), formatter.string(from: day) == date,
              let today = formatter.date(from: formatter.string(from: now)), day <= today else { return nil }
        return (today.timeIntervalSince(day) < 30 * 86400, date)
    }

    static func registeredType(_ description: String) -> IPNetworkType? {
        let tokens = description.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        let words = Set(tokens)
        guard words.isDisjoint(with: ["no", "not", "non", "except", "excluding", "without"]) else { return nil }
        let hosting = !words.isDisjoint(with: ["idc", "hosting", "colocation", "datacenter", "datacentre", "vps"])
            || zip(tokens, tokens.dropFirst()).contains { $0 == "data" && ($1 == "center" || $1 == "centre") }
        let access = !words.isDisjoint(with: ["ftth", "residential", "broadband", "cellular", "lte", "5g"])
        guard hosting != access else { return nil }
        return hosting ? .idc : .isp
    }

    public static func savedVPS(ip: String, servers: [VPSEndpoint]) -> VPSEndpoint? {
        guard let address = IPv4Address(ip) else { return nil }
        return servers.first { IPv4Address($0.host) == address }
    }

    private static func ripe(_ endpoint: String, _ ip: String) -> URL {
        var url = URLComponents(string: "https://stat.ripe.net/data/" + endpoint + "/data.json")!
        url.queryItems = [URLQueryItem(name: "resource", value: ip)]
        return url.url!
    }

    private static func route(ip: String, address: Data, session: URLSession) async -> IPRoute? {
        struct Announcement: Decodable { let prefix: String; let asns: [String] }
        struct Validation: Decodable { let prefix, resource, status: String }
        guard let info = await json(RIPE<Announcement>.self, ripe("network-info", ip), session)?.data,
              let prefix = IPPrefix(info.prefix), prefix.contains(address) else { return nil }
        let origins = info.asns.compactMap(UInt32.init)
        guard origins.count == info.asns.count, !origins.isEmpty, !origins.contains(0) else { return nil }
        let asns = Set(origins).sorted()
        var route = IPRoute(prefix: info.prefix, origins: asns)
        for asn in asns {
            guard !Task.isCancelled else { break }
            var url = URLComponents(url: ripe("rpki-validation", String(asn)), resolvingAgainstBaseURL: false)!
            url.queryItems?.append(URLQueryItem(name: "prefix", value: info.prefix))
            if let row = await json(RIPE<Validation>.self, url.url!, session)?.data,
               row.resource == String(asn), row.prefix == info.prefix {
                route.authorizations[asn] = IPRoute.Authorization(rawValue: row.status)
            }
        }
        return route
    }

    private static func registeredNetwork(ip: String, address: Data, session: URLSession) async -> Registration? {
        struct DNS: Decodable {
            struct Answer: Decodable { let type: Int; let data: String }
            let Answer: [Answer]?
        }
        let name = address.reversed().map(String.init).joined(separator: ".") + ".origin.asn.cymru.com"
        let dnsURL = URL(string: "https://dns.google/resolve?type=TXT&name=" + name)!
        let answers = await json(DNS.self, dnsURL, session)?.Answer ?? []
        let endpoints = ["apnic": "https://rdap.apnic.net/ip/", "arin": "https://rdap.arin.net/registry/ip/",
                         "ripencc": "https://rdap.db.ripe.net/ip/", "lacnic": "https://rdap.lacnic.net/rdap/ip/",
                         "afrinic": "https://rdap.afrinic.net/rdap/ip/"]
        var registry: String?
        var longest = -1
        for answer in answers where answer.type == 16 {
            let parts = answer.data.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                .components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count >= 4, let prefix = IPPrefix(parts[1]), prefix.contains(address),
                  prefix.length > longest, let endpoint = endpoints[parts[3].lowercased()] else { continue }
            registry = endpoint
            longest = prefix.length
        }
        if let registry, let record = await json(Registration.self, URL(string: registry + ip)!, session) {
            return record
        }
        return await json(Registration.self, URL(string: "https://rdap.org/ip/" + ip)!, session)
    }

    private struct IPinfo: Decodable {
        let ip: String
        let country: String?
        let city: String?
        let anycast: Bool?
    }

    private static func maxMindCountry(ip: String, session: URLSession) async -> String? {
        let geo = await json(RIPE<Location>.self, ripe("maxmind-geo-lite", ip), session)
        let matches = geo?.data.located_resources.filter { $0.resource == ip + "/32" && $0.unknown_percentage == 0 } ?? []
        guard matches.count == 1, matches[0].locations.count == 1,
              let place = matches[0].locations.first, place.covered_percentage == 100 else { return nil }
        return country(place.country)
    }

    private static func allocation(ip: String, address: Data, session: URLSession) async -> (code: String, prefix: String)? {
        struct Allocations: Decodable {
            struct Record: Decodable { let resource, status, last_time: String; let country: String? }
            let latest: String
            let rirs: [Record]
        }
        var url = URLComponents(url: ripe("rir", ip), resolvingAgainstBaseURL: false)!
        url.queryItems?.append(URLQueryItem(name: "lod", value: "2"))
        guard let data = await json(RIPE<Allocations>.self, url.url!, session)?.data else { return nil }
        let formatter = ISO8601DateFormatter()
        let timestamp = data.latest.hasSuffix("Z") ? data.latest : data.latest + "Z"
        guard let latest = formatter.date(from: timestamp),
              (-86400...7 * 86400).contains(Date().timeIntervalSince(latest)) else { return nil }
        let candidates = data.rirs.compactMap { row -> (length: Int, code: String, prefix: String)? in
            guard row.last_time == data.latest, ["allocated", "assigned"].contains(row.status.lowercased()),
                  let prefix = IPPrefix(row.resource), prefix.contains(address), let code = country(row.country) else { return nil }
            return (prefix.length, code, row.resource)
        }
        guard let longest = candidates.map(\.length).max() else { return nil }
        let countries = Set(candidates.filter { $0.length == longest }.map(\.code))
        guard countries.count == 1, let entry = candidates.first(where: { $0.length == longest }) else { return nil }
        return (entry.code, entry.prefix)
    }

    public func lookup(ip: String, using session: URLSession) async -> IPQuality {
        let empty = IPQuality(risk: IPRisk(listings: nil, dropped: nil))
        guard let address = IPv4Address(ip)?.rawValue, !Task.isCancelled else { return empty }
        let now = reputationClock()
        if let item = results[ip], fresh(item.time, seconds: 6 * 3600),
           fresh(item.quality.risk.ipsumPublished, seconds: Self.reputationMaxAge, now: now),
           fresh(item.quality.risk.dropPublished, seconds: Self.reputationMaxAge, now: now) {
            return item.quality
        }
        async let ipinfo = json(IPinfo.self, URL(string: "https://ipinfo.io/" + ip + "/json")!, session)
        async let maxmind = Self.maxMindCountry(ip: ip, session: session)
        async let allocation = Self.allocation(ip: ip, address: address, session: session)
        async let route = Self.route(ip: ip, address: address, session: session)
        async let record = Self.registeredNetwork(ip: ip, address: address, session: session)
        var quality = empty
        if let info = await ipinfo, bytes(info.ip) == address {
            quality.anycast = info.anycast == true
            if !quality.anycast {
                quality.ipinfoCountry = country(info.country)
                quality.englishCity = info.city
            }
        }
        quality.route = await route
        quality.maxmindCountry = await maxmind
        if let allocation = await allocation {
            quality.allocated = allocation.code
            quality.allocationPrefix = allocation.prefix
        }
        var description = ""
        if let reg = await record, reg.objectClassName == "ip network",
           let lo = bytes(reg.startAddress), let hi = bytes(reg.endAddress),
           address.count == lo.count, address.count == hi.count,
           !address.lexicographicallyPrecedes(lo), !hi.lexicographicallyPrecedes(address) {
            quality.registered = country(reg.country)
            quality.registeredRange = reg.startAddress + " – " + reg.endAddress
            let remarks = reg.remarks?.filter { $0.title?.lowercased() == "description" }.flatMap { $0.description ?? [] } ?? []
            description = ([reg.name ?? ""] + remarks).joined(separator: " ")
        }
        // Let the short address lookups finish before transferring the larger public feeds.
        guard !Task.isCancelled else { return empty }
        async let cloud = cloudRanges.match(address, using: session)
        async let risk = self.risk(ip, session: session)
        if let provider = await cloud {
            quality.networkType = .idc
            quality.typeSource = provider
        } else if let type = Self.registeredType(description) {
            quality.networkType = type
            quality.typeSource = "RDAP · " + description
        }
        quality.risk = await risk
        if !Task.isCancelled, quality.allocated != nil, quality.registered != nil,
           (quality.ipinfoCountry != nil || quality.anycast), quality.maxmindCountry != nil,
           let route = quality.route, route.origins.count == route.authorizations.count, quality.risk.dropped != nil,
           fresh(dropFetchedAt, seconds: 86400, now: reputationClock()), quality.risk.listings != nil, quality.risk.recentISCReport != nil {
            results = results.filter { fresh($0.value.time, seconds: 6 * 3600) }
            results[ip] = (Date(), quality)
        }
        return quality
    }
}
