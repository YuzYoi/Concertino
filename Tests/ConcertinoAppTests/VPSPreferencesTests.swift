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
        try expect(store.history[first.id]?.first != nil && store.history[second.id]?.first != nil, "Valid legacy history did not migrate")
        try expect(store.overviewServer == second && store.history[second.id]?.first?.pingLoss == 12,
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

    @MainActor static func scopedHistory() async throws {
        let suite = "io.github.idealstarry.concertino.check." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { throw AppCheckFailure("Missing fixture suite") }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: scratch)
        }
        let log = scratch.appendingPathComponent("history.json")
        let first = try VPSEndpoint(host: "one.example")
        let second = try VPSEndpoint(host: "two.example")
        let third = try VPSEndpoint(host: "three.example")
        let store = VPSStore(defaults: defaults, logURL: log)
        try expect(store.save(first) && store.save(second), "Could not seed test servers")
        let runs = try (1...9).map { i -> VPSSample in
            guard let sample = VPSHistoryFile.recoverSample([
                "id": i, "tcpMilliseconds": [], "pingLoss": 100, "downloadMbps": [12.5],
                "testTarget": i == 9 ? "obsolete.example" : VPSTestTarget.host
            ]) else { throw AppCheckFailure("Invalid sample fixture") }
            return sample
        }
        var calls: [VPSEndpoint] = []
        let probe: @MainActor (VPSEndpoint) async -> VPSSample = { server in
            calls.append(server)
            return runs[calls.count - 1]
        }
        try expect(store.refresh(third, using: probe) == nil, "A stale selection started a full test")
        // Simulate a temporarily unavailable log directory.
        try Data().write(to: scratch)
        let single = store.refresh(second, using: probe)
        try expect(store.testing == second.id && store.refresh(first, using: probe) == nil, "Overlapping tests started")
        await single?.value
        try expect(calls == [second] && store.testing == nil && store.history[first.id]?.isEmpty == true,
                   "A single test should touch only the selected endpoint")
        try expect(store.history[second.id]?.first?.id == runs[0].id, "Fallback history missing from the panel")
        try FileManager.default.removeItem(at: scratch)
        await store.refresh(first, using: probe)?.value
        try expect(calls == [second, first], "A manual test must never queue a second server")
        await store.refresh(second, using: probe)?.value
        try expect(calls == [second, first, second], "Only the chosen server should run once per click")
        let logRuns = try VPSHistoryFile.read(at: log)
        try expect(logRuns[second.id]?.map(\.id) == [runs[2].id, runs[0].id], "Fallback did not join the next successful write")
        for _ in 4...8 { await store.refresh(second, using: probe)?.value }
        let expected = runs[3...7].reversed().map(\.id)
        try expect(store.history[second.id]?.map(\.id) == expected, "History must retain the latest five tests")
        try expect(try VPSHistoryFile.read(at: log)[second.id]?.map(\.id) == expected, "In-memory and persisted history diverged")
        let renamed = try VPSEndpoint(name: "Renamed", host: second.host)
        try expect(!store.canSave(renamed, replacing: nil) && !store.save(renamed),
                   "A second name must not create a duplicate endpoint")
        try expect(store.canSave(renamed, replacing: second) && store.save(renamed, replacing: second),
                   "Editing a server should retain its identity")
        try expect(!store.canModify(second) && !store.remove(second) && !store.remove(second, includingHistory: false) &&
                   !store.save(first, replacing: second) && store.refresh(second, using: probe) == nil &&
                   store.history[renamed.id]?.map(\.id) == expected && store.servers == [first, renamed],
                   "Stale actions after a rename must not run tests or remove the current server or its history")
        try expect(store.save(second, replacing: renamed), "Editing the current selection must remain available")
        try expect(try VPSHistoryFile.read(at: log)[second.id]?.map(\.id) == expected, "A stale removal changed saved history")
        try VPSHistoryFile.update(at: log) { log in
            log[second.id] = [runs[8], runs[5], runs[5]] + Array(runs[3...7])
            return true
        }
        let reopened = VPSStore(defaults: defaults, logURL: log)
        try expect(reopened.history[second.id]?.map(\.id) == expected, "Mixed targets or duplicates polluted history")
        try expect(reopened.overviewServer == second && VPSTestSummary(reopened.history[second.id]?.first) == .routes(measured: 1, total: 1),
                   "100% ping loss must not hide a successful transfer")
        await reopened.refresh(second, using: { _ in runs[7] })?.value
        try expect(try VPSHistoryFile.read(at: log)[second.id]?.map(\.id) == expected,
                   "A write allowed an obsolete target to evict a comparable test")
        let pending = reopened.refresh(first, using: { _ in runs[0] })
        try expect(!reopened.remove(first) && reopened.remove(second) && reopened.save(third), "Only the tested server is busy")
        await pending?.value
        try expect(reopened.history[second.id] == nil && reopened.history[third.id]?.isEmpty == true,
                   "The test resurrected a removed server or tested a new one")
    }
}
