import AppKit
import Combine
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

@MainActor
enum LibraryWindowChecks {
    // Exercise AppKit notifications without ordering a real window on screen,
    // changing the test runner's activation policy or activating another app.
    private final class Window: NSWindow {
        var shown = 0
        var minimized = false
        var stillVisible = false
        override var isVisible: Bool { stillVisible }
        override var isMiniaturized: Bool { minimized }
        override func makeKeyAndOrderFront(_ sender: Any?) { shown += 1 }
        override func deminiaturize(_ sender: Any?) { minimized = false }
    }

    private final class Application: LibraryApplication {
        enum Event { case regular, activate, hide, accessory, unhide }
        var events: [Event] = []
        let changes = PassthroughSubject<Void, Never>()
        var focusChanges: AnyPublisher<Void, Never> { changes.eraseToAnyPublisher() }
        var isActive = false
        var isHidden = false
        var hasRelinquishedMenuBar = true
        var policy: NSApplication.ActivationPolicy = .accessory

        func activationPolicy() -> NSApplication.ActivationPolicy { policy }
        func setActivationPolicy(_ policy: NSApplication.ActivationPolicy) -> Bool {
            events.append(policy == .regular ? .regular : .accessory)
            self.policy = policy
            return true
        }
        func hide(_ sender: Any?) { events.append(.hide); isHidden = true }
        func unhideWithoutActivation() { events.append(.unhide); isHidden = false }
        func activate(ignoringOtherApps: Bool) {
            events.append(.activate)
            isActive = true
            hasRelinquishedMenuBar = false
        }
    }

    private static func drain() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    private final class CommandTarget: NSObject {
        var received: [SessionCommand] = []
        @objc func pick(_ sender: NSMenuItem) {
            if let command = sender.representedObject as? SessionCommand { received.append(command) }
        }
    }

    private static func sessionMenu() throws {
        let historySearch: [AppLanguage: String] = [
            .english: "Search chat history…", .simplifiedChinese: "聚焦搜索…",
            .traditionalChinese: "聚焦搜尋…", .japanese: "チャット履歴を検索…"
        ]
        for lang in AppLanguage.allCases {
            let menu = NSMenu(), target = CommandTarget()
            for command in SessionCommand.allCases {
                let item = command.menuItem(lang: lang, action: #selector(CommandTarget.pick(_:)))
                item.target = target
                menu.addItem(item)
                menu.performActionForItem(at: menu.numberOfItems - 1)
            }
            try expect(target.received == [.titles, .messages, .link], "All three commands must be clickable")
            try expect(menu.items[0].title == lang.text("Search titles") &&
                       menu.items[1].title == historySearch[lang],
                       "Distinguish the inline title filter from the chat search dialog in \(lang)")
            target.received.removeAll()
            for key in ["F", "f", "l"] {
                let event = NSEvent.keyEvent(with: .keyDown, location: .zero,
                    modifierFlags: key == "F" ? [.command, .shift] : .command, timestamp: 0,
                    windowNumber: 0, context: nil, characters: key.lowercased(), charactersIgnoringModifiers: key,
                    isARepeat: false, keyCode: key == "l" ? 37 : 3)!
                try expect(menu.performKeyEquivalent(with: event), "Missing menu shortcut for \(key)")
            }
            try expect(target.received == [.messages, .titles, .link], "Do not confuse ⌘⇧F with ⌘F")
        }
    }

    static func run() async throws {
        _ = NSApplication.shared
        try sessionMenu()
        let window = Window(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        for menuFirst in [true, false] {
            let app = Application()
            let lifecycle = LibraryWindowLifecycle(app: app)
            lifecycle.show(window)
            lifecycle.show(window)
            try expect(app.events == [.regular, .activate], "Repeated opens must not request focus again")
            app.events = []
            lifecycle.willClose(window)
            lifecycle.willClose(window)
            try expect(app.events.isEmpty && !lifecycle.isOpen, "Changing policy inside willClose disturbs the menu bar")
            await drain()
            try expect(app.events == [.hide], "Let AppKit choose the next foreground app once")
            app.isActive = menuFirst
            app.hasRelinquishedMenuBar = menuFirst
            app.changes.send()
            app.changes.send()
            await drain()
            try expect(app.events == [.hide], "Wait for resignation AND a new menu owner")
            app.isActive = false
            app.hasRelinquishedMenuBar = true
            app.changes.send()
            app.changes.send()
            await drain()
            try expect(app.events == [.hide, .accessory, .unhide], "Only one background transition per close")
            app.changes.send()
            await drain()
            try expect(app.events.count == 3 && !window.isVisible, "A completed close retained its observer")
        }

        let app = Application()
        let lifecycle = LibraryWindowLifecycle(app: app)
        lifecycle.show(window)
        window.stillVisible = true
        app.events = []
        lifecycle.willClose(window)
        await drain()
        try expect(app.events.isEmpty, "A full-screen window may still be ordering out after willClose")
        window.stillVisible = false
        NotificationCenter.default.post(name: NSWindow.didExitFullScreenNotification, object: window)
        await drain()
        try expect(app.events == [.hide], "Resume the close when the window finishes leaving full screen")
        app.isActive = false
        app.hasRelinquishedMenuBar = true
        app.changes.send()
        await drain()
        try expect(app.events == [.hide, .accessory, .unhide], "Complete the deferred return to menu-only mode")

        lifecycle.show(window)
        app.events = []
        lifecycle.willClose(window)
        lifecycle.show(window)
        await drain()
        try expect(lifecycle.isOpen && app.events.isEmpty, "A close must not hide a window already reopened")
        lifecycle.willClose(window)
        await drain()
        app.isActive = false
        app.hasRelinquishedMenuBar = true
        app.changes.send()
        lifecycle.show(window)
        await drain()
        try expect(app.events == [.hide, .unhide, .activate] && lifecycle.isOpen,
                   "A queued resignation must not demote the reopened window")

        app.events = []
        window.minimized = true
        lifecycle.show(window)
        try expect(!window.minimized && app.events.isEmpty, "Restoring from the Dock must keep the app menu")
        app.isActive = false
        app.hasRelinquishedMenuBar = true
        app.isHidden = true
        lifecycle.show(window)
        try expect(app.events == [.unhide, .activate], "A hidden window must reopen without toggling Dock presence")
        app.events = []
        app.isActive = false
        app.hasRelinquishedMenuBar = true
        lifecycle.willClose(window)
        await drain()
        try expect(app.events == [.accessory], "Closing in the background must not move focus")

        lifecycle.show(window)
        app.events = []
        let shows = window.shown
        lifecycle.willClose(window)
        lifecycle.terminate()
        lifecycle.show(window)
        app.changes.send()
        await drain()
        try expect(app.events.isEmpty && window.shown == shows, "No activation work may race termination")
    }
}
