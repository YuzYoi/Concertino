import Foundation

/// Read-only controller order. No historical hit counts or subscription data.
public struct MihomoRule: Equatable, Sendable {
    public let index: Int
    public let type, payload, proxy: String
    public let disabled: Bool?

    public init(index: Int, type: String, payload: String, proxy: String, disabled: Bool? = nil) {
        self.index = index
        self.type = type
        self.payload = payload
        self.proxy = proxy
        self.disabled = disabled
    }

    static func decode(_ data: Data) throws -> [Self] {
        struct Response: Decodable {
            struct Item: Decodable {
                struct Extra: Decodable { let disabled: Bool? }
                let index: Int?
                let type, payload, proxy: String?
                let extra: Extra?
            }
            let rules: [Item]
        }
        let rows = try JSONDecoder().decode(Response.self, from: data).rules
        // A duplicate (including a collision with a missing index) makes the
        // controller's numbering ambiguous. Preserve the original order throughout.
        var seen = Set<Int>()
        let unique = rows.enumerated().allSatisfy { offset, row in
            let index = row.index ?? offset
            return index >= 0 && seen.insert(index).inserted
        }
        return rows.enumerated().compactMap { offset, row in
            guard let type = ruleType(row.type) else { return nil }
            return Self(index: unique ? row.index ?? offset : offset, type: type,
                        payload: safePayload(row.payload, type: type) ?? "", proxy: safeLabel(row.proxy) ?? "",
                        disabled: row.extra?.disabled)
        }
    }

    fileprivate static func ruleType(_ raw: String?) -> String? {
        guard let type = MihomoConnection.text(raw), type.allSatisfy({
            $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_")
        }) else { return nil }
        return type
    }

    private static let accountFields: Set<String> = ["inuser", "in-user", "uid"]

    fileprivate static func safePayload(_ raw: String?, type: String) -> String? {
        let kind = type.lowercased()
        if kind == "match" { return raw?.isEmpty == false ? nil : "" }
        guard !accountFields.contains(kind), let value = safeValue(raw) else { return nil }
        // Mihomo formats nested conditions as (InUser,…) or (!(Uid,…)).
        // Sub-rules may keep (IN-USER,…). Inspect just the operator at each depth.
        if value.contains(",") {
            for clause in value.split(separator: "(") {
                guard let comma = clause.firstIndex(of: ",") else { continue }
                let field = clause[..<comma].trimmingCharacters(in: .whitespaces).lowercased()
                if accountFields.contains(field) { return nil }
            }
        }
        return value
    }

    // A subscription can use a spaced separator in a display name, e.g. "JP / 01".
    // Check each part without relaxing the path restrictions on rule conditions.
    fileprivate static func safeLabel(_ raw: String?) -> String? {
        guard let raw, raw.utf8.count <= 1024 else { return nil }
        if !raw.contains("/") { return safeValue(raw) }
        let parts = raw.components(separatedBy: " / ")
        guard parts.count > 1, parts.allSatisfy({ safeValue($0) != nil }) else { return nil }
        return raw
    }

    // A display-only basename would merge different users' ProcessPath rules.
    private static func safeValue(_ raw: String?) -> String? {
        guard let value = MihomoConnection.routeName(raw),
              !value.contains(where: { "@?=\\".contains($0) }) else { return nil }
        if let slash = value.firstIndex(of: "/") {
            guard let prefix = UInt8(value[value.index(after: slash)...]), prefix <= 128,
                  VPSDiagnostics.numericAddress(String(value[..<slash])) != nil else { return nil }
        }
        return value
    }
}

/// A transient signature reported by /connections, without client or destination metadata.
public struct MihomoRuleMatch: Hashable, Sendable {
    public let type, payload: String
    /// Leaf first, outer policy last. Redacted names stay in their original
    /// slots, so an empty final element never promotes an inner hop to policy.
    public let chains: [String]

    public init(type: String, payload: String, chains: [String]) {
        self.type = type
        self.payload = payload
        var labels = chains
        for i in chains.indices where MihomoRule.safeLabel(chains[i]) == nil {
            labels[i] = ""
        }
        self.chains = labels
    }

    static func read(type: String?, payload: String?, chains: [String]) -> Self? {
        guard let type = MihomoRule.ruleType(type),
              let value = MihomoRule.safePayload(payload, type: type) else { return nil }
        return Self(type: type, payload: value, chains: chains)
    }
}
