import Foundation
import Network

// A relative count of corroborating lists, never a probability of fraud.
public struct IPRisk: Sendable {
    public let listings: Int?
    public let dropped: Bool?

    public var score: Int? {
        if dropped == true { return 100 }
        guard let listings, dropped != nil || listings > 0 else { return nil }
        return Int((Double(min(listings, 8)) * 100 / 8).rounded())
    }
}

public struct IPQuality: Sendable {
    public var networkType: String?
    public var typeSource: String?
    public var registered: String?
    public var located: String?
    public var locationSource: String?
    public var risk: IPRisk

    public var likelyNative: Bool? {
        guard let registered, let located else { return nil }
        return registered == located
    }
}

private func fetch(_ url: URL, with session: URLSession, limit: Int) async -> Data? {
    guard !Task.isCancelled, let (data, response) = try? await session.data(from: url),
          let http = response as? HTTPURLResponse, http.statusCode == 200,
          !data.isEmpty, data.count <= limit else { return nil }
    return data
}

private func json<T: Decodable>(_ type: T.Type, _ url: URL, _ session: URLSession) async -> T? {
    guard let data = await fetch(url, with: session, limit: 2_000_000) else { return nil }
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
        let locations: [Place]
    }
    let located_resources: [Match]
}
private struct Origin: Decodable { let asns: [String] }
private struct Registration: Decodable {
    struct Remark: Decodable { let title: String?; let description: [String]? }
    let objectClassName: String
    let startAddress: String
    let endAddress: String
    let country: String?
    let name: String?
    let remarks: [Remark]?
}

private struct PeeringNetwork: Decodable {
    let asn: UInt32
    let info_type: String?
    let info_types: [String]?
}
private struct PeeringResponse: Decodable { let data: [PeeringNetwork] }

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

struct ReputationIndex {
    let counts: [String: Int]
    let published: Date

    init?(data: Data) {
        guard let text = String(data: data, encoding: .utf8), text.hasPrefix("# IPsum"),
              text.hasSuffix("\n") else { return nil }
        let datePrefix = "# Last update: "
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        var date: Date?
        var counts: [String: Int] = [:]
        for line in text.split(separator: "\n") {
            if line.hasPrefix("#") {
                if line.hasPrefix(datePrefix) { date = formatter.date(from: String(line.dropFirst(datePrefix.count))) }
                continue
            }
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count == 2, let hits = Int(fields[1]), hits > 0 else { return nil }
            let ip = String(fields[0])
            if IPv4Address(ip) != nil { counts[ip] = hits }
            else if IPv6Address(ip) == nil { return nil }
        }
        guard let date, !counts.isEmpty else { return nil }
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
    }
    let ranges: [IPPrefix]
    let published: Date

    init?(data: Data, family: IPFamily) {
        let decoder = JSONDecoder()
        var ranges: [IPPrefix] = []
        var published: Date?
        for line in data.split(separator: 10) {
            guard let row = try? decoder.decode(Record.self, from: line) else { return nil }
            if let cidr = row.cidr, let range = IPPrefix(cidr), range.network.count == (family == .v4 ? 4 : 16) {
                ranges.append(range)
            } else if row.type == "metadata", row.records == ranges.count, let stamp = row.timestamp {
                published = Date(timeIntervalSince1970: stamp)
            } else { return nil }
        }
        guard let published, !ranges.isEmpty else { return nil }
        self.published = published
        self.ranges = ranges
    }
}

