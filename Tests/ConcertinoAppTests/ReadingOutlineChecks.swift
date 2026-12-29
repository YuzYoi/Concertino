import AppKit
import SwiftUI
@testable import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

@MainActor enum ReadingOutlineChecks {
    static func run() throws {
        let session = Session(agent: .codex, uuid: UUID().uuidString, title: "Outline", roots: [],
                              updated: .now, archived: false, isChild: false, isSideChat: false, projectID: nil,
                              sourceFile: URL(fileURLWithPath: "/dev/null"))
        var state = SessionTranscriptState(sessionID: session.id)
        var messages = (0..<64).map { Message(id: $0 * 7, isUser: $0.isMultiple(of: 2), text: "Message \($0)") }
        messages[5] = Message(id: 35, isUser: false,
                              text: String(repeating: "段落 ", count: 100) + "Ｃafé\n東京" + String(repeating: " long", count: 80))
        var reader = ResponseAnnotations.Reader()
        let input = """
        <response-annotations>
        [{"id":"row","text":"Keep the map","annotation":"Can we use it offline?"}]
        </response-annotations>

        ## My request:
        Check the saved copy.
        """
        messages[6] = Message(id: 42, isUser: true, text: input)
        messages[6].annotations = reader.read(input, isUser: true)
        state.didRead(messages)
        guard let entry = state.entry else { throw AppCheckFailure("Missing reading fixture") }
        let prompts = entry.prompts
        try expect(prompts.count == 32 && prompts.first == 0 && prompts.last == 62 &&
                   ReadingOutline.currentPrompt(in: messages, prompts: prompts, anchorID: 35) == 4 &&
                   ReadingOutline.currentPrompt(in: messages, prompts: prompts, anchorID: nil) == 62,
                   "The outline uses transcript order, including when sparse IDs point into a reply")
        let terms = MessageQuery("cafe 東京").terms
        let rows = try ReadingOutline.matches(in: messages, terms: terms)
        let excerpt = ReadingOutline.excerpt(messages[5], terms: terms)
        try expect(rows == [5] && excerpt.hasPrefix("…") && excerpt.hasSuffix("…") && excerpt.contains("Ｃafé 東京"),
                   "Find a reply inside a long message regardless of width, diacritics or case")
        let markdown = Message(id: 12, isUser: false, text: "**Open** [a file](https://example.org).\n\n| A | B |")
        try expect(ReadingOutline.excerpt(markdown, terms: ["open"]) == "Open a file." &&
                   ReadingOutline.excerpt(markdown, terms: ["example.org"]).contains("https://example.org"),
                   "Search excerpts omit Markdown decoration but keep a matching URL visible")
        let quoted = try ReadingOutline.matches(in: messages, terms: ["offline", "copy"])
        let hidden = try ReadingOutline.matches(in: messages, terms: ["response-annotations"])
        try expect(quoted == [6] && hidden.isEmpty && ReadingOutline.excerpt(messages[6], terms: []) == "Check the saved copy.",
                   "Show the actual request and search selected text without exposing its storage format")

        let earlier = state.earlierCount
        try expect(earlier > 0 && state.jump(to: messages[60], terms: []) && state.earlierCount == earlier,
                   "A recent turn should not mount older history")
        try expect(state.jump(to: messages[5], terms: terms) && state.earlierCount == 0 &&
                   state.pinnedID == 35 && state.restoring == .init(messageID: 35, fraction: 0) &&
                   state.reading.highlight?.terms == terms && state.entry?.readAt == entry.readAt,
                   "An in-session search uses the same pinned alignment without a new read")
        let stale = Message(id: 35, isUser: false, text: "Changed")
        try expect(!state.jump(to: stale, terms: []) && state.reading.highlight?.terms == terms,
                   "An expired popover destination must not move the reader or clear the current hit")
        try expect(state.jump(to: messages[2], terms: []) && state.reading.highlight == nil &&
                   SessionTranscriptState(sessionID: session.id).restoring?.messageID == 14,
                   "An outline jump clears the old hit and survives a reader remount")
        state.followLatest()
        try expect(state.reading.anchor == nil && state.pinnedID == nil, "Allow following the latest reply again")

        let doc = MessageDocument("| **Name** | Count | Note |\n| --- | ---: | --- |\n| Swift | 2 | |")
        guard case .table(var table) = doc.blocks.first else { throw AppCheckFailure("Missing table fixture") }
        try expect(table.tabSeparatedText == "Name\tCount\tNote\nSwift\t2\t", "Copy visible labels and preserve empty cells")
        table.rows[1][2] = AttributedString("first\tline\r\nsecond")
        try expect(table.tabSeparatedText.hasSuffix("\tfirst line second"), "Tabs inside a cell cannot shift the next column")

        _ = NSApplication.shared
        let navigation = ReadingNavigation(entry: entry, agentName: session.agent.name) { _, _ in }
        let child = Session(agent: .antigravity, uuid: UUID().uuidString, title: "Child", roots: [],
                            updated: session.updated, archived: true, isChild: true, isSideChat: false,
                            projectID: nil, sourceFile: session.sourceFile, antigravityOrigin: .desktop)
        var delegated = messages[0]
        delegated.isDelegatedTask = true
        let narrow = DesignTokens.minimumConversationWidth - 2 * DetailLayout.pageInset
        for language in AppLanguage.allCases {
            let agent = session.agent.name
            try expect(ReadingOutline.author(messages[0], agent: agent, in: language) == language.text("You") &&
                       ReadingOutline.author(messages[1], agent: agent, in: language) == agent &&
                       ReadingOutline.author(delegated, agent: agent, in: language) == language.text("From the parent session"),
                       "The outline and accessible message labels must distinguish the parent from the user")
            for source in [session, child] {
                let metadata = SessionMetadata(session: source).environment(\.appLanguage, language)
                for width in [narrow - ReadingHeader.portraitSize - ReadingHeader.spacing, narrow, 450, 720] {
                    let header = metadata.frame(width: width)
                    let loading = NSHostingView(rootView: header).fittingSize
                    let ready = NSHostingView(rootView: header.environment(\.readingNavigation, navigation)).fittingSize
                    try expect(loading == ready && ready.height > 0 && ready.height <= (width == 720 ? 24 : 44),
                               "Loading the outline changed the header size for \(source.clientName) at \(width) in \(language)")
                }
            }
        }
    }
}
