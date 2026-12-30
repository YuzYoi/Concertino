import Foundation
#if !CONCERTINO_PORTABLE_TEST
import XCTest
@testable import ConcertinoCore
#endif

enum MihomoRuleChecks {
    private enum Failure: Error { case catalog, duplicateIndex, snapshot, matches, privacy, regression }

    static func run() throws {
        let catalog = try MihomoRule.decode(Data(#"""
        {"rules":[
          {"index":7,"type":"RuleSet","payload":"work","proxy":"  Tokyo #1 ","extra":{"disabled":false,"hitCount":98}},
          {"type":"DomainSuffix","payload":"example.org","proxy":"DIRECT","extra":{"disabled":true}},
          {"type":"IPCIDR","payload":"192.0.2.0/24","proxy":"JP / 01","extra":{}},
          {"type":"ProcessPath","payload":"/Users/test/Private","proxy":"https://user@server"},
          {"type":"Match","proxy":"DIRECT"},
          {"type":"InUser","payload":"local-account","proxy":"DIRECT"}
        ]}
        """#.utf8))
        guard catalog == [
            MihomoRule(index: 7, type: "RuleSet", payload: "work", proxy: "  Tokyo #1 ", disabled: false),
            MihomoRule(index: 1, type: "DomainSuffix", payload: "example.org", proxy: "DIRECT", disabled: true),
            MihomoRule(index: 2, type: "IPCIDR", payload: "192.0.2.0/24", proxy: "JP / 01"),
            MihomoRule(index: 3, type: "ProcessPath", payload: "", proxy: ""),
            MihomoRule(index: 4, type: "Match", payload: "", proxy: "DIRECT"),
            MihomoRule(index: 5, type: "InUser", payload: "", proxy: "DIRECT")
        ], try MihomoRule.decode(Data(#"{"rules":[]}"#.utf8)).isEmpty,
            (try? MihomoRule.decode(Data("{}".utf8))) == nil else { throw Failure.catalog }
        let duplicate = try MihomoRule.decode(Data(#"""
        {"rules":[{"index":1,"type":"Domain"},{"type":"Domain"},{"index":1,"type":"Match"}]}
        """#.utf8))
        guard duplicate.map(\.index) == [0, 1, 2] else { throw Failure.duplicateIndex }
        try nestedConditions()
        try matches()
    }

    private static func nestedConditions() throws {
        let hidden = [
            ("AND", "((IN-USER,alice),(NETWORK,TCP))"),
            ("AND", "((Network,tcp) && (InUser,alice))"),
            ("OR", "((Domain,example.org) || (NOT,(!(Uid,501))))"),
            ("NOT", "(!(UID,501))"),
            ("SubRules", "(AND,((NETWORK,udp),( In-User ,alice)))"),
            ("SubRules", "(UID,123)")
        ]
        let visible = [
            ("AND", "((Network,tcp) && (DomainSuffix,uid.example.org))"),
            ("OR", "((RuleSet,in-user) || (NOT,(!(DstPort,443))))")
        ]
        let conditions = hidden + visible
        let catalog = try JSONSerialization.data(withJSONObject: [
            "rules": conditions.map { ["type": $0.0, "payload": $0.1, "proxy": "DIRECT"] }
        ])
        let rows = try MihomoRule.decode(catalog)
        guard rows.map(\.payload) == Array(repeating: "", count: hidden.count) + visible.map(\.1),
              hidden.allSatisfy({ MihomoRuleMatch.read(type: $0.0, payload: $0.1, chains: ["DIRECT"]) == nil }),
              visible.allSatisfy({ MihomoRuleMatch.read(type: $0.0, payload: $0.1, chains: ["DIRECT"])?.payload == $0.1 })
        else { throw Failure.privacy }
    }

    private static func matches() throws {
        let direct = ["DIRECT"]
        let path = ["  Tokyo #1 ", "Work", "Manual"]
        func row(_ id: String, _ type: Any?, _ payload: Any?, _ chain: [String]) -> [String: Any] {
            var item: [String: Any] = [
                "id": id, "chains": chain, "upload": 4, "download": 8,
                "metadata": ["host": "private.example.org", "destinationIP": "192.0.2.11",
                             "processPath": "/Applications/Fixture.app/Contents/MacOS/Fixture"]
            ]
            item["rule"] = type
            item["rulePayload"] = payload
            return item
        }
        let entries = [
            row("a", "RuleSet", "work", path), row("b", "RuleSet", "work", path),
            row("a", "Match", "", direct), row("", "Match", "", direct),
            row("c", "RuleSet", "work", [path[0], "Other"]),
            row("d", "Match", "", direct), row("e", "Match", nil, direct),
            row("f", "IPCIDR", "2001:db8::/32", direct),
            row("g", "ProcessPath", "/Users/person/Private", direct),
            row("h", "Domain", "https://host/private", direct),
            row("i", "Domain", "token=private", direct),
            row("j", "Domain", "user@host", direct),
            row("k", "RuleSet", "work", ["DIRECT", "https://host/secret"]),
            row("l", nil, "private", direct), row("m", "Domain", nil, direct),
            row("n", "Match", ["private"], direct), row("o", ["extension"], "", direct),
            row("p", "InUser", "local-account", direct), row("q", "Uid", "501", direct),
            row("r", "RuleSet", "work", ["JP / 01", "Relay"]),
            row("s", "RuleSet", "work", ["user@host", "Relay"]),
            row("t", "RuleSet", "work", ["/Users/name/private", "Relay"]),
            row("u", "RuleSet", "work", ["Node", "token=private", "Relay"]),
            row("v", "RuleSet", "work", ["user@host", "/private/outer"]),
            row("w", "RuleSet", "work", [])
        ]
        let data = try JSONSerialization.data(withJSONObject: [
            "connections": entries, "uploadTotal": 9, "downloadTotal": 11
        ])
        func sample(details: Bool, matches: Bool) throws -> VPSApplicationSnapshot {
            guard let result = VPSApplicationSnapshot(data: data, sockets: nil, includeDetails: details,
                    includeRuleMatches: matches, kinds: [path[0]: .proxy]) else { throw Failure.snapshot }
            return result
        }
        let regular = try sample(details: false, matches: false)
        let active = try sample(details: false, matches: true)
        let detail = try sample(details: true, matches: false)
        let both = try sample(details: true, matches: true)
        let expected = [
            MihomoRuleMatch(type: "RuleSet", payload: "work", chains: path): 2,
            MihomoRuleMatch(type: "RuleSet", payload: "work", chains: [path[0], "Other"]): 1,
            MihomoRuleMatch(type: "RuleSet", payload: "work", chains: ["JP / 01", "Relay"]): 1,
            MihomoRuleMatch(type: "RuleSet", payload: "work", chains: ["", "Relay"]): 2,
            MihomoRuleMatch(type: "RuleSet", payload: "work", chains: ["Node", "", "Relay"]): 1,
            MihomoRuleMatch(type: "RuleSet", payload: "work", chains: ["DIRECT", ""]): 1,
            MihomoRuleMatch(type: "RuleSet", payload: "work", chains: ["", ""]): 1,
            MihomoRuleMatch(type: "RuleSet", payload: "work", chains: []): 1,
            MihomoRuleMatch(type: "Match", payload: "", chains: direct): 2,
            MihomoRuleMatch(type: "IPCIDR", payload: "2001:db8::/32", chains: direct): 1
        ]
        guard active.ruleMatches == expected, both.ruleMatches == expected else { throw Failure.matches }
        let chains = Set(active.ruleMatches.keys.map(\.chains))
        guard chains.contains(["DIRECT", ""]), chains.contains(["Node", "", "Relay"]),
              chains.contains(["", "Relay"]), chains.contains(["", ""]), chains.contains([]) else { throw Failure.privacy }
        guard regular.ruleMatches.isEmpty, detail.ruleMatches.isEmpty, active.details == nil,
              VPSApplicationSnapshot(data: Data(#"{"connections":null}"#.utf8), sockets: nil,
                                     includeRuleMatches: true)?.ruleMatches.isEmpty == true else { throw Failure.privacy }
        guard both.count == entries.count - 2, both.count == active.count, both.details == detail.details,
              active.totals?.upload == 9, active.totals?.download == 11,
              regular.applicationsByRoute == active.applicationsByRoute,
              regular.rates(since: nil) == active.rates(since: nil) else { throw Failure.regression }
    }
}

#if !CONCERTINO_PORTABLE_TEST
final class MihomoRuleTests: XCTestCase {
    func testRuleCatalogAndMatches() throws { try MihomoRuleChecks.run() }
}
#endif
