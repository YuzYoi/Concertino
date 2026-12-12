import Foundation
@testable import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

@MainActor enum SessionNavigationChecks {
    static func run() throws {
        let path = "/Projects/Example"
        let root = URL(fileURLWithPath: path)
        let project = UUID().uuidString.lowercased()
        let codex = Session(agent: .codex, uuid: UUID().uuidString.lowercased(), title: "Source", roots: [path],
                            updated: Date(), archived: false, isChild: false, isSideChat: false,
                            projectID: nil, sourceFile: root)
        var other = Session(agent: .antigravity, uuid: UUID().uuidString.lowercased(), title: "Peer", roots: [path],
                            updated: Date(), archived: false, isChild: false, isSideChat: false,
                            projectID: project, sourceFile: root, antigravityOrigin: .desktop)
        let id = SessionPair(codex.id, other.id)
        let suite = "io.github.idealstarry.concertino.check." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AppStore(defaults: defaults)
        var library = Library()
        library.sessions = [other, codex]
        library.projects = [Project(path: path, agents: [.codex, .antigravity], sessions: library.sessions)]
        store.library = library
        let route = Route.project(path)
        store.select(route)
        store.syncSplitSelection(isSplit: true)
        store.selectedSessions[route] = codex.id
        store.showLinked(other, from: codex)
        try expect(store.trail == [codex.id, other.id] && store.navigationDirection == .forward, "Split selection did not enter history")
        store.back()
        try expect(store.trail.isEmpty && store.selectedSessions[route] == codex.id && !store.canGoBack
                   && store.navigationDirection == .back,
                   "Returning to split view switched to the first row")
        store.showLinked(other, from: codex)
        store.syncSplitSelection(isSplit: false)
        store.back()
        try expect(store.trail == [codex.id], "A narrower window should restore the original detail")
        store.showLinked(other, from: codex)
        store.showLinked(codex, from: other)
        try expect(store.trail == [codex.id], "Revisiting the caller created a navigation cycle")
        store.back()
        try expect(store.trail.isEmpty && store.selectedSessions[route] == nil, "Compact back should reach the list")

        var state = SessionTranscriptState(sessionID: codex.id)
        let messages = (0..<40).map { Message(id: $0 * 3, isUser: $0.isMultiple(of: 2), text: String($0)) }
        state.didRead(messages)
        let anchor = SessionReading.Anchor(messageID: 66, fraction: 0.65)
        state.reading.anchor = anchor
        state.didRead(messages + [Message(id: 120, isUser: false, text: "new")])
        try expect(!state.reading.expanded, "A normal refresh unnecessarily expanded the transcript")
        state.didRead(messages + [120, 123, 126].map { Message(id: $0, isUser: false, text: "new") })
        var reopened = SessionTranscriptState(sessionID: codex.id)
        let peer = SessionTranscriptState(sessionID: other.id)
        try expect(reopened.reading.expanded && reopened.reading.anchor == anchor && peer.reading.anchor == nil,
                   "New replies hid the reading position or another agent inherited it")
        reopened.didFail(CocoaError(.fileReadNoPermission))
        try expect(reopened.reading.anchor == anchor, "A failed refresh should keep the bookmark")
        reopened.didRead(messages.filter { $0.id != 66 })
        try expect(reopened.reading.anchor == nil && reopened.reading.expanded, "Restoration targeted a missing message")

        func status(_ link: ProjectLinkStatus = .connected, desktop: DesktopProjectConnection? = nil,
                    turns: [AgentLoopRecord] = []) -> SessionContinuation {
            let pair = IndexedSessionPair(id, sessionsByID: [codex.id: codex, other.id: other])!
            return SessionContinuation(pair: pair, connections: [path: desktop ?? .connected(project)],
                                       links: [path: link], turns: turns)
        }
        try expect(status() == .desktop && other.clientName == "Antigravity Desktop", "Missing two-way desktop handoff")
        try expect(status(.hookIssue(.needsTrust)) == .client(path, .hookIssue(.needsTrust))
                   && status(.waitingForClients) == .client(path, .waitingForClients)
                   && status(.otherBuild(.antigravity)) == .client(path, .otherBuild(.antigravity)),
                   "A configured sidecar alone is not a ready pair")
        try expect(status(desktop: .offline(project)) == .project(path, "Offline")
                   && status(desktop: .connected("wrong")) == .differentProject,
                   "Do not recommend another project's connection")
        let turn = AgentLoopRecord(id: "turn", requestID: "request", direction: .antigravityToCodex,
                                   phase: .deliveryUnconfirmed, surface: "desktop", callerURI: other.link.absoluteString,
                                   targetURI: codex.link.absoluteString, projectPath: path, promptPreview: nil,
                                   model: nil, error: nil, startedAt: .now, updatedAt: .now)
        try expect(status(turns: [turn]) == .retry("request"), "Unknown delivery must not suggest a new send")
        other.antigravityOrigin = nil
        try expect(status() == .sourceUnknown, "An unresolved surface was treated as Desktop")
        other.antigravityOrigin = .cli
        try expect(status(desktop: .missing) == .cli && other.originalLink == nil && !other.canLink,
                   "A CLI-only target was advertised as a two-way desktop pairing")
        var cli = codex
        cli.isCodexCLI = true
        try expect(cli.clientName == "Codex CLI" && !cli.canLink, "Codex CLI identity was hidden")
    }
}
