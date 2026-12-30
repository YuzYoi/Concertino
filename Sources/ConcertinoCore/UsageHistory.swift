import CryptoKit
import Foundation

/// A per-source, local record of usage, independent of the transcript index and
/// of purgeable caches. Only the app opts in. Never persist a Session, Metering
/// (which also carries quotas and a cursor), path, account, or project here.
struct UsageHistory: Sendable {
    let agent: Agent
    let root: URL
    let directory: URL
    private var imported = false
    private var missing: [String: (stamp: UsageFileStamp, events: [UsageEvent])] = [:]

    init(agent: Agent, root: URL, directory: URL) {
        self.agent = agent
        self.root = root
        let scope = Self.key(root.standardizedFileURL.path)
        self.directory = directory.appendingPathComponent(agent.rawValue + "-" + scope, isDirectory: true)
    }

    private static func key(_ value: String) -> String {
        Data(SHA256.hash(data: Data(value.utf8))).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_")
    }

    /// Apply once at the reader boundary, not once per chart or refresh.
    /// Shared requests must match even when a copy has a different session ID.
    static func deidentify(_ events: inout [UsageEvent]) {
        for i in events.indices {
            if let id = events[i].requestID { events[i].requestID = key(id) }
        }
    }

    private struct Record: Codable {
        let key: String
        let events: [UsageEvent]
    }

    private static let sizeLimit = 128 * 1024 * 1024

    private func file(_ key: String) -> URL {
        directory.appendingPathComponent(key + ".plist")
    }

    private func decode(_ bytes: Data, key: String) -> [UsageEvent]? {
        guard let saved = try? PropertyListDecoder().decode(Record.self, from: bytes),
              saved.key == key, saved.events.allSatisfy(\.validCounters) else { return nil }
        return saved.events
    }

    // When an interior record goes missing, the next cumulative observation
    // spans that gap. Use the original measured split only if both endpoints
    // match and the retained requests account for the entire difference.
    private func reconcile(_ events: inout [UsageEvent], source: [UsageEvent],
                           prior: [UsageEvent], retained: inout [UsageEvent]) {
        guard !retained.isEmpty, source.count == events.count else { return }
        let byDate = Dictionary(grouping: source.indices) { source[$0].date }
        let previous = Set(prior.compactMap(\.requestID))
        let live = Set(events.compactMap(\.requestID))
        retained.removeAll { old in
            guard let i = byDate[old.date]?.first(where: { index in
                guard let raw = source[index].requestID else { return false }
                let observation = CodexSource.observation(raw)
                return observation.endIndex != raw.endIndex && Self.key("\(observation)/\(old.tokens)") == old.requestID
            }) else { return false }
            // Same timestamp and cumulative counter, possibly a corrected
            // increment. Never add the previous increment a second time.
            if i > 0, old.tokens < source[i].tokens, let anchor = events[i - 1].requestID,
               previous.contains(anchor), let base = CodexSource.cumulative(source[i - 1]),
               let end = CodexSource.cumulative(source[i]), end - base == source[i].tokens {
                var remaining = source[i].tokens - old.tokens
                for event in prior where event.date > source[i - 1].date && event.date < old.date {
                    guard let id = event.requestID, !live.contains(id), event.tokens <= remaining else { return true }
                    remaining -= event.tokens
                }
                if remaining == 0 { events[i] = old }
            }
            return true
        }
    }

