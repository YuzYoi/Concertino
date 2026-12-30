import CryptoKit
import Foundation
@testable import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

@MainActor
func checkAPIPrices() async throws {
    typealias Catalog = APIPriceCatalog
    guard let seed = Catalog.bundledDocument(), let bundled = Catalog(seed) else {
        throw AppCheckFailure("The independent price seed must be available offline")
    }
    try expect(bundled.edition == Catalog.bundled.edition && seed.models.count >= 11, "Price seed identity")
    let base = Catalog.Prices(input: 1, read: 0.1, write: 2, output: 5)
    let next = Catalog.Prices(input: 2, read: 0.2, write: 4, output: 10)
    let first = Catalog.Rate(from: nil, standard: base, long: nil)
    let second = Catalog.Rate(from: "2030-01-01", standard: next, long: .init(above: 100, prices: base))
    func catalog(_ revision: Int = 2, _ rates: [Catalog.Rate]? = nil,
                 alias: String = "example-id", date: String = "2030-01-01") -> Catalog.Document {
        let model = Catalog.Model(name: "Example", aliases: [alias], rates: rates ?? [first, second])
        return .init(schema: 1, revision: revision, published: date, models: seed.models + [model])
    }
    guard let updated = Catalog(catalog()) else { throw AppCheckFailure("Compatible pricing catalog") }
    try expect(updated.supersedes(bundled) && !bundled.supersedes(updated), "Monotonic catalog revisions")
    let day = Date(timeIntervalSince1970: 1_893_456_000)
    func event(_ when: Date, _ cached: Int = 10, model: String = "example-id") -> UsageEvent {
        UsageEvent(date: when, tokens: 100 + cached, requestID: nil, inputTokens: 90,
                   cachedTokens: cached, outputTokens: 10, cacheWriteTokens: 10, model: model)
    }
    var estimate = APIEstimate()
    let before = estimate.add(event(day.addingTimeInterval(-0.1)), prices: updated)
    let after = estimate.add(event(day), prices: updated)
    let over = estimate.add(event(day, 11, model: "Example (High)"), prices: updated)
    try expect(abs((before ?? 0) - 0.000151) < 1e-12 && abs((after ?? 0) - 0.000302) < 1e-12 &&
               abs((over ?? 0) - 0.0001511) < 1e-12 && estimate.lines.map(\.id) == ["Example"],
               "Look up each request date even on a same-model hit; long prompts include cache reads")
    let unknown = estimate.add(event(day, model: "Example preview"), prices: updated)
    let unlisted = estimate.add(event(day), prices: bundled)
    try expect(unknown == nil && unlisted == nil && estimate.unknownModelTokens == 220,
               "Do not price unknown variants or carry rates between editions")
    let variant = Catalog.Model(name: "Variant", aliases: ["example-id-max", "example-id-tiered"],
                                rates: [.init(from: second.from, standard: base, long: nil)])
    guard let expanded = Catalog(.init(schema: 1, revision: 3, published: "2030-01-01",
                                       models: catalog().models + [variant])), expanded.supersedes(updated)
    else { throw AppCheckFailure("A new catalog can price variants independently") }
    var probe = APIEstimate()
    let decorated = event(day, model: "example-id-max (High)")
    try expect(probe.add(decorated, prices: updated) == nil &&
               probe.add(decorated, prices: expanded) == before &&
               probe.add(event(day, model: "EXAMPLE-ID-TIERED-high"), prices: expanded) == before &&
               probe.lines.map(\.id) == ["Variant"] &&
               probe.add(event(day.addingTimeInterval(-1), model: "example-id-max (High)"), prices: expanded) == nil &&
               expanded.timeline(for: "example-id-preview-high") == nil,
               "Prefer the longest listed alias and never borrow a base rate before its first quote")
    try expect(expanded.timeline(for: "example-id-none")?.name == "Example" &&
               expanded.timeline(for: "Example (None)")?.name == "Example",
               "Recognize the no-reasoning variant in both client identifiers and labels")
    let restricted = Catalog(catalog(3, [second]))
    try expect(restricted?.timeline(for: "Example")?.rate(at: day.addingTimeInterval(-1)) == nil &&
               restricted?.supersedes(updated) == false, "Never extend a dated price backwards or erase a historical rate")
    let invalid = Catalog.Prices(input: -1, read: 1, write: 1, output: 1)
    try expect(Catalog(catalog(3, [second, first])) == nil &&
               Catalog(catalog(3, [second, second])) == nil &&
               Catalog(catalog(3, [.init(from: nil, standard: invalid, long: nil)])) == nil &&
               Catalog(catalog(3, alias: "GPT-6.1-SOL")) == nil &&
               Catalog(catalog(3, date: "2028-02-30")) == nil, "Reject ambiguous aliases, invalid dates, rates and history")

    // No release credentials, user records or network calls.
    let key = Curve25519.Signing.PrivateKey()
    let pinned = key.publicKey.rawRepresentation.base64EncodedString()
    func signed(_ doc: Catalog.Document) throws -> Data {
        let sig = try key.signature(for: Catalog.message(doc))
        return try JSONEncoder().encode(Catalog.Envelope(catalog: doc, signature: sig.base64EncodedString()))
    }
    let data = try signed(catalog())
    let rollback = try signed(seed)
    let changed = try signed(catalog(3, [second]))
    let wrong = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
    let altered = Data(String(decoding: data, as: UTF8.self).replacingOccurrences(of: "Example", with: "Changed").utf8)
    try expect(Catalog(signed: data, publicKey: wrong) == nil && Catalog(signed: altered, publicKey: pinned) == nil &&
               Catalog(signed: Data(repeating: 0, count: Catalog.limit + 1), publicKey: pinned) == nil,
               "Only a bounded catalog signed by the pinned key can be installed")
    let payload = try await APIPriceStore.download { request in
        try expect(request.url == APIPriceStore.url && request.httpMethod == "GET" && request.httpBody == nil &&
                   request.url?.query == nil && request.allHTTPHeaderFields == ["Accept": "application/json"],
                   "Price checks must not include model names, usage, paths or account information")
        return (data, HTTPURLResponse(url: APIPriceStore.url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
    try expect(payload == data, "The updater should pass through the signed bytes")
    do {
        _ = try await APIPriceStore.download { _ in
            (data, HTTPURLResponse(url: URL(string: "https://invalid.test/")!, statusCode: 200,
                                   httpVersion: nil, headerFields: nil)!)
        }
        throw AppCheckFailure("Unexpected redirect")
    } catch is URLError { }

    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let file = root.appendingPathComponent("pricing/prices.json")
    let suite = "price-update-tests." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { try? fm.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
    let store = APIPriceStore(file: file, publicKey: pinned)
    try expect(await store.snapshot().edition == bundled.edition, "Offline startup uses bundled prices")
    let checks = APIPriceUpdates(defaults: defaults, store: store, fetch: { data })
    var scans = 0
    let check = checks.check(automatic: true, now: day) { scans += 1 }
    let joined = checks.check(automatic: false, now: day) { scans += 1 }
    try expect(check != nil && joined == check, "Coalesce automatic and manual price checks")
    await check?.value
    try expect(scans == 1 && checks.result == .updated && checks.generation == 1 &&
               checks.check(automatic: true, now: day.addingTimeInterval(86_399), onChange: {}) == nil,
               "Refresh local usage once and do not retry on each timer tick")
    try expect(await APIPriceStore(file: file, publicKey: pinned).snapshot().edition == updated.edition,
               "Offline relaunch verifies the signed catalog")
    // The metering cache holds counts, not prices. Reprice the same local
    // requests in memory and again after restarting, without refetching usage.
    let codex = root.appendingPathComponent("codex")
    let sessions = codex.appendingPathComponent("sessions")
    try fm.createDirectory(at: sessions, withIntermediateDirectories: true)
    let log = [
        #"{"type":"session_meta","timestamp":"2029-12-31T23:59:55Z","payload":{"id":"\#(UUID().uuidString.lowercased())"}}"#,
        #"{"type":"turn_context","payload":{"model":"example-id"}}"#,
        #"{"type":"event_msg","timestamp":"2029-12-31T23:59:59Z","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":100},"last_token_usage":{"total_tokens":100,"input_tokens":90,"cached_input_tokens":10,"output_tokens":10}}}}"#,
        #"{"type":"event_msg","timestamp":"2030-01-01T00:00:00Z","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":200},"last_token_usage":{"total_tokens":100,"input_tokens":90,"cached_input_tokens":10,"output_tokens":10}}}}"#
    ]
    try Data(log.joined(separator: "\n").utf8).write(to: sessions.appendingPathComponent("example.jsonl"))
    let meters = root.appendingPathComponent("counts")
    let history = root.appendingPathComponent("usage")
    let index = LocalIndex(home: root, codexHome: codex, activityCacheDirectory: meters, usageHistoryDirectory: history)
    let asOf = day.addingTimeInterval(1)
    try fm.setAttributes([.modificationDate: asOf], ofItemAtPath: sessions.appendingPathComponent("example.jsonl").path)
    let old = await index.scan(now: asOf, agents: [.codex])
    try expect(old.profiles[.codex]?.apiEstimate.unpricedTokens == 200, "Unlisted model before price update")
    for reader in [index, LocalIndex(home: root, codexHome: codex, activityCacheDirectory: meters)] {
        let fresh = await reader.scan(now: asOf, agents: [.codex], prices: await store.snapshot())
        let detail = fresh.profiles[.codex]?.readings.compactMap(\.dollars) ?? []
        let totals = CombinedUsage(fresh, agents: [.codex])
        try expect(!totals.partial && totals.priceEdition == updated.edition && totals.week.count == 200 &&
                   abs((totals.dollars ?? 0) - 0.000393) < 1e-12 && detail.count == 2 &&
                   abs(detail[0] - 0.000131) < 1e-12 && abs(detail[1] - 0.000262) < 1e-12,
                   "Reprice cached requests by date and keep the per-session and overview totals aligned")
    }
    try fm.removeItem(at: sessions.appendingPathComponent("example.jsonl"))
    try fm.removeItem(at: meters)
    let offline = LocalIndex(home: root, codexHome: codex, usageHistoryDirectory: history)
    let saved = await offline.scan(now: asOf, agents: [.codex], prices: updated)
    let revalued = CombinedUsage(saved, agents: [.codex])
    try expect(saved.sessions.isEmpty && revalued.week.count == 200 &&
               abs((revalued.entries.first?.estimate?.retained?.dollars ?? 0) - 0.000393) < 1e-12 &&
               revalued.dollars == revalued.entries.first?.estimate?.retained?.dollars,
               "An offline price update can revalue retained counts without the original text or cache")
    for candidate in [rollback, altered, changed, Data(data.prefix(31))] {
        try expect(await store.refresh { candidate } == .rejected, "Reject stale, damaged or incompatible updates")
    }
    try expect(await store.refresh { throw URLError(.notConnectedToInternet) } == .unavailable &&
               (try Data(contentsOf: file)) == data, "Failed checks leave the last known good snapshot intact")
    let blocked = APIPriceStore(file: file.appendingPathComponent("blocked.json"), publicKey: pinned)
    let writeResult = await blocked.refresh { data }
    let afterFailure = await blocked.snapshot()
    try expect(writeResult == .saveFailed && afterFailure.edition == bundled.edition,
               "Do not activate a price table that failed to persist")
    await checks.check(automatic: false, now: day) { scans += 1 }?.value
    try expect(checks.result == .current && scans == 1, "Unchanged prices do not invalidate the usage index")
    var library = Library(refreshed: day)
    var profile = Profile()
    profile.available = true
    profile.apiEstimate = estimate
    library.profiles[.codex] = profile
    library.priceEdition = updated.edition
    let cache = root.appendingPathComponent("overview.plist")
    CombinedUsage(library, agents: [.codex]).save(at: cache)
    try expect(CombinedUsage.saved(at: cache, now: day, prices: updated.edition) != nil &&
               CombinedUsage.saved(at: cache, now: day, prices: bundled.edition) == nil,
               "Never preview costs from a different price table")
    try altered.write(to: file)
    try expect(await APIPriceStore(file: file, publicKey: pinned).snapshot().edition == bundled.edition,
               "Do not trust cached prices without rechecking their signature")
    checks.stop()
    try expect(checks.check(automatic: false, now: day) { scans += 1 } == nil,
               "Never start a background download after shutdown")
}
