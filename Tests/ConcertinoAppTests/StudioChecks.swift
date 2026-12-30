import Foundation
@testable import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
import XCTest
@testable import Concertino
#endif

@MainActor enum StudioChecks {
    static func run() throws {
        try preparedDraft()
        try history()
        let limit = String(repeating: "音", count: 16_000)
        try expect(StudioDraft.isValid(limit) && !StudioDraft.isValid(limit + "a") &&
                   !StudioDraft.isValid(" \n") && !StudioDraft.isValid("a\0b"),
                   "Check the UTF-8 request limit, empty prompts and embedded NULs before handoff")
    }

    private static func preparedDraft() throws {
        let suite = "io.github.idealstarry.concertino.studio-test." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let first = root.appendingPathComponent("A").path, second = root.appendingPathComponent("B").path
        let store = AppStore(defaults: defaults, localIndex: LocalIndex(home: root))
        var library = Library()
        library.projects = [first, second].map { path in
            let sessions = Agent.allCases.map { agent in
                Session(agent: agent, uuid: UUID().uuidString.lowercased(), title: "Private title", roots: [path],
                        updated: Date(), archived: false, isChild: false, isSideChat: false,
                        projectID: agent == .antigravity ? UUID().uuidString.lowercased() : nil,
                        sourceFile: root.appendingPathComponent(UUID().uuidString),
                        antigravityOrigin: agent == .antigravity ? .desktop : nil,
                        codexDirectory: agent == .codex ? path : nil)
            }
            return Project(path: path, agents: Set(Agent.allCases), sessions: sessions)
        }
        library.sessions = library.projects.flatMap(\.sessions)
        for agent in Agent.allCases {
            var profile = Profile()
            profile.available = true
            library.profiles[agent] = profile
        }
        store.library = library
        store.mergeProject(second, into: first)
        let old = library.projects[0].sessions[0], previous = library.projects[1].sessions[1]
        store.openProject(first, designer: old)
        store.ensemble.draft = "Keep this private"
        guard let shared = store.ensembleDraftProject(at: first, designer: old),
              let id = shared.reference(for: .antigravity)?.projectID else {
            throw AppCheckFailure("The shared original folder must accept its own Designer")
        }
        var changed = old
        changed.codexProjectID = UUID().uuidString
        try expect(shared.matchesConnection(.connected(id)) && !shared.matchesConnection(.available(id)) &&
                   !shared.matchesConnection(.connected(UUID().uuidString)) &&
                   store.ensembleDraftProject(at: first, designer: changed) == nil &&
                   store.ensembleDraftProject(at: first, designer: previous) == nil,
                   "A connection or Designer from another native project cannot authorize a send")
        store.openProject(second)
        try expect(store.route == .ensemble(second) && store.ensemble.path == second &&
                   store.ensemble.draft.isEmpty && store.ensemble.selectedSession == nil,
                   "Merged folders must not reopen a sibling's active workspace or carry over its draft")
        store.openProject(first)
        for missing in Agent.allCases {
            var reduced = library
            let kept = library.projects[0].sessions.filter { $0.agent != missing }
            reduced.projects[0] = Project(path: first, agents: Set(kept.map(\.agent)), sessions: kept)
            reduced.sessions = reduced.projects.flatMap(\.sessions)
            store.library = reduced
            store.openEnsembleDraft("Do not insert", at: first)
            try expect(store.route == .project(first) && store.canCollaborate && store.ensembleDraftProject(at: first) == nil &&
                       store.ensembleDraftProject(at: second) != nil &&
                       store.alert == "The calling project or session link has changed.",
                       "A different folder in the same sidebar group cannot supply a missing desktop conversation")
            store.alert = nil
            reduced = library
            reduced.profiles[missing] = nil
            store.library = reduced
            try expect(store.ensembleProject(at: first)?.ready == true && store.ensembleDraftProject(at: first) == nil,
                       "A stale session index cannot stand in for a missing data source")
            store.library = library
            store.openProject(first)
            try expect(store.ensembleDraftProject(at: first) != nil &&
                       store.ensemble.selectedSession == old.id && store.ensemble.draft == "Keep this private" &&
                       store.ensemble.run == nil,
                       "Restore the unsent draft and its destination when both desktop conversations return")
        }
        store.openProject(second, designer: previous)
        let entry = store.homeRoute
        store.openHome()
        let folders = store.expandedFolders
        let brief = "Review only the public example.\nKeep all files unchanged."
        store.openEnsembleDraft(brief, at: second)
        try expect(store.route == .ensemble(second) && store.ensemble.path == second &&
                   store.ensemble.draft == brief && store.ensemble.selectedSession == nil &&
                   store.ensemble.chosenDesigner == previous.agent && store.ensemble.draftNeedsReview &&
                   store.expandedFolders == folders && store.ensemble.run == nil,
                   "Prepare only the visible brief in its original folder, with no inherited conversation or send")
        store.openInLibrary(previous.id, rememberRoute: true)
        try expect(store.activeReaderID == previous.id, "A recent conversation must open in the reader")
        store.back()
        try expect(store.route == .ensemble(second) && store.ensemble.draft == brief &&
                   store.ensemble.selectedSession == nil && store.ensemble.run == nil,
                   "Reading a previous conversation must not import it or arm a reply")
        store.openEnsembleDraft(brief, at: second)
        try expect(store.alert == nil && store.ensemble.selectedSession == nil && store.ensemble.draftNeedsReview,
                   "Reopening an unchanged, unsent brief is harmless")
        store.back()
        try expect(store.route == entry && store.trail.isEmpty && !store.canGoBack,
                   "Preserve the entry route across a draft and reader visit")
        store.openEnsembleDraft("Do not overwrite", at: first)
        try expect(store.alert != nil && store.ensemble.draft == "Keep this private" &&
                   store.ensemble.selectedSession == old.id && !store.ensemble.draftNeedsReview && store.ensemble.run == nil,
                   "Preserve a conflicting draft, its Designer and its original source")
        store.alert = nil
        store.openEnsembleDraft("Keep this private", at: first)
        try expect(store.alert != nil && store.ensemble.selectedSession == old.id &&
                   !store.ensemble.draftNeedsReview && store.ensemble.run == nil,
                   "Matching an existing private reply must not turn it into a handoff")
        for (text, path) in [("", second), (brief, ""), (brief, "/absent"), ("bad\0draft", second)] {
            store.alert = nil
            store.openEnsembleDraft(text, at: path)
            try expect(store.alert != nil && store.ensemble.path == first && store.ensemble.draft == "Keep this private",
                       "Do not switch folders when the brief or the original path is invalid")
        }
        store.select(.ensemble(second))
        try expect(store.ensemble.draft == brief && store.ensemble.draftNeedsReview,
                   "A handoff remains protected after visiting another folder")
        store.ensemble.draft += " Keep it short."
        store.ensemble.chooseDesigner(.codex)
        try expect(store.ensemble.draftNeedsReview && !store.ensemble.prepareHandoff(brief, at: first),
                   "Editing or changing Designer must not remove review or assign this draft to another project")
        store.ensemble.draft = ""
        try expect(!store.ensemble.draftNeedsReview, "Clearing the draft forgets its handoff source")
        store.ensemble.draft = brief
        store.alert = nil
        store.openEnsembleDraft(brief, at: second)
        try expect(store.alert != nil && !store.ensemble.draftNeedsReview && store.ensemble.draft == brief,
                   "Matching manually typed text does not authorize replacing an existing local draft")
        store.select(.ensemble(first))
        store.alert = nil
        store.ensemble.suspendForQuit()
        store.openEnsembleDraft(brief, at: second)
        try expect(store.alert != nil && store.ensemble.path == first && store.ensemble.run == nil,
                   "A handoff during quit must not change the running application")
    }

