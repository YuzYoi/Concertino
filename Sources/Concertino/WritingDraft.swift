import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

/// The editor owns its text and undo stack. SwiftUI sees only small changes
/// to the controls, never a new copy of a long document for each keystroke.
@MainActor final class WritingBuffer: NSObject, ObservableObject, NSTextViewDelegate {
    struct Controls: Equatable {
        var dirty = false
        var selected = false
        var multipleSelections = false
        var empty = false
        var canUndo = false
        var canRedo = false
    }

    let original: String
    let documents = MessageDocuments()
    let edits = PassthroughSubject<Void, Never>()
    private var saved: String
    private var savedLength: Int
    private let history = UndoManager()
    private(set) weak var editor: NSTextView?
    @Published private(set) var controls = Controls()
    @Published private(set) var insertFailed = false
    private static let active = NSHashTable<WritingBuffer>.weakObjects()
    static var hasUnsavedChanges: Bool { active.allObjects.contains { $0.dirty } }

    init(_ text: String) {
        original = text
        saved = text
        savedLength = text.utf16.count
        super.init()
        controls.empty = text.isEmpty
        // Menu and keyboard undo bypass the toolbar. Wait for AppKit to
        // finish moving the operation to the opposite stack before reading it.
        for event in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(textDidChange(_:)),
                                                    name: event, object: history)
        }
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    var text: String { editor?.string ?? original }

    private var dirty: Bool {
        guard let editor, let storage = editor.textStorage else { return false }
        return storage.length != savedLength || !editor.string.utf8.elementsEqual(saved.utf8)
    }

    func attach(_ view: NSTextView) {
        editor = view
        view.allowsUndo = true
        view.delegate = self
        Self.active.add(self)
    }

    func detach(_ view: NSTextView) {
        guard editor === view else { return }
        Self.active.remove(self)
        view.delegate = nil
        editor = nil
        history.removeAllActions()
    }

    func undoManager(for view: NSTextView) -> UndoManager? { history }
    func textDidChange(_ notification: Notification) {
        refresh()
        edits.send()
    }
    func textViewDidChangeSelection(_ notification: Notification) {
        guard let editor else { return }
        var updated = controls
        updated.selected = editor.selectedRange().length > 0
        updated.multipleSelections = editor.selectedRanges.count != 1
        if controls != updated { controls = updated }
    }

    func refresh() {
        guard let editor, let storage = editor.textStorage else { return }
        let updated = Controls(dirty: dirty,
                               selected: editor.selectedRange().length > 0,
                               multipleSelections: editor.selectedRanges.count != 1, empty: storage.length == 0,
                               canUndo: history.canUndo, canRedo: history.canRedo)
        if controls != updated { controls = updated }
    }

    func undo(redo: Bool = false) {
        editor?.breakUndoCoalescing()
        if redo { history.redo() } else { history.undo() }
    }

    func markSaved(_ snapshot: String) {
        saved = snapshot
        savedLength = snapshot.utf16.count
        refresh()
    }

    func finish(inserting text: String?, using insert: ((String) -> Bool)?, dismiss: () -> Void) {
        if let text, insert?(text) != true {
            insertFailed = true
            return
        }
        dismiss()
    }

    /// A stale or split UTF-16 range must never turn into "insert everything".
    func insertion(selection: Bool) -> String? {
        guard let editor, !editor.hasMarkedText(), editor.selectedRanges.count == 1,
              (editor.selectedRange().length > 0) == selection else { return nil }
        let source = editor.string
        if !selection { return source.isEmpty ? nil : source }
        guard let range = Range(editor.selectedRange(), in: source), !range.isEmpty else { return nil }
        return String(source[range])
    }

    nonisolated static func write(_ snapshot: String, to url: URL) throws {
        guard url.isFileURL, url.pathExtension.lowercased() == "md" else { throw CocoaError(.fileWriteInvalidFileName) }
        try Data(snapshot.utf8).write(to: url, options: .atomic)
    }
}

