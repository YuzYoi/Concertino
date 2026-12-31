import Foundation
@testable import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

@MainActor enum ConversationInspectorChecks {
    static func run() throws {
        try activityLabels()
        let session = Session(agent: .codex, uuid: UUID().uuidString, title: "Read", roots: [],
                              updated: .now, archived: false, isChild: false, isSideChat: false,
                              projectID: nil, sourceFile: URL(fileURLWithPath: "/synthetic/first"))
        let target = InspectorTarget.session(session.id, session.sourceFile, 0)
        for pixel: CGFloat in [1, 0.5] { try widths(target, pixel: pixel) }
        try navigation(session)
        try topics()
    }

    private static func widths(_ target: InspectorTarget, pixel: CGFloat) throws {
        let other = InspectorTarget.group(.init(group: UUID(), topic: nil))
        for rail in [DesignTokens.railExpandedWidth, DesignTokens.railCompactWidth] {
            var choice = InspectorLayout.Choice()
            func layout(_ window: CGFloat, for item: InspectorTarget?) -> InspectorLayout {
                InspectorLayout(window: window, rail: rail, pixel: pixel, target: item, choice: choice)
            }
            let edge = rail + 2 * pixel + 288 + 720
            let wide = layout(edge, for: target), narrow = layout(edge - pixel, for: target)
            try expect(wide.wide && wide.width == 288 && wide.isVisible(for: target) && !wide.isVisible(for: other)
                       && !narrow.wide && !narrow.visible && !layout(edge, for: nil).visible,
                       "Auto-open only when 720 points remain after the rail, inspector and both seams")
            choice.toggle(target, in: wide)
            choice.toggle(target, in: narrow)
            let opened = layout(edge - pixel, for: target)
            try expect(opened.width == 264 && !opened.overlays && !layout(edge - pixel, for: other).visible
                       && !layout(edge - pixel, for: nil).visible && !layout(edge, for: target).visible,
                       "A manually opened narrow panel belongs to one target and leaves the wide choice intact")
            choice.toggle(target, in: opened)
            choice.toggle(target, in: layout(edge, for: target))
            try expect(!layout(edge - pixel, for: target).visible && layout(edge, for: target).visible,
                       "Reopen a hidden wide panel independently of narrow mode")
        }

        let preferred: CGFloat = 332
        var choice = InspectorLayout.Choice()
        func layout(_ window: CGFloat) -> InspectorLayout {
            let rail = SidebarSizing(window: window, pixel: pixel).width(preferred)
            return InspectorLayout(window: window, rail: rail, pixel: pixel, target: target, choice: choice)
        }
        func rail() -> CGFloat {
            SidebarSizing(window: 970, pixel: pixel, minimumDetail: layout(970).minimumDetail(pixel: pixel)).width(preferred)
        }
        choice.toggle(target, in: layout(970))
        let edge = DesignTokens.railExpandedWidth + 460 + 264 + 2 * pixel
        try expect(rail() == 970 - 460 - 264 - 2 * pixel && !layout(edge).overlays && layout(edge - pixel).overlays,
                   "Temporarily limit the rail before overlaying a reader narrower than 460 points")
        choice.toggle(target, in: layout(970))
        try expect(rail() == preferred, "Closing the panel must restore the saved wide sidebar")
    }

    private static func navigation(_ session: Session) throws {
        let suite = "Inspector." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        let store = AppStore(defaults: defaults, localIndex: LocalIndex(home: home))
        let other = Session(agent: .codex, uuid: UUID().uuidString, title: session.title, roots: [],
                            updated: .now, archived: false, isChild: false, isSideChat: false,
                            projectID: nil, sourceFile: home.appendingPathComponent("second"))
        store.library.sessions = [session, other]
        store.show(session)
        let source = store.sourceGeneration, target = InspectorTarget.session(session.id, session.sourceFile, source)
        let row = Message(id: 7, isUser: true, text: "Original")
        var reader = SessionTranscriptState(sessionID: session.id)
        reader.didRead([row])
        func valid(_ message: Message) -> Bool {
            reader.permitsAction(on: message, session: session, route: nil, store: store, generation: source)
        }
        try expect(target.isCurrent(in: store) && valid(row) && reader.jump(to: row, terms: []),
                   "The live reader accepts its own source row")
        let stale = Message(id: row.id, isUser: true, text: "Old version")
        try expect(!valid(stale) && !reader.jump(to: stale, terms: []) &&
                   !InspectorTarget.session(session.id, session.sourceFile, source + 1).isCurrent(in: store),
                   "A reused message ID and a different source generation cannot authorize navigation")
        store.show(other)
        try expect(!target.isCurrent(in: store) && !valid(row), "Do not follow the previous reader's rows after a switch")
        store.show(session)
        try expect(target.isCurrent(in: store) && valid(row), "Returning to the original session restores navigation")
        var replacement = session
        replacement.sourceFile = home.appendingPathComponent("replacement")
        store.library.sessions = [replacement]
        try expect(!target.isCurrent(in: store) && !valid(row) && reader.pinnedID == row.id,
                   "Replacing the transcript invalidates old destinations without moving the reader")
    }

    private static func topics() throws {
        let topic = GroupTopic("Side")
        var profile = GroupProfile(title: "Inspector", motif: 1)
        profile.topics = [topic]
        var room = GroupRoom(profile)
        let prompts = (0..<9).map { GroupMessage(topic: topic.id, text: "Question \($0)") }
        for prompt in prompts { room.append(prompt) }
        var answer = GroupMessage(topic: topic.id, text: "Plan", replyTo: prompts.last?.id)
        answer.host = GroupHost(agent: .codex, model: "sample", effort: "medium")
        answer.proposal = GroupProposal(parts: [.init(memberID: UUID(), alias: "A", role: "", task: "Read")])
        room.append(answer)
        let main = GroupMessage(topic: nil, text: "Main")
        room.append(main)
        let side = GroupInspectorData(room: room, topic: topic.id), original = GroupInspectorData(room: room, topic: nil)
        try expect(side.plan?.id == answer.id && side.context.map(\.id) == prompts.suffix(8).map(\.id)
                   && original.plan == nil && original.context.map(\.id) == [main.id],
                   "Keep the last eight user posts and the plan within their own conversation")
        let removed = GroupInspectorData(room: room.deletingConversation(topic.id).room, topic: topic.id)
        try expect(removed.plan == nil && removed.context.isEmpty, "A deleted topic cannot inherit another topic's rows")
    }
    private static func activityLabels() throws {
        var step = TranscriptActivity.Step()
        step.files = 2
        step.searches = 3
        step.commands = 8
        try expect(TranscriptActivityView.summary(step, in: .english) ==
                   "Read 2 files, searched files 3 times, ran 8 commands", "Summarize the actual actions together")
        step.thought = true
        step.compacted = true
        for language in AppLanguage.allCases {
            let summary = TranscriptActivityView.summary(step, in: language)
            try expect(summary.contains(language.text("Thought")) && summary.contains(language.text("Context compacted"))
                       && !summary.contains("%@") && !summary.contains("0s"), "Only report a recorded duration")
        }
    }
}
