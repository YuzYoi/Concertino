import AppKit
import SwiftUI
import WebKit
@testable import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

@MainActor enum ConversationReadingChecks {
    static func run() async throws {
        try ReadingOutlineChecks.run()
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try codexQuestionReplies()
        try documents()
        try tableLayout()
        try transcriptLayout()
        try scrollRouting()
        try await previewVisibility()
        try await attachments(in: home)
        try files(in: home)
        try positions()
        try readingLine()
        try await followingDuringResize()
        try composerKeys()
        try await delivery(in: home)
        try await render()
    }

    private static func codexQuestionReplies() throws {
        let open = "<send_user_message_question_reply>", close = "</send_user_message_question_reply>"
        let first = #"{"questionItemId":"[\"request_user_input_async\",\"fixture\",0]","question":"明天的会议改到几点？","answer":"下午三点"}"#
        let second = #"{"questionItemId":"[\"request_user_input_async\",\"fixture\",1]","question":"**Which, \"A\" or B?**","answer":"[A](file:///example)\n<B>"}"#
        func wrapped(_ rows: String) -> String { open + "\n[" + rows + "]\n" + close }
        func parsed(_ text: String) -> CodexQuestionReply? {
            CodexQuestionReply(Message(id: 1, isUser: true, text: text), agent: .codex)
        }
        let raw = wrapped(first), user = Message(id: 1, isUser: true, text: raw)
        try expect(parsed(raw)?.plainText == "明天的会议改到几点？\n下午三点" && user.displayText == raw,
                   "Decode complete Codex replies without changing the source message")
        try expect(parsed(raw).flatMap { SessionQuote.inserting($0.plainText, into: "好") } ==
                   "> 明天的会议改到几点？\n> 下午三点\n\n好", "Quote the displayed answer without its transport envelope")
        let many = wrapped(first + "," + second)
        guard let reply = parsed(many) else { return try expect(false, "Multiple prompt replies should be visible") }
        try expect(reply.plainText == "明天的会议改到几点？\n下午三点\n\n**Which, \"A\" or B?**\n[A](file:///example)\n<B>",
                   "Keep reply order, newlines and literal markup")
        try expect(CodexQuestionReply(user, agent: .antigravity) == nil &&
                   CodexQuestionReply(Message(id: 2, isUser: false, text: raw), agent: .codex) == nil,
                   "Other clients and assistant examples must remain untouched")
        for invalid in [wrapped(""), wrapped("{}"), wrapped(first + ",{}"), wrapped(#"{"question":"Q","answer":"A"}"#),
                        raw.replacingOccurrences(of: "request_user_input_async", with: "other"),
                        raw.replacingOccurrences(of: #""answer":"下午三点""#, with: #""answer":42"#),
                        raw.replacingOccurrences(of: "下午三点", with: " "), String(raw.dropLast()),
                        "Note\n" + raw, raw + "\nNote", raw + raw, "    " + raw, "~~~json\n" + raw + "\n~~~"] {
            try expect(parsed(invalid) == nil, "Do not partially decode examples, prose or malformed replies")
        }
        let view = CodexQuestionReply.Content(reply: reply, terms: [], typography: TranscriptTypography(windowWidth: 970))
        let size = NSHostingView(rootView: view).fittingSize
        let narrow = NSHostingView(rootView: view.frame(width: 88)).fittingSize
        try expect(size.height > 64 && narrow.height > size.height, "Every question and answer must wrap inside the bubble")
    }

    private static func composerKeys() throws {
        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 280, height: 60))
        var sends = 0
        func handled(_ modifiers: EventModifiers = [], repeating: Bool = false, enabled: Bool = true) -> Bool {
            let result = ComposerReturn.handle(in: editor, modifiers: modifiers, repeating: repeating,
                                               enabled: enabled) { sends += 1 }
            if case .handled = result { return true }
            return false
        }
        editor.string = "a替换b"
        editor.setSelectedRange(NSRange(location: 1, length: 2))
        try expect(handled(.shift) && editor.string == "a\nb" && sends == 0,
                   "Shift-Return inserts one newline at the selection")
        try expect(handled() && handled(repeating: true) && handled(enabled: false) && sends == 1,
                   "Only the initial enabled Return sends")
        try expect(!handled(.command) && !handled(.option) && !handled(.control) && sends == 1,
                   "Leave modified editor commands and the send shortcut to AppKit")
        for candidate in ["拼音", "にほん"] {
            editor.setMarkedText(candidate, selectedRange: NSRange(location: candidate.utf16.count, length: 0),
                                 replacementRange: NSRange(location: NSNotFound, length: 0))
            try expect(editor.hasMarkedText() && !handled() && !handled(.shift) && sends == 1,
                       "A marked candidate must not be submitted or replaced by a newline")
            editor.unmarkText()
        }
    }

