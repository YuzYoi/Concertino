import AppKit
import Combine
import SwiftUI
import ConcertinoCore

@MainActor
final class UsageMenu: NSObject, NSWindowDelegate {
    private enum Command {
        case profile(Agent), network(NetworkCommand), settings, home, quit
    }

    private let store: AppStore
    private let network: NetworkProxy?
    private var presentation = MenuPresentation()
    private var paletteObserver: AnyCancellable?
    private var networkObserver: AnyCancellable?
    private let canNavigate: () -> Bool
    private let showWindow: () -> Void
    private let quit: @MainActor () -> Void
    private var pendingCommand: Command?
    private(set) var panel: UsageControlsPanel?
    private weak var source: NSStatusBarButton?
    private var localClick: Any?
    private var outsideClick: Any?

    init(store: AppStore, network: NetworkProxy? = nil, canNavigate: @escaping () -> Bool = { true },
         quit: @escaping @MainActor () -> Void = { NSApp.terminate(nil) },
         showWindow: @escaping () -> Void) {
        self.store = store
        self.network = network
        self.canNavigate = canNavigate
        self.quit = quit
        self.showWindow = showWindow
    }

    static func shouldOpenOnReopen(hasVisibleWindows: Bool, active: Bool, event: NSAppleEventDescriptor?) -> Bool {
        guard !hasVisibleWindows else { return false }
        // A background reopen (e.g. open -g) must not display the panel.
        return event?.paramDescriptor(forKeyword: AEKeyword(kAEApplicationActivationExpected))?.booleanValue ?? active
    }

    /// The status button can be shorter than the menu bar on a display
    /// with a camera housing. In full screen the bar may also be auto-hidden.
    static func menuArea(visible: NSRect, displayTop: CGFloat, safeTop: CGFloat, barHeight: CGFloat) -> NSRect {
        var area = visible
        let barBottom = displayTop - max(safeTop, barHeight)
        area.size.height = max(0, min(visible.maxY, barBottom) - visible.minY)
        return area
    }

    private static func menuArea(on screen: NSScreen) -> NSRect {
        menuArea(visible: screen.visibleFrame, displayTop: screen.frame.maxY,
                 safeTop: screen.safeAreaInsets.top, barHeight: NSStatusBar.system.thickness)
    }

    static func anchor(button: NSRect, menuWidth: CGFloat, screen: NSRect) -> NSPoint {
        let inset = min(6, max(0, (screen.width - menuWidth) / 2))
        let left = max(screen.minX + inset, min(button.midX - menuWidth / 2, screen.maxX - inset - menuWidth))
        return NSPoint(x: left, y: min(button.minY, screen.maxY) - 2)
    }

