import AppKit
import SwiftUI
import ConcertinoCore

@MainActor
final class UsageMenu: NSObject, NSWindowDelegate {
    private enum Command {
        case profile(Agent), network(NetworkCommand), settings, overview, quit
    }

    private let store: AppStore
    private let network: NetworkProxy?
    private let canNavigate: () -> Bool
    private let showWindow: () -> Void
    private let quit: @MainActor () -> Void
    private var trackingMenu: NSMenu?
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
        // Background reopens (e.g. open -g) omit the activation request. Starting
        // a tracking loop here can leave an unattended menu blocking later events.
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

    static func anchor(button: NSRect, menuWidth: CGFloat, screen: NSRect, rightToLeft: Bool) -> NSPoint {
        // AppKit anchors the leading corner of a popup, not its centre.
        let inset = min(6, max(0, (screen.width - menuWidth) / 2))
        let left = max(screen.minX + inset, min(button.midX - menuWidth / 2, screen.maxX - inset - menuWidth))
        return NSPoint(x: rightToLeft ? left + menuWidth : left, y: min(button.minY, screen.maxY) - 2)
    }

    var usesControlsPanel: Bool { store.workspace.showNetworkMenu && network?.current != nil }

    @objc func present(_ button: NSStatusBarButton) {
        if let panel { panel.close(); return }
        guard trackingMenu == nil, let window = button.window, let screen = window.screen else { return }
        let frame = window.convertToScreen(button.convert(button.bounds, to: nil))
        let menu = makeMenu()
        if usesControlsPanel {
            source = button
            button.highlight(true)
            store.refreshMenuIfNeeded()
            showControls(menu, from: button)
            return
        }
        let point = Self.anchor(button: frame, menuWidth: menu.size.width, screen: Self.menuArea(on: screen),
                                rightToLeft: NSApp.userInterfaceLayoutDirection == .rightToLeft)
        track(menu) {
            button.highlight(true)
            store.refreshMenuIfNeeded()
            menu.popUp(positioning: nil, at: point, in: nil)
            button.highlight(false)
            menu.removeAllItems()
        }
    }

