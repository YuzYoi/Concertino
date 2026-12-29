import AppKit

/// The main window and application menu confirm. The status item’s Quit,
/// system termination and update helper go straight to normal shutdown checks.
@MainActor enum QuitConfirmation {
    private static var presenting = false
    private static var approvedDiscard = false

    static func alert(in lang: AppLanguage, unsaved: Bool = false) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = lang.text("Quit Concertino?")
        if unsaved {
            alert.informativeText = lang.text("Your unsaved writing edits will be lost.")
        }
        let quit = alert.addButton(withTitle: lang.text(unsaved ? "Discard and quit" : "Quit"))
        let cancel = alert.addButton(withTitle: lang.text("Cancel"))
        quit.keyEquivalent = ""
        alert.window.initialFirstResponder = cancel
        alert.window.defaultButtonCell = cancel.cell as? NSButtonCell
        return alert
    }

    static func request(in lang: AppLanguage) {
        let unsaved = WritingDraft.hasUnsavedChanges
        guard confirm(in: lang, unsaved: unsaved) else { return }
        approvedDiscard = unsaved
        defer { approvedDiscard = false }
        NSApp.terminate(nil)
    }

    // The status item, updater and system may request termination directly.
    static func canTerminate(in lang: AppLanguage) -> Bool {
        approvedDiscard || !WritingDraft.hasUnsavedChanges || confirm(in: lang, unsaved: true)
    }

    private static func confirm(in lang: AppLanguage, unsaved: Bool) -> Bool {
        guard !presenting else { return false }
        presenting = true
        defer { presenting = false }
        let alert = alert(in: lang, unsaved: unsaved)
        NSApp.activate()
        // Making Cancel the default replaces its Escape equivalent with Return.
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.window === alert.window, event.charactersIgnoringModifiers == "\u{1b}" else { return event }
            NSApp.stopModal(withCode: .alertSecondButtonReturn)
            return nil
        }
        let choice = alert.runModal()
        if let monitor { NSEvent.removeMonitor(monitor) }
        return choice == .alertFirstButtonReturn
    }
}