    @objc func present(_ button: NSStatusBarButton) {
        if let panel { panel.close(); return }
        guard let window = button.window, let screen = window.screen else { return }
        let frame = window.convertToScreen(button.convert(button.bounds, to: nil))
        guard let panel = preparePanel(makeMenu(), button: frame, screen: Self.menuArea(on: screen)) else { return }
        source = button
        button.highlight(true)
        store.refreshMenuIfNeeded()
        panel.makeKeyAndOrderFront(nil)
        // A non-activating panel can open while another app stays active.
        // Key-window notifications alone cannot see a click on that desktop.
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        outsideClick = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak panel] _ in
            panel?.close()
        }
        localClick = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self, weak panel, weak button] event in
            guard let panel, self?.panel === panel, !panel.selecting, event.window !== panel,
                  event.window?.parent !== panel else { return event }
            if let button, event.window === button.window,
               button.bounds.contains(button.convert(event.locationInWindow, from: nil)) { return event }
            panel.close()
            return event
        }
    }

    // Keep the same surface when Network is hidden or has no profiles.
    // Only the individual selectors open native menus.
    func preparePanel(_ menu: NSMenu, button: NSRect, screen: NSRect) -> UsageControlsPanel? {
        guard panel == nil else { return nil }
        let panel = UsageControlsPanel(menu: menu, button: button, screen: screen)
        // The hosting views and AppKit's resolved layer share this panel's lifetime.
        paletteObserver = store.$pageIvory.removeDuplicates().sink { [weak panel, presentation] ivory in
            presentation.ivory = ivory
            panel?.applyPalette(ivory: ivory)
        }
        // Rows are a snapshot. Don't keep a stale network card (or its live
        // readings) if Settings changes while a child menu is tracking.
        networkObserver = store.$workspace.map(\.networkEnabled).removeDuplicates().dropFirst()
            .sink { [weak panel] _ in panel?.close() }
        panel.delegate = self
        self.panel = panel
        presentation.isOpen = true
        return panel
    }

    func windowDidResignKey(_ notification: Notification) {
        guard let panel, notification.object as? NSWindow === panel, !panel.selecting else { return }
        // A second click on the status item dismisses in present(_:).
        if let button = source, NSApp.currentEvent?.window === button.window,
           let event = NSApp.currentEvent, button.bounds.contains(button.convert(event.locationInWindow, from: nil)) {
            return
        }
        panel.close()
    }

    func windowWillClose(_ notification: Notification) {
        guard let panel, notification.object as? NSWindow === panel else { return }
        panel.delegate = nil
        if let localClick { NSEvent.removeMonitor(localClick) }
        if let outsideClick { NSEvent.removeMonitor(outsideClick) }
        localClick = nil
        outsideClick = nil
        paletteObserver = nil
        networkObserver = nil
        presentation.isOpen = false
        presentation = MenuPresentation()
        self.panel = nil
        source?.highlight(false)
        source = nil
        if let command = pendingCommand {
            pendingCommand = nil
            perform(command)
        }
    }

    private func resizeControls() { panel?.fitRows() }

    private func perform(_ command: Command) {
        if let panel {
            guard pendingCommand == nil else { return }
            pendingCommand = command
            panel.close()
            return
        }
        switch command {
        case .quit: quit(); return
        case _ where !canNavigate(): break // Bring the attached sheet forward without changing its page.
        case .profile(let agent):
            // A Claude quota alone does not create an Antigravity profile.
            if store.detectedAgents.contains(agent) { store.select(.profile(agent)) }
            else { store.openHome() }
        case .network(let action):
            guard store.workspace.networkEnabled, let network else { return }
            switch action {
            case .open(let tab): store.openNetwork(tab)
            case .access(let change): change.apply(to: network); return
            case .enableTUN: TunnelRecovery.enable(network, in: store.language); return
            case .recoverTUN(let recovery): recovery.apply(to: network); return
            case .restore: network.system(false); return
            }
        case .settings: store.openProductPage(.settings)
        case .home: store.openHome()
        }
        showWindow()
    }

    func makeMenu() -> NSMenu {
        let menu = NSMenu(title: "Concertino")
        menu.autoenablesItems = false
        presentation.ivory = store.pageIvory
        let lang = store.language
        let agents = store.menuAgents
        for agent in agents {
            if menu.numberOfItems > 0 { menu.addItem(.separator()) }
            let item = NSMenuItem(title: agent.name, action: #selector(openAgent(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = agent.rawValue
            let content = LiveMenuGroup(store: store, agent: agent, modelColumn: agents.contains(.antigravity), update: { [weak self, weak item] data in
                guard let item, let view = item.view else { return }
                item.setAccessibilityLabel(data.accessibleSummary)
                if view.frame.height != data.height {
                    view.setFrameSize(NSSize(width: view.frame.width, height: data.height))
                    item.menu?.itemChanged(item)
                    self?.resizeControls()
                }
            }) { [weak self] in
                self?.perform(.profile(agent))
            }
            let data = content.snapshot(at: Date())
            let view = NSHostingView(rootView: content)
            view.sizingOptions = []
            view.frame = NSRect(x: 0, y: 0, width: MenuQuotaGroup.width, height: data.height)
            view.autoresizingMask = [.width]
            item.view = view
            item.setAccessibilityLabel(data.accessibleSummary)
            menu.addItem(item)
        }
        if !agents.isEmpty { menu.addItem(.separator()) }
        let visibleNetwork = store.workspace.networkEnabled ? network : nil
        if let visibleNetwork {
            menu.addItem(networkItem(visibleNetwork))
            menu.addItem(.separator())
        }
        let footer = NSMenuItem(title: lang.text("Open"), action: #selector(openWindow), keyEquivalent: "1")
        footer.target = self
        let targets = MenuRefresh(agents: agents, network: visibleNetwork)
        let shortcut = NSMenuItem(title: lang.text("Refresh"), action: #selector(refresh(_:)), keyEquivalent: "r")
        let controls = MenuFooter(store: store, refresh: targets, refreshShortcut: shortcut,
                                  openWindow: { [weak self] in self?.openWindow() },
                                  quit: { [weak self] in self?.quitApplication() })
        let view = NSHostingView(rootView: controls)
        view.sizingOptions = []
        view.frame = NSRect(x: 0, y: 0, width: MenuQuotaGroup.width, height: controls.height)
        view.autoresizingMask = [.width]
        footer.view = view
        menu.addItem(footer)
        // The panel forwards keyboard shortcuts to these hidden menu items.
        shortcut.target = self
        shortcut.representedObject = targets
        shortcut.isHidden = true
        shortcut.allowsKeyEquivalentWhenHidden = true
        shortcut.isEnabled = targets.canRefresh(in: store)
        menu.addItem(shortcut)
        let quitKey = menu.addItem(withTitle: lang.text("Quit"), action: #selector(quitApplication), keyEquivalent: "q")
        quitKey.target = self
        quitKey.isHidden = true
        quitKey.allowsKeyEquivalentWhenHidden = true
        let settings = menu.addItem(withTitle: lang.text("Settings"), action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        settings.isHidden = true
        settings.allowsKeyEquivalentWhenHidden = true
        return menu
    }

    private func networkItem(_ proxy: NetworkProxy) -> NSMenuItem {
        let item = NSMenuItem(title: store.language.text("Network"), action: nil, keyEquivalent: "")
        let card = MenuNetworkCard(proxy: proxy, lang: store.language, presentation: presentation,
                                   networkEnabled: { [weak store] in store?.workspace.networkEnabled == true },
                                   resize: { [weak self, weak item] height in
            guard let item, let view = item.view, view.frame.height != height else { return }
            view.setFrameSize(NSSize(width: view.frame.width, height: height))
            item.menu?.itemChanged(item)
            self?.resizeControls()
        }) { [weak self] command in
            self?.perform(.network(command))
        }
        let view = NSHostingView(rootView: card)
        view.sizingOptions = []
        view.frame = NSRect(x: 0, y: 0, width: MenuQuotaGroup.width, height: card.height)
        view.autoresizingMask = [.width]
        item.view = view
        item.setAccessibilityLabel(item.title)
        return item
    }

    @objc private func openAgent(_ item: NSMenuItem) {
        if let name = item.representedObject as? String, let agent = Agent(rawValue: name) { perform(.profile(agent)) }
    }
    @objc private func openWindow() { perform(.home) }
    @objc private func openSettings() { perform(.settings) }
    @objc private func quitApplication() { perform(.quit) }
    @objc private func refresh(_ item: NSMenuItem) {
        (item.representedObject as? MenuRefresh)?.perform(in: store)
    }
}

/// A closed panel can be retained by AppKit while its child menu finishes
/// tracking. End live readings immediately, even if that view is still alive.
@MainActor @Observable final class MenuPresentation {
    var isOpen = false
    var ivory = false
}

/// A status item should not activate Concertino or move the user's main
/// window. A non-activating panel can still handle Escape and shortcuts.
@MainActor final class UsageControlsPanel: NSPanel {
    private let rows: UsageMenuContent
    private let top: NSPoint
    var selecting = false
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(menu: NSMenu, button: NSRect, screen: NSRect) {
        rows = UsageMenuContent(menu: menu)
        let width = rows.frame.width
        top = UsageMenu.anchor(button: button, menuWidth: width, screen: screen)
        let frame = NSRect(x: top.x, y: top.y - rows.frame.height, width: width, height: rows.frame.height)
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isExcludedFromWindowsMenu = true
        hidesOnDeactivate = false
        isMovable = false
        // The panel shadow must not draw over any status items.
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue - 1)
        animationBehavior = .none
        collectionBehavior = [.transient, .moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        // Only the area outside the rounded content should be transparent.
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        contentView = rows
        setFrame(frame, display: false)
    }

    func fitRows() {
        let size = rows.arrange()
        let rect = NSRect(x: top.x, y: top.y - size.height, width: size.width, height: size.height)
        setFrame(rect, display: true)
        invalidateShadow()
    }

    func applyPalette(ivory: Bool) {
        rows.ivory = ivory
    }

    override func cancelOperation(_ sender: Any?) { close() }
}

/// The menu remains the single source for row sizing, commands and shortcuts.
final class UsageMenuContent: NSView {
    private static let cornerRadius: CGFloat = 13
    private let commands: NSMenu
    private(set) var rows: [NSView] = []
    var ivory = false {
        didSet { if oldValue != ivory { updateBackground() } }
    }
    override var isFlipped: Bool { true }

    init(menu: NSMenu) {
        commands = menu
        super.init(frame: NSRect(x: 0, y: 0, width: MenuQuotaGroup.width, height: 1))
        // Clip the whole surface so the window shadow follows the corners.
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.cornerRadius = Self.cornerRadius
        layer?.masksToBounds = true
        updateBackground()
        for item in menu.items where !item.isHidden {
            let row: NSView
            if item.isSeparatorItem {
                let line = NSBox()
                line.boxType = .separator
                row = line
            } else if let view = item.view {
                // NSMenuItem keeps its own view's origin at zero, including
                // while inactive. Position the container, not the item view.
                row = NSView(frame: view.bounds)
                row.addSubview(view)
            } else { continue }
            rows.append(row)
            addSubview(row)
        }
        setFrameSize(arrange())
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        // The layer stores a resolved CGColor, so refresh it with the controls.
        updateBackground()
    }

    private func updateBackground() {
        layer?.backgroundColor = Surface.cardColor(for: effectiveAppearance, ivory: ivory).cgColor
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        for case let rule as NSBox in rows {
            if ivory {
                rule.boxType = .custom
                rule.borderWidth = 0
                rule.fillColor = NSColor(PagePalette.color(.rule, dark: dark))
            } else {
                rule.boxType = .separator
            }
        }
    }

    func arrange() -> NSSize {
        let width = MenuQuotaGroup.width
        var y: CGFloat = 6
        for row in rows {
            if row is NSBox {
                let inset = MenuQuotaGroup.inset
                row.frame = NSRect(x: inset, y: y + 4, width: width - 2 * inset, height: 1)
                y += 9
            } else {
                let height = row.subviews.first?.frame.height ?? row.frame.height
                row.frame = NSRect(x: 0, y: y, width: width, height: height)
                y += height
            }
        }
        return NSSize(width: width, height: y + 6)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        commands.performKeyEquivalent(with: event) || super.performKeyEquivalent(with: event)
    }
}

/// Both the footer and ⌘R refresh only the sections present in this menu.
/// Resolve the current subscription at click time, since the profile can change in place.
@MainActor struct MenuRefresh {
    let agents: [Agent]
    let network: NetworkProxy?
    static let subscriptionTimeout: Duration = .seconds(5)

    func subscriptionID(in store: AppStore) -> UUID? {
        guard store.workspace.networkEnabled, let profile = network?.current,
              profile.subscription != nil else { return nil }
        return profile.id
    }

    func hasTargets(in store: AppStore) -> Bool {
        !agents.isEmpty || subscriptionID(in: store) != nil
    }

    func isRefreshing(in store: AppStore) -> Bool {
        // A slow subscription must never own the footer while quotas are visible.
        if !agents.isEmpty {
            return (agents.contains(.codex) && store.codexRequest == .menu) ||
                (agents.contains(.antigravity) && store.geminiRequest == .menu)
        }
        return subscriptionID(in: store) != nil && network?.refreshingUsage != nil
    }

    func canRefresh(in store: AppStore) -> Bool {
        guard !isRefreshing(in: store) else { return false }
        return !agents.isEmpty || (subscriptionID(in: store) != nil && network?.locked == false)
    }

    @discardableResult
    func perform(in store: AppStore, readUsage: @escaping (URL) async throws -> ProxyQuota? = MihomoFiles.fetchUsage)
        -> Task<Bool, Error>? {
        guard canRefresh(in: store) else { return nil }
        if !agents.isEmpty { store.refreshMenuQuotas(agents) }
        guard let id = subscriptionID(in: store) else { return nil }
        // NetworkProxy coalesces pending reads and skips locked profiles.
        return network?.refreshUsage(id, timeout: Self.subscriptionTimeout, using: readUsage)
    }
}

struct MenuInk {
    let primary: Color
    let secondary: Color

    init(ivory: Bool = false, scheme: ColorScheme = .light) {
        primary = ivory ? PagePalette.color(.ink, dark: scheme == .dark) : .primary
        secondary = ivory ? PagePalette.color(.muted, dark: scheme == .dark) : .secondary
    }
}

struct MenuFooter: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var store: AppStore
    let refresh: MenuRefresh
    weak var refreshShortcut: NSMenuItem?
    let openWindow: () -> Void
    let quit: () -> Void

    let height: CGFloat = 30
    private var ink: MenuInk { MenuInk(ivory: store.pageIvory, scheme: scheme) }

    private var divider: some View {
        Divider().frame(height: 13).overlay {
            if store.pageIvory { PagePalette.color(.rule, dark: scheme == .dark) }
        }
    }

    private struct CommandStyle: ButtonStyle {
        let height: CGFloat
        @Environment(\.isEnabled) private var enabled
        @ViewState private var hovered = false

        func makeBody(configuration: Configuration) -> some View {
            // Long titles use the spare highlight padding before scaling the text.
            HStack(spacing: 0) {
                Spacer(minLength: 0).frame(maxWidth: 8)
                configuration.label.layoutPriority(1)
                Spacer(minLength: 0).frame(maxWidth: 8)
            }
            .background {
                TextActionHighlight(hovered: enabled && hovered, pressed: enabled && configuration.isPressed,
                                    labelInset: 6)
            }
            .padding(.horizontal, 3)
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: height)
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
        }
    }

    private func command<Icon: View>(_ key: String, shortcut: String, action: @escaping () -> Void,
                                     @ViewBuilder icon: () -> Icon) -> some View {
        let title = store.language.text(key)
        return Button(action: action) {
            HStack(spacing: 7) {
                icon().frame(width: 16, height: 18, alignment: .trailing)
                    .foregroundStyle(ink.secondary).accessibilityHidden(true)
                Text(title).lineLimit(1).minimumScaleFactor(0.9)
            }
        }
        .help(title + " (" + shortcut + ")")
    }

    var body: some View {
        HStack(spacing: 0) {
            command("Open", shortcut: "⌘1", action: openWindow) { Image(systemName: "macwindow") }
            divider
            refreshButton
            divider
            command("Quit", shortcut: "⌘Q", action: quit) { Image(systemName: "power") }
        }
        .foregroundStyle(ink.primary)
        .buttonStyle(CommandStyle(height: height))
        .environment(\.pageIvory, store.pageIvory)
        .font(.system(size: MenuRefreshSymbol.pointSize))
        .padding(.horizontal, 4)
        .frame(height: height)
    }

    private var refreshButton: some View {
        let enabled = refresh.canRefresh(in: store)
        return command("Refresh", shortcut: "⌘R", action: { refresh.perform(in: store) }) {
            if refresh.isRefreshing(in: store) {
                ProgressView().controlSize(.small)
            } else {
                RefreshGlyph(placement: .menu)
            }
        }
        .disabled(!enabled)
        .onChange(of: enabled) { _, value in refreshShortcut?.isEnabled = value }
        .opacity(refresh.hasTargets(in: store) ? 1 : 0.45)
    }
}

struct MenuQuotaGroup: Equatable {
    struct Row: Equatable, Identifiable {
        struct ID: Hashable {
            let model: String
            let minutes: Int
        }
        let id: ID
        let period: String
        let countdown: String
        let fraction: Double
        let percentage: String
        let lastKnown: Bool
        let details: String
    }

    static let width: CGFloat = 284
    static let inset: CGFloat = 12
    static let modelWidth: CGFloat = 50
    static let labelWidth: CGFloat = 78
    static let padding: CGFloat = 8
    static let headerHeight: CGFloat = 20
    static let rowHeight: CGFloat = 30
    // A compact title still shares the same baseline rhythm as each data row.
    static let spacing: CGFloat = (rowHeight - headerHeight) / 2
    let agent: Agent
    let plan: String?
    let rows: [Row]
    let models: [String]
    let language: AppLanguage

    var height: CGFloat {
        let lines = CGFloat(max(1, rows.count)) * Self.rowHeight
        let gaps = CGFloat(max(1, models.count)) * Self.spacing
        return 2 * Self.padding + Self.headerHeight + gaps + lines
    }
    var accessibleSummary: String {
        ([agent.name, plan ?? ""] + (rows.isEmpty ? [language.text("Usage unavailable")] : rows.map(\.details)))
            .filter { !$0.isEmpty }.joined(separator: ", ")
    }

    init(agent: Agent, quotas: [Quota], now: Date, cached: Bool, language: AppLanguage,
         antigravityPlan: String? = nil, claudeQuotas: [Quota] = []) {
        self.agent = agent
        self.language = language
        let groups: [(model: String, readings: [Quota])]
        if agent == .antigravity {
            let gemini = Quota.currentWindows(quotas.filter { Quota.isGeminiGroup($0.group) }, at: now)
            let claude = Quota.currentWindows(claudeQuotas, at: now)
            groups = [("Gemini", gemini), ("Claude", claude)]
            let latest = (gemini + claude).max(by: { $0.observed < $1.observed })
            plan = cached || latest == nil ? nil : latest?.planName ?? antigravityPlan
        } else {
            let codex = Quota.currentWindows(quotas, at: now)
            groups = [("", codex)]
            plan = codex.max(by: { $0.observed < $1.observed })?.planName
        }
        func row(_ q: Quota, model: String) -> Row {
            let period = Self.compactTime(minutes: q.minutes, exactPeriod: true)
            let percentage = language.quotaPercent(q.remainingPercent)
            let stale = q.isLastKnown(at: now, cached: cached)
            let countdown = Self.countdown(to: q.resets, now: now)
            let fullLabel = (model.isEmpty ? "" : q.displayGroup + " · ") + language.text(period)
            var details = [fullLabel, language.text("%@ left", percentage)]
            if let reset = q.resets, !countdown.isEmpty { details.append(language.text("Resets %@", language.timestamp(reset))) }
            if stale { details.append(language.text("Last recorded %@", language.timestamp(q.observed))) }
            return Row(id: .init(model: model, minutes: q.minutes), period: period, countdown: countdown,
                       fraction: q.remainingPercent / 100, percentage: percentage,
                       lastKnown: stale, details: details.joined(separator: ", "))
        }
        rows = groups.flatMap { group in
            group.readings.map { row($0, model: group.model) }
        }
        models = groups.filter { !$0.readings.isEmpty }.map(\.model)
    }

    static func countdown(to reset: Date?, now: Date) -> String {
        guard let interval = reset?.timeIntervalSince(now), interval > 0, interval <= 366 * 86400 else { return "" }
        return compactTime(minutes: Int(ceil(interval / 60)))
    }

    // Keep the reported period precise, but avoid jumping back to hours
    // every time a multi-day countdown changes by a minute.
    private static func compactTime(minutes: Int, exactPeriod: Bool = false) -> String {
        let hours = minutes / 60
        if hours >= 24 && (!exactPeriod || minutes % 60 == 0) {
            let days = "\(hours / 24)d"
            return hours % 24 == 0 ? days : "\(days) \(hours % 24)h"
        }
        if hours == 0 { return "\(minutes)m" }
        return minutes % 60 == 0 ? "\(hours)h" : "\(hours)h \(minutes % 60)m"
    }
}

private struct LiveMenuGroup: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var store: AppStore
    let agent: Agent
    let modelColumn: Bool
    let update: (MenuQuotaGroup) -> Void
    let action: () -> Void

    func snapshot(at now: Date) -> MenuQuotaGroup {
        MenuQuotaGroup(agent: agent, quotas: store.readings(for: agent, at: now), now: now,
                       cached: store.usesCachedQuota(for: agent), language: store.language,
                       antigravityPlan: store.antigravityMenuPlan, claudeQuotas: store.claudeMenuQuotas)
    }

    var body: some View {
        TimelineView(.everyMinute) { _ in
            let data = snapshot(at: Date())
            MenuQuotaCard(data: data, tint: store.profileMark(for: .agent(agent), in: scheme),
                          modelColumn: modelColumn, action: action)
                .environment(\.colorAgentIcons, store.colorAgentIcons)
                .environment(\.colorGroupAvatars, store.colorGroupAvatars)
                .environment(\.pageIvory, store.pageIvory)
                .onChange(of: data, initial: true) { _, value in update(value) }
        }
    }
}

struct MenuQuotaCard: View {
    let data: MenuQuotaGroup
    let tint: Color
    var modelColumn = true
    let action: () -> Void
    @Environment(\.pageIvory) private var ivory
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var hovering = false
    private var ink: MenuInk { MenuInk(ivory: ivory, scheme: scheme) }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: MenuQuotaGroup.spacing) {
                HStack(spacing: RailGlyph.labelSpacing) {
                    RailGlyph(icon: .agent(data.agent))
                    HStack(alignment: .firstTextBaseline, spacing: RailGlyph.labelSpacing) {
                        Text(verbatim: data.agent.name).font(.system(size: 13.5)).fixedSize()
                        if let plan = data.plan {
                            Text(verbatim: plan).font(.system(size: 11.5)).foregroundStyle(ink.secondary)
                                .help(plan)
                        }
                    }
                }
                .frame(height: MenuQuotaGroup.headerHeight)
                .background { TextActionHighlight(hovered: hovering) }
                if data.rows.isEmpty {
                    Text(data.language.text("Usage unavailable")).foregroundStyle(ink.secondary)
                        .frame(maxWidth: .infinity, minHeight: MenuQuotaGroup.rowHeight, alignment: .leading)
                } else {
                    ForEach(data.models, id: \.self) { model in
                        let readings = data.rows.filter { $0.id.model == model }
                        VStack(spacing: 0) {
                            ForEach(readings) { row in
                                quotaRow(row, showModel: row.id == readings.first?.id)
                            }
                        }
                    }
                }
            }
            .foregroundStyle(ink.primary)
            .font(.system(size: 12.5))
            .lineLimit(1)
            .padding(.horizontal, MenuQuotaGroup.inset - 6)
            .padding(.vertical, MenuQuotaGroup.padding - 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .padding(.horizontal, 6).padding(.vertical, 2)
        .accessibilityLabel(Text(verbatim: data.accessibleSummary))
    }

    private func quotaRow(_ row: MenuQuotaGroup.Row, showModel: Bool) -> some View {
        let low = row.fraction <= 0.1
        let bar = low ? Color.red : tint
        return HStack(spacing: 0) {
            if modelColumn {
                Text(verbatim: showModel ? row.id.model : "")
                    .frame(width: MenuQuotaGroup.modelWidth, alignment: .leading)
            }
            Text(verbatim: row.period).foregroundStyle(modelColumn ? ink.secondary : ink.primary)
                .minimumScaleFactor(0.85)
                .frame(width: modelColumn ? MenuQuotaGroup.labelWidth - MenuQuotaGroup.modelWidth : MenuQuotaGroup.labelWidth, alignment: .leading)
            UsageTrack(fraction: row.fraction, tint: bar)
                .animation(reduceMotion ? nil : AppMotion.gauge, value: row.fraction)
            Text(verbatim: row.percentage)
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(low ? Color.red : ink.primary)
                .frame(width: 44, alignment: .trailing)
            TimeGlyph(side: 12)
                .frame(width: 18).opacity(row.lastKnown ? 1 : 0)
            Text(verbatim: row.countdown).font(.system(size: 11.5)).foregroundStyle(ink.secondary)
                .minimumScaleFactor(0.85).frame(width: 52, alignment: .leading)
        }
        .monospacedDigit().frame(height: MenuQuotaGroup.rowHeight)
        .help(row.details)
    }
}
