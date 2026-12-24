import AppKit

/// A local control request can never approve itself, including through
/// Return in the window that was active before the sheet appeared.
@MainActor enum LocalApproval {
    static func alert(language lang: AppLanguage, origin: String, action: LocalCommand.Action, details: [String]) -> NSAlert {
        let alert = NSAlert()
        let source = ["codex": "Codex", "antigravity": "Antigravity", "cli": "Concertino CLI"][origin] ?? "Concertino"
        alert.messageText = lang.text("Control." + action.rawValue, source)
        // Names can come from another application. Keep each value on a
        // single logical line and never interpret it as markup.
        let rows = details.map { text in
            String(text.unicodeScalars.map { scalar -> Character in
                switch scalar.properties.generalCategory {
                case .control, .format, .lineSeparator, .paragraphSeparator: " "
                default: Character(scalar)
                }
            })
        }
        alert.informativeText = rows.joined(separator: "\n")
        let confirm = alert.addButton(withTitle: lang.text("Allow once"))
        let cancel = alert.addButton(withTitle: lang.text("Cancel"))
        confirm.keyEquivalent = ""
        cancel.keyEquivalent = "\u{1b}"
        alert.window.defaultButtonCell = cancel.cell as? NSButtonCell
        alert.window.initialFirstResponder = cancel
        return alert
    }

    static func request(in window: NSWindow, language: AppLanguage, origin: String,
                        action: LocalCommand.Action, details: [String]) async -> Bool {
        guard action.needsApproval, details.joined().count <= 1024 else { return false }
        let prompt = alert(language: language, origin: origin, action: action, details: details)
        let sheet = prompt.window
        DispatchQueue.main.asyncAfter(deadline: .now() + 75) { [weak window, weak sheet] in
            guard let window, let sheet, window.attachedSheet === sheet else { return }
            window.endSheet(sheet, returnCode: .cancel)
        }
        let choice = await prompt.beginSheetModal(for: window)
        return choice == .alertFirstButtonReturn && !Task.isCancelled
    }
}
