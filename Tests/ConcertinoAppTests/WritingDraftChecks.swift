import AppKit
@testable import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
import XCTest
@testable import Concertino
#endif

@MainActor enum WritingDraftChecks {
    static func run() throws {
        let excerpt = "🌱 é\nはじめに"
        let source = "# \(excerpt)\n\n**正文**  \n"
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 420, height: 300))
        view.isRichText = false
        view.string = source
        let buffer = WritingBuffer(source)
        buffer.attach(view)
        view.setSelectedRange((source as NSString).range(of: excerpt))
        try expect(buffer.controls.selected && buffer.insertion(selection: true) == excerpt,
                   "Insert only the selected Unicode text, preserving line breaks")
        try expect(buffer.insertion(selection: false) == nil, "A new selection must invalidate a stale full-draft action")
        view.isEditable = false
        try expect(buffer.insertion(selection: true) == excerpt && buffer.insertion(selection: false) == nil,
                   "Collapsing a split preview must keep the insertion scoped to the selection")
        view.selectedRanges = [(source as NSString).range(of: "はじめに"), (source as NSString).range(of: "正文")]
            .map { NSValue(range: $0) }
        try expect(buffer.controls.multipleSelections && buffer.insertion(selection: true) == nil &&
                   buffer.insertion(selection: false) == nil, "Disjoint ranges cannot silently insert one range or the draft")
        view.isEditable = true
        view.setSelectedRange(NSRange(location: 0, length: 0))
        try expect(!buffer.controls.multipleSelections && buffer.insertion(selection: true) == nil &&
                   buffer.insertion(selection: false) == source,
                   "A lost selection cannot silently insert the entire draft")

        view.insertText("案", replacementRange: (source as NSString).range(of: "文"))
        let edited = buffer.text
        try expect(edited.contains("正案") && buffer.original == source && buffer.controls.dirty && buffer.controls.canUndo,
                   "A same-length edit is dirty and leaves the original reply intact")
        buffer.undo()
        try expect(buffer.text == source && !buffer.controls.dirty && buffer.controls.canRedo,
                   "Undo to the initial reply clears the dirty state")
        buffer.undo(redo: true)
        try expect(buffer.text == edited && buffer.controls.dirty, "Redo restores the edited draft")
        view.setSelectedRange((edited as NSString).range(of: excerpt))
        var events = [String]()
        let dismiss = { events.append("dismiss") }
        buffer.finish(inserting: excerpt, using: { _ in false }, dismiss: dismiss)
        try expect(events.isEmpty && buffer.insertFailed && buffer.controls.canUndo && buffer.controls.dirty &&
                   buffer.text == edited && buffer.insertion(selection: true) == excerpt && WritingDraft.hasUnsavedChanges,
                   "A rejected insertion must keep the editor, selection, undo history and unsaved changes")
        buffer.finish(inserting: excerpt, using: nil, dismiss: dismiss)
        try expect(events.isEmpty, "Losing the destination is not a request to discard edits")
        buffer.finish(inserting: excerpt, using: { events.append($0); return true }, dismiss: dismiss)
        try expect(events == [excerpt, "dismiss"], "Insert exactly once before dismissing the editor")

        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        defer { try? FileManager.default.removeItem(at: url) }
        try WritingBuffer.write(edited, to: url)
        let bytes = try Data(contentsOf: url)
        try expect(bytes == Data(edited.utf8), "Markdown export preserves the exact text and trailing spaces")
        buffer.markSaved(edited)
        try expect(!buffer.controls.dirty && buffer.original == source, "Save advances only the clean baseline")
        view.undoManager?.undo()
        try expect(buffer.controls.dirty && buffer.text == source && buffer.controls.canRedo,
                   "System undo after save must refresh both the warning and the redo button")
        view.undoManager?.redo()
        try expect(!buffer.controls.dirty && buffer.controls.canUndo, "System redo returns to the saved baseline")
        buffer.undo()

        let other = NSTextView(frame: view.frame)
        weak var released: WritingBuffer?
        try autoreleasepool {
            let second = WritingBuffer("")
            released = second
            second.attach(other)
            try expect(WritingDraft.hasUnsavedChanges, "A clean second window cannot cancel the first one's warning")
            other.insertText("案", replacementRange: NSRange(location: 0, length: 0))
            buffer.detach(view)
            try expect(WritingDraft.hasUnsavedChanges, "Closing one window leaves another edited draft protected")
            second.markSaved("案")
            try expect(!WritingDraft.hasUnsavedChanges, "Detached windows cannot leave stale warnings")
        }
        try expect(released == nil && !WritingDraft.hasUnsavedChanges, "The quit check must not retain drafts")
        try checkPreviewEdits()
        try checkDestination()
    }

    private static func checkDestination() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let suite = "WritingDraftChecks." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AppStore(defaults: defaults, localIndex: LocalIndex(home: home))
        func session() -> Session {
            let id = UUID().uuidString.lowercased()
            return Session(agent: .codex, uuid: id, title: "Same title", roots: [home.path], updated: .now,
                           archived: false, isChild: false, isSideChat: false, projectID: nil,
                           sourceFile: home.appendingPathComponent(id), codexDirectory: home.path, codexProjectID: "project")
        }
        let one = session(), two = session(), route = Route.project(home.path)
        var library = Library()
        library.sessions = [one, two]
        library.projects = [Project(path: home.path, agents: [.codex], sessions: library.sessions)]
        store.library = library
        store.route = route
        let outbox = store.conversationOutbox
        store.selectedSessions[route] = one.id
        let split = ReaderDraft(text: "source", source: one, splitRoute: route, store: store).insertion(in: store)
        try expect(split?("prefix") == true, "Split reader accepts a draft in the selected session")
        store.selectedSessions[route] = two.id
        try expect(split?("stale") == false, "A changed split selection must reject the old insertion")

        store.show(one)
        let insert = ReaderDraft(text: "source", source: one, splitRoute: nil, store: store).insertion(in: store)
        let text = "🌱 e\u{301}  \n"
        try expect(insert?(text) == true, "The active reader can append a selection")
        store.show(two)
        try expect(insert?("stale") == false, "Do not redirect edits to another reader with the same title")
        store.back()
        store.route = .overview
        try expect(insert?("stale") == false, "A hidden reader cannot accept an insertion")
        store.route = route
        store.library.sessions[0].sourceFile = home.appendingPathComponent("replacement")
        try expect(insert?("stale") == false, "A replacement transcript cannot receive the original edits")
        store.library = library
        store.library.projects = []
        try expect(insert?("stale") == false, "A lost project invalidates the original draft destination")
        try expect(outbox.draft(one.id).utf8.elementsEqual(("prefix\n\n" + text).utf8) &&
                   outbox.draft(two.id).isEmpty && outbox.deliveries.isEmpty,
                   "Append exact text only to the original draft without sending anything")
        store.library = library
        outbox.edit("", for: one.id)
        let observer = outbox.inserted.sink { outbox.edit("é", for: $0) }
        defer { observer.cancel() }
        try expect(insert?("e\u{301}") == false && outbox.draft(one.id).utf8.count == 2,
                   "Do not close if the destination replaced the inserted bytes with equivalent Unicode")
    }

    private static func checkPreviewEdits() throws {
        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 420, height: 300))
        editor.isRichText = false
        let buffer = WritingBuffer("")
        buffer.attach(editor)
        defer { buffer.detach(editor) }
        try expect(buffer.controls.empty && buffer.insertion(selection: false) == nil, "Never insert an empty draft")
        var edits = 0
        let observer = buffer.edits.sink { edits += 1 }
        defer { observer.cancel() }
        for character in ["文", "稿", "🌱"] {
            let previous = edits
            editor.insertText(character, replacementRange: editor.selectedRange())
            try expect(edits > previous, "Preview must update even when the controls did not change")
        }
        let beforeSelection = edits
        editor.setSelectedRange(NSRange(location: 0, length: 1))
        try expect(edits == beforeSelection, "Selecting text must not reparse a long draft")
        editor.setMarkedText("候", selectedRange: NSRange(location: 1, length: 0),
                             replacementRange: editor.selectedRange())
        try expect(editor.hasMarkedText() && buffer.insertion(selection: false) == nil &&
                   buffer.insertion(selection: true) == nil, "Never insert uncommitted input")
        editor.unmarkText()
        editor.insertText("", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        try expect(buffer.controls.empty && buffer.insertion(selection: false) == nil &&
                   !buffer.controls.dirty, "Clearing a new draft returns to a clean, empty state")
    }
}

#if !CONCERTINO_PORTABLE_TEST
final class WritingDraftTests: XCTestCase {
    @MainActor func testDraft() throws { try WritingDraftChecks.run() }
}
#endif