/// TextKit estimates the height of a long document again when its width
/// changes. Keep a visible line in place instead of preserving an old y offset.
private final class WritingTextView: NSTextView {
    override func setFrameSize(_ newSize: NSSize) {
        guard let window, frame.width > 0, newSize.width > 0, newSize.width != frame.width,
              visibleRect.minY > 0, !visibleRect.isEmpty else {
            super.setFrameSize(newSize)
            return
        }
        let selection = selectedRange()
        guard selection.location != NSNotFound else { super.setFrameSize(newSize); return }
        let point = NSPoint(x: textContainerOrigin.x + (textContainer?.lineFragmentPadding ?? 0), y: visibleRect.midY)
        let caret = firstRect(forCharacterRange: NSRange(location: selection.location, length: 0), actualRange: nil)
        let caretY = convert(window.convertFromScreen(caret), from: nil).midY
        let selectedLine = caret.height > 0 && (visibleRect.minY...visibleRect.maxY).contains(caretY)
        let index = selectedLine ? selection.location : characterIndexForInsertion(at: point)
        let offset = selectedLine ? caretY - visibleRect.minY : visibleRect.height / 2
        guard index != NSNotFound else { super.setFrameSize(newSize); return }
        super.setFrameSize(newSize)
        // Wait for the clip view to settle. A newer resize or edit wins.
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window, self.frame.width == newSize.width,
                  self.selectedRange() == selection, let storage = self.textStorage, index <= storage.length else { return }
            let range = NSRange(location: index, length: 0)
            self.scrollRangeToVisible(range)
            let updated = self.firstRect(forCharacterRange: range, actualRange: nil)
            guard updated.height > 0 else { return }
            let target = self.convert(window.convertFromScreen(updated), from: nil).midY
            self.scroll(NSPoint(x: 0, y: target - offset))
        }
    }
}

private struct WritingPage: NSViewRepresentable {
    let buffer: WritingBuffer
    let original: Bool
    let label: String
    var editable = false

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = WritingTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.autohidesScrollers = true
        let view = scroll.documentView as! NSTextView
        view.isRichText = false
        view.importsGraphics = false
        view.isEditable = editable
        view.isSelectable = true
        view.drawsBackground = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isAutomaticDataDetectionEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        view.smartInsertDeleteEnabled = false
        view.textContainerInset = NSSize(width: 21, height: 21)
        view.font = .systemFont(ofSize: 15)
        view.textColor = .labelColor
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 5
        view.defaultParagraphStyle = paragraph
        view.string = buffer.original
        view.setSelectedRange(NSRange(location: 0, length: 0))
        view.setAccessibilityLabel(label)
        if !original { buffer.attach(view) }
        return scroll
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        guard let view = nsView.documentView as? NSTextView, view.isEditable != editable else { return }
        view.isEditable = editable
    }

    static func dismantleNSView(_ nsView: NSScrollView, coordinator: ()) {
        guard let editor = nsView.documentView as? NSTextView else { return }
        (editor.delegate as? WritingBuffer)?.detach(editor)
    }
}

private struct WritingPreview: View {
    @Environment(\.detailLayout) private var layout
    let buffer: WritingBuffer
    @ViewState private var ready: String?
    @ViewState private var revision = 0

    var body: some View {
        Group {
            if let ready {
                ScrollView {
                    MessageBody(text: ready, terms: [], documents: buffer.documents, typography: layout.readerTypography,
                                assistantSession: nil, canPreviewHTML: false)
                        .equatable()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 26).padding(.vertical, 21)
                }
            } else { ProgressView().controlSize(.small) }
        }
        .onReceive(buffer.edits) { revision &+= 1 }
        .task(id: revision) {
            // Keep the last rendered page visible while typing. Take just
            // one snapshot after a pause, without observing the whole draft.
            if revision != 0 {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            let snapshot = buffer.text, documents = buffer.documents
            await Task.detached(priority: .userInitiated) {
                _ = documents.document(snapshot, assistant: false)
            }.value
            if !Task.isCancelled { ready = snapshot }
        }
    }
}

