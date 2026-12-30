import ConcertinoCore
import SwiftUI

/// All offsets refer to the actual plain-text draft, including the original @alias.
/// No attachment characters, avatar data or session titles enter the message.
struct GroupMentionSpan: Equatable, Sendable {
    let alias: String
    let range: NSRange

    func deletion(in text: String, at caret: Int, aliases: [String]) -> NSRange? {
        let end = NSMaxRange(range)
        guard caret > range.location, caret <= end + 2, caret <= text.utf16.count else { return nil }
        if caret > end {
            let separator = (text as NSString).substring(with: NSRange(location: end, length: caret - end))
            guard separator == " " || (separator == ", " && GroupMentions.needsComma(alias, aliases: aliases))
            else { return nil }
        }
        return NSRange(location: range.location, length: max(end, caret) - range.location)
    }
}

/// An explicit choice ends a query. While typing a longer name, Tab or
/// a click may extend a recognized alias, but Return must preserve its body.
struct GroupMentionQuery: Equatable {
    let term: String
    let hasBody: Bool

    init?(_ suffix: String?, in ranges: [GroupMentionSpan], caret: Int, length: Int, editingAt: Int?) {
        guard let suffix else { return nil }
        term = suffix
        let start = caret - suffix.utf16.count - 1
        if let span = ranges.last(where: { $0.range.location == start }) {
            guard start == editingAt, NSMaxRange(span.range) < caret || caret == length else { return nil }
            hasBody = NSMaxRange(span.range) < caret
        } else {
            hasBody = false
        }
    }
}

struct GroupMentionEdit: Equatable {
    let range: NSRange
    let replacement: String

    init?(alias: String, text: String, caret: Int, query: String?, aliases: [String]) {
        guard let split = Range(NSRange(location: caret, length: 0), in: text)?.lowerBound else { return nil }
        var prefix = String(text[..<split])
        let suffix = text[split...]
        let current = GroupMentions.completion(in: prefix)
        let query = query ?? (current == "" ? "" : nil)
        if let query {
            guard current == query else { return nil }
            prefix.removeLast(query.count + 1)
        }
        let before = prefix.utf16.count
        if GroupMentions.matches(in: prefix + suffix, aliases: aliases).contains(where: { $0.alias == alias }) {
            range = NSRange(location: before, length: caret - before)
            replacement = ""
        } else {
            let inserted = GroupMentions.inserting(alias, in: prefix, aliases: aliases, completing: false)
            if inserted.hasPrefix(prefix) {
                range = NSRange(location: before, length: caret - before)
                var value = String(inserted.dropFirst(prefix.count))
                // The user already typed a valid marker here, possibly
                // immediately after CJK text. Do not invent a leading space.
                if query != nil && value.first == " " { value.removeFirst() }
                if suffix.first?.isWhitespace == true && value.last == " " { value.removeLast() }
                replacement = value
            } else {
                // A quote or unclosed code fence owns the cursor. Keep the
                // explicit recipient outside it, just as in the draft router.
                guard query == nil else { return nil }
                range = NSRange(location: 0, length: 0)
                replacement = String(inserted.dropLast(prefix.count))
            }
        }
    }
}

struct GroupMentionBadge: Equatable {
    let span: GroupMentionSpan
    let title: String
    let motif: Int

    var label: String { span.alias == title ? title : span.alias + " · " + title }
    var width: CGFloat {
        min(246, ceil((label as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 14)]).width) + 33)
    }
}

// Reserve one indivisible piece of the line for each completed name. The
// storage stays plain so AppKit can handle undo, copying and IME composition.
private final class MentionGlyphs: NSObject, NSLayoutManagerDelegate {
    var widths: [Int: CGFloat] = [:]

    func layoutManager(_ manager: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
                       properties: UnsafePointer<NSLayoutManager.GlyphProperty>, characterIndexes: UnsafePointer<Int>,
                       font: NSFont, forGlyphRange range: NSRange) -> Int {
        guard !widths.isEmpty else { return 0 }
        var result = Array(UnsafeBufferPointer(start: properties, count: range.length))
        for i in result.indices {
            if let width = widths[characterIndexes[i]] { result[i] = width > 0 ? .controlCharacter : .null }
        }
        manager.setGlyphs(glyphs, properties: result, characterIndexes: characterIndexes, font: font, forGlyphRange: range)
        return range.length
    }

    func layoutManager(_ manager: NSLayoutManager, shouldUse action: NSLayoutManager.ControlCharacterAction,
                       forControlCharacterAt offset: Int) -> NSLayoutManager.ControlCharacterAction {
        widths[offset] == nil ? action : .whitespace
    }