    /// A calendar-only read can lack model breakdowns. It must never overwrite
    /// richer pricing data from a scan, even after a restart.
    @discardableResult
    func remember(_ input: [UsageEvent], for uuid: String, onlyIfNew: Bool,
                  created: Date? = nil, sourceEvents: [UsageEvent] = []) throws -> (live: [UsageEvent], retained: [UsageEvent]) {
        var events = input
        let cutoff = agent == .codex ? created : nil
        guard !events.isEmpty || cutoff != nil else { return (input, []) }
        let id = Self.key(uuid)
        let url = file(id)
        let fm = FileManager.default
        if events.isEmpty, !fm.fileExists(atPath: url.path) { return (input, []) }
        let readOnly = onlyIfNew && fm.fileExists(atPath: url.path)
        if readOnly && sourceEvents.isEmpty { return (input, []) }
        var folder = directory
        if !fm.fileExists(atPath: folder.path) {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            var flags = URLResourceValues()
            flags.isExcludedFromBackup = true
            try? folder.setResourceValues(flags)
        }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        var bytes = try encoder.encode(Record(key: id, events: events))
        var retained: [UsageEvent] = []
        if let stamp = UsageFileStamp(url), (1...Self.sizeLimit).contains(stamp.size) {
            let old = try Data(contentsOf: url, options: .mappedIfSafe)
            if old == bytes { return (input, []) }
            // An incremental sync can bring back only part of the log.
            // Keep missing, identifiable requests. Without an ID the live
            // version wins: matching on timestamp or token count is unsafe.
            if let prior = decode(old, key: id) {
                let live = Set(events.compactMap(\.requestID))
                retained = prior.filter { event in
                    guard event.date >= (cutoff ?? .distantPast) else { return false }
                    if events.isEmpty { return true }
                    return event.requestID.map { !live.contains($0) } ?? false
                }
                if agent == .codex { reconcile(&events, source: sourceEvents, prior: prior, retained: &retained) }
                if readOnly { return (events, []) }
                if !retained.isEmpty {
                    bytes = try encoder.encode(Record(key: id, events: events + retained))
                    if old == bytes { return (events, events.isEmpty ? [] : retained) }
                }
            } else if events.isEmpty || readOnly {
                return (input, [])
            }
        } else if events.isEmpty || readOnly {
            return (input, [])
        }
        guard bytes.count <= Self.sizeLimit else { throw CocoaError(.fileWriteOutOfSpace) }
        try bytes.write(to: url, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return (events, events.isEmpty ? [] : retained)
    }

    /// Import a prior install's counter-only caches once. An old cache directory
    /// can be shared by several CODEX_HOME values, so validate the actual source.
    private func importCache(_ cache: ActivityFileCache, active: Set<String>) throws {
        guard let cacheDirectory = cache.directory else { return }
        let prefix = agent.rawValue + "-"
        let fm = FileManager.default
        guard fm.fileExists(atPath: cacheDirectory.path) else { return }
        for name in try fm.contentsOfDirectory(atPath: cacheDirectory.path)
            where name.hasPrefix(prefix) && name.hasSuffix(".plist") {
            let uuid = String(name.dropFirst(prefix.count).dropLast(6)).lowercased()
            guard UUID(uuidString: uuid) != nil, !active.contains(uuid),
                  !fm.fileExists(atPath: file(Self.key(uuid)).path),
                  var events = cache.detachedEvents(named: name, agent: agent, root: root, uuid: uuid) else { continue }
            Self.deidentify(&events)
            try remember(events, for: uuid, onlyIfNew: true)
        }
    }

    /// Live sources always win, including restored or relocated sessions.
    /// Keep only the detached rows in memory, not a second index of all usage.
    mutating func retained(excluding active: Set<String>, cache: ActivityFileCache) -> (events: [UsageEvent], incomplete: Bool) {
        var incomplete = false
        if !imported {
            do {
                try importCache(cache, active: active)
                imported = true
            } catch { incomplete = true }
        }
        guard FileManager.default.fileExists(atPath: directory.path) else {
            missing = [:]
            return ([], incomplete)
        }
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return ([], true) }
        let live = Set(active.map(Self.key))
        var next: [String: (stamp: UsageFileStamp, events: [UsageEvent])] = [:]
        var events: [UsageEvent] = []
        for name in files.sorted() where name.hasSuffix(".plist") {
            let id = String(name.dropLast(6))
            guard !live.contains(id) else { continue }
            let url = file(id)
            guard let stamp = UsageFileStamp(url), (1...Self.sizeLimit).contains(stamp.size) else {
                incomplete = true
                continue
            }
            let rows: [UsageEvent]
            if let cached = missing[id], cached.stamp == stamp {
                rows = cached.events
            } else {
                guard let bytes = try? Data(contentsOf: url, options: .mappedIfSafe),
                      let saved = decode(bytes, key: id) else {
                    incomplete = true
                    continue
                }
                rows = saved
            }
            next[id] = (stamp, rows)
            events.append(contentsOf: rows)
        }
        missing = next
        return (events, incomplete)
    }
}
