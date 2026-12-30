import AppKit
@testable import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

@MainActor enum ProjectOrganizationChecks {
    static func run() throws {
        let suite = "io.github.idealstarry.project-test." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let a = "/Projects/A", b = "/Projects/B"
        func chat(_ agent: Agent, _ name: String, _ path: String?) -> Session {
            Session(agent: agent, uuid: UUID().uuidString.lowercased(), title: name, roots: path.map { [$0] } ?? [],
                    updated: Date(), archived: false, isChild: false, isSideChat: false,
                    projectID: agent == .antigravity ? UUID().uuidString.lowercased() : nil,
                    sourceFile: URL(fileURLWithPath: "/dev/null"), isProjectless: path == nil,
                    antigravityOrigin: agent == .antigravity ? .desktop : nil,
                    codexDirectory: agent == .codex ? (path ?? "/Projects") : nil,
                    codexProjectID: agent == .codex && path != nil ? "a" : nil)
        }
        let first = chat(.codex, "Alpha", a), second = chat(.antigravity, "Beta", b)
        let alone = chat(.codex, "Standalone", nil), peer = chat(.antigravity, "Other", a)
        var library = Library()
        library.sessions = [peer, alone, second, first]
        library.projects = [Project(path: a, agents: [.codex, .antigravity], sessions: [peer, first]),
                            Project(path: b, agents: [.antigravity], sessions: [second])]
        library.codexProjectIDs = [a: ["a"], b: ["b"]]
        for agent in Agent.allCases {
            var profile = Profile()
            profile.available = true
            library.profiles[agent] = profile
        }
        let store = AppStore(defaults: defaults)
        store.library = library
        store.syncSplitSelection(isSplit: true)
        let initialFolders = store.expandedFolders
        store.openProject(a, designer: first)
        try expect(store.route == .ensemble(a) && store.ensemble.selectedSession == first.id &&
                   store.activeReaderID == nil && store.ensemble.run == nil, "Only the named project opens, without a send")
        store.ensemble.draft = "A only"
        store.openProject(b, designer: second)
        try expect(store.route == .ensemble(a) && store.ensemble.selectedSession == first.id &&
                   store.ensemble.draft == "A only", "A single-source folder cannot start a Designer draft")
        store.openProject(b)
        var prepared = false
        store.openDetail(.ensemble(b)) { _ in prepared = true }
        store.select(.ensemble(b), recordHistory: true)
        store.route = .ensemble(b)
        try expect(!prepared && store.route == .ensemble(a) && store.ensemble.path == a &&
                   store.ensemble.draft == "A only" && store.ensemble.selectedSession == first.id && !store.canGoBack,
                   "A registered directory without both sessions cannot replace the current workspace or prepare a draft")
        store.openProject(a)
        try expect(store.ensemble.draft == "A only" && store.ensemble.selectedSession == first.id &&
                   store.expandedFolders == initialFolders,
                   "Restore the right Designer draft without changing the initial sidebar disclosure")
        store.readFromTree(first, in: .project(a))
        store.toggleFolder(a)
        store.toggleFolder("")
        try expect(store.expandedFolders == [""] && store.activeReaderID == first.id && store.route == .project(a),
                   "Closing a project or toggling Standalone must keep the current reader")
        store.toggleFolder(b)
        try expect(store.expandedFolders == [b, ""] && store.activeReaderID == first.id &&
                   store.route == .project(a) && store.ensemble.path == a && store.ensemble.draft == "A only",
                   "Expanding another project keeps the current reader and Designer draft")
        let reopened = AppStore(defaults: defaults)
        reopened.library = library
        try expect(reopened.expandedFolders == [b, ""], "Remember each folder independently, including Standalone")
        store.toggleFolder("")
        store.toggleFolder(b)
        try expect(store.expandedFolders.isEmpty && store.activeReaderID == first.id && store.route == .project(a),
                   "Collapsing another project also keeps the current reader")
        var paired = library
        let partner = chat(.codex, "Partner", b)
        paired.projects[1] = Project(path: b, agents: [.codex, .antigravity], sessions: [partner, second])
        paired.sessions.append(partner)
        store.library = paired
        store.openProject(b)
        try expect(store.expandedFolders.isEmpty && store.route == .ensemble(b) && store.ensemble.draft.isEmpty,
                   "The music note opens a collapsed project's own workspace without expanding it")
        store.toggleFolder(a)
        try expect(store.expandedFolders == [a] && store.route == .ensemble(b) && store.ensemble.path == b,
                   "Expanding a different project keeps the visible Ensemble workspace")
        store.toggleFolder(a)
        try expect(store.expandedFolders.isEmpty && store.route == .ensemble(b),
                   "Closing an expanded project must leave Ensemble visible")
        try expect(store.initialProjectPopoverFolders() == [b] && store.expandedFolders.isEmpty,
                   "The compact picker can reveal only its current project without writing sidebar state")
        store.ensemble.draft = "Private B"
        store.openDetail(.insights)
        try expect(store.routeHistory.last == .ensemble(b), "A valid workspace should be in the back stack")
        store.applyScannedLibrary(library)
        store.back()
        try expect(store.route == .insights && !store.canGoBack && store.ensemble.draft == "Private B",
                   "Back must skip a workspace that lost a desktop session without destroying its draft")
        store.library = paired
        store.openProject(b)
        store.openSettings(.general)
        store.applyScannedLibrary(library)
        store.closeProductPage()
        try expect(store.route == .project(b) && store.ensemble.path == b && store.ensemble.draft == "Private B",
                   "A refresh behind settings leaves the reader available without a stale workspace")
        let ungrouped = store.sessionList(for: .chats, treeFilter: store.treeFilter)
        try expect(ungrouped.rows.map(\.id) == [alone.id], "Standalone lists sessions directly even with all folders closed")
        store.readFromTree(alone, in: .chats, revealInSidebar: false)
        try expect(store.route == .chats && store.activeReaderID == alone.id &&
                   store.initialProjectPopoverFolders().isEmpty && store.expandedFolders.isEmpty,
                   "Opening a standalone session changes neither the full sidebar nor the project picker")
        store.readFromTree(first, in: .project(a), revealInSidebar: false)
        try expect(store.activeReaderID == first.id && store.expandedFolders.isEmpty,
                   "Opening a session from a popover must preserve the full sidebar")
        store.openProject(a)
        try expect(store.expandedFolders.isEmpty && store.ensemble.draft == "A only",
                   "The compact Ensemble shortcut must not expand a collapsed folder or lose its draft")
        store.toggleFolder(a)
        try expect(store.expandedFolders == [a] && store.route == .ensemble(a) && store.ensemble.draft == "A only",
                   "Expanding a project leaves its current workspace and draft intact")
        store.readFromTree(first, in: .project(a))
        store.openProject(a)
        try expect(store.route == .ensemble(a) && store.expandedFolders == [a] &&
                   store.ensemble.draft == "A only" && store.ensemble.selectedSession == first.id &&
                   store.activeReaderID == nil,
                   "One click on the project note returns from a session without folding the project or losing its draft")
        store.readFromTree(first, in: .project(a))
        store.renameProject(a, name: "  Strings  ")
        store.mergeProject(b, into: a)
        store.openProject(b)
        try expect(store.route == .project(a) && store.ensemble.path == a && store.activeReaderID == first.id,
                   "A merged project must not borrow the workspace of its last active sibling")
        try expect(store.treeLabel(a) == "Strings" && store.treeLabel(b) == "Strings" &&
                   store.tree.projects.count == 1 && store.tree.list(a).count == 3 &&
                   store.sessionsByID[second.id]?.roots == [b] && store.activeReaderID == first.id,
                   "Merging presentation must not change source ownership or the current reader")
        store.moveSession(first.id, to: "")
        try expect(store.route == .chats && store.activeReaderID == first.id &&
                   store.tree.list("").count == 2 && !store.tree.list(a).contains(first),
                   "Move to Standalone must keep the same reader and have only one row")
        store.setLinked(true, between: alone, and: second)
        let navigation = store.linked(to: alone)
        try expect(navigation.count == 1 && navigation.first?.readingOnly == true &&
                   store.pairs.isEmpty && SessionLinks.pairs(in: defaults).isEmpty &&
                   store.tree.list("").contains(alone), "Link and Move must be independent of each other and of MCP")
        if let pair = navigation.first {
            try expect(SessionContinuation(pair: pair, connections: [:], links: [:], turns: []) == .readingOnly,
                       "A reading link must never be a handoff target")
        }
        let reloaded = AppStore(defaults: defaults)
        reloaded.library = library
        try expect(reloaded.treeLabel(b) == "Strings" && reloaded.tree.list("").contains(first) &&
                   reloaded.linked(to: alone).count == 1 && reloaded.ensemble.draft.isEmpty,
                   "Restore organization and links on relaunch, never a transient brief")
        reloaded.separateProject(b)
        reloaded.moveSession(alone.id, to: b)
        try expect(reloaded.tree.list(b).contains(alone) && !reloaded.tree.list("").contains(alone) &&
                   reloaded.sessionProject(for: alone, route: .project(b)) == nil &&
                   reloaded.ensembleProject(at: b)?.ready == false, "Moving a chat cannot grant access to its target")
        reloaded.setLinked(false, between: alone, and: second)
        reloaded.undoOrganization()
        try expect(reloaded.tree.list("").contains(alone) && !reloaded.isLinked(alone, second),
                   "Undo should restore placement without reviving a removed link")
        reloaded.moveSession(first.id, to: b)
        reloaded.readFromTree(first, in: .project(b))
        reloaded.moveSession(first.id, to: nil)
        try expect(reloaded.tree.list(a).contains(first) && reloaded.route == .project(a) &&
                   reloaded.sessionsByID[first.id]?.link == first.link, "Restoring a chat must preserve its deep link")
        let old = reloaded.organization
        reloaded.renameProject(a, name: "Other name")
        defaults.set(Data("bad".utf8), forKey: ProjectOrganization.key)
        try expect(ProjectOrganization.load(defaults) == old, "Use the previous valid snapshot after corruption")
        try checkClient(first, second, b, library)
    }

