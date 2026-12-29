import AppKit
import Combine
import SwiftUI
import ConcertinoCore

@main @MainActor
final class ConcertinoApp: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    private let store = AppStore()
    private lazy var vps = VPSStore(journal: store.networkJournal)
    private var status: NSStatusItem?
    private var usageMenu: UsageMenu?
    private var libraryWindow: NSWindow?
    private var control: LocalControl?
    private lazy var lifecycle = LibraryWindowLifecycle(app: NSApp)
    private var languageObserver: AnyCancellable?
    private var appearanceObserver: AnyCancellable?
    private var calendarObserver: AnyCancellable?
    private var trafficObserver: AnyCancellable?
    private var wakeObserver: AnyCancellable?
    private var mouseMonitor: Any?
    private var refreshTimer: Timer?
    private var launched = false
    private var pendingOpenURL: URL?

    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments.first == "--cli" { LocalConsole.cli(Array(arguments.dropFirst())) }
        if arguments.first == "--apply-release" { RelaunchConcertino.main(); return }
        if TunnelService.handle(arguments) { return }
        if ProxyBackground.handle(arguments) { return }
        if MihomoRuntime.runWorker(arguments) { return }
        if ConversationTurn.handleWorker(arguments) { return }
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
                let enabled = WorkspacePreferences.load(from: SessionLinks.preferences).enabledAgents
                result = (try? SessionLinkHook.response(agent: agent, input: FileHandle.standardInput.readDataToEndOfFile(),
                    preferences: SessionLinks.preferences, deliveryDirectory: directory,
                    callerDirectory: directory.deletingLastPathComponent().appendingPathComponent("CallerContexts"),
                    recordWork: enabled.contains(agent), allowProposals: enabled.count == Agent.allCases.count)) ?? [:]
            }
            let data = (try? JSONSerialization.data(withJSONObject: result)) ?? Data("{}".utf8)
            FileHandle.standardOutput.write(data + Data([10]))
            return
        }
        let application = NSApplication.shared
        let delegate = ConcertinoApp()
        application.delegate = delegate
        if application.activationPolicy() != .accessory { application.setActivationPolicy(.accessory) }
        withExtendedLifetime(delegate) { application.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        EnsembleHistory.io.async { EnsembleBridge.live.prune() }
        store.refreshAppInstallations()
        store.makeProxySettings = { [network = vps.network] in ProxySettingsDraft(proxy: network) }
        vps.network.confirmCoreDownload = { [weak store] in
            guard let store else { return false }
            NSApp.activate()
            return MihomoDownload.alert(in: store.language).runModal() == .alertFirstButtonReturn
        }
        vps.advisor.didSelect = { [weak self] in
            Task { @MainActor in await self?.vps.network.syncChoices() }
        }
        trafficObserver = store.$workspace.removeDuplicates().sink { [weak self] workspace in
            guard let self else { return }
            vps.vpn = workspace.vpn
            vps.network.trafficMonitor.configure(workspace: workspace, managed: vps.network.api,
                                                 profile: vps.network.current?.trafficScope, nodes: vps.network.current?.nodes)
        }
        let agentCheck = Task.detached(priority: .utility) { await ProxyBackground.checkForUpdate() }
        vps.network.launchIfRequested(agentCheck: agentCheck, relay: UpdateRelay.fromLaunch())
        store.remote.start(in: store)
        appearanceObserver = store.$appearance.removeDuplicates().sink { NSApp.appearance = $0.native }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        status = item
        item.button?.imagePosition = .imageOnly
        observeProxyStatus()
        usageMenu = UsageMenu(store: store, network: vps.network, canNavigate: { [weak self] in
            self?.libraryWindow?.attachedSheet == nil
        }) { [weak self] in self?.openLibrary() }
        item.button?.target = usageMenu
        item.button?.action = #selector(UsageMenu.present(_:))
        item.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
        languageObserver = store.$language.removeDuplicates().sink { [weak self] language in
            self?.installMenus(language)
            if let self { updateStatusDescription(.current(vps.network), language: language) }
        }
        let center = NotificationCenter.default
        calendarObserver = center.publisher(for: .NSCalendarDayChanged)
            .merge(with: center.publisher(for: .NSSystemTimeZoneDidChange))
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.store.networkJournal.prune()
                self?.vps.network.trafficMonitor.prune()
                self?.store.appActivity.checkpoint()
                self?.store.refreshLocalRecords()
            }
        store.refreshInBackground()
        wakeObserver = NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.vps.network.trafficMonitor.prune()
                self?.store.checkForUpdatesIfDue()
            }
        store.checkForUpdatesIfDue()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let store = self?.store else { return }
                store.checkForUpdatesIfDue()
                self?.vps.network.trafficMonitor.prune()
                if store.libraryVisible || store.workspace.hasTimeSources {
                    store.refreshAppInstallations()
                }
                store.refreshInBackground(ifOlderThan: 45)
            }
        }
        launched = true
        let commands = LocalControl(store: store, vps: vps, reveal: { [weak self] in self?.openLibrary() },
                                    available: { [weak self] in
            guard let self else { return false }
            return !lifecycle.isTerminating && libraryWindow?.attachedSheet == nil &&
                NSApp.modalWindow == nil && store.libraryEditor == nil
        }, approve: { [weak self] lang, client, command, details in
            guard let self, !lifecycle.isTerminating else { return false }
            openLibrary()
            guard let window = libraryWindow, window.isVisible, window.attachedSheet == nil else { return false }
            return await LocalApproval.request(in: window, language: lang, origin: client,
                                               action: command.action, details: details)
        })
        do {
            try commands.listen()
            control = commands
        } catch {
            NSLog("Concertino local control unavailable")
        }
        if let url = pendingOpenURL {
            pendingOpenURL = nil
            handleOpenURL(url)
        }
    }

    private func observeProxyStatus() {
        let access = withObservationTracking {
            MenuProxyAccess.current(vps.network)
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeProxyStatus() }
        }
        status?.button?.image = ScoreMark.shared.menuBarImage(badge: access.badge)
        updateStatusDescription(access, language: store.language)
    }

    private func updateStatusDescription(_ access: MenuProxyAccess, language: AppLanguage) {
        let title = "Concertino · " + language.text(access.summary.title)
        status?.button?.toolTip = title
        status?.button?.setAccessibilityLabel(title)
    }

    private func scheduleMenu() {
        // Return from the Apple event before entering AppKit's synchronous menu loop.
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(togglePanel), object: nil)
        perform(#selector(togglePanel), with: nil, afterDelay: 0)
    }

    @objc private func togglePanel() {
        guard !lifecycle.isTerminating else { return }
        status?.button?.performClick(nil)
    }

    @objc private func openLibrary() {
        guard !lifecycle.isTerminating else { return }
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(togglePanel), object: nil)
        if libraryWindow == nil {
            let size = DesignTokens.initialWindowSize(in: NSScreen.main?.visibleFrame.size)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
            window.title = "Concertino"
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isOpaque = true
            window.backgroundColor = Surface.windowColor
            applyWindowStyle(window, fullScreen: false)
            window.acceptsMouseMovedEvents = true
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.contentView?.superview?.layoutSubtreeIfNeeded()
            let controlsCenterY = window.standardWindowButton(.closeButton).map {
                window.frame.height - $0.convert($0.bounds, to: nil).midY
            } ?? (window.frame.height - window.contentLayoutRect.maxY) / 2
            let host = NSHostingController(rootView: LibraryView(windowControlsCenterY: controlsCenterY, vps: vps)
                .modifier(AppEnvironment(store: store)))
            window.installLibraryContent(host)
            if !window.setFrameUsingName("ConcertinoMainWindow") {
                window.setContentSize(size)
                window.center()
            }
            window.applyLibraryMinimum(in: (window.screen ?? NSScreen.main)?.visibleFrame)
            window.setFrameAutosaveName("ConcertinoMainWindow")
            libraryWindow = window
            mouseMonitor = window.monitorOutsideFieldClicks()
        } else if let window = libraryWindow, !lifecycle.isOpen {
            // Closing from full screen can skip the final exit notification.
            applyWindowStyle(window, fullScreen: window.styleMask.contains(.fullScreen))
        }
        guard let window = libraryWindow else { return }
        lifecycle.show(window)
        if window.attachedSheet == nil { window.makeFirstResponder(nil) }
        store.refreshLocalRecords(ifOlderThan: 20)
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
        // Leave an existing window (including Hide or Minimize) to AppKit.
        guard !lifecycle.isTerminating else { return false }
        if lifecycle.isOpen || hasVisibleWindows { return true }
        if UsageMenu.shouldOpenOnReopen(hasVisibleWindows: hasVisibleWindows, active: sender.isActive,
                                        event: NSAppleEventManager.shared().currentAppleEvent) {
            scheduleMenu()
        }
        return false
    }
    func windowDidChangeScreen(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === libraryWindow else { return }
        window.applyLibraryMinimum(in: window.screen?.visibleFrame)
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        guard let window = libraryWindow else { return }
        window.applyLibraryMinimum(in: (window.screen ?? NSScreen.main)?.visibleFrame)
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === libraryWindow else { return }
        let visible = lifecycle.isOpen && window.occlusionState.contains(.visible)
        guard visible != store.libraryVisible else { return }
        store.libraryVisible = visible
        if visible && NSApp.isActive { store.refreshLocalRecords(ifOlderThan: 45) }
    }

    func windowWillEnterFullScreen(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === libraryWindow else { return }
        applyWindowStyle(window, fullScreen: true)
    }

    func windowDidFailToEnterFullScreen(_ window: NSWindow) {
        if window === libraryWindow { applyWindowStyle(window, fullScreen: false) }
    }

    func windowDidFailToExitFullScreen(_ window: NSWindow) {
        if window === libraryWindow { applyWindowStyle(window, fullScreen: true) }
    }

    func windowWillExitFullScreen(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === libraryWindow else { return }
        store.isFullScreen = false
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === libraryWindow else { return }
        applyWindowStyle(window, fullScreen: false)
    }

    private func applyWindowStyle(_ window: NSWindow, fullScreen: Bool) {
        if fullScreen {
            window.toolbar = nil
        } else {
            window.applyLibraryMinimum(in: (window.screen ?? NSScreen.main)?.visibleFrame, restoringToolbar: true)
        }
        if store.isFullScreen != fullScreen { store.isFullScreen = fullScreen }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard sender === libraryWindow, store.productPage != nil else { return true }
        store.closeProductPage()
        return false
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === libraryWindow else { return }
        lifecycle.willClose(window)
        if store.libraryVisible { store.libraryVisible = false }
        store.closeProductPage()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard QuitConfirmation.canTerminate(in: store.language) else { return .terminateCancel }
        if let draft = store.proxySettings, draft.edited || draft.saving {
            store.closeProductPage()
            guard let pending = draft.saveTask else {
                // Synchronous validation can fail while the window is minimized.
                // Bring the draft and its error back just as we do on a failed save.
                openLibrary()
                return .terminateCancel
            }
            Task {
                guard await pending.value else {
                    sender.reply(toApplicationShouldTerminate: false)
                    openLibrary()
                    return
                }
                await finishTerminating(sender, cleanup: beginShutdown())
            }
            return .terminateLater
        }
        let cleanup = beginShutdown()
        guard cleanup != nil || vps.network.needsShutdown else {
            lifecycle.terminate()
            return .terminateNow
        }
        Task { await finishTerminating(sender, cleanup: cleanup) }
        return .terminateLater
    }

    private func beginShutdown() -> Task<Void, Never>? {
        // Only after any settings save succeeds. Network cleanup can take long
        // enough for another wave to start if we wait for willTerminate.
        store.ensemble.suspendForQuit()
        return vps.advisor.shutdown()
    }

    private func finishTerminating(_ sender: NSApplication, cleanup: Task<Void, Never>?) async {
        await cleanup?.value
        let ready = await vps.network.shutdown()
        if ready { lifecycle.terminate() }
        else {
            store.ensemble.resumeAfterCancelledQuit()
            vps.advisor.resumeAfterCancelledQuit()
        }
        sender.reply(toApplicationShouldTerminate: ready)
        if !ready {
            store.networkTab = .proxy
            store.select(.network)
            openLibrary()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        store.remote.stop()
        control?.stop()
        refreshTimer?.invalidate()
        vps.network.trafficMonitor.finish()
        wakeObserver?.cancel()
        store.updateChecks.stop()
        store.priceUpdates.stop()
        store.appActivity.configure([])
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
    }
    func applicationDidBecomeActive(_ notification: Notification) {
        store.refreshAppInstallations()
        if store.libraryVisible { store.refreshLocalRecords(ifOlderThan: 45) }
    }
    @objc private func requestQuit(_ sender: NSMenuItem) {
        QuitConfirmation.request(in: store.language)
    }
    @objc private func showInfo(_ sender: NSMenuItem) {
        guard libraryWindow?.attachedSheet == nil, let page = sender.representedObject as? ProductInfo else { return }
        store.openProductPage(page)
        if libraryWindow?.isKeyWindow == true {
            libraryWindow?.makeFirstResponder(nil)
        } else {
            openLibrary()
        }
    }
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let command = item.representedObject as? SessionCommand else { return true }
        return libraryWindow?.isKeyWindow == true && libraryWindow?.attachedSheet == nil &&
            store.productPage == nil && command.available(in: store.layout(hasServers: !vps.servers.isEmpty))
    }
    @objc private func performSessionCommand(_ sender: NSMenuItem) {
        guard validateMenuItem(sender), let command = sender.representedObject as? SessionCommand else { return }
        store.sessionCommands.send(command)
    }
    private func installMenus(_ lang: AppLanguage) {
        let bar = NSMenu(), appItem = NSMenuItem(), editItem = NSMenuItem(), windowItem = NSMenuItem()
        bar.addItem(appItem); bar.addItem(editItem); bar.addItem(windowItem)
        let app = NSMenu(title: "Concertino")
        for page in ProductInfo.menuPages {
            if page == .settings { app.addItem(.separator()) }
            let item = page.menuItem(lang: lang, action: #selector(showInfo(_:)))
            item.target = self
            app.addItem(item)
        }
        app.addItem(.separator())
        app.addItem(withTitle: lang.text("Hide Concertino"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(.separator())
        app.addItem(withTitle: lang.text("Quit Concertino"), action: #selector(requestQuit(_:)), keyEquivalent: "q").target = self
        appItem.submenu = app
        let edit = NSMenu(title: lang.text("Edit"))
        edit.addItem(withTitle: lang.text("Undo"), action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: lang.text("Redo"), action: Selector(("redo:")), keyEquivalent: "Z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        for (name, action, key) in [("Cut", "cut:", "x"), ("Copy", "copy:", "c"), ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")] {
            edit.addItem(withTitle: lang.text(name), action: NSSelectorFromString(action), keyEquivalent: key)
        }
        edit.addItem(.separator())
        for command in SessionCommand.allCases {
            let item = command.menuItem(lang: lang, action: #selector(performSessionCommand(_:)))
            item.target = self
            edit.addItem(item)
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
