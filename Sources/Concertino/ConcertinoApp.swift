import AppKit
import SwiftUI
import ConcertinoCore

@main @MainActor
final class ConcertinoApp: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let store = AppStore()
    private var status: NSStatusItem?
    private var usageMenu: UsageMenu?
    private var libraryWindow: NSWindow?
    private var refreshTimer: Timer?

    static func main() {
        let application = NSApplication.shared
        let delegate = ConcertinoApp()
        application.delegate = delegate
        application.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { application.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        status = item
        let mark = ScoreMark.image(size: NSSize(width: 21, height: 19), white: true)
        // AppKit adds its own side insets around the optical bounds of a status image.
        // A narrower alignment rect uses that space while drawing the full-size score.
        mark.alignmentRect = NSRect(origin: .zero, size: mark.size).insetBy(dx: 1.5, dy: 0)
        item.button?.image = mark
        item.button?.imagePosition = .imageOnly
        item.button?.toolTip = "Concertino"
        item.button?.setAccessibilityLabel("Concertino")
        usageMenu = UsageMenu(store: store, open: { [weak self] agent in
            if let agent { self?.store.select(.profile(agent)) }
            self?.openLibrary()
        }, settings: { [weak self] in self?.openSettings() })
        item.menu = usageMenu?.menu
        installMenus()
        store.refresh()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.store.refresh(ifOlderThan: 45) }
        }
    }

    @objc private func togglePanel() {
        status?.button?.performClick(nil)
    }

    @objc private func openLibrary() {
        if libraryWindow == nil {
            let size = NSSize(width: 640, height: 720)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                                  styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
            window.title = "Concertino"
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.titlebarSeparatorStyle = .none
            window.isOpaque = false
            window.backgroundColor = .clear
            window.acceptsMouseMovedEvents = true
            window.collectionBehavior = [.fullScreenNone]
            window.isReleasedWhenClosed = false
            window.delegate = self
            let host = NSHostingController(rootView: LibraryView().environmentObject(store).environment(\.locale, Interface.locale))
            host.sizingOptions = []
            window.contentViewController = host
            window.setContentSize(size)
            window.contentMinSize = size
            window.contentMaxSize = size
            window.center()
            libraryWindow = window
        }
        NSApp.setActivationPolicy(.regular)
        libraryWindow?.deminiaturize(nil)
        libraryWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        store.refresh(ifOlderThan: 20)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.last else { return }
        if url.host == "menu" && url.scheme == "concertino" { togglePanel(); return }
        if url.host != "library" || url.scheme != "concertino" { store.receive(url) }
        openLibrary()
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { togglePanel() }
        return true
    }
    func windowWillClose(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationDidBecomeActive(_ notification: Notification) { store.refresh(ifOlderThan: 45) }
    @objc private func refresh() { store.refresh() }
    @objc private func openSettings() { openLibrary(); store.settingsPresented = true }
    @objc private func openSessionLink() {
        openLibrary()
        guard let window = libraryWindow else { return }
        let dialog = NSAlert()
        dialog.messageText = "Open Session Link"
        let entry = NSTextField(frame: NSRect(x: 0, y: 0, width: 330, height: 24))
        entry.placeholderString = "concertino://session/…"
        dialog.accessoryView = entry
        dialog.addButton(withTitle: "Open")
        dialog.addButton(withTitle: "Cancel")
        dialog.window.initialFirstResponder = entry
        dialog.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            guard let url = URL(string: entry.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)), Session.id(from: url) != nil else {
                self.store.alert = "Enter a valid Concertino session link."
                return
            }
            if !NSWorkspace.shared.open(url) { self.store.alert = "macOS could not open this session link." }
        }
    }
    private func installMenus() {
        let bar = NSMenu(), appItem = NSMenuItem(), editItem = NSMenuItem(), windowItem = NSMenuItem()
        bar.addItem(appItem); bar.addItem(editItem); bar.addItem(windowItem)
        let app = NSMenu(title: "Concertino")
        app.addItem(withTitle: "Open Concertino", action: #selector(openLibrary), keyEquivalent: "1").target = self
        app.addItem(withTitle: "Open Session Link…", action: #selector(openSessionLink), keyEquivalent: "l").target = self
        app.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",").target = self
        app.addItem(withTitle: "Refresh usage", action: #selector(refresh), keyEquivalent: "r").target = self
        app.addItem(.separator())
        app.addItem(withTitle: "Quit Concertino", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = app
        let edit = NSMenu(title: "Edit")
        for (name, action, key) in [("Cut", "cut:", "x"), ("Copy", "copy:", "c"), ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")] {
            edit.addItem(withTitle: name, action: NSSelectorFromString(action), keyEquivalent: key)
        }
        editItem.submenu = edit
        let windows = NSMenu(title: "Window")
        windows.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = windows
        NSApp.windowsMenu = windows
        NSApp.mainMenu = bar
    }
}