    func layoutManager(_ manager: NSLayoutManager, boundingBoxForControlGlyphAt glyphIndex: Int,
                       for container: NSTextContainer, proposedLineFragment line: NSRect, glyphPosition: NSPoint,
                       characterIndex offset: Int) -> NSRect {
        NSRect(x: 0, y: 0, width: min(widths[offset] ?? 0, line.width), height: line.height)
    }
}

private struct MentionLabel: View {
    let badge: GroupMentionBadge

    var body: some View {
        HStack(spacing: 4) {
            PlayerFace(badge.motif, size: 19)
            Text(verbatim: badge.label).lineLimit(1).truncationMode(.tail)
        }
        .font(.system(size: 14))
        .padding(.horizontal, 5)
        .frame(height: 22)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7))
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

struct GroupMentionField: NSViewRepresentable {
    @Environment(\.colorScheme) var scheme
    @Environment(\.colorGroupAvatars) var colored
    @Environment(\.isEnabled) var enabled
    @Binding var text: String
    @Binding var focused: Bool
    @Binding var cursor: Int?
    let handle: Handle
    let label: String
    let badges: [GroupMentionBadge]
    let aliases: [String]
    let command: (UInt16) -> Bool

    @MainActor final class Handle {
        weak var view: Editor?
    }

    /// The suggestions and the text view act as a single control. Only
    /// dismiss the editor for a click outside the whole composer.
    struct Bounds: NSViewRepresentable {
        let handle: Handle

