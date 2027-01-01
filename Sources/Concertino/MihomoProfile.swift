import Foundation
import ConcertinoCore

enum ProxyMode: String, Codable, CaseIterable {
    case rule, global, direct
    var title: String {
        switch self { case .rule: "Rule"; case .global: "Global"; case .direct: "Direct" }
    }
}

enum ProxyFailure: Error, Equatable {
    case coreInUse
    case damaged, invalid, unsupported, source, download, binary, port, test, start, changed, save, authorization
    case coreRequired, tunnelSetup, tunnelApproval, tunnelService
    case otherTunnel, tunnel, restore, missingProfile, duplicate, updateRolledBack, connectivity

    var message: String {
        switch self {
        case .damaged: "Cannot read the saved profiles. The original file is unchanged."
        case .invalid: "Check the profile, group names and rules."
        case .unsupported: "Use a Clash YAML file with inline nodes and rules. External providers are unsupported."
        case .source: "Enter a valid HTTPS subscription address."
        case .download: "Could not update the subscription. The saved copy is unchanged."
        case .coreInUse: "Mihomo is still in use. Your connections are unchanged. Try again when the proxy is idle."
        case .updateRolledBack: "The new core failed verification. The previous core is running."
        case .connectivity: "The new core could not reach the test sites. Your running core is unchanged."
        case .coreRequired: "The proxy needs a verified copy of Mihomo."
        case .binary: "Could not install or verify Mihomo. Check your connection and try again."
        case .port: "This port is in use. Choose another port."
        case .test: "Mihomo rejected this configuration. Check rules and node names."
        case .start: "Mihomo did not start. Check the port and configuration."
        case .changed: "The current selection changed. Refresh and try again."
        case .save: "Could not save network preferences."
        case .authorization: "macOS did not apply the proxy settings. Check permissions."
        case .tunnelSetup: "TUN service setup was cancelled or failed. Check administrator access and try again."
        case .tunnelApproval: "Allow the TUN service in Login Items & Extensions."
        case .tunnelService: "Concertino couldn’t connect to the TUN service."
        case .otherTunnel: "Turn off the other TUN connection first."
        case .tunnel: "TUN did not start or lost its network interface. Check authorization and reconnect."
        case .restore: "Could not restore proxy settings. Keep Concertino open and retry."
        case .duplicate: "Choose a unique profile name and subscription."
        case .missingProfile: "Choose a profile first."
        }
    }
}

struct ProxyQuota: Codable, Equatable, Sendable {
    var upload: Int64?
    var download: Int64?
    var total: Int64?
    var expire: Int64?

    var usedBytes: Int64? {
        guard let upload, let download, upload >= 0, download >= 0 else { return nil }
        let (value, overflow) = upload.addingReportingOverflow(download)
        return overflow ? nil : value
    }

    var remainingBytes: Int64? {
        guard let total, total > 0, let usedBytes else { return nil }
        return max(0, total - usedBytes)
    }

    var fractionLeft: Double? {
        guard let total, let remainingBytes else { return nil }
        return Double(remainingBytes) / Double(total)
    }

    var expiration: Date? {
        guard let expire, (1...253_402_300_799).contains(expire) else { return nil }
        return Date(timeIntervalSince1970: Double(expire))
    }

    var reported: Bool {
        (total ?? 0) > 0 || usedBytes != nil || expiration != nil
    }

    // A provider can return only a renewal date or plan size on a later
    // request. Never discard a measured balance or combine different reports.
    func canReplace(_ previous: Self?) -> Bool {
        reported && (previous?.usedBytes == nil || usedBytes != nil)
            && (previous?.remainingBytes == nil || remainingBytes != nil)
    }

    init(header: String) {
        for part in header.split(separator: ";") {
            let field = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard field.count == 2, let n = Int64(field[1]), n >= 0 else { continue }
            switch field[0].lowercased() {
            case "upload": upload = n
            case "download": download = n
            case "total": total = n
            case "expire": expire = n
            default: break
            }
        }
    }
}

struct ProxyGroup: Codable, Equatable, Identifiable, Sendable {
    let name: String
    let type: String
    let proxies: [String]
    var hidden: Bool?
    var id: String { name }
}