struct WritingDraft: View {
    static var hasUnsavedChanges: Bool { WritingBuffer.hasUnsavedChanges }
    private enum Mode: String, CaseIterable { case edit = "Edit", preview = "Preview", original = "Original" }
    @Environment(\.appLanguage) private var lang
    @Environment(\.dismiss) private var dismiss
    @StateObject private var buffer: WritingBuffer
    @ViewState private var mode = Mode.edit
    @ViewState private var saving = false
    @ViewState private var saveFailed = false
    @ViewState private var confirming = false
    @ViewState private var copied = false
    @ViewState private var pendingInsert: String?
    private let onInsert: ((String) -> Bool)?

    init(text: String, onInsert: ((String) -> Bool)? = nil) {
        _buffer = StateObject(wrappedValue: WritingBuffer(text))
        self.onInsert = onInsert
    }

    var body: some View {
        if #available(macOS 15.0, *) {
            content.presentationSizing(.fitted)
        } else {
            content
        }
    }

    private var content: some View {
        GeometryReader { area in
            let compact = area.size.width < 540 && onInsert != nil && mode != .original
            let split = mode == .preview && area.size.width >= 800
            let editing = mode == .edit || split
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    closeButton
                    ChartModePicker(selection: $mode, modes: Mode.allCases, label: lang.text("Writing")) {
                        lang.text($0.rawValue)
                    }
                    Spacer(minLength: 0)
                    if editing { historyButtons }
                    if !compact {
                        if editing { Hairline(axis: .vertical).frame(height: 16) }
                        fileActions(compact: false)
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 11)
                Hairline()
                if buffer.insertFailed {
                    Label(lang.text("Couldn’t insert the text. Copy or save your edits before closing."), systemImage: "exclamationmark.circle")
                        .font(.callout).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 16).padding(.top, 8)
                }
                pages(split: split, editing: editing, width: area.size.width)
                if compact {
                    Hairline()
                    fileActions(compact: true)
                        .padding(.horizontal, 16).padding(.vertical, 9)
                }
            }
            .task(id: editing) {
                await Task.yield()
                guard !Task.isCancelled, let editor = buffer.editor, let window = editor.window else { return }
                if editing {
                    if mode == .edit || window.firstResponder === window { window.makeFirstResponder(editor) }
                } else if window.firstResponder === editor { window.makeFirstResponder(nil) }
            }
        }
        .frame(minWidth: 410, idealWidth: 860, maxWidth: 1200, minHeight: 300, idealHeight: 550, maxHeight: 900)
        .background(Surface.paper)
        .disabled(saving)
        .interactiveDismissDisabled(saving || buffer.controls.dirty)
        .onExitCommand { close() }
        .onChange(of: mode) { copied = false }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { copied = false }
        }
        .alert(lang.text("Save your edits?"), isPresented: $confirming) {
            Button(lang.text("Save Markdown…")) { save(closeAfter: true) }
            Button(lang.text(pendingInsert == nil ? "Discard edits" : "Insert without saving"), role: .destructive) {
                finish(inserting: pendingInsert)
            }
            Button(lang.text("Keep editing"), role: .cancel) { pendingInsert = nil }
        } message: {
            Text(lang.text("The original reply stays unchanged. Unsaved edits will be lost when you close this draft."))
        }
        .alert(lang.text("Couldn’t save the Markdown file."), isPresented: $saveFailed) {
            Button(lang.text("Keep editing"), role: .cancel) {}
        }
    }

    private func pages(split: Bool, editing: Bool, width: CGFloat) -> some View {
        let divider = (width / 2).rounded(.down)
        // The same NSTextView must survive every mode and width change.
        // Keep its selection, undo manager and scroll position attached.
        return ZStack(alignment: .leading) {
            WritingPage(buffer: buffer, original: false, label: lang.text("Markdown draft"),
                        editable: editing && !saving)
                .frame(width: split ? divider : width)
                .opacity(editing ? 1 : 0).allowsHitTesting(editing)
                .accessibilityHidden(!editing)
            if mode == .original {
                WritingPage(buffer: buffer, original: true, label: lang.text("Original"))
            } else if mode == .preview {
                HStack(spacing: 0) {
                    if split { Hairline(axis: .vertical) }
                    WritingPreview(buffer: buffer)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .padding(.leading, split ? divider : 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var closeButton: some View {
        HeaderIconButton(action: { close() }) { Image(systemName: "xmark") }
            .keyboardShortcut("w")
            .help(lang.text("Close")).accessibilityLabel(lang.text("Close"))
            .accessibilityValue(buffer.controls.dirty ? lang.text("Unsaved") : "")
            .overlay(alignment: .topTrailing) {
                if buffer.controls.dirty {
                    Circle().fill(.secondary).frame(width: 6, height: 6)
                        .help(lang.text("Unsaved")).accessibilityHidden(true)
                }
            }
    }

    private var historyButtons: some View {
        HStack(spacing: 2) {
            HeaderIconButton(action: { buffer.undo() }) { Image(systemName: "arrow.uturn.backward") }
                .help(lang.text("Undo")).accessibilityLabel(lang.text("Undo")).disabled(!buffer.controls.canUndo)
            HeaderIconButton(action: { buffer.undo(redo: true) }) { Image(systemName: "arrow.uturn.forward") }
                .help(lang.text("Redo")).accessibilityLabel(lang.text("Redo")).disabled(!buffer.controls.canRedo)
        }
    }

    private func fileActions(compact: Bool) -> some View {
        HStack(spacing: 2) {
            let copyLabel = lang.text(copied ? "Copied" : "Copy")
            HeaderIconButton(action: {
                let value = mode == .original ? buffer.original : buffer.text
                guard !value.isEmpty else { return }
                NSPasteboard.general.clearContents()
                copied = NSPasteboard.general.setString(value, forType: .string)
            }) { Image(systemName: copied ? "checkmark" : "doc.on.doc") }
                .help(copyLabel).accessibilityLabel(copyLabel)
                .disabled(mode == .original ? buffer.original.isEmpty : buffer.controls.empty)
            if mode != .original {
                HeaderIconButton(action: { save() }) { Image(systemName: "square.and.arrow.down") }
                    .help(lang.text("Save Markdown…")).accessibilityLabel(lang.text("Save Markdown…"))
                    .keyboardShortcut("s")
            }
            if compact { Spacer(minLength: 0) }
            if onInsert != nil, mode != .original {
                // Shrinking a split preview must never turn a selection
                // into a full-draft insertion, even while the editor is hidden.
                let selected = buffer.controls.selected
                let title = lang.text(selected ? "Insert selection" : "Insert full draft")
                Button {
                    if let text = buffer.insertion(selection: selected) { close(inserting: text) }
                } label: {
                    ZStack {
                        Text(lang.text("Insert selection")).hidden()
                        Text(lang.text("Insert full draft")).hidden()
                        Text(title)
                    }
                    .font(.body.weight(.medium))
                }
                .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 13))
                .accessibilityLabel(title)
                .disabled(buffer.controls.empty || buffer.controls.multipleSelections)
                .fixedSize().padding(.leading, 8)
            }
        }
    }

    private func close(inserting text: String? = nil) {
        guard !saving else { return }
        buffer.refresh()
        if buffer.controls.dirty {
            pendingInsert = text
            confirming = true
        } else { finish(inserting: text) }
    }

    private func finish(inserting selected: String?) {
        pendingInsert = nil
        buffer.finish(inserting: selected, using: onInsert) { dismiss() }
    }

    private func save(closeAfter: Bool = false) {
        guard !saving, let window = buffer.editor?.window else { return }
        saving = true
        Task { @MainActor in
            defer { saving = false; pendingInsert = nil }
            let panel = NSSavePanel()
            panel.nameFieldStringValue = lang.text("Writing") + ".md"
            if let markdown = UTType(filenameExtension: "md") { panel.allowedContentTypes = [markdown] }
            guard await panel.beginSheetModal(for: window) == .OK, let file = panel.url else { return }
            let snapshot = buffer.text
            do {
                try await Task.detached(priority: .userInitiated) { try WritingBuffer.write(snapshot, to: file) }.value
                buffer.markSaved(snapshot)
                if closeAfter && !buffer.controls.dirty { finish(inserting: pendingInsert) }
            } catch { saveFailed = true }
        }
    }
}
