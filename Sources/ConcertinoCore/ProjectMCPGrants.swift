import Foundation

enum ProjectMCPGrants {
    static let rules = ["create_codex_session", "continue_codex_session"]
        .map { "mcp(concertino/" + $0 + ")" }
    private static let legacyReadRules: Set<String> = ["mcp(concertino/read_session)", "mcp(concertino/linked_sessions)"]

    private static func trackedFile(project: String, config: URL) -> URL {
        config.appendingPathComponent("sidecars/concertino-\(project)/concertino-managed-grants.json")
    }

    static func hasManagedReadGrants(project: String, config: URL) -> Bool {
        guard let data = try? Data(contentsOf: trackedFile(project: project, config: config)),
              let tracked = try? JSONDecoder().decode([String].self, from: data) else { return false }
        return !legacyReadRules.isDisjoint(with: tracked)
    }

    // Track only entries we added. A pre-existing user grant survives Disconnect.
    static func set(_ enabled: Bool, project: String, config: URL) throws {
        typealias Object = [String: Any]
        let fm = FileManager.default
        let receipt = trackedFile(project: project, config: config)
        let file = config.appendingPathComponent("projects/" + project + ".json")
        let tracked = fm.fileExists(atPath: receipt.path)
            ? try JSONDecoder().decode([String].self, from: Data(contentsOf: receipt)) : []
        if !enabled && tracked.isEmpty { return }
        let original = try Data(contentsOf: file)
        func object(_ value: Any?) -> Object? {
            if value == nil || value is NSNull { return [:] }
            return value as? Object
        }
        guard var document = try JSONSerialization.jsonObject(with: original) as? Object,
              document["id"] as? String == project,
              var group = object(document["permissionGrants"]),
              var policy = object(group["permissionGrants"]),
              let existing = (policy["allow"] == nil || policy["allow"] is NSNull ? [] : policy["allow"]) as? [String] else {
            throw SourceError.unavailable("The Antigravity project permissions could not be read.")
        }
        let oldReadGrants = Set(tracked).intersection(legacyReadRules)
        let owned = Set(tracked).intersection(rules)
        let missing = rules.filter { !existing.contains($0) }
        let keep = owned.union(missing)
        let revoke = enabled ? oldReadGrants : oldReadGrants.union(owned)
        let updated = existing.filter { !revoke.contains($0) } + (enabled ? missing : [])
        if enabled && !missing.isEmpty {
            // Keep ownership of old grants until their removal is committed.
            try JSONEncoder().encode(keep.union(oldReadGrants).sorted()).write(to: receipt, options: .atomic)
        }
        if updated != existing {
            if updated.isEmpty { policy.removeValue(forKey: "allow") } else { policy["allow"] = updated }
            group["permissionGrants"] = policy
            document["permissionGrants"] = group
            let bytes = try JSONSerialization.data(withJSONObject: document, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            guard try Data(contentsOf: file) == original else { throw SourceError.unavailable("The Antigravity settings have changed.") }
            try bytes.write(to: file, options: .atomic)
        }
        if !enabled || keep.isEmpty && !tracked.isEmpty { try fm.removeItem(at: receipt) }
        else if !oldReadGrants.isEmpty { try JSONEncoder().encode(keep.sorted()).write(to: receipt, options: .atomic) }
    }
}
