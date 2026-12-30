import AppKit

/// The main window and application menu confirm. The status item’s Quit,
/// system termination and update helper go straight to normal shutdown checks.
@MainActor enum QuitConfirmation {
    private static var presenting = false

    static func alert(in lang: AppLanguage) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = lang.text("Quit Concertino?")
        let quit = alert.addButton(withTitle: lang.text("Quit"))
        let cancel = alert.addButton(withTitle: lang.text("Cancel"))
        quit.keyEquivalent = ""
        alert.window.initialFirstResponder = cancel
        alert.window.defaultButtonCell = cancel.cell as? NSButtonCell
        return alert
    }

    static func request(in lang: AppLanguage) {
        guard confirm(in: lang) else { return }
        NSApp.terminate(nil)
    }

    private static func confirm(in lang: AppLanguage) -> Bool {
        guard !presenting else { return false }
        presenting = true
        defer { presenting = false }
        let alert = alert(in: lang)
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