        func makeNSView(context: Context) -> NSView {
            let area = NSView()
            context.coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak area, weak handle] event in
                guard let area, let window = area.window, window === event.window, let editor = handle?.view,
                      window.firstResponder === editor,
                      !area.bounds.intersection(area.visibleRect).contains(area.convert(event.locationInWindow, from: nil))
                else { return event }
                window.makeFirstResponder(nil)
                return event
            }
            return area
        }

        final class Coordinator { var monitor: Any? }
        func makeCoordinator() -> Coordinator { Coordinator() }
        func updateNSView(_ view: NSView, context: Context) {}
        static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
            if let monitor = coordinator.monitor { NSEvent.removeMonitor(monitor) }
        }
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        let view = Editor(usingTextLayoutManager: false)
        view.configure()
        scroll.documentView = view
        handle.view = view
        return scroll
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: ()) {
        guard let view = scroll.documentView as? Editor else { return }
        view.input = nil
        view.delegate = nil
        view.history.removeAllActions()
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? Editor else { return }
        let previous = view.input
        view.setAccessibilityLabel(label)
        view.isEditable = enabled
        if view.string != text && !view.hasMarkedText() {
            view.input = nil
            view.resetCompletion()
            view.string = text
            view.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
            view.history.removeAllActions()
        }
        view.input = self
        if badges != previous?.badges || scheme != previous?.scheme || colored != previous?.colored {
            view.decorate()
        }
        if focused && view.window?.firstResponder !== view {
            DispatchQueue.main.async { [weak view] in
                guard let view, view.input?.focused == true, view.window?.firstResponder !== view else { return }
                view.window?.makeFirstResponder(view)
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView scroll: NSScrollView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, let editor = handle.view,
              let layout = editor.layoutManager, let container = editor.textContainer else { return nil }
        if editor.frame.width != width { editor.setFrameSize(NSSize(width: width, height: editor.frame.height)) }
        layout.ensureLayout(forBoundingRect: CGRect(x: 0, y: 0, width: width, height: 110), in: container)
        let height = max(layout.usedRect(for: container).maxY, layout.extraLineFragmentRect.maxY)
        return CGSize(width: width, height: min(110, max(22, ceil(height))))
    }

    final class Editor: NSTextView, NSTextViewDelegate {
        var input: GroupMentionField?
        let history = UndoManager()
        private let glyphs = MentionGlyphs()
        private var tags: [(NSRange, NSView)] = []
        private(set) var editingAt: Int?
        private var inserted: NSRange?

        func resetCompletion() {
            editingAt = nil
            inserted = nil
        }

        func complete(_ edit: GroupMentionEdit, markedLength: Int) {
            window?.makeFirstResponder(self)
            if markedLength > 0 { unmarkText() }
            let range = NSRange(location: edit.range.location, length: edit.range.length + markedLength)
            guard range.length > 0 || !edit.replacement.isEmpty else { return }
            resetCompletion()
            breakUndoCoalescing()
            insertText(edit.replacement, replacementRange: range)
            breakUndoCoalescing()
            if !edit.replacement.isEmpty {
                inserted = NSRange(location: range.location, length: edit.replacement.utf16.count)
            }
        }

        func configure() {
            delegate = self
            layoutManager?.delegate = glyphs
            isRichText = false
            importsGraphics = false
            drawsBackground = false
            isAutomaticQuoteSubstitutionEnabled = false
            isAutomaticDashSubstitutionEnabled = false
            isAutomaticTextReplacementEnabled = false
            isAutomaticSpellingCorrectionEnabled = false
            isAutomaticLinkDetectionEnabled = false
            smartInsertDeleteEnabled = false
            allowsUndo = true
            isVerticallyResizable = true
            isHorizontallyResizable = false
            autoresizingMask = [.width]
            maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            textContainer?.widthTracksTextView = true
            textContainer?.lineFragmentPadding = 0
            font = .systemFont(ofSize: 14)
            textColor = .labelColor
            let paragraph = NSMutableParagraphStyle()
            paragraph.minimumLineHeight = 22
            defaultParagraphStyle = paragraph
            typingAttributes[.paragraphStyle] = paragraph
            typingAttributes[.baselineOffset] = 2.5
        }

        func undoManager(for view: NSTextView) -> UndoManager? { history }

        func decorate() {
            guard let input, let layout = layoutManager else { return }
            for (_, tag) in tags { tag.removeFromSuperview() }
            tags.removeAll(keepingCapacity: true)
            glyphs.widths.removeAll(keepingCapacity: true)
            for badge in input.badges {
                let range = badge.span.range
                guard NSMaxRange(range) <= string.utf16.count else { continue }
                for i in range.location..<NSMaxRange(range) { glyphs.widths[i] = i == range.location ? badge.width : 0 }
                let tag = NSHostingView(rootView: MentionLabel(badge: badge)
                    .environment(\.colorScheme, input.scheme).environment(\.colorGroupAvatars, input.colored))
                tag.sizingOptions = []
                tags.append((range, tag))
                addSubview(tag)
            }
            let all = NSRange(location: 0, length: string.utf16.count)
            layout.invalidateGlyphs(forCharacterRange: all, changeInLength: 0, actualCharacterRange: nil)
            layout.invalidateLayout(forCharacterRange: all, actualCharacterRange: nil)
            updateInsertionPointStateAndRestartTimer(true)
            needsLayout = true
            needsDisplay = true
        }

        override func layout() {
            super.layout()
            guard let layout = layoutManager, let container = textContainer else { return }
            for (range, tag) in tags where NSMaxRange(range) <= string.utf16.count {
                let glyph = NSRange(location: layout.glyphIndexForCharacter(at: range.location), length: 1)
                let rect = layout.boundingRect(forGlyphRange: glyph, in: container)
                tag.frame = NSRect(x: textContainerOrigin.x + rect.minX, y: textContainerOrigin.y + rect.midY - 11,
                                   width: min(glyphs.widths[range.location] ?? rect.width, container.size.width), height: 22)
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

        override func becomeFirstResponder() -> Bool {
            guard super.becomeFirstResponder() else { return false }
            if input?.focused == false { input?.focused = true }
            return true
        }

        override func resignFirstResponder() -> Bool {
            guard super.resignFirstResponder() else { return false }
            if input?.focused == true { input?.focused = false }
            return true
        }

        func textDidChange(_ notification: Notification) {
            inserted = nil
            let end = selectedRange().location
            let source = string as NSString
            if end > 0, end <= source.length, [64, 0xFF20].contains(source.character(at: end - 1)) {
                editingAt = end - 1
            } else if let editingAt, end <= editingAt || end > editingAt + 65 {
                self.editingAt = nil
            }
            input?.text = string
            updateCursor()
        }
        func textViewDidChangeSelection(_ notification: Notification) { updateCursor() }

        private func updateCursor() {
            guard let input, input.text == string, !hasMarkedText() else { return }
            let range = selectedRange()
            let position = range.length == 0 && range.location < string.utf16.count ? range.location : nil
            if input.cursor != position { input.cursor = position }
        }

        override func keyDown(with event: NSEvent) {
            if !hasMarkedText(), event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
               [36, 76, 48, 53, 125, 126].contains(event.keyCode) {
                if event.isARepeat && [36, 76, 48].contains(event.keyCode) { return }
                if input?.command(event.keyCode) == true { return }
            }
            super.keyDown(with: event)
        }

        override func deleteBackward(_ sender: Any?) {
            let selection = selectedRange()
            guard !hasMarkedText(), selection.length == 0, let input, string == input.text else {
                super.deleteBackward(sender)
                return
            }
            let range: NSRange?
            if let inserted, NSMaxRange(inserted) == selection.location {
                range = inserted
            } else {
                range = input.badges.last(where: { $0.span.range.location < selection.location })?.span
                    .deletion(in: string, at: selection.location, aliases: input.aliases)
            }
            guard let range else { super.deleteBackward(sender); return }
            breakUndoCoalescing()
            insertText("", replacementRange: range)
            breakUndoCoalescing()
        }
    }
}