    private static func history() throws {
        let flow = EnsembleFlow(stage: .stopped, designer: .codex, steps: [
            .init(role: .worker, client: .antigravity, after: [], state: .done, relayed: false),
            .init(role: .qc, client: .codex, after: [.worker], state: .stopped, relayed: true)
        ])
        let plan = try EnsemblePlan(reply: "- [Worker] Work\n- [QC after Worker] Verify")
        let record = EnsembleRecord(id: UUID(), started: Date(), flow: flow, goal: "Review layout",
                                    plan: plan, results: [.worker: "Private output"], final: "")
        let restored = try JSONDecoder().decode(EnsembleRecord.self, from: JSONEncoder().encode(record))
        try expect(restored == record && restored.flow.completedCount == 1 &&
                   restored.matchesRequest("  LAYOUT ") && restored.matchesRequest("") &&
                   !restored.matchesRequest("private") && !restored.matchesRequest("Verify"),
                   "Only count actual results and filter by the original request without searching private output")
        let peer = EnsembleRecord(id: UUID(), started: Date(), flow: flow, goal: "Check the map",
                                  plan: plan, results: [:], final: "")
        try concurrentHistory([record, peer])
    }

    private static func concurrentHistory(_ records: [EnsembleRecord]) throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        for index in 0..<8 {
            let archive = EnsembleHistory(path: "/Atlas", projectID: "studio", root: root.appendingPathComponent("\(index)"))
            DispatchQueue.concurrentPerform(iterations: records.count) { number in
                try? archive.save(records[number])
            }
            try expect(try Set(archive.read().map(\.id)) == Set(records.map(\.id)),
                       "Concurrent first saves must both survive, even when the archive folder is new")
        }
        let unsafe = root.appendingPathComponent("shared")
        try files.createDirectory(at: unsafe, withIntermediateDirectories: false)
        try files.setAttributes([.posixPermissions: 0o750], ofItemAtPath: unsafe.path)
        try expect((try? withEnsembleLock(unsafe) { true }) == nil,
                   "An existing group-readable lock folder must still be refused")
        let alias = root.appendingPathComponent("alias")
        try files.createSymbolicLink(at: alias, withDestinationURL: root)
        try expect((try? withEnsembleLock(alias) { true }) == nil,
                   "A symbolic link must never substitute for the lock directory")
    }
}

#if !CONCERTINO_PORTABLE_TEST
final class StudioTests: XCTestCase {
    @MainActor func testStudio() throws { try StudioChecks.run() }
}
#endif