    private static func attachments(in home: URL) async throws {
        guard let context = CGContext(data: nil, width: 1200, height: 500, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let bitmap = context.makeImage(),
              let png = NSBitmapImageRep(cgImage: bitmap).representation(using: .png, properties: [:]) else {
            throw AppCheckFailure("Prepare an embedded image")
        }
        let session = Session(agent: .codex, uuid: UUID().uuidString, title: "Attachments", roots: [],
                              updated: Date(), archived: false, isChild: false, isSideChat: false, projectID: nil,
                              sourceFile: home.appendingPathComponent("images.jsonl"))
        let sources = ["data:image/png;base64," + png.base64EncodedString(), "data:image/png;base64,AQID"]
        let parts = sources.map { ["type": "input_image", "image_url": $0] }
        let data = try JSONSerialization.data(withJSONObject: ["type": "response_item", "payload": [
            "type": "message", "role": "user", "content": parts
        ]])
        try data.write(to: session.sourceFile)
        let snapshot = try TranscriptSnapshot.load(session)
        guard let files = snapshot.messages.first?.annotations?.attachments, files.count == 2 else {
            throw AppCheckFailure("Keep image-only messages and the order of their attachments")
        }
        let small = await TranscriptPictures.shared.load(files[0], preview: false)
        let full = await TranscriptPictures.shared.load(files[0], preview: true)
        let invalid = await TranscriptPictures.shared.load(files[1], preview: true)
        try expect(small?.width == 600 && small?.height == 250 && full?.width == 1200 && full?.height == 500 &&
                   invalid == nil, "Bound thumbnail resolution, preserve the enlarged image and reject invalid data")
        let single = try JSONSerialization.data(withJSONObject: ["type": "response_item", "payload": [
            "type": "message", "role": "user", "content": [parts[0]]
        ]])
        try single.write(to: session.sourceFile)
        let refreshed = try TranscriptSnapshot.load(session, cached: snapshot)
        let unchanged = try TranscriptSnapshot.load(session, cached: refreshed)
        try expect(!refreshed.isSameRevision(as: snapshot) && unchanged.isSameRevision(as: refreshed),
                   "Skip unchanged scans, never skip a replaced transcript")
        let photo = refreshed.messages.first?.annotations?.attachments.first
        try expect(photo?.imageSize?.width == 1200 && photo?.imageSize?.height == 500 &&
                   files[0].imageSize == nil && files[0].imageData() == nil,
                   "Reserve the exact screenshot size before decoding, retaining fixed grid cells and rejecting stale records")
        try expect(MessageAttachment.Record.pngSize(sources[1]) == nil &&
                   MessageAttachment.Record.pngSize("https://example.invalid/clipboard.png") == nil,
                   "A malformed or remote image cannot supply a layout hint")
    }

    private static func documents() throws {
        let document = MessageDocument("""
        ## Reading

        **Decision** and *evidence*
        second line

        > Quote

        1. One
        2. Two

        | Entry | Count |
        | --- | ---: |
        | Atlas | 2 |

        ```swift
        print("Hello")
        ```

        ```html
        <button>Go</button>
        ```
        """)
        var headings = 0, quotes = 0, tables = 0, code = 0, previews = 0, softBreaks = 0
        var markers: [String] = []
        for block in document.blocks {
            switch block {
            case .paragraph(let paragraph):
                if paragraph.heading == 2 { headings += 1 }
                if paragraph.quotation { quotes += 1 }
                if let marker = paragraph.marker { markers.append(marker) }
                if String(paragraph.content.characters).contains("evidence\nsecond line") { softBreaks += 1 }
            case .table(let table):
                if table.rows.count == 2, table.columns.count == 2, String(table.rows[1][0].characters) == "Atlas" { tables += 1 }
            case .code(let language, _, let preview):
                if language == "swift" && !preview { code += 1 }
                if language == "html" && preview { previews += 1 }
            default: break
            }
        }
        try expect(headings == 1 && quotes == 1 && markers == ["1.", "2."] && softBreaks == 1 &&
                   tables == 1 && code == 1 && previews == 1, "Preserve Markdown block types, line breaks and code language")
        let links = MessageDocument("[ok](https://example.org) [bad](file:///tmp/file) [app](concertino://host)")
        guard case .paragraph(let paragraph) = links.blocks.first else { throw AppCheckFailure("Expected Markdown links") }
        try expect(paragraph.content.runs.compactMap(\.link).map(\.absoluteString) == ["https://example.org"],
                   "Only normal web links should be active in prose")
        let oversized = String(repeating: "x", count: MessageDocument.maxBytes + 1)
        guard case .literal(oversized) = MessageDocument(oversized).blocks.first else {
            throw AppCheckFailure("Oversized prose should stay readable as plain text")
        }
        let marker = VisualizationFile.start + #"{"path":"/a.html"}"# + VisualizationFile.end
        let text = "Before\n\(marker)\nAfter\n<oai-mem-citation>\nCitation\n</oai-mem-citation>"
        let cache = MessageDocuments()
        let agent = cache.document(text)
        guard agent.blocks.count == 3, case .visualization(path: "/a.html") = agent.blocks[1],
              case .paragraph(let tail) = agent.blocks.last, String(tail.content.characters) == "After" else {
            throw AppCheckFailure("A Codex figure belongs in the prose at the original marker")
        }
        for doc in [cache.document(text, assistant: false), MessageDocument("```\n\(marker)\n```"), MessageDocument("`\(marker)`")] {
            try expect(!doc.blocks.contains { if case .visualization = $0 { return true }; return false },
                       "User text and literal code must never activate a figure")
        }
        let literalFigure = MessageDocument("```text\n\(marker)\n```")
        guard case .code(_, let example, _) = literalFigure.blocks.first, example == marker || example == marker + "\n" else {
            throw AppCheckFailure("Do not add empty lines to a literal example of a figure")
        }
        let joined = MessageDocument("$$x^2$$\n\n**Then**\n\nA $y$ value.")
        try expect(joined.blocks.count == 1, "Use one renderer for a sequence of equations and prose")
        let unfinished = String(repeating: #"\(open "#, count: 4000)
        let next = MessageMath(unfinished + #"\(x\)"#)
        try expect(next.markdown == unfinished + "\u{e360}0\u{e361}", "Recover at the next valid equation after incomplete math")
        let matrix = #"\[\begin{pmatrix}1&2\\[4pt]3&4\end{pmatrix}\]"#
        try expect(MessageMath(matrix).markdown.contains("\u{e360}"), "Row spacing is not a second equation opener")
        let source = #"""
        \[P=\begin{pmatrix}0.8&0.2\\0.3&0.7\end{pmatrix}\]

        例如 \(P_{12}=0.2\)，**概率**为 20%。`$value$`

        ```tex
        $a$ and \[b\]
        ```
        """#
        let math = MessageDocument(source)
        guard case .typeset(let html, let original) = math.blocks.first,
              case .code(_, let codeSource, false) = math.blocks.last else { throw AppCheckFailure("Missing inline math") }
        try expect(html.contains(#"data-tex="display""#) && html.contains(#"data-tex="inline""#) &&
                   html.contains("0.8&amp;0.2") && html.contains("<strong>概率</strong>") &&
                   html.contains("<code>$value$</code>") && original.contains(#"\(P_{12}=0.2\)"#) &&
                   codeSource.contains(#"$a$ and \[b\]"#), "Preserve TeX and leave code untouched")
        let literal = MessageDocument(#"A $x < y$ and \(</span><img src=x>\)."#)
        guard case .typeset(let escaped, _) = literal.blocks.first, !escaped.contains("<img"),
              escaped.contains("&lt;") else { throw AppCheckFailure("Formulae may not insert HTML") }
        let equation = #"\[\sum_{i=0}^n P_{i}\]"#
        let long = MessageDocument(String(repeating: equation + "\n\n", count: 187))
        let passages = long.blocks.compactMap { block -> String? in
            if case .typeset(_, let original) = block { return original }
            return nil
        }
        let counts = passages.map { $0.components(separatedBy: equation).count - 1 }
        try expect(counts.reduce(0, +) == 187 && counts.allSatisfy { (1...8).contains($0) },
                   "Break long derivations between whole equations without dropping any")
    }

    private static func tableLayout() throws {
        _ = NSApplication.shared
        let text = String(repeating: "保留这段跨行的**校验结果**，检查窄窗口中每一行的底部。", count: 4)
        func height(_ rows: Int, _ width: CGFloat, window: CGFloat = 970) throws -> CGFloat {
            let document = MessageDocument("| 文件 | 说明 | 修改 |\n|---|---|---|\n" +
                String(repeating: "| **A.txt** | 正文 185 词 | \(text) |\n", count: rows))
            guard case .table(let table) = document.blocks.first else { throw AppCheckFailure("Missing table") }
            let view = NSHostingView(rootView: MessageTable(table: table, terms: [],
                typography: TranscriptTypography(windowWidth: window))
                .frame(width: width).fixedSize(horizontal: false, vertical: true))
            return view.fittingSize.height
        }
        let narrow = try height(1, 320)
        let threeRows = try height(3, 320)
        let wide = try height(3, 720)
        try expect(narrow > 85 && threeRows > 2 * narrow && threeRows > wide + 50,
                   "Wrap at the final column width and reserve the full height of every row")
        let desktop = try height(3, 720, window: 1920)
        let expanded = try height(3, 1440, window: 1920)
        try expect(desktop > wide && expanded < desktop,
                   "Tables must follow the text size and wrap again as the reader widens")
    }

    private static func transcriptLayout() throws {
        let documents = MessageDocuments()
        let longReply = String(repeating: "A paragraph with **emphasis**, 中文和日本語の文章。", count: 28)
        func reply(_ window: CGFloat) -> MessageBody {
            MessageBody(text: longReply, terms: [], documents: documents,
                        typography: TranscriptTypography(windowWidth: window), assistantSession: "reader")
        }
        func height(_ message: MessageBody, _ width: CGFloat) -> CGFloat {
            NSHostingView(rootView: message.frame(width: width)
                .fixedSize(horizontal: false, vertical: true)).fittingSize.height
        }
        let compact = reply(970)
        let wide = reply(1920)
        let limit = DesignTokens.maximumParagraphWidth
        try expect(compact != wide && height(compact, 700) < height(wide, 700),
                   "Equatable messages must change type when the window moves between reading sizes")
        try expect(height(wide, 840) > height(wide, limit) && height(wide, limit) == height(wide, 2800),
                   "Use more space for prose on a desktop, but stop lengthening lines on ultrawide displays")
        let short = NSHostingView(rootView: MessageBody(text: "OK", terms: [], documents: documents,
            typography: wide.typography, assistantSession: nil))
        try expect(short.fittingSize.width < 80, "A short user message should still hug its text")
    }

    private final class ScrollReceiver: NSScrollView {
        var received: NSEvent?
        override func scrollWheel(with event: NSEvent) { received = event }
    }

    private static func scrollRouting() throws {
        let scroll = ScrollReceiver(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let document = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 1600))
        scroll.documentView = document
        let web = TranscriptWebView(frame: document.bounds, configuration: WKWebViewConfiguration())
        document.addSubview(web)
        func wheel(_ dx: Int32, _ dy: Int32, _ phase: CGScrollPhase? = nil,
                   momentum: CGMomentumScrollPhase = .none) throws -> NSEvent {
            guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                   wheel1: dy, wheel2: dx, wheel3: 0) else {
                throw AppCheckFailure("Could not create a scroll event")
            }
            cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase?.rawValue ?? 0))
            cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Int64(momentum.rawValue))
            guard let event = NSEvent(cgEvent: cg) else { throw AppCheckFailure("Missing wheel event") }
            return event
        }
        for event in try [wheel(2, 60), wheel(-2, -60), wheel(2, 20, .began), wheel(6, 3, .changed),
                          wheel(0, 0, .ended), wheel(5, 2, momentum: .begin), wheel(0, 0, momentum: .end)] {
            web.scrollWheel(with: event)
            try expect(scroll.received === event, "Pass vertical swipes, direction drift and inertia through the equation")
        }
        let sideways = try [wheel(20, 1, .began), wheel(3, 5, .changed), wheel(0, 0, .ended)]
        try expect(!sideways.contains(where: web.followsTranscript), "Horizontal swipes stay on wide content")
    }

    private static func previewVisibility() async throws {
        let frame = NSRect(x: 0, y: 0, width: 400, height: 220)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        let scroll = NSScrollView(frame: frame)
        window.contentView = scroll
        let document = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 2400))
        scroll.documentView = document
        // Finish the initial scroll view layout before positioning the marker.
        // Keep the borderless window attached through the last asynchronous check.
        scroll.layoutSubtreeIfNeeded()
        defer { window.contentView = nil }
        scroll.contentView.scroll(to: .zero)
        let marker = TranscriptVisibility.Marker(frame: NSRect(x: 0, y: 1750, width: 400, height: 200))
        document.addSubview(marker)
        var visible = true
        var changes: [Bool] = []
        marker.observe(Binding(get: { visible }, set: { value in
            visible = value
            changes.append(value)
        }), kind: .math)
        func check(_ expected: Bool, _ message: String) async throws {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
            // Removal is debounced on the main actor. Observe the binding, not
            // the scheduling delay of that task on a busy macOS runner.
            if !expected {
                let deadline = ContinuousClock.now + .seconds(2)
                while visible && ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(10))
                }
            }
            try expect(visible == expected,
                       "\(message) (clip \(scroll.contentView.bounds), marker \(marker.frame), changes \(changes))")
        }
        try await check(false, "Keep distant equations unmounted")
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 1600))
        try await check(true, "Mount equations after restoring the reading position")
        marker.setFrameOrigin(.zero)
        try await check(true, "A transient change in document height should not unload an equation")
        marker.setFrameOrigin(NSPoint(x: 0, y: 1750))
        try await Task.sleep(for: .milliseconds(150))
        try await check(true, "A visible equation survives the pending removal")
        marker.setFrameOrigin(.zero)
        try await check(false, "Re-evaluate the marker when text above it reflows")
        marker.setFrameOrigin(NSPoint(x: 0, y: 1700))
        try await check(true, "Remount after an estimated row height is corrected without a scroll event")
        scroll.contentView.scroll(to: .zero)
        marker.stop()
        try await check(true, "A queued measurement must not write back after dismantling the view")
        try expect(changes == [false, true, false, true], "Transient reflow must not unmount and remount the equation")

        // An upward swipe should warm the earlier band without mounting
        // the same distance below the viewport or waiting for another swipe.
        let position = TranscriptPosition()
        let clip = scroll.contentView
        clip.scroll(to: NSPoint(x: 0, y: 1_100))
        position.clip = clip
        position.clipY = clip.bounds.minY + 85
        position.userScrolled(in: clip)
        let earlier = TranscriptVisibility.Marker(frame: NSRect(x: 0, y: 100, width: 400, height: 180))
        let later = TranscriptVisibility.Marker(frame: NSRect(x: 0, y: 2_140, width: 400, height: 180))
        var above = false, below = false
        for band in [earlier, later] { band.position = position; document.addSubview(band) }
        defer { earlier.stop(); later.stop() }
        earlier.observe(Binding(get: { above }, set: { above = $0 }), kind: .messages)
        later.observe(Binding(get: { below }, set: { below = $0 }), kind: .messages)
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        try expect(above && !below, "Preload in the direction of the swipe without laying out distant replies behind it")
    }

    private static func files(in home: URL) throws {
        let id = UUID().uuidString.lowercased()
        let session = "codex/" + id
        let dir = home.appendingPathComponent("visualizations/2026/12/21/" + id)
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("figure.html")
        let html = "<b>local</b>"
        try Data(html.utf8).write(to: file)
        func read(_ url: URL) -> String? { VisualizationFile.read(url.path, sessionID: session, home: home) }
        try expect(read(file) == html && read(home.appendingPathComponent("figure.html")) == nil &&
                   VisualizationFile.read(file.path, sessionID: "codex/" + UUID().uuidString, home: home) == nil &&
                   VisualizationFile.read(file.path, sessionID: "antigravity/" + id, home: home) == nil &&
                   VisualizationFile.read(file.path + "\u{0}.html", sessionID: session, home: home) == nil,
                   "Read figures only for the correct native session")
        let alias = dir.appendingPathComponent("alias.html")
        try fm.createSymbolicLink(at: alias, withDestinationURL: file)
        try expect(read(alias) == nil, "Reject symlinked figures")
        let otherDay = home.appendingPathComponent("visualizations/2026/12/22")
        try fm.createSymbolicLink(at: otherDay, withDestinationURL: dir.deletingLastPathComponent())
        try expect(read(otherDay.appendingPathComponent(id + "/figure.html")) == nil, "Reject a symlinked directory")
        let hard = dir.appendingPathComponent("shared.html")
        try fm.linkItem(at: file, to: hard)
        try expect(read(hard) == nil, "Reject hard links")
        try fm.removeItem(at: hard)
        try Data(repeating: 32, count: VisualizationFile.byteLimit + 1).write(to: file)
        try expect(read(file) == nil, "Reject oversized figure sources")
    }

    private static func positions() throws {
        let id = UUID().uuidString
        var state = SessionTranscriptState(sessionID: id)
        var messages = (0..<65).map { Message(id: $0, isUser: $0.isMultiple(of: 2), text: "Message \($0)") }
        state.didRead(messages)
        try expect(state.earlierCount == 45 && state.restoring == nil && state.reading.anchor == nil,
                   "Open the recent suffix at its end")
        state.showEarlier()
        try expect(state.earlierCount == 0 && state.restoring?.messageID == 45, "Keep the reading line on prepend")
        try expect((45 + state.bandOffset).isMultiple(of: SessionTranscriptState.bandSize),
                   "Prepending a partial band must preserve the IDs of the existing message groups")
        state.didRead(messages, jumpTo: 5, highlightTerms: ["Message"])
        messages.append(Message(id: 65, isUser: false, text: "New"))
        state.didRead(messages, appended: true)
        let reopened = SessionTranscriptState(sessionID: id)
        try expect(reopened.pinnedID == 5 && reopened.reading.highlight?.message.id == 5,
                   "Returning from another conversation should keep a search result")
        state.followLatest()
        try expect(state.reading.highlight == nil && state.pinnedID == nil &&
                   SessionTranscriptState(sessionID: id).restoring == nil, "Jump to latest should clear a remembered position")
    }

    private static func followingDuringResize() async throws {
        final class Document: NSView { override var isFlipped: Bool { true } }
        let frame = NSRect(x: 0, y: 0, width: 420, height: 400)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        let scroll = NSScrollView(frame: frame)
        window.contentView = scroll
        let document = Document(frame: NSRect(x: 0, y: 0, width: 420, height: 2_000))
        scroll.documentView = document
        let end = TranscriptEnd.Marker()
        document.addSubview(end)
        var following = true
        end.install(Binding(get: { following }, set: { following = $0 }), revision: 1)
        defer { end.stop() }
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        let clip = scroll.contentView
        try expect(abs(clip.bounds.maxY - document.frame.height) < 1, "Start on the last line")
        // Do not pump the run loop. A deferred-only correction shows the
        // old bottom for a frame each time the window height changes.
        clip.setFrameSize(NSSize(width: 420, height: 365))
        try expect(abs(clip.bounds.maxY - document.frame.height) < 1, "Keep the last line visible during a resize")
        document.setFrameSize(NSSize(width: 420, height: 2_120))
        try expect(abs(clip.bounds.maxY - document.frame.height) < 1, "Follow newly measured rows without a gap")
        clip.scroll(to: CGPoint(x: 0, y: clip.bounds.minY - 18))
        NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: scroll)
        let reading = clip.bounds.minY
        document.setFrameSize(NSSize(width: 420, height: 2_190))
        try expect(!following && clip.bounds.minY == reading, "A reply must not pull a reader back down, even one line up")
        clip.scroll(to: CGPoint(x: 0, y: 520))
        clip.setFrameSize(NSSize(width: 420, height: 320))
        try expect(abs(clip.bounds.minY - 520) < 1, "Resizing while reading history must not jump to the end")
        clip.scroll(to: CGPoint(x: 0, y: document.frame.height - clip.bounds.height))
        NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: scroll)
        document.setFrameSize(NSSize(width: 420, height: 2_240))
        try expect(following && abs(clip.bounds.maxY - document.frame.height) < 1,
                   "Returning to the bottom must resume following replies")
        clip.scroll(to: CGPoint(x: 0, y: clip.bounds.minY - 30))
        NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: scroll)
        try expect(!following, "Reading earlier messages pauses following")
        document.setFrameSize(NSSize(width: 420, height: clip.bounds.height))
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        try expect(following, "Resume when the entire group becomes visible without another scroll gesture")
    }

    private static func readingLine() throws {
        final class Document: NSView { override var isFlipped: Bool { true } }
        let frame = NSRect(x: 0, y: 0, width: 420, height: 400)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        let scroll = NSScrollView(frame: frame)
        window.contentView = scroll
        let document = Document(frame: NSRect(x: 0, y: 0, width: 420, height: 2_000))
        let marker = TranscriptLandmark.Marker(frame: NSRect(x: 0, y: 600, width: 420, height: 1_200))
        marker.messageID = 31
        document.addSubview(marker)
        scroll.documentView = document
        let clip = scroll.contentView
        clip.scroll(to: NSPoint(x: 0, y: 900))
        let rows = TranscriptPosition()
        let outgoing = TranscriptEnd.Marker()
        let incoming = TranscriptEnd.Marker()
        outgoing.position = rows
        incoming.position = rows
        outgoing.stop()
        try expect(rows.observer === incoming, "Dismantling a previous reader must not detach its replacement")
        incoming.stop()
        try expect(rows.observer == nil, "Detach the last observer when the reader closes")
        rows.add(marker)
        for gap: CGFloat in [0, 9, 14, 14.5, 22, 22.5] {
            marker.setFrameOrigin(NSPoint(x: 0, y: clip.bounds.minY + gap))
            rows.pin = rows.remember(in: clip)
            if gap <= 22 {
                let resized = NSRect(x: 0, y: 930 + gap, width: 320, height: 1_850)
                try expect(rows.pin?.leadingGap == gap && rows.origin(for: resized, in: clip.bounds, documentHeight: 3_000) == 930,
                           "Keep the real gap above a reflowed bubble")
            } else {
                try expect(rows.pin == nil, "Do not attach to an unrelated row off the reading line")
            }
            rows.pin = nil
        }
        marker.setFrameOrigin(NSPoint(x: 0, y: 600))
        let line = rows.remember(in: clip)
        try expect(line?.messageID == 31 && line?.fraction == 0.25, "Remember the actual visible line")
        marker.setFrameOrigin(NSPoint(x: 0, y: 919))
        try expect(rows.origin(in: clip, height: 2_319) == 1_219, "Compensate for earlier rows growing above the viewport")
        marker.setFrameOrigin(NSPoint(x: 0, y: 600))
        let equation = NSView(frame: NSRect(x: 0, y: 625, width: 420, height: 125))
        document.addSubview(equation)
        rows.addPreview(equation)
        _ = rows.remember(in: clip)
        equation.setFrameSize(NSSize(width: 420, height: 150))
        try expect(rows.origin(in: clip, height: 2_025) == 925, "Follow an equation inside the same reply")
        _ = rows.remember(in: clip)
        clip.scroll(to: NSPoint(x: 0, y: 800))
        marker.setFrameOrigin(NSPoint(x: 0, y: 350))
        equation.setFrameOrigin(NSPoint(x: 0, y: 375))
        try expect(rows.origin(in: clip, height: clip.bounds.maxY) == 650, "Do not subtract a bottom clamp twice")
        let next = CGRect(x: 0, y: 540, width: 420, height: 80)
        let rounded = CGRect(x: 0, y: 650.5, width: 420, height: 400)
        try expect(rows.origin(for: next, in: rounded, documentHeight: 2_000) == 665,
                   "Keep tracking the reading line across half-point rounding")
        try expect(rows.origin(for: next, in: rounded.offsetBy(dx: 0, dy: 5), documentHeight: 2_000) == nil,
                   "Do not resist a new scroll gesture")
        rows.forget()
        try expect(rows.origin(in: clip, height: 2_000) == nil, "An old reading line must not undo a search jump")
    }

    private static func replyControls(_ session: Session) throws {
        try expect(ReplySummary.displayName("GPT-6.3-Astra") == "GPT-6.3 Astra" &&
                   ReplySummary.displayName("gpt-6.3-astra") == "GPT-6.3 Astra" &&
                   ReplySummary.displayName("GPT-6.3 Astra") == "GPT-6.3 Astra" &&
                   ReplySummary.displayName("Non-GPT-Model") == "Non-GPT-Model",
                   "Use natural model labels without changing provider identifiers")
        try expect(CodexAppServer.replySpeeds(["additionalSpeedTiers": ["fast", "ultrafast"]]) == [.standard, .fast, .ultrafast] &&
                   CodexAppServer.replySpeeds([:]).isEmpty &&
                   CodexAppServer.replySpeeds(["serviceTiers": [["id": "priority"]], "additionalSpeedTiers": ["ultrafast"]]) ==
                        [.standard, .fast], "Modern per-model speed tiers take precedence over legacy capabilities")
        let model = ReplyCatalog.Model(id: "gpt-6.3-astra", title: "GPT-6.3 Astra",
                                       efforts: ["high", "persistent"], requiredEffort: nil, speeds: [.standard, .fast])
        let alternate = ReplyCatalog.Model(id: "other", title: "Other", efforts: ["low"], requiredEffort: nil,
                                           speeds: [.standard, .fast, .ultrafast])
        let saved = RecordedReplySettings(model: model.id, effort: "persistent", mode: "default")
        var current = session
        current.recordedReply = saved
        var selection = ReplySelection()
        let first = ReplySummary(session: current, recorded: nil, catalog: nil, selection: selection)
        try expect(first.model == model.title && first.effort == "persistent" && first.mode == .standard &&
                   selection.options == ReplyOptions(), "Show indexed settings without starting a client or pinning overrides")
        let catalog = ReplyCatalog(models: [model, alternate], modes: [],
                                   currentModel: nil, currentEffort: nil, currentSpeed: .fast)
        let recorded = ReplySummary(session: session, recorded: saved, catalog: catalog, selection: selection)
        try expect(recorded.effectiveModel == model && recorded.effort == first.effort && recorded.speed == .fast &&
                   recorded.speed?.symbol == "bolt.fill" && selection.options.speed == nil,
                   "A matching local model can offer efforts even if the client omits its current model")
        let defaults = ReplyCatalog(models: [model], modes: [], currentModel: model.id, currentEffort: nil, projectSpeed: .fast)
        let local = RecordedReplySettings(model: model.id, speed: "default")
        try expect(ReplySummary(session: current, recorded: local, catalog: defaults, selection: selection).speed == .standard &&
                   ReplySummary(session: current, recorded: nil, catalog: defaults, selection: selection).speed == .fast &&
                   ReplySummary(session: current, recorded: local, catalog: catalog, selection: selection).speed == .fast,
                   "Prefer the live session speed, then its local record, then the project default")
        var speed = ReplySelection(speed: .standard)
        let normal = ReplySummary(session: current, recorded: saved, catalog: catalog, selection: speed)
        try expect(normal.speed == .standard && normal.speed?.symbol == nil && speed.options == ReplyOptions(speed: .standard),
                   "Standard must explicitly override Fast without setting a collaboration mode")
        speed.choose(alternate)
        speed.speed = .ultrafast
        speed.choose(model)
        try expect(speed.speed == nil, "Drop an unavailable speed when changing models")
        let pid = UUID().uuidString.lowercased()
        let desktop = Session(agent: .antigravity, uuid: UUID().uuidString.lowercased(), title: "Map",
                              roots: current.roots, updated: Date(), archived: false, isChild: false,
                              isSideChat: false, projectID: pid, sourceFile: current.sourceFile, antigravityOrigin: .desktop)
        typealias Issue = ReplyCatalog.DesktopIssue
        try expect(Issue.status(for: desktop, connection: .available(pid)) == .notConnected &&
                   Issue.status(for: desktop, connection: .offline(pid)) == .offline &&
                   Issue.status(for: desktop, connection: .update(pid)) == .needsUpdate &&
                   Issue.status(for: desktop, connection: .connected(pid)) == nil &&
                   Issue.status(for: desktop, connection: .available("different")) == .wrongProject &&
                   Issue.status(for: desktop, connection: .conflict)?.action == nil &&
                   Issue.status(for: current, connection: .offline(pid)) == nil,
                   "Expose a connection action only for the project that owns this Antigravity session")
        let prior = RecordedReplySettings(model: "gemini-4-helium", title: "Gemini Helium", effort: "medium")
        let variants = ReplyCatalog.antigravityModels("gemini-helium-medium\tGemini Helium (Medium)")
        let aliases = ReplyCatalog(models: variants, modes: [], currentModel: nil, currentEffort: nil)
        let alias = ReplySummary(session: desktop, recorded: prior, catalog: aliases, selection: selection)
        try expect(alias.effectiveModel?.id == "gemini-helium" && alias.effort == "medium" && selection.options == ReplyOptions(),
                   "Match a unique Desktop display name without forcing an explicit model")
        let live = ReplyCatalog(models: [model, alternate], modes: [.standard, .plan],
                                currentModel: alternate.id, currentEffort: nil, currentMode: .plan)
        let fresh = ReplySummary(session: current, recorded: saved, catalog: live, selection: selection)
        try expect(fresh.model == alternate.title && fresh.effort == nil && fresh.mode == .plan,
                   "A live model change must not inherit the previous model’s reasoning effort")
        selection.choose(model)
        let same = ReplySummary(session: current, recorded: saved, catalog: catalog, selection: selection)
        try expect(same.effort == saved.effort && selection.options.effort == nil,
                   "Picking the same model still shows its inherited effort without pinning it")
        selection.choose(nil)
        selection.chooseEffort("high", for: .codex, using: recorded.effectiveModel)
        try expect(selection.options == ReplyOptions(effort: "high"), "Codex can override just the effort")
        selection.chooseEffort("low", for: .codex, using: recorded.effectiveModel)
        try expect(selection.effort == "high", "Reject effort levels unsupported by the current model")
        selection.chooseEffort("high", for: .antigravity, using: recorded.effectiveModel)
        try expect(selection.options == ReplyOptions(model: model.id, effort: "high"),
                   "Antigravity pairs an effort override with the corresponding model")
        selection.choose(alternate)
        selection.mode = .plan
        let manual = ReplySummary(session: current, recorded: saved, catalog: catalog, selection: selection)
        try expect(manual.model == alternate.title && manual.mode == .plan && manual.effort == nil &&
                   manual.inheritedTitle == model.title, "Show overrides and keep the session’s value available to restore")
        let empty = ReplySummary(session: session, recorded: nil, catalog: nil, selection: ReplySelection())
        try expect(empty.model == nil && empty.effort == nil && empty.mode == nil,
                   "A session with missing evidence must not pick a default model or mode")
        for language in AppLanguage.allCases {
            func panel(_ choice: ReplySelection) -> NSSize {
                let view = ReplySettingsPanel(session: current, recorded: saved, catalog: catalog,
                    loading: false, selection: .constant(choice), reload: {}).environment(\.appLanguage, language)
                return NSHostingView(rootView: view).fittingSize
            }
            let size = panel(ReplySelection())
            let rows = ModelSettingsPanel {
                Text(verbatim: Agent.antigravity.name)
            } rows: {
                ModelSettingRow(title: language.text("Model"), value: alternate.title) { Text("A") }
                ModelSettingRow(title: language.text("Reasoning effort"), value: language.text("Use session settings"),
                                locked: true) { EmptyView() }
            }
            let settingsSize = NSHostingView(rootView: rows).fittingSize
            try expect(settingsSize.width == size.width && settingsSize.height + 32 == size.height,
                       "Model settings share the reply width and reserve one row for speed in \(language)")
            try expect(size == panel(selection) && size.width < 320 && size.height < 200,
                       "Changing a reply override should not move or resize the settings panel in \(language)")
            let unavailable = ReplySettingsPanel(session: desktop, recorded: prior, catalog: nil, loading: false,
                selection: .constant(.init()), reload: {}, issue: .notConnected, connect: {}).environment(\.appLanguage, language)
            let waiting = NSHostingView(rootView: unavailable).fittingSize
            try expect(waiting.width == size.width && waiting.height < 230, "Fit last reply and Connect in \(language)")
        }
    }

    private static func annotations(_ session: Session) throws {
        let source = """
        <response-annotations>
        [{"id":"row","text":"Keep the map","annotation":"离线时也能打开吗？"}]
        </response-annotations>

        ## My request:
        Check the saved copy.
        """
        var reader = ResponseAnnotations.Reader()
        var message = Message(id: 0, isUser: true, text: source)
        message.annotations = reader.read(source, isUser: true)
        let address = MessageAddress(session: session, message: message)
        try expect(message.displayText == "Keep the map\n\n离线时也能打开吗？\n\nCheck the saved copy." &&
                   address.messageID(in: [message], sessionID: session.id) == 0,
                   "Copy the readable annotation without changing the message locator")
        func size(_ message: Message) -> NSSize {
            NSHostingView(rootView: AnnotationPopover(references: message.annotations?.selections ?? [])).fittingSize
        }
        let short = size(message)
        let longSource = source.replacingOccurrences(of: "Keep the map", with: String(repeating: "Keep the map. ", count: 150))
        message = Message(id: 1, isUser: true, text: longSource)
        message.annotations = reader.read(longSource, isUser: true)
        let long = size(message)
        try expect(short.width == 304 && short.height > 40 && short.height < long.height && long.height <= 300,
                   "The quotation popover fits short comments and scrolls long passages: \(short), \(long)")
        try expect(message.displayText.hasPrefix("Keep the map") && message.displayText.contains("Check the saved copy.") &&
                   !message.displayText.contains("response-annotations"), "Keep long quotations readable when copied")
    }

    private static func quotes(_ parent: Session, child: Session, store: AppStore) throws {
        let text = "第一行\r\n\r\n第二行\u{2028}🎵", draft = "🙂保留这一段"
        guard let value = SessionQuote.inserting(text, into: draft) else { throw AppCheckFailure("Missing quote") }
        try expect(value == "> 第一行\n> \n> 第二行\n> 🎵\n\n" + draft && SessionQuote.cost(text) == value.utf8.count - draft.utf8.count,
                   "Quote every line, including blanks, without changing the draft")
        let selected = (draft as NSString).range(of: "这一段")
        let moved = SessionQuote.selection([selected], from: draft, to: value)
        try expect(moved == [(value as NSString).range(of: "这一段")] &&
                   SessionQuote.selection(nil, from: draft, to: value) == [NSRange(location: value.utf16.count, length: 0)] &&
                   SessionQuote.selection([NSRange(location: NSNotFound, length: 0)], from: draft, to: value) == nil,
                   "Preserve UTF-16 selection and keep an unfocused draft out of select-all")
        let limit = String(repeating: "x", count: 63_996 - draft.utf8.count)
        try expect(SessionQuote.inserting(limit, into: draft)?.utf8.count == 64_000 &&
                   SessionQuote.inserting(limit + "x", into: draft) == nil && SessionQuote.cost(" \n") == nil &&
                   SessionQuote.cost("a\0b") == nil && SessionQuote.inserting(text, into: "a\0") == nil,
                   "Reject invalid quotes before inserting any part of them")

        let outbox = ConversationOutbox { _ in throw AppCheckFailure("Quoting must never send") }
        outbox.edit(draft, for: parent.id)
        func target(_ session: Session, ready: Bool = true, marked: Bool = false) -> SessionQuote.Target? {
            SessionQuote.destination(session, current: store.sessionsByID[session.id], project: nil, outbox: outbox,
                                     draft: draft, ready: ready, marked: marked)
        }
        var replacement = parent
        replacement.sourceFile = parent.sourceFile.appendingPathExtension("new")
        let available = target(parent)
        try expect(available?.allows(parent, bytes: SessionQuote.cost(limit)) == true &&
                   available?.allows(parent, bytes: SessionQuote.cost(limit + "x")) == false &&
                   available?.allows(replacement, bytes: 1) == false && target(replacement) == nil &&
                   target(parent, ready: false) == nil && target(parent, marked: true) == nil,
                   "Do not expose a quote for an incompatible source, unavailable editor, IME or oversized draft")
        guard let available, let twice = SessionQuote.inserting("再次引用", into: value),
              let selection = SessionQuote.selection(moved, from: value, to: twice) else {
            throw AppCheckFailure("Missing consecutive quote")
        }
        let placement = SessionQuote.Placement(target: available, text: twice, ranges: selection)
        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 140))
        editor.string = value
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        placement.restore(in: editor, for: parent, draft: twice)
        try expect(editor.selectedRange().location == 0, "Never apply new offsets to the previous native text")
        editor.string = twice
        let end = NSRange(location: twice.utf16.count, length: 0)
        editor.setSelectedRange(end)
        placement.restore(in: editor, for: replacement, draft: twice)
        placement.restore(in: editor, for: child, draft: twice)
        placement.restore(in: editor, for: parent, draft: "已修改")
        try expect(editor.selectedRange() == end, "A pending selection belongs only to its original source and draft")
        placement.restore(in: editor, for: parent, draft: twice)
        try expect(editor.selectedRange() == (twice as NSString).range(of: "这一段"),
                   "Keep the same selected characters through a second quote in the focused editor")
        editor.setMarkedText("这一段", selectedRange: NSRange(location: 1, length: 0),
                             replacementRange: editor.selectedRange())
        let candidate = editor.selectedRange()
        placement.restore(in: editor, for: parent, draft: twice)
        try expect(editor.hasMarkedText() && editor.string == twice && editor.selectedRange() == candidate,
                   "Do not replace a marked selection even when the visible draft is identical")
        editor.unmarkText()
        let reservation = UUID()
        try expect(outbox.reserveGroupTurn(parent.id, request: reservation) && target(parent) == nil,
                   "A busy session cannot accept even an already-open Quote action")
        outbox.releaseGroupTurn(parent.id, request: reservation)
        try expect(target(parent) != nil, "Restore quoting when the session can reply again")
        outbox.edit("新的草稿", for: parent.id)
        outbox.edit(draft, for: child.id)
        try expect(target(parent) == nil && target(child) == nil && outbox.draft(parent.id) == "新的草稿" && outbox.deliveries.isEmpty,
                   "Keep a changed draft and never quote into a read-only child")

        let row = Message(id: 1, isUser: false, text: text), generation = store.sourceGeneration
        var reader = SessionTranscriptState(sessionID: parent.id)
        reader.didRead([row])
        func active(_ session: Session, _ source: Int) -> Bool {
            reader.permitsAction(on: row, session: session, route: nil, store: store, generation: source)
        }
        try expect(active(parent, generation) && !active(replacement, generation) && !active(parent, generation + 1),
                   "Recheck the source and generation before copying or quoting")
        store.show(child)
        var childReader = SessionTranscriptState(sessionID: child.id)
        childReader.didRead([row])
        try expect(!active(parent, generation) &&
                   childReader.permitsAction(on: row, session: child, route: nil, store: store, generation: generation),
                   "Allow Copy on the read-only foreground record, never on the outgoing page")
        store.back()
        reader.didRead([Message(id: row.id, isUser: false, text: "已替换")])
        try expect(!active(parent, generation), "A recycled row ID cannot replay a prior action")
        reader.didRead([])
        try expect(!active(parent, generation), "A removed message cannot touch a draft or clipboard")
        let route = Route.project(parent.roots[0]), original = store.route
        store.select(route)
        reader.didRead([row])
        func splitActive() -> Bool {
            reader.permitsAction(on: row, session: parent, route: route, store: store, generation: generation)
        }
        try expect(splitActive() && !active(parent, generation), "Only the mounted split reader owns the actions")
        store.sessionSearches[route] = "no matching conversation"
        try expect(!splitActive(), "Filtering away a session invalidates its old menu")
        store.sessionSearches[route] = nil
        store.select(original)
        store.show(parent)
    }

    private static func delivery(in home: URL) async throws {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AppStore(defaults: defaults, localIndex: LocalIndex(home: home))
        func session(_ title: String, parent: String? = nil) -> Session {
            var value = Session(agent: .codex, uuid: UUID().uuidString.lowercased(), title: title, roots: [home.path],
                                updated: Date(), archived: false, isChild: parent != nil, isSideChat: false,
                                projectID: nil, sourceFile: home.appendingPathComponent(title))
            value.codexDirectory = home.path
            value.parentSessionID = parent
            return value
        }
        let parent = session("Main"), child = session("Review", parent: parent.id)
        try replyControls(parent)
        try annotations(parent)
        let unknown = session("Main", parent: "codex/missing")
        var library = Library()
        library.sessions = [parent, child, unknown]
        library.projects = [Project(path: home.path, agents: [.codex], sessions: [parent])]
        store.library = library
        try expect(store.childrenBySession[parent.id]?.map(\.id) == [child.id] &&
                   child.replyDirectory() == nil && store.childrenBySession.count == 1, "Only native edges identify a child")
        store.showLinked(child, from: parent)
        try expect(store.trail == [parent.id, child.id], "A child opens over its own parent")
        store.back()
        try expect(store.trail.last == parent.id, "Back restores the parent")
        try quotes(parent, child: child, store: store)
        let models = ReplyCatalog.antigravityModels("""
            gemini-4-neon-high\tGemini Neon (High)
            gemini-4-neon-low\tGemini Neon (Low)
            gemini-4-neon-high\tGemini Neon (High)
            gemini-pro-orchestrator\tOrchestrator (Carbon)
            not a model
            """)
        try expect(models.count == 2 && models[0].title == "Gemini Neon" &&
                   models[0].efforts == ["low", "high"] && models[0].requiredEffort == "high",
                   "Group exact model variants, keeping the first available effort")
        let older = ReplyCatalog.antigravityModels("model-high\tModel (High)", separateEffort: false)
        let optional = ReplyCatalog.antigravityModels("model-high\tModel (High)\nmodel\tModel")
        try expect(older.first?.id == "model-high" && older.first?.efforts.isEmpty == true &&
                   optional.first?.requiredEffort == nil && optional.first?.efforts == ["high"],
                   "Preserve literal variants on older clients and allow inheritance when a base model is listed last")
        var choice = ReplySelection(mode: .plan)
        choice.choose(models[0], preferring: "low")
        try expect(choice.effort == "low", "Reselecting the same Antigravity model preserves the last supported effort")
        choice.choose(nil)
        choice.choose(models[0])
        try expect(choice.options == ReplyOptions(model: "gemini-4-neon", effort: "high", mode: .plan),
                   "A variant-only model always sends a supported effort")
        choice.choose(models[1])
        try expect(choice.effort == nil, "An unrelated model cannot inherit an incompatible effort")
        choice.choose(.init(id: "local", title: "Local", efforts: ["high", "medium"], requiredEffort: nil))
        choice.effort = "medium"
        choice.speed = .fast
        let turn = try ConversationTurn(source: parent, project: home.path, destination: .original, prompt: "Next",
                                        options: choice.options)
        let outbox = ConversationOutbox { current in
            guard current.id == turn.id, current.options == turn.options else { throw AppCheckFailure("Unexpected request") }
            throw SourceError.unavailable("Offline")
        }
        outbox.select(choice, for: parent.id)
        try expect(outbox.selection(parent.id) == choice && outbox.selection(child.id) == ReplySelection(),
                   "Reply choices stay with their own conversation")
        outbox.edit("Draft", for: parent.id)
        try expect(outbox.draft(child.id).isEmpty && outbox.draft(parent.id) == "Draft", "Keep drafts with their original session")
        try expect(outbox.send(turn, store: store) && !outbox.send(turn, store: store), "Coalesce repeated clicks")
        try expect(outbox.selection(parent.id).speed == nil && outbox.deliveries[parent.id]?.turn.options.speed == .fast,
                   "A one-turn speed is retained for retries and cleared for the next draft")
        for _ in 0..<100 where outbox.busy(parent.id) { try await Task.sleep(for: .milliseconds(10)) }
        try expect(outbox.deliveries[parent.id]?.phase.retryable == true, "Keep an interrupted request available")
        choice.choose(nil)
        choice.mode = nil
        try expect(choice.options == ReplyOptions() && outbox.deliveries[parent.id]?.turn.options.effort == "medium",
                   "Clearing the picker cannot rewrite the pending delivery")
        store.library = library
        let duplicate = try ConversationTurn(source: parent, project: home.path, destination: .original, prompt: "Next")
        try expect(!outbox.send(duplicate, store: store) && outbox.send(turn, store: store), "Retry only the previous delivery ID")
        outbox.reset()
        let blockedStore = AppStore(defaults: defaults, localIndex: LocalIndex(home: home))
        blockedStore.library = library
        let blocked = ConversationOutbox { _ in throw CodexWorkflow.ReplyBlock.activeWriter }
        blocked.select(ReplySelection(speed: .fast), for: parent.id)
        try expect(blocked.send(turn, store: blockedStore), "Start an isolated writer refusal")
        for _ in 0..<100 where blocked.busy(parent.id) { try await Task.sleep(for: .milliseconds(10)) }
        try expect(blocked.deliveries[parent.id]?.phase == .notSent(.activeWriter) &&
                   blocked.deliveries[parent.id]?.keptNewDraft == false &&
                   blocked.draft(parent.id) == turn.prompt && blocked.selection(parent.id).speed == .fast,
                   "Restore drafts and one-turn options after an explicit pre-submit refusal")
        try expect(blocked.send(duplicate, store: blockedStore), "An unsent message can be edited and submitted again")
        blocked.edit("A newer draft", for: parent.id)
        for _ in 0..<100 where blocked.busy(parent.id) { try await Task.sleep(for: .milliseconds(10)) }
        try expect(blocked.draft(parent.id) == "A newer draft" &&
                   blocked.deliveries[parent.id]?.keptNewDraft == true &&
                   blocked.deliveries[parent.id]?.turn.prompt == duplicate.prompt && blocked.draft(child.id).isEmpty,
                   "A concurrent edit must survive a refused turn without losing its original text")
        blocked.dismiss(parent.id)
        try expect(blocked.draft(parent.id) == "A newer draft" && blocked.deliveries[parent.id] == nil,
                   "Clearing a refusal never clears the next draft")
        blocked.reset()
        await Task.yield()
        try expect(outbox.deliveries.isEmpty && outbox.draft(parent.id).isEmpty &&
                   outbox.selection(parent.id) == ReplySelection(), "Changing sources drops pending UI state")
    }

    private static func render() async throws {
        _ = NSApplication.shared
        try expect(!LocalPreview.allowed(URL(string: "https://example.org"), mainFrame: true) &&
                   !LocalPreview.allowed(URL(string: "file:///tmp/a"), mainFrame: false) &&
                   LocalPreview.height(.infinity) == nil && LocalPreview.height(5000) == 1200, "Constrain preview navigation and size")
        try expect(FormulaResources.assets != nil, "Bundle the local equation renderer")
        for mode in [LocalPreview.Mode.staticHTML, .figure, .math] {
            var height: CGFloat?, failed = false
            let delegate = IsolatedHTML.PreviewDelegate(mode: mode, height: Binding(get: { height }, set: { height = $0 }),
                                                        failed: Binding(get: { failed }, set: { failed = $0 }))
            let configuration = IsolatedHTML.configuration(for: delegate, terms: ["example", "P_"])
            try expect(!configuration.websiteDataStore.isPersistent &&
                       configuration.defaultWebpagePreferences.allowsContentJavaScript == (mode == .figure),
                       "Only the isolated figure can execute page scripts")
            let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 410, height: 170), configuration: configuration)
            defer { IsolatedHTML.dismantleNSView(view, coordinator: delegate) }
            view.navigationDelegate = delegate
            view.uiDelegate = delegate
            let source = mode == .math
                ? #"<p>Example <span data-tex="inline">P_{12}</span></p><span data-tex="display">\begin{pmatrix}0.8&amp;0.2\\0.3&amp;0.7\end{pmatrix}</span>"#
                : """
                <div style="height:59px"></div><script>
                if (self !== top && self.origin === 'null' && !window.webkit?.messageHandlers?.measure)
                  document.body.firstElementChild.style.height='117px';
                </script>
                """
            await IsolatedHTML.load(LocalPreview.page(source, mode: mode), into: view, delegate: delegate)
            for _ in 0..<240 where height == nil && !failed { try await Task.sleep(for: .milliseconds(25)) }
            try expect(!failed && height != nil, "Local preview should finish measuring \(mode)")
            if mode == .math {
                let count = try await view.evaluateJavaScript("document.querySelectorAll('.katex').length") as? Int
                try expect(count == 2, "Render the equation and the matrix without external resources")
                let marked = try await view.evaluateJavaScript("Array.from(document.querySelectorAll('mark'), m => m.textContent)") as? [String]
                try expect(marked == ["Example"], "Searching the prose must not dismantle the equation")
            } else {
                try expect(height == (mode == .figure ? 117 : 59), "An isolated interactive figure should execute without access to the app")
            }
            delegate.stop()
            delegate.fail()
            try expect(!failed, "Ignore late failures after a conversation preview has been removed")
        }
    }
}