public actor IPQualityService {
    private var reputation: ReputationIndex?
    private var drops: [IPFamily: DropIndex] = [:]
    private var fetched: [String: Date] = [:]
    private var results: [String: (time: Date, quality: IPQuality)] = [:]
    public init() {}

    private func fresh(_ date: Date?, seconds: TimeInterval) -> Bool {
        guard let date else { return false }
        return (-3600...seconds).contains(Date().timeIntervalSince(date))
    }

    private func risk(_ ip: String, family: IPFamily, session: URLSession) async -> IPRisk {
        // Download the public lists as a whole. The feed maintainers never receive the lookup address.
        if family == .v4, !fresh(fetched["IPsum"], seconds: 86400) {
            let url = URL(string: "https://raw.githubusercontent.com/stamparm/ipsum/master/ipsum.txt")!
            if let data = await fetch(url, with: session, limit: 32_000_000), let index = ReputationIndex(data: data) {
                reputation = index
                fetched["IPsum"] = Date()
            }
        }
        if !fresh(fetched[family.rawValue], seconds: 86400) {
            let filename = family == .v4 ? "drop_v4.json" : "drop_v6.json"
            let url = URL(string: "https://www.spamhaus.org/drop/" + filename)!
            if let data = await fetch(url, with: session, limit: 4_000_000), let index = DropIndex(data: data, family: family) {
                drops[family] = index
                fetched[family.rawValue] = Date()
            }
        }
        let counts = family == .v4 && fresh(reputation?.published, seconds: 3 * 86400) ? reputation?.counts : nil
        let index = drops[family]
        let dropped = fresh(index?.published, seconds: 3 * 86400) ? bytes(ip).flatMap { address in
            index?.ranges.contains { $0.contains(address) }
        } : nil
        return IPRisk(listings: counts.map { $0[ip, default: 0] }, dropped: dropped)
    }

    static func networkType(description: String, roles: [String]) -> (String, String)? {
        let words = Set(description.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
        // Prefer explicit use of this allocation to the role of its entire AS.
        if !words.isDisjoint(with: ["hosting", "colocation", "datacenter", "datacentre", "vps"])
            || description.lowercased().contains("data center") { return ("Hosting", "RDAP") }
        if !words.isDisjoint(with: ["ftth", "residential", "broadband"]) { return ("Broadband", "RDAP") }
        if !words.isDisjoint(with: ["cellular", "lte", "5g"]) { return ("Mobile", "RDAP") }
        let mapping = ["Cable/DSL/ISP": "Access ISP", "NSP": "Transit", "Content": "Content network",
                       "Educational/Research": "Education", "Enterprise": "Enterprise", "Non-Profit": "Nonprofit",
                       "Network Services": "Network services", "Government": "Government", "Route Server": "Route server"]
        let types = Set(roles.compactMap { mapping[$0] })
        guard let first = types.first else { return nil }
        return (types.count == 1 ? first : "Mixed network", "PeeringDB · " + roles.joined(separator: ", "))
    }

    private static func ripe(_ endpoint: String, _ ip: String) -> URL {
        var url = URLComponents(string: "https://stat.ripe.net/data/" + endpoint + "/data.json")!
        url.queryItems = [URLQueryItem(name: "resource", value: ip)]
        return url.url!
    }

    private static func registeredNetwork(ip: String, address: Data, session: URLSession) async -> Registration? {
        struct DNS: Decodable {
            struct Answer: Decodable { let type: Int; let data: String }
            let Answer: [Answer]?
        }
        let name: String
        if address.count == 4 {
            name = address.reversed().map(String.init).joined(separator: ".") + ".origin.asn.cymru.com"
        } else {
            let hex = address.map { String(format: "%02x", $0) }.joined()
            name = hex.reversed().map(String.init).joined(separator: ".") + ".origin6.asn.cymru.com"
        }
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

    private static func location(ip: String, session: URLSession) async -> (String?, String?) {
        struct IPinfo: Decodable { let ip: String; let country: String? }
        let info = await json(IPinfo.self, URL(string: "https://ipinfo.io/" + ip + "/json")!, session)
        if let info, bytes(info.ip) == bytes(ip), let code = country(info.country) { return (code, "IPinfo") }
        let geo = await json(RIPE<Location>.self, ripe("maxmind-geo-lite", ip), session)
        let locations = geo?.data.located_resources.flatMap(\.locations) ?? []
        if locations.count == 1, locations[0].covered_percentage == 100, let code = country(locations[0].country) {
            return (code, "MaxMind GeoLite")
        }
        return (nil, nil)
    }

    private static func roles(ip: String, asn: String?, session: URLSession) async -> [String] {
        var number = asn.flatMap { UInt32($0.hasPrefix("AS") ? String($0.dropFirst(2)) : $0) }
        if number == nil {
            let origin = await json(RIPE<Origin>.self, ripe("network-info", ip), session)
            if let asns = origin?.data.asns, asns.count == 1 { number = UInt32(asns[0]) }
        }
        guard let number else { return [] }
        let url = URL(string: "https://www.peeringdb.com/api/net?asn=\(number)&depth=0")!
        let result = await json(PeeringResponse.self, url, session)
        guard let item = result?.data.first(where: { $0.asn == number }) else { return [] }
        if let roles = item.info_types, !roles.isEmpty { return roles }
        return item.info_type.map { [$0] } ?? []
    }

    public func lookup(ip: String, asn: String?, family: IPFamily, using session: URLSession) async -> IPQuality {
        let empty = IPQuality(risk: IPRisk(listings: nil, dropped: nil))
        guard family.accepts(ip), let address = bytes(ip), !Task.isCancelled else { return empty }
        if let item = results[ip], fresh(item.time, seconds: 6 * 3600) { return item.quality }
        async let geo = Self.location(ip: ip, session: session)
        async let record = Self.registeredNetwork(ip: ip, address: address, session: session)
        async let networks = Self.roles(ip: ip, asn: asn, session: session)
        async let risk = self.risk(ip, family: family, session: session)
        var quality = await IPQuality(risk: risk)
        (quality.located, quality.locationSource) = await geo
        var description = ""
        if let reg = await record, reg.objectClassName == "ip network",
           let lo = bytes(reg.startAddress), let hi = bytes(reg.endAddress),
           address.count == lo.count, address.count == hi.count,
           !address.lexicographicallyPrecedes(lo), !hi.lexicographicallyPrecedes(address) {
            quality.registered = country(reg.country)
            let remarks = reg.remarks?.filter { $0.title?.lowercased() == "description" }.flatMap { $0.description ?? [] } ?? []
            description = ([reg.name ?? ""] + remarks).joined(separator: " ")
        }
        (quality.networkType, quality.typeSource) = await Self.networkType(description: description, roles: networks) ?? (nil, nil)
        if !Task.isCancelled, quality.networkType != nil, quality.likelyNative != nil,
           quality.risk.dropped != nil, family == .v6 || quality.risk.listings != nil {
            results = results.filter { fresh($0.value.time, seconds: 6 * 3600) }
            results[ip] = (Date(), quality)
        }
        return quality
    }
}