    private static func checkClient(_ first: Session, _ second: Session, _ b: String, _ library: Library) throws {
        guard let op = CodexProjectMove(session: first, destination: b, library: library) else {
            try expect(false, "A desktop Codex conversation should support a unique destination")
            return
        }
        var ambiguous = library
        ambiguous.codexProjectIDs[b] = ["b", "other"]
        try expect(CodexProjectMove(session: first, destination: b, library: ambiguous) == nil &&
                   CodexProjectMove(session: second, destination: b, library: library) == nil,
                   "Never guess ambiguous registrations or apply Codex changes to Antigravity")
        var writes = 0, reads = 0
        let expected: [String: Any] = ["id": "b", "roots": [["path": b]]]
        func snapshot(_ id: String, status: String = "idle") -> [String: Any] {
            ["thread": ["id": first.uuid, "cwd": first.codexDirectory!, "projectId": id, "status": ["type": status]]]
        }
        for status in ["active", "idle"] {
            do {
                try op.apply { method, _ in
                    if method == "project/read" { return ["project": expected] }
                    if method == "thread/metadata/update" { writes += 1 }
                    return snapshot(status == "active" ? "a" : "other", status: status)
                }
                try expect(false, "Reject active and externally moved sources")
            } catch CodexProjectMove.Failure.changed {}
        }
        try expect(writes == 0, "No write during validation")
        try op.apply { method, params in
            if method == "project/read" { return ["project": expected] }
            if method == "thread/metadata/update" {
                try expect(params["projectId"] as? String == "b" && params["threadId"] as? String == first.uuid &&
                           params.count == 2, "Only project ID may be changed")
                writes += 1
            } else { reads += 1 }
            return snapshot(writes == 0 ? "a" : "b")
        }
        try expect(writes == 1 && reads == 2, "A single metadata update requires a successful read-back")
    }
}
