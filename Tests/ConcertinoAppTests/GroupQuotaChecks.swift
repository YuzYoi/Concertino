import Foundation
import SQLite3
@testable import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

@MainActor enum GroupQuotaChecks {
    static func run() async throws {
        let now = Date()
        func reading(_ group: String = "", minutes: Int = 300, used: Double = 100,
                     age: Double = 0, reset: Double? = 600) -> Quota {
            Quota(minutes: minutes, usedPercent: used, resets: reset.map { now.addingTimeInterval($0) },
                  observed: now.addingTimeInterval(-age), group: group)
        }
        try expect(GroupQuota.exhausted(reading(age: 180), at: now) &&
                   GroupQuota.exhausted(reading(minutes: 10_080), at: now), "Include both quota windows and the 180s boundary")
        for invalid in [reading(age: 180.01), reading(age: -1), reading(reset: nil), reading(reset: 0),
                        reading(reset: 18_001), reading(minutes: 60), reading(used: 99.99), reading(used: 101),
                        reading(used: .nan), reading(used: .infinity)] {
            try expect(!GroupQuota.exhausted(invalid, at: now), "Invalid or stale readings cannot block a group turn")
        }

        let suite = "GroupQuotaChecks." + UUID().uuidString
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AppStore(defaults: defaults, localIndex: LocalIndex(home: home))
        func session(_ agent: Agent) -> Session {
            let uuid = UUID().uuidString.lowercased()
            return Session(agent: agent, uuid: uuid, title: "Claude", roots: [home.path], updated: now,
                           archived: false, isChild: false, isSideChat: false, projectID: nil,
                           sourceFile: home.appendingPathComponent(uuid + ".db"))
        }
        var profile = Profile()
        profile.quotas = [reading(used: 4), reading(minutes: 10_080)]
        store.library.profiles[.codex] = profile
        try expect(GroupQuota.knownBlocked(session(.codex), store: store), "Weekly exhaustion alone blocks Codex without a plan label")

        func report(_ gemini: [Quota], _ claude: [Quota]) {
            store.acceptAntigravityReport(.init(gemini: gemini, claude: claude), manual: false) { nil }
        }
        let gemini = session(.antigravity), unknown = session(.antigravity)
        try replySettings(for: gemini)
        let primary = reading("Gemini"), secondary = reading("Claude")
        // The fixture deliberately has no step_payload column. Planner A used
        // Gemini. A newer, unrelated generation B used Claude.
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        try expect(sqlite3_open(gemini.sourceFile.path, &db) == SQLITE_OK, "Create synthetic session")
        func execute(_ sql: String) throws {
            try expect(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK, "Write synthetic model metadata")
        }
        try execute("""
            CREATE TABLE steps(idx INTEGER PRIMARY KEY, step_type, status, metadata BLOB);
            INSERT INTO steps VALUES (1,15,3,X'4a035a0161'), (2,17,3,X'4a035a0162');
            CREATE TABLE gen_metadata(idx INTEGER PRIMARY KEY, data BLOB);
            INSERT INTO gen_metadata VALUES (1,X'0a0e22035a01619a010667656d696e69'),
                                            (2,X'0a0e22035a01629a0106636c61756465');
            """)
        report([primary], [reading("Claude", used: 42)])
        try expect(!GroupQuota.knownBlocked(gemini, store: store), "The synchronous check must not load a database")
        try expect(await GroupQuota.blocked(gemini, store: store), "Match the completed reply by request ID")
        try expect(!(await GroupQuota.blocked(unknown, store: store)), "Never borrow another conversation's model")
        guard let current = store.readings(for: .antigravity, at: now).first,
              let claude = store.claudeMenuQuotas.first else {
            throw AppCheckFailure("Both reported pools should remain available for usage estimates")
        }
        try expect(current.group == "Gemini" && store.usageBudget(for: current, agent: .antigravity, at: now).displayTokens == 0,
                   "The usage page keeps the exhausted Gemini window separate")
        try execute("INSERT INTO steps VALUES (3,15,3,X'4a035a0162')")
        try expect(!(await GroupQuota.blocked(gemini, store: store)), "An in-session model change takes effect immediately")
        try expect(claude.group == "Claude" && store.usageBudget(for: claude, agent: .antigravity, at: now).percent == 58,
                   "Claude retains its own percentage when the active conversation switches models")
        report([], [secondary])
        try expect(await GroupQuota.blocked(gemini, store: store), "A Claude-only report applies to Claude")
        try expect(!(await GroupQuota.blocked(unknown, store: store)), "A missing pool is not an exhausted pool")
        var gpt = unknown
        gpt.recordedReply = .init(model: "gpt-5")
        try expect(!GroupQuota.knownBlocked(gpt, store: store), "A Claude-only report cannot block GPT")
        report([reading("Gemini", age: 181)], [reading("Claude + GPT")])
        try expect(GroupQuota.knownBlocked(gpt, store: store) && !GroupQuota.knownBlocked(unknown, store: store),
                   "Shared GPT quota applies, but stale Gemini evidence cannot block an unknown model")
        report([primary], [secondary])
        try expect(GroupQuota.knownBlocked(unknown, store: store), "Both live, exhausted pools block an unknown model")
        store.acceptAntigravityReport(nil, manual: false) { nil }
        try expect(!(await GroupQuota.blocked(gemini, store: store)), "Cached quotas cannot block after a failed refresh")
    }

    private static func replySettings(for session: Session) throws {
        for lang in AppLanguage.allCases {
            try expect(Set(["xhigh", "max", "ultra"].map(lang.replyEffort)).count == 3,
                       "Extra high, Max and Ultra need distinct menu labels in \(lang)")
        }
        var thread = session
        thread.recordedReply = .init(model: "gemini-4-neon", effort: "high")
        let previous = ReplyCatalog.Model(id: "gemini-4-neon", title: "Old name", efforts: ["low", "high"], requiredEffort: nil)
        let refreshed = ReplyCatalog.Model(id: previous.id, title: "New name", efforts: ["low"], requiredEffort: "low")
        let live = ReplyCatalog(models: [refreshed], modes: [], currentModel: previous.id, currentEffort: nil)
        var draft = ReplySelection(model: previous)
        let summary = ReplySummary(session: thread, recorded: nil, catalog: live, selection: draft)
        try expect(summary.model == refreshed.title && summary.inheritedEffort == nil &&
                   summary.effectiveModel?.requiredEffort == "low" && draft.options == ReplyOptions(model: previous.id),
                   "A refreshed model must not advertise an inherited level it dropped or change the draft")
        draft.chooseEffort("low", for: .antigravity, using: summary.effectiveModel)
        try expect(draft.options == ReplyOptions(model: previous.id, effort: "low"),
                   "Picking the refreshed variant must use its current capabilities")
    }
}

#if !CONCERTINO_PORTABLE_TEST
import XCTest

final class GroupQuotaTests: XCTestCase {
    @MainActor func testOriginalSessionPools() async throws { try await GroupQuotaChecks.run() }
}
#endif