struct ProxyProfile: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    var name: String
    var subscription: URL?
    var interval: Int?
    var updated: Date
    var quota: ProxyQuota?
    var quotaUpdated: Date?
    // Usage checks are independent of the profile's scheduled update.
    var usageRefreshedAt: Date?
    var mode: ProxyMode
    var selected: [String: String]
    var keepRules: Bool
    var overrides: [String] = []
    private(set) var rules: [String]
    // Optional for existing profiles. Keep the original subscription intact.
    private(set) var personalRules: [String]?
    private(set) var removedRules: [RemovedRule]?
    struct RemovedRule: Codable, Equatable, Sendable, Hashable {
        let text: String
        let occurrence: Int
        var sourceIndex: Int?
    }
    private(set) var groups: [ProxyGroup]
    private(set) var nodes: [String]
    private var extraGroups: Set<String>
    // Protocol-specific credentials never enter UserDefaults, the journal or the UI.
    private var payload: Data
    var ruleCount: Int { ruleList.count }
    var ruleList: ProxyRuleList { ProxyRuleList(self) }
    var effectiveRules: [String] {
        if removedRules == nil && personalRules == nil { return overrides + rules }
        let list = ruleList
        return (0..<list.count).map { list[$0] }
    }

    enum RuleEdit: Sendable {
        case add(String, priority: Bool)
        case remove(Int)
        case restore(RemovedRule)
        case priority([String])
    }

    mutating func editRules(_ edit: RuleEdit) throws {
        switch edit {
        case .add(let rule, let priority):
            guard !rule.isEmpty, rule.utf8.count <= 4096, !rule.contains(where: \.isNewline),
                  rule.contains(","), ruleCount < 100_000 else { throw ProxyFailure.invalid }
            if priority { overrides.insert(rule, at: 0) }
            else { personalRules = [rule] + (personalRules ?? []) }
        case .priority(let lines):
            guard ruleCount - overrides.count + lines.count > 0,
                  lines.count <= 100_000, lines.allSatisfy({ !$0.isEmpty && !$0.contains(where: \.isNewline) })
            else { throw ProxyFailure.invalid }
            overrides = lines
        case .remove(let index):
            let list = ruleList
            guard (0..<list.count).contains(index), list.count > 1 else { throw ProxyFailure.invalid }
            if index < overrides.count {
                overrides.remove(at: index)
            } else if index < list.localCount {
                personalRules?.remove(at: index - overrides.count)
                if personalRules?.isEmpty == true { personalRules = nil }
            } else {
                let position = list.sourceIndex(index)
                let text = rules[position]
                let number = rules.prefix(position).lazy.filter { $0 == text }.count
                let removed = RemovedRule(text: text, occurrence: number, sourceIndex: position)
                removedRules = (removedRules ?? []) + [removed]
            }
        case .restore(let rule):
            guard removedRules?.contains(rule) == true else { throw ProxyFailure.changed }
            removedRules?.removeAll { $0 == rule }
            if removedRules?.isEmpty == true { removedRules = nil }
        }
    }

    private mutating func matchRemovedRules() {
        guard var removed = removedRules else { return }
        var indices: [String: [Int: Int]] = [:]
        for i in removed.indices {
            removed[i].sourceIndex = nil
            indices[removed[i].text, default: [:]][removed[i].occurrence] = i
        }
        var counts: [String: Int] = [:]
        for (index, text) in rules.enumerated() {
            guard let offsets = indices[text] else { continue }
            if let i = offsets[counts[text, default: 0]] { removed[i].sourceIndex = index }
            counts[text, default: 0] += 1
        }
        removedRules = removed
    }
    var manual: [ProxyGroup] { groups.filter { $0.type == "select" && $0.hidden != true } }

    /// Older libraries kept the full group configuration in the payload
    /// but omitted visibility from their derived list. Rebuild it in memory.
    mutating func restoreGroupVisibility() throws {
        if groups.contains(where: { $0.hidden == nil }) {
            groups = try Self.decodeGroups(body())
        }
    }

    static func subscriptionURL(_ text: String) throws -> URL {
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.contains(where: \.isWhitespace), let url = URL(string: raw),
              url.scheme?.lowercased() == "https", url.host?.isEmpty == false,
              url.user == nil, url.password == nil, url.fragment == nil else { throw ProxyFailure.source }
        return url
    }

    private struct Metadata: Decodable {
        struct Selection: Decodable { let name, now: String }
        let name, url: String?
        let updated: Double?
        let selected: [Selection]?
        let extra: ProxyQuota?
        let interval: Int?
        let baseGroups: [String]?
    }

    private static func label(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 600 && !value.contains("://") &&
            value.rangeOfCharacter(from: .controlCharacters) == nil
    }

    private static func filter(_ raw: [String: Any]) throws -> [String: Any] {
        for key in ["proxy-providers", "rule-providers", "sub-rules"] {
            if let item = raw[key], (item as? NSDictionary)?.count != 0 { throw ProxyFailure.unsupported }
        }
        // Never adopt subscription-supplied listeners, UI paths, controllers, TUN
        // settings, scripts, files, geodata download locations or LAN access.
        guard let proxies = raw["proxies"] as? [[String: Any]], !proxies.isEmpty,
              proxies.count <= 4096 else { throw ProxyFailure.unsupported }
        var body: [String: Any] = ["proxies": proxies]
        for key in ["proxy-groups", "ipv6", "hosts", "geodata-mode", "unified-delay", "tcp-concurrent",
                    "sniffer", "find-process-mode", "global-client-fingerprint"] {
            body[key] = raw[key]
        }
        if var dns = raw["dns"] as? [String: Any] {
            dns.removeValue(forKey: "listen")
            body["dns"] = dns
        }
        return body
    }

    init(imported data: Data, name: String? = nil, url: URL? = nil, now: Date = Date()) throws {
        guard let response = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = response["profile"] as? [String: Any] else { throw ProxyFailure.invalid }
        let metadata = try response["metadata"].map {
            try JSONDecoder().decode(Metadata.self, from: JSONSerialization.data(withJSONObject: $0))
        }
        id = UUID()
        self.name = (name ?? metadata?.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.label(self.name), self.name.count <= 100 else { throw ProxyFailure.invalid }
        subscription = try (url?.absoluteString ?? metadata?.url).map(Self.subscriptionURL)
        updated = metadata?.updated.map(Date.init(timeIntervalSince1970:)) ?? now
        quota = metadata?.extra
        interval = metadata?.interval.flatMap { (15...43200).contains($0) ? $0 : nil }
        if let supplied = raw["mode"], !(supplied is NSNull) {
            guard let name = supplied as? String,
                  let parsed = ProxyMode(rawValue: name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
            else { throw ProxyFailure.invalid }
            mode = parsed
        } else {
            mode = .rule
        }
        selected = [:]
        for entry in metadata?.selected ?? [] { selected[entry.name] = entry.now }
        keepRules = metadata != nil
        var body = try Self.filter(raw)
        let proxies = body["proxies"] as? [[String: Any]] ?? []
        nodes = proxies.compactMap { $0["name"] as? String }
        guard !nodes.isEmpty, nodes.count == proxies.count, nodes.allSatisfy(Self.label),
              Set(nodes).count == nodes.count else { throw ProxyFailure.invalid }
        if body["proxy-groups"] == nil {
            body["proxy-groups"] = [["name": "PROXY", "type": "select", "proxies": nodes]]
        }
        groups = try Self.decodeGroups(body)
        extraGroups = Set(groups.map(\.name)).subtracting(metadata?.baseGroups ?? groups.map(\.name))
        guard raw["rules"] == nil || raw["rules"] is [String] else { throw ProxyFailure.invalid }
        rules = raw["rules"] as? [String] ?? []
        if rules.isEmpty, let first = groups.first { rules = ["MATCH," + first.name] }
        guard !rules.isEmpty, rules.count <= 100_000 else { throw ProxyFailure.invalid }
        payload = try JSONSerialization.data(withJSONObject: body, options: .sortedKeys)
        trimSelection()
    }

    private static func decodeGroups(_ body: [String: Any]) throws -> [ProxyGroup] {
        guard let raw = body["proxy-groups"] as? [[String: Any]], raw.count <= 256,
              !raw.contains(where: { $0["use"] != nil }) else { throw ProxyFailure.unsupported }
        var groups = try JSONDecoder().decode([ProxyGroup].self, from: JSONSerialization.data(withJSONObject: raw))
        guard Set(groups.map(\.name)).count == groups.count,
              groups.allSatisfy({ label($0.name) && !$0.proxies.isEmpty && !$0.name.contains("/") &&
                  !$0.name.contains("\\") && $0.name != "." && $0.name != ".." }) else { throw ProxyFailure.invalid }
        for index in groups.indices where groups[index].hidden == nil { groups[index].hidden = false }
        return groups
    }

    private mutating func trimSelection() {
        let global = Set(nodes + groups.map(\.name) + ["DIRECT", "REJECT"])
        // Hidden selectors can still route traffic. Preserve their configured
        // choices even though they are not offered in the UI or controller.
        let choices = groups.filter { $0.type == "select" }
        selected = selected.filter { key, value in
            key == "GLOBAL" ? global.contains(value) : choices.contains { $0.name == key && $0.proxies.contains(value) }
        }
    }

    func sameNodes(as other: Self) -> Bool {
        id == other.id && nodes == other.nodes && subscription == other.subscription && payload == other.payload
    }

    // A refresh can keep the UUID and every display name but change where a
    // node connects. Usage-only updates don't invalidate an open picker.
    func sameSelection(as other: Self) -> Bool {
        name == other.name && mode == other.mode && selected == other.selected && sameNodes(as: other)
    }

    func sameRouting(as other: Self) -> Bool {
        id == other.id && mode == other.mode && selected == other.selected &&
            overrides == other.overrides && personalRules == other.personalRules &&
            removedRules == other.removedRules && rules == other.rules && payload == other.payload
    }

    private func body() throws -> [String: Any] {
        guard let object = try JSONSerialization.jsonObject(with: payload) as? [String: Any] else { throw ProxyFailure.invalid }
        return try Self.filter(object)
    }

    /// Keep local rule edits and merged policy groups across node refreshes.
    /// Missing targets fail Mihomo preflight instead of dropping a routing policy.
    mutating func refresh(from fresh: Self) throws {
        var incoming = try fresh.body()
        let current = try body()
        if keepRules {
            let extra = (current["proxy-groups"] as? [[String: Any]] ?? []).filter {
                extraGroups.contains($0["name"] as? String ?? "")
            }
            let base = (incoming["proxy-groups"] as? [[String: Any]] ?? []).filter {
                !extraGroups.contains($0["name"] as? String ?? "")
            }
            incoming["proxy-groups"] = extra + base
            for key in ["dns", "hosts", "ipv6", "unified-delay", "tcp-concurrent", "geodata-mode"] {
                incoming[key] = current[key]
            }
        } else {
            rules = fresh.rules
            matchRemovedRules()
            guard ruleCount > 0 else { throw ProxyFailure.invalid }
            extraGroups = []
        }
        groups = try Self.decodeGroups(incoming)
        nodes = fresh.nodes
        if let freshQuota = fresh.quota, freshQuota.canReplace(quota) {
            quota = freshQuota
            quotaUpdated = nil
            usageRefreshedAt = nil
        } else if quota != nil, quotaUpdated == nil {
            quotaUpdated = usageRefreshedAt ?? updated
        }
        updated = fresh.updated
        payload = try JSONSerialization.data(withJSONObject: incoming, options: .sortedKeys)
        trimSelection()
    }

    func render(port: Int, socket: String, bridge: TunnelBridge? = nil, extraPort: Int? = nil) throws -> Data {
        guard (1024...65535).contains(port), socket.hasPrefix("/"), socket.utf8.count < 104 else { throw ProxyFailure.invalid }
        var document = try body()
        document["mode"] = mode.rawValue
        document["mixed-port"] = port
        if let extraPort {
            guard (1024...65535).contains(extraPort), extraPort != port else { throw ProxyFailure.port }
            // This listener is constructed locally, never imported from a provider.
            document["listeners"] = [["name": "Concertino Loopback", "type": "mixed",
                                      "listen": "127.0.0.1", "port": extraPort, "udp": true]]
        }
        document["allow-lan"] = false
        document["bind-address"] = "127.0.0.1"
        document["external-controller-unix"] = socket
        document["log-level"] = "silent"
        document["profile"] = ["store-selected": false]
        document["rules"] = effectiveRules
        if let bridge {
            // Bind all real egress to the physical interface so that the
            // tunnel cannot capture its own outbound connections.
            document["interface-name"] = bridge.interface
            var dns = document["dns"] as? [String: Any] ?? [:]
            dns["enable"] = true
            dns["listen"] = "127.0.0.1:\(bridge.dnsPort)"
            dns["enhanced-mode"] = "redir-host"
            if dns["nameserver"] == nil { dns["nameserver"] = ["https://1.1.1.1/dns-query"] }
            document["dns"] = dns
        }
        document["tun"] = ["enable": false]
        // Preselect before opening any listener. Also restore GLOBAL over the local socket.
        if var groups = document["proxy-groups"] as? [[String: Any]] {
            for i in groups.indices {
                guard let key = groups[i]["name"] as? String, let pick = selected[key],
                      var options = groups[i]["proxies"] as? [String], let index = options.firstIndex(of: pick) else { continue }
                options.insert(options.remove(at: index), at: 0)
                groups[i]["proxies"] = options
            }
            document["proxy-groups"] = groups
        }
        return try JSONSerialization.data(withJSONObject: document, options: [.sortedKeys, .withoutEscapingSlashes])
    }
}

/// Map visible numbers to source rows without copying a 100,000-line subscription.
struct ProxyRuleList: Equatable, Sendable {
    private let priority: [String]
    private let local: [String]
    private let source: [String]
    private let removed: [Int]

    init(_ profile: ProxyProfile) {
        priority = profile.overrides
        local = profile.personalRules ?? []
        source = profile.rules
        let rules = profile.rules
        let deleted = profile.removedRules?.compactMap { rule -> Int? in
            guard let i = rule.sourceIndex, rules.indices.contains(i), rules[i] == rule.text else { return nil }
            return i
        } ?? []
        removed = Set(deleted).sorted()
    }

    var localCount: Int { priority.count + local.count }
    var count: Int { localCount + source.count - removed.count }

    func sourceIndex(_ index: Int) -> Int {
        let offset = index - localCount
        var low = 0, high = removed.count
        while low < high {
            let mid = low + (high - low) / 2
            if removed[mid] - mid <= offset { low = mid + 1 } else { high = mid }
        }
        return offset + low
    }

    subscript(_ index: Int) -> String {
        if index < priority.count { return priority[index] }
        if index < localCount { return local[index - priority.count] }
        return source[sourceIndex(index)]
    }
}

struct ProxyLibrary: Codable, Equatable, Sendable {
    var profiles: [ProxyProfile] = []
    var currentID: UUID?
    var port = 17897
    var startOnLaunch = true
    /// Optional loopback-only listener. It never authorizes a system change.
    var additionalPort: Int?
    /// Explicit startup preference, scoped to one macOS network service.
    var resumeService: String?
    var current: ProxyProfile? { profiles.first { $0.id == currentID } }

    func resumes(on service: String?) -> Bool {
        guard let service else { return false }
        return startOnLaunch && current != nil && resumeService == service
    }

    // An explicit update may continue a live proxy without opting the user
    // into future login resumption. A different saved network is never used.
    func permitsUpdate(on service: String?) -> Bool {
        guard let service else { return false }
        return startOnLaunch && current != nil && (resumeService == nil || resumeService == service)
    }

    func needsLegacyLaunch(build: Int, service: String) -> Bool {
        build < 47 || (build < 72 && !resumes(on: service))
    }

    func canTransfer(_ record: SystemProxy.Receipt, settings: [String: Any], service: String?) -> Bool {
        permitsUpdate(on: service) && service == record.service && record.port == port &&
            BackgroundProxyChange.eligible(record) && SystemProxy.matches(settings, port: port)
    }

    func canReclaim(_ record: SystemProxy.Receipt, settings: [String: Any], service: String?,
                    relay: UpdateRelay? = nil,
                    listener: (Int) -> pid_t? = ProxyBackground.listenerOwner) -> Bool {
        if let relay {
            // Launch-only hint checked against the original receipt in
            // UpdateRelay.fromLaunch. The app never changes the system route.
            return permitsUpdate(on: service) && service == record.service &&
                record.port == port && BackgroundProxyChange.eligible(record) &&
                relay.matches(settings, record: record, listener: listener)
        }
        return resumes(on: service) && canTransfer(record, settings: settings, service: service)
    }

    mutating func update(_ profile: ProxyProfile) {
        if let index = profiles.firstIndex(where: { $0.id == profile.id }) { profiles[index] = profile }
        else { profiles.append(profile) }
        if currentID == nil { currentID = profile.id }
    }
}