    // The outer menu must not enter a tracking loop while its native
    // selectors need to open. Keep its original position and rounded edges.
    func showControls(_ menu: NSMenu, from anchor: NSView) {
        guard trackingMenu == nil, let window = anchor.window else { return }
        let button = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let panel = UsageControlsPanel(menu: menu, button: button, screen: window.screen.map(Self.menuArea(on:)))
        panel.delegate = self
        trackingMenu = menu
        self.panel = panel
        panel.makeKeyAndOrderFront(nil)
        // A non-activating panel can open while another app stays active.
        // Key-window notifications alone cannot see a click on that desktop.
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        outsideClick = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak panel] _ in
            panel?.close()
        }
        localClick = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self, weak panel, weak anchor] event in
            guard let panel, self?.panel === panel, !panel.selecting, event.window !== panel,
                  event.window?.parent !== panel else { return event }
            if let anchor, event.window === anchor.window,
               anchor.bounds.contains(anchor.convert(event.locationInWindow, from: nil)) { return event }
            panel.close()
            return event
        }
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
        self.panel = nil
        source?.highlight(false)
        source = nil
        trackingMenu?.removeAllItems()
        finishTracking()
    }

    private func resizeControls() { panel?.fitRows() }

    // cancelTracking() requests dismissal. Only change the frontmost app or
    // terminate after popUp has actually returned and the button is unlit.
    func track(_ menu: NSMenu, _ body: () -> Void) {
        guard trackingMenu == nil else { return }
        trackingMenu = menu
        body()
        finishTracking()
    }

    private func finishTracking() {
        trackingMenu = nil
        if let command = pendingCommand {
            pendingCommand = nil
            perform(command)
        }
    }

    private func perform(_ command: Command) {
        if let trackingMenu {
            guard pendingCommand == nil else { return }
            pendingCommand = command
            if let panel { panel.close() }
            else { trackingMenu.cancelTracking() }
            return
        }
        switch command {
        case .quit: quit(); return
        case _ where !canNavigate(): break // Bring the attached sheet forward without changing its page.
        case .profile(let agent):
            // A Claude quota alone does not create an Antigravity profile.
            store.select(store.detectedAgents.contains(agent) ? .profile(agent) : .overview)
        case .network(let action):
            guard let network else { return }
            switch action {
            case .open(let tab): store.openNetwork(tab)
            case .access(let change): change.apply(to: network); return
            case .restore: network.system(false); return
            }
        case .settings: store.openProductPage(.settings)
        case .overview: store.select(.overview)
        }
        showWindow()
    }

    func makeMenu() -> NSMenu {
        let menu = NSMenu(title: "Concertino")
        menu.autoenablesItems = false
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
        if let network, store.workspace.showNetworkMenu {
            menu.addItem(networkItem(network))
            menu.addItem(.separator())
        }
        let footer = NSMenuItem(title: lang.text("Open"), action: #selector(openWindow), keyEquivalent: "1")
        footer.target = self
        let controls = MenuFooter(store: store, agents: agents,
                                  openWindow: { [weak self] in self?.openWindow() },
                                  quit: { [weak self] in self?.quitApplication() })
        let view = NSHostingView(rootView: controls)
        view.sizingOptions = []
        view.frame = NSRect(x: 0, y: 0, width: MenuQuotaGroup.width, height: controls.height)
        view.autoresizingMask = [.width]
        footer.view = view
        menu.addItem(footer)
        // AppKit handles key equivalents while the status menu is tracking.
        let shortcut = menu.addItem(withTitle: lang.text("Refresh"), action: #selector(refresh(_:)), keyEquivalent: "r")
        shortcut.target = self
        shortcut.representedObject = agents
        shortcut.isHidden = true
        shortcut.allowsKeyEquivalentWhenHidden = true
        shortcut.isEnabled = !agents.isEmpty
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
        let card = MenuNetworkCard(proxy: proxy, lang: store.language, resize: { [weak self, weak item] height in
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
    @objc private func openWindow() { perform(.overview) }
    @objc private func openSettings() { perform(.settings) }
    @objc private func quitApplication() { perform(.quit) }
    @objc private func refresh(_ item: NSMenuItem) {
        if let agents = item.representedObject as? [Agent] { store.refreshMenuQuotas(agents) }
    }
}

/// A status item should not activate Concertino or move the user's main
/// window. A non-activating panel can still handle Escape and shortcuts.
@MainActor final class UsageControlsPanel: NSPanel {
    private let rows: UsageMenuContent
    private let top: NSPoint
    var selecting = false
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(menu: NSMenu, button: NSRect, screen: NSRect?) {
        rows = UsageMenuContent(menu: menu)
        let width = rows.frame.width
        top = UsageMenu.anchor(button: button, menuWidth: width, screen: screen ?? button, rightToLeft: false)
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

    override func cancelOperation(_ sender: Any?) { close() }
}

/// The menu remains the single source for row sizing, commands and shortcuts.
final class UsageMenuContent: NSView {
    private static let cornerRadius: CGFloat = 13
    private let commands: NSMenu
    private(set) var rows: [NSView] = []
    override var isFlipped: Bool { true }

    init(menu: NSMenu) {
        commands = menu
        super.init(frame: NSRect(x: 0, y: 0, width: MenuQuotaGroup.width, height: 1))
        // The window shadow follows the alpha of the whole panel. Glass
        // alone leaves a faint rectangular edge outside its rounded surface.
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.cornerRadius = Self.cornerRadius
        layer?.masksToBounds = true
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
        let background = makeBackground()
        background.autoresizingMask = [.width, .height]
        addSubview(background, positioned: .below, relativeTo: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Keep glass behind the menu rows. Putting the hosting views inside
    /// glass changes their foreground vibrancy and keyboard event routing.
    private func makeBackground() -> NSView {
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            let glass = NSGlassEffectView(frame: bounds)
            glass.cornerRadius = Self.cornerRadius
            glass.style = .regular
            return glass
        }
        #endif
        let surface = NSVisualEffectView(frame: bounds)
        surface.material = .popover
        surface.blendingMode = .behindWindow
        surface.state = .active
        surface.wantsLayer = true
        surface.layer?.cornerCurve = .continuous
        surface.layer?.cornerRadius = Self.cornerRadius
        surface.layer?.masksToBounds = true
        return surface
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

struct MenuFooter: View {
    @ObservedObject var store: AppStore
    let agents: [Agent]
    let openWindow: () -> Void
    let quit: () -> Void

    let height: CGFloat = 30

    private func command(_ key: String, icon: String, shortcut: String,
                         action: @escaping () -> Void) -> some View {
        let title = store.language.text(key)
        return Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon).frame(width: 16).foregroundStyle(.secondary).accessibilityHidden(true)
                Text(title).lineLimit(1).minimumScaleFactor(0.9)
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 30)
        }
        .help(title + " (" + shortcut + ")")
    }

    var body: some View {
        HStack(spacing: 7) {
            command("Open", icon: "macwindow", shortcut: "⌘1", action: openWindow)
            Spacer(minLength: 8)
            refreshButton
            Divider().frame(height: 13)
            command("Quit", icon: "power", shortcut: "⌘Q", action: quit)
                .buttonStyle(TextActionStyle(color: .secondary, labelInset: 10))
        }
        .buttonStyle(TextActionStyle(labelInset: 10))
        .font(.system(size: 12.5))
        .padding(.horizontal, MenuQuotaGroup.inset - 10)
        .frame(height: height)
    }

    private var refreshButton: some View {
        let refreshing = (agents.contains(.codex) && store.refreshingCodexQuota) ||
            (agents.contains(.antigravity) && store.refreshingGeminiQuota)
        let refresh = store.language.text("Refresh")
        return Button { store.refreshMenuQuotas(agents) } label: {
            Group {
                if refreshing {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "arrow.clockwise").foregroundStyle(.secondary)
                }
            }
            .frame(width: 30, height: 30)
        }
        .buttonStyle(TextActionStyle(labelInset: 9))
        .disabled(agents.isEmpty || refreshing)
        .accessibilityLabel(Text(refresh))
        .help(refresh + " (⌘R)")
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

    static let width: CGFloat = 272
    static let inset: CGFloat = 14
    static let modelWidth: CGFloat = 50
    static let labelWidth: CGFloat = 84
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
        let periods = agent == .codex ? [300, 10080, 43200] : [300, 10080]
        func current(_ quota: Quota) -> Bool {
            periods.contains(quota.minutes) && quota.observed <= now && !quota.hasEnded(at: now) && (0...100).contains(quota.usedPercent)
        }
        let groups: [(model: String, readings: [Quota])]
        if agent == .antigravity {
            let gemini = quotas.filter { Quota.isGeminiGroup($0.group) && current($0) }
            let claude = claudeQuotas.filter(current)
            groups = [("Gemini", gemini), ("Claude", claude)]
            let latest = (gemini + claude).max(by: { $0.observed < $1.observed })
            plan = cached || latest == nil ? nil : latest?.planName ?? antigravityPlan
        } else {
            let codex = quotas.filter(current)
            groups = [("", codex)]
            plan = codex.max(by: { $0.observed < $1.observed })?.planName
        }
        func row(_ q: Quota, model: String) -> Row {
            let period = Self.compactTime(minutes: q.minutes)
            let percentage = q.remainingPercent > 0 && q.remainingPercent < 1
                ? "<" + language.percent(1) : language.percent(q.remainingPercent)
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
        let readings = groups.flatMap { group in
            periods.compactMap { minutes in
                group.readings.filter { $0.minutes == minutes }.max { $0.observed < $1.observed }
                    .map { row($0, model: group.model) }
            }
        }
        rows = readings
        models = groups.filter { !$0.readings.isEmpty }.map(\.model)
    }

    static func countdown(to reset: Date?, now: Date) -> String {
        guard let interval = reset?.timeIntervalSince(now), interval > 0, interval <= 366 * 86400 else { return "" }
        return compactTime(minutes: Int(ceil(interval / 60)))
    }

    // Periods and countdowns share the same units in every menu language.
    private static func compactTime(minutes: Int) -> String {
        let hours = minutes / 60
        if hours >= 24 {
            let days = "\(hours / 24)d"
            return hours % 24 == 0 ? days : "\(days) \(hours % 24)h"
        }
        if hours == 0 { return "\(minutes)m" }
        return minutes % 60 == 0 ? "\(hours)h" : "\(hours)h \(minutes % 60)m"
    }
}

private struct LiveMenuGroup: View {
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
            MenuQuotaCard(data: data, tint: store.profileColor(for: agent), modelColumn: modelColumn, action: action)
                .onChange(of: data, initial: true) { _, value in update(value) }
        }
    }
}

struct MenuQuotaCard: View {
    let data: MenuQuotaGroup
    let tint: Color
    var modelColumn = true
    let action: () -> Void
    @Environment(\.self) private var environment
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: MenuQuotaGroup.spacing) {
                HStack(spacing: 7) {
                    AgentIcon(agent: data.agent, size: 16)
                    Text(verbatim: data.agent.name).font(.system(size: 13.5, weight: .medium)).fixedSize()
                    if let plan = data.plan {
                        Text(verbatim: plan).font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                }
                .frame(height: MenuQuotaGroup.headerHeight)
                .background { TextActionHighlight(hovered: hovering) }
                if data.rows.isEmpty {
                    Text(data.language.text("Usage unavailable")).foregroundStyle(.secondary)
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
        let ink = row.lastKnown ? Color.secondary : low ? .red : tint.chartTint(in: environment)
        return HStack(spacing: 0) {
            if modelColumn {
                Text(verbatim: showModel ? row.id.model : "")
                    .frame(width: MenuQuotaGroup.modelWidth, alignment: .leading)
            }
            Text(verbatim: row.period).foregroundStyle(modelColumn ? Color.secondary : .primary)
                .minimumScaleFactor(0.85)
                .frame(width: modelColumn ? MenuQuotaGroup.labelWidth - MenuQuotaGroup.modelWidth : MenuQuotaGroup.labelWidth, alignment: .leading)
            GeometryReader { geometry in
                Capsule().fill(Color.primary.opacity(0.08))
                    .overlay(alignment: .leading) {
                        if row.fraction > 0 {
                            Capsule().fill(ink).frame(width: max(2, geometry.size.width * row.fraction))
                        }
                    }
                    .animation(reduceMotion ? nil : AppMotion.gauge, value: row.fraction)
            }
            .frame(height: 5)
            Text(verbatim: row.percentage)
                .font(.system(size: 13, weight: .medium, design: .rounded))
                .foregroundStyle(row.lastKnown ? Color.secondary : low ? .red : .primary)
                .frame(width: 44, alignment: .trailing)
            Image(systemName: "clock").font(.system(size: 10)).foregroundStyle(.secondary)
                .frame(width: 18).opacity(row.lastKnown ? 1 : 0)
                .accessibilityHidden(true)
            Text(verbatim: row.countdown).font(.system(size: 11.5)).foregroundStyle(.secondary)
                .minimumScaleFactor(0.85).frame(width: 52, alignment: .leading)
        }
        .monospacedDigit().frame(height: MenuQuotaGroup.rowHeight)
        .help(row.details)
    }
}
