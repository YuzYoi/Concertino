import Foundation

enum ProjectMCPGrants {
    static let rules = ["create_codex_session", "continue_codex_session", "read_session", "linked_sessions"]
        .map { "mcp(concertino/" + $0 + ")" }

    // Track only entries we added. A pre-existing user grant survives Disconnect.
    static func set(_ enabled: Bool, project: String, config: URL) throws {
        typealias Object = [String: Any]
        let fm = FileManager.default
        let folder = config.appendingPathComponent("sidecars/concertino-" + project)
        let receipt = folder.appendingPathComponent("concertino-managed-grants.json")
        let file = config.appendingPathComponent("projects/" + project + ".json")
        let tracked = fm.fileExists(atPath: receipt.path)
            ? try JSONDecoder().decode([String].self, from: Data(contentsOf: receipt)) : []
        if !enabled && tracked.isEmpty { return }
        let original = try Data(contentsOf: file)
        guard var document = try JSONSerialization.jsonObject(with: original) as? Object,
              document["id"] as? String == project,
              let group = (document["permissionGrants"] ?? Object()) as? Object,
              var policy = (group["permissionGrants"] ?? Object()) as? Object,
              let existing = (policy["allow"] ?? [String]()) as? [String] else {
            throw SourceError.unavailable("The Antigravity project permissions could not be read.")
        }
        var container = group
        let owned = Set(tracked).intersection(rules)
        let missing = rules.filter { !existing.contains($0) }
        let updated = enabled ? existing + missing : existing.filter { !owned.contains($0) }
        if enabled && !missing.isEmpty {
            // Write the receipt first so Disconnect can recover after an interrupted update.
            try JSONEncoder().encode(owned.union(missing).sorted()).write(to: receipt, options: .atomic)
        }
        if updated != existing {
            if updated.isEmpty { policy.removeValue(forKey: "allow") } else { policy["allow"] = updated }
            container["permissionGrants"] = policy
            document["permissionGrants"] = container
            let bytes = try JSONSerialization.data(withJSONObject: document, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            guard try Data(contentsOf: file) == original else { throw SourceError.unavailable("The Antigravity settings have changed.") }
            try bytes.write(to: file, options: .atomic)
        }
        if !enabled { try fm.removeItem(at: receipt) }
    }
}
