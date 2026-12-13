import AppKit
import Combine
import SwiftUI
import ConcertinoCore

@main @MainActor
final class ConcertinoApp: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let store = AppStore()
    private lazy var vps = VPSStore()
    private var status: NSStatusItem?
    private var usageMenu: UsageMenu?
    private var libraryWindow: NSWindow?
    private var aboutWindow: NSWindow?
    private var infoWindows: [ProductInfo: NSWindow] = [:]
    private var languageObserver: AnyCancellable?
    private var appearanceObserver: AnyCancellable?
    private var calendarObserver: AnyCancellable?
    private var mouseMonitor: Any?
    private var refreshTimer: Timer?
    private var launched = false
    private var pendingOpenURL: URL?

    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments.count == 3, arguments.first == "--codex-turn-worker" {
            CodexWorkflow.work(owner: arguments[1], request: arguments[2])
            return
        }
        if arguments.count == 3, arguments.first == "--antigravity-turn-worker" {
            AntigravityWorkflow.work(owner: arguments[1], request: arguments[2])
            return
        }
        if arguments.first == "--mcp" {
            let client = arguments.count == 2 ? Agent(rawValue: arguments[1]) : nil
            guard arguments.count == 1 || client != nil else { return }
            SessionMCP.run(client: client)
            return
        }
        if arguments.first == "--session-hook" {
            var result: [String: Any] = [:]
            if arguments.count == 2, let agent = Agent(rawValue: arguments[1]),
               let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
                let domain = Bundle.main.bundleIdentifier ?? "io.github.idealstarry.concertino"
                let directory = support.appendingPathComponent(domain).appendingPathComponent("DeliveredLinks", isDirectory: true)
                result = (try? SessionLinkHook.response(agent: agent, input: FileHandle.standardInput.readDataToEndOfFile(),
                    preferences: SessionLinks.preferences, deliveryDirectory: directory,
                    callerDirectory: directory.deletingLastPathComponent().appendingPathComponent("CallerContexts"))) ?? [:]
            }
            let data = (try? JSONSerialization.data(withJSONObject: result)) ?? Data("{}".utf8)
            FileHandle.standardOutput.write(data + Data([10]))
            return
        }
        let application = NSApplication.shared
        let delegate = ConcertinoApp()
        application.delegate = delegate
        application.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { application.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        store.appActivity.configure(store.workspace.recordedApps)
        appearanceObserver = store.$appearance.removeDuplicates().sink { NSApp.appearance = $0.native }
        let item = NSStatusBar.system.statusItem(withLength: 20)
        status = item
        item.button?.image = ScoreMark.menuBarImage
        item.button?.imagePosition = .imageOnly
        item.button?.toolTip = "Concertino"
        item.button?.setAccessibilityLabel("Concertino")
        usageMenu = UsageMenu(store: store) { [weak self] agent in
            self?.store.select(agent.map { .profile($0) } ?? .overview)
            self?.openLibrary()
        }
        item.menu = usageMenu?.menu
        languageObserver = store.$language.removeDuplicates().sink { [weak self] language in
            self?.installMenus(language)
            self?.aboutWindow?.title = language.text("About Concertino")
            self?.infoWindows.forEach { page, window in window.title = language.text(page.rawValue) }
        }
        let center = NotificationCenter.default
        calendarObserver = center.publisher(for: .NSCalendarDayChanged)
            .merge(with: center.publisher(for: .NSSystemTimeZoneDidChange))
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.store.appActivity.checkpoint()
                self?.store.refreshLocalRecords()
            }
        store.refreshInBackground()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.store.refreshInBackground(ifOlderThan: 45) }
        }
        launched = true
        if let url = pendingOpenURL {
            pendingOpenURL = nil
            handleOpenURL(url)
        }
    }

    private func scheduleMenu() {
        // Return from the Apple event before entering AppKit's synchronous menu loop.
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(togglePanel), object: nil)
        perform(#selector(togglePanel), with: nil, afterDelay: 0)
    }

    @objc private func togglePanel() {
        status?.button?.performClick(nil)
    }

    @objc private func openLibrary() {
        if libraryWindow == nil {
            let size = DesignTokens.defaultWindowSize
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
            window.title = "Concertino"
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.toolbarStyle = .unifiedCompact
            window.toolbar = NSToolbar(identifier: "LibraryToolbar")
            window.titlebarSeparatorStyle = .none
            window.isOpaque = false
            window.backgroundColor = .clear
            window.acceptsMouseMovedEvents = true
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.contentView?.superview?.layoutSubtreeIfNeeded()
            let controlsCenterY = window.standardWindowButton(.closeButton).map {
                window.frame.height - $0.convert($0.bounds, to: nil).midY
            } ?? (window.frame.height - window.contentLayoutRect.maxY) / 2
            let host = NSHostingController(rootView: LibraryView(windowControlsCenterY: controlsCenterY, vps: vps)
                .modifier(AppEnvironment(store: store)))
            host.sizingOptions = []
            host.safeAreaRegions = []
            window.contentViewController = host
            window.minSize = DesignTokens.minimumWindowSize
            window.contentMinSize = DesignTokens.minimumWindowSize
            if !window.setFrameUsingName("ConcertinoMainWindow") {
                window.setContentSize(size)
                window.center()
            } else {
                var frame = window.frame
                let minSize = DesignTokens.minimumWindowSize
                if frame.width < minSize.width || frame.height < minSize.height {
                    frame.size.width = max(frame.width, minSize.width)
                    frame.size.height = max(frame.height, minSize.height)
                    window.setFrame(frame, display: false)
                }
            }
            window.setFrameAutosaveName("ConcertinoMainWindow")
            libraryWindow = window
            store.isFullScreen = window.styleMask.contains(.fullScreen)
            mouseMonitor = window.monitorOutsideFieldClicks()
        }
        bringToFront(libraryWindow)
        if let window = libraryWindow, window.attachedSheet == nil {
            window.makeFirstResponder(nil)
        }
        store.refreshLocalRecords(ifOlderThan: 20)
    }

    private func bringToFront(_ window: NSWindow?) {
        NSApp.setActivationPolicy(.regular)
        window?.deminiaturize(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.orderFrontRegardless()
        DispatchQueue.main.async { [weak window] in
            guard let window, window.isVisible else { return }
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.last else { return }
        guard launched else { pendingOpenURL = url; return }
        handleOpenURL(url)
    }

    private func handleOpenURL(_ url: URL) {
        let scheme = url.scheme?.lowercased()
        let host = url.host?.lowercased()
        if scheme == "concertino" && host == "menu" { scheduleMenu(); return }
        if scheme != "concertino" || host != "library" { store.receive(url) }
        openLibrary()
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if UsageMenu.shouldOpenOnReopen(hasVisibleWindows: hasVisibleWindows, active: sender.isActive,
                                        event: NSAppleEventManager.shared().currentAppleEvent) {
            scheduleMenu()
        }
        return true
    }
    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        guard sender === libraryWindow else { return frameSize }
        let minSize = DesignTokens.minimumWindowSize
        return NSSize(
            width: max(frameSize.width, minSize.width),
            height: max(frameSize.height, minSize.height)
        )
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === libraryWindow else { return }
        store.libraryVisible = window.occlusionState.contains(.visible)
    }

    func windowWillEnterFullScreen(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === libraryWindow else { return }
        window.toolbar = nil
        window.isOpaque = true
        window.backgroundColor = .windowBackgroundColor
        store.isFullScreen = true
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === libraryWindow else { return }
        store.isFullScreen = true
    }

    func windowWillExitFullScreen(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === libraryWindow else { return }
        store.isFullScreen = false
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === libraryWindow else { return }
        window.toolbarStyle = .unifiedCompact
        window.toolbar = NSToolbar(identifier: "LibraryToolbar")
        window.titlebarSeparatorStyle = .none
        window.isOpaque = false
        window.backgroundColor = .clear
        store.isFullScreen = false
    }

    func windowWillClose(_ notification: Notification) {
        let closing = notification.object as? NSWindow
        if closing === libraryWindow { store.libraryVisible = false }
        infoWindows = infoWindows.filter { $0.value !== closing }
        let windows = [libraryWindow, aboutWindow].compactMap { $0 } + infoWindows.values
        if !windows.contains(where: { $0 !== closing && ($0.isVisible || $0.isMiniaturized) }) {
            NSApp.setActivationPolicy(.accessory)
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ notification: Notification) {
        store.appActivity.configure([])
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
    }
    func applicationDidBecomeActive(_ notification: Notification) { store.refreshLocalRecords(ifOlderThan: 45) }
    @objc private func openAbout() {
        if aboutWindow == nil {
            let host = NSHostingController(rootView: AboutView())
            let window = NSWindow(contentViewController: host)
            window.styleMask = [.titled, .closable]
            window.title = store.language.text("About Concertino")
            window.backgroundColor = .textBackgroundColor
            window.titlebarAppearsTransparent = true
            window.toolbarStyle = .unifiedCompact
            window.toolbar = NSToolbar(identifier: "AboutToolbar")
            window.titlebarSeparatorStyle = .none
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            aboutWindow = window
        }
        bringToFront(aboutWindow)
    }
    @objc private func showInfo(_ sender: NSMenuItem) {
        guard let page = sender.representedObject as? ProductInfo else { return }
        if let window = infoWindows[page] {
            bringToFront(window)
            return
        }
        let host = NSHostingController(rootView: ProductInfoView(page: page).modifier(AppEnvironment(store: store)))
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.titled, .closable]
        window.title = store.language.text(page.rawValue)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        infoWindows[page] = window
        bringToFront(window)
    }
    @objc private func openSettings() {
        openLibrary()
        store.settingsPresented = true
    }
    private func installMenus(_ lang: AppLanguage) {
        let bar = NSMenu(), appItem = NSMenuItem(), editItem = NSMenuItem(), windowItem = NSMenuItem()
        bar.addItem(appItem); bar.addItem(editItem); bar.addItem(windowItem)
        let app = NSMenu(title: "Concertino")
        app.addItem(withTitle: lang.text("About Concertino"), action: #selector(openAbout), keyEquivalent: "").target = self
        for page in ProductInfo.allCases {
            let item = app.addItem(withTitle: lang.text(page.rawValue), action: #selector(showInfo(_:)), keyEquivalent: "")
            item.representedObject = page
            item.target = self
        }
        app.addItem(.separator())
        app.addItem(withTitle: lang.text("Settings") + "…", action: #selector(openSettings), keyEquivalent: ",").target = self
        app.addItem(.separator())
        app.addItem(withTitle: lang.text("Hide Concertino"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(.separator())
        app.addItem(withTitle: lang.text("Quit Concertino"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = app
        let edit = NSMenu(title: lang.text("Edit"))
        edit.addItem(withTitle: lang.text("Undo"), action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: lang.text("Redo"), action: Selector(("redo:")), keyEquivalent: "Z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        for (name, action, key) in [("Cut", "cut:", "x"), ("Copy", "copy:", "c"), ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")] {
            edit.addItem(withTitle: lang.text(name), action: NSSelectorFromString(action), keyEquivalent: key)
        }
        editItem.submenu = edit
        let windows = NSMenu(title: lang.text("Window"))
        windows.addItem(withTitle: lang.text("Minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windows.addItem(withTitle: lang.text("Close Window"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = windows
        NSApp.windowsMenu = windows
        NSApp.mainMenu = bar
    }
}
