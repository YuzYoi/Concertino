import Foundation
import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

enum VPSPreferencesChecks {
    @MainActor static func recoverDamagedRecords() throws {
        let id = UUID().uuidString
        let suite = "io.github.idealstarry.concertino.check." + id
        guard let defaults = UserDefaults(suiteName: suite) else { throw AppCheckFailure("Missing fixture suite") }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(id)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: scratch)
        }
        let log = scratch.appendingPathComponent("history.json")
        let key = "network.vps.v1"
        let first = try VPSEndpoint(name: "First", host: "first.example")
        let second = try VPSEndpoint(name: "Second", host: "second.example")
        let third = try VPSEndpoint(name: "Third", host: "third.example")
        let fields: [String: Any] = [
            "servers": [["name": first.name, "host": first.host], ["host": "bad port", "port": -1],
                        ["name": second.name, "host": second.host]],
            "history": [first.id: [["id": 1, "tcpMilliseconds": []], ["id": "bad"]],
                        second.id: [["id": 2, "tcpMilliseconds": [], "pingLoss": 12]]],
            "serverRoutes": [first.id: [["kind": "vless", "port": 443], ["kind": "unknown", "port": 99]]]
        ]
        let original = try JSONSerialization.data(withJSONObject: fields)
        defaults.set(original, forKey: key)
        let store = VPSStore(defaults: defaults, logURL: log)
        try expect(store.servers == [first, second], "An invalid entry hid valid servers")
        try expect(store.samples[first.id] != nil && store.samples[second.id] != nil, "Valid legacy history did not migrate")
        try expect(store.overviewServer == second && store.samples[second.id]?.pingLoss == 12,
                   "Overview should use the latest measured server regardless of list order")
        try expect(store.importedRoutes(first, supplementing: nil).map(\.port) == [443], "Valid imported route was lost")
        try expect(store.save(third), "Could not add a server after recovery")
        let reopened = VPSStore(defaults: defaults, logURL: log)
        try expect(reopened.servers == [first, second, third], "Next edit discarded recovered servers")
        func backups() -> [Data] {
            defaults.dictionaryRepresentation().compactMap { entry in
                entry.key.hasPrefix(key + ".damaged-") ? entry.value as? Data : nil
            }
        }
        try expect(backups() == [original], "Original preferences must be backed up verbatim once")
        let truncated = Data("{".utf8)
        defaults.set(truncated, forKey: key)
        let unreadable = VPSStore(defaults: defaults, logURL: log)
        try expect(defaults.data(forKey: key) == truncated, "An unreadable preference was overwritten on load")
        try expect(unreadable.save(third) && Set(backups()) == Set([original, truncated]), "Second recovery overwrote the prior backup")
        let duplicates = try JSONEncoder().encode(["servers": [first, try VPSEndpoint(name: "Copy", host: first.host), second]])
        defaults.set(duplicates, forKey: key)
        let deduplicated = VPSStore(defaults: defaults, logURL: log)
        try expect(deduplicated.servers == [first, second] && defaults.data(forKey: key) == duplicates,
                   "Duplicate IDs must not produce duplicate panels, probes or silent writes")
        try expect(deduplicated.save(third) && backups().contains(duplicates),
                   "Deduplication must preserve the original settings when saving")
    }
}
