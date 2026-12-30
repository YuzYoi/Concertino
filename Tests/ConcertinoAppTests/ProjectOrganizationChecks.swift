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
        let initialRoute = store.route
        try expect(store.expandedFolders == [a], "Only the first project is expanded for a new library")
        store.toggleFolder(a)
        for path in [a, b] {
            store.toggleFolder(path)
            try expect(store.expandedFolders == [path] && store.route == initialRoute && !store.canGoBack,
                       "Opening a folder only reveals its sessions, regardless of client count")
            store.toggleFolder(path)
            try expect(store.expandedFolders.isEmpty && store.route == initialRoute && !store.canGoBack,
                       "Closing a folder leaves the current page and history alone")
        }
        store.readFromTree(first, in: .project(a))
        store.toggleFolder(a)
        store.toggleFolder("")
        try expect(store.expandedFolders == [""] && store.activeReaderID == first.id && store.route == .project(a),
                   "Closing a project or toggling Standalone must keep the current reader")
        store.toggleFolder(b)
        try expect(store.expandedFolders == [b, ""] && store.activeReaderID == first.id && store.route == .project(a),
                   "Expanding another project keeps the current reader")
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
        store.readFromTree(second, in: .project(b), revealInSidebar: false)
        try expect(store.initialProjectPopoverFolders() == [b] && store.expandedFolders.isEmpty,
                   "The compact picker can reveal only its current project without writing sidebar state")
        store.openDetail(.insights)
        try expect(store.routeHistory.last == .project(b), "The current project should be in the back stack")
        store.applyScannedLibrary(library)
        store.back()
        try expect(store.route == .project(b) && !store.canGoBack && store.activeReaderID == second.id,
                   "Back must restore the selected conversation after another client disappears")
        store.library = paired
        store.openSettings(.general)
        store.applyScannedLibrary(library)
        store.closeProductPage()
        try expect(store.route == .project(b) && store.activeReaderID == second.id,
                   "A refresh behind settings preserves the open conversation")
        let ungrouped = store.sessionList(for: .chats, treeFilter: store.treeFilter)
        try expect(ungrouped.rows.map(\.id) == [alone.id], "Standalone lists sessions directly even with all folders closed")
        store.readFromTree(alone, in: .chats, revealInSidebar: false)
        try expect(store.route == .chats && store.activeReaderID == alone.id &&
                   store.initialProjectPopoverFolders().isEmpty && store.expandedFolders.isEmpty,
                   "Opening a standalone session changes neither the full sidebar nor the project picker")
        store.readFromTree(first, in: .project(a), revealInSidebar: false)
        try expect(store.activeReaderID == first.id && store.expandedFolders.isEmpty,
                   "Opening a session from a popover must preserve the full sidebar")
        store.toggleFolder(a)
        try expect(store.expandedFolders == [a] && store.route == .project(a) && store.activeReaderID == first.id,
                   "Expanding the active folder keeps the conversation chosen from the popover")
        store.renameProject(a, name: "  Strings  ")
        store.mergeProject(b, into: a)
        try expect(store.route == .project(a) && store.treeLabel(a) == "Strings" && store.treeLabel(b) == "Strings" &&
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
                   reloaded.linked(to: alone).count == 1, "Restore organization and links on relaunch")
        reloaded.separateProject(b)
        reloaded.moveSession(alone.id, to: b)
        try expect(reloaded.tree.list(b).contains(alone) && !reloaded.tree.list("").contains(alone) &&
                   reloaded.sessionProject(for: alone, route: .project(b)) == nil &&
                   reloaded.sessionsByID[alone.id]?.roots == [], "Moving a chat cannot grant access to its target")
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
