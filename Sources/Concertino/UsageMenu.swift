import AppKit
import SwiftUI
import ConcertinoCore

@MainActor
final class UsageMenu: NSObject {
    private let store: AppStore
    private let showWindow: () -> Void
    private let quit: @MainActor () -> Void

    init(store: AppStore, quit: @escaping @MainActor () -> Void = { NSApp.terminate(nil) },
         showWindow: @escaping () -> Void) {
        self.store = store
        self.quit = quit
        self.showWindow = showWindow
    }

    static func shouldOpenOnReopen(hasVisibleWindows: Bool, active: Bool, event: NSAppleEventDescriptor?) -> Bool {
        guard !hasVisibleWindows else { return false }
        // Background reopens (e.g. open -g) omit the activation request. Starting
        // a tracking loop here can leave an unattended menu blocking later events.
        return event?.paramDescriptor(forKeyword: AEKeyword(kAEApplicationActivationExpected))?.booleanValue ?? active
    }

    static func anchor(button: NSRect, menuWidth: CGFloat, screen: NSRect, rightToLeft: Bool) -> NSPoint {
        // AppKit anchors the leading corner of a popup, not its centre.
        let inset = min(6, max(0, (screen.width - menuWidth) / 2))
        let left = max(screen.minX + inset, min(button.midX - menuWidth / 2, screen.maxX - inset - menuWidth))
        return NSPoint(x: rightToLeft ? left + menuWidth : left, y: button.minY - 1)
    }

    @objc func present(_ button: NSStatusBarButton) {
        guard let window = button.window, let screen = window.screen else { return }
        let frame = window.convertToScreen(button.convert(button.bounds, to: nil))
        let menu = makeMenu()
        let point = Self.anchor(button: frame, menuWidth: menu.size.width, screen: screen.visibleFrame,
                                rightToLeft: NSApp.userInterfaceLayoutDirection == .rightToLeft)
        button.highlight(true)
        defer {
            button.highlight(false)
            menu.removeAllItems()
        }
        store.refreshMenuIfNeeded()
        menu.popUp(positioning: nil, at: point, in: nil)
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
            let content = LiveMenuGroup(store: store, agent: agent, update: { [weak item] data in
                guard let item, let view = item.view else { return }
                item.setAccessibilityLabel(data.accessibleSummary)
                if view.frame.height != data.height {
                    view.setFrameSize(NSSize(width: view.frame.width, height: data.height))
                    item.menu?.itemChanged(item)
                }
            }) { [weak self, weak menu] in
                menu?.cancelTracking()
                self?.openProfile(agent)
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
        let footer = NSMenuItem(title: lang.text("Open"), action: #selector(openWindow), keyEquivalent: "1")
        footer.target = self
        let view = NSHostingView(rootView: MenuFooter(store: store, agents: agents, open: { [weak self, weak menu] destination in
            menu?.cancelTracking()
            self?.open(destination)
        }, quit: { [weak self, weak menu] in
            menu?.cancelTracking()
            self?.quit()
        }))
        view.sizingOptions = []
        view.frame = NSRect(x: 0, y: 0, width: MenuQuotaGroup.width, height: MenuFooter.height)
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

    private func openProfile(_ agent: Agent) {
        // A Claude quota alone does not create an Antigravity profile.
        store.select(store.detectedAgents.contains(agent) ? .profile(agent) : .overview)
        showWindow()
    }

    private func open(_ destination: MenuFooter.Destination) {
        switch destination {
        case .overview: store.select(.overview)
        case .timeline: store.openWorkTimeline()
        case .time:
            if store.workspace.recordedApps.isEmpty {
                store.openSettings(.sources)
            } else {
                store.select(.appActivity, recordHistory: true)
            }
        case .settings: store.openProductPage(.settings)
        }
        showWindow()
    }

    @objc private func openAgent(_ item: NSMenuItem) {
        if let name = item.representedObject as? String, let agent = Agent(rawValue: name) { openProfile(agent) }
    }
    @objc private func openWindow() { open(.overview) }
    @objc private func openSettings() { open(.settings) }
    @objc private func quitApplication() { quit() }
    @objc private func refresh(_ item: NSMenuItem) {
        if let agents = item.representedObject as? [Agent] { store.refreshMenuQuotas(agents) }
    }
}

struct MenuFooter: View {
    enum Destination { case overview, timeline, time, settings }

    static let height: CGFloat = 69
    @ObservedObject var store: AppStore
    let agents: [Agent]
    let open: (Destination) -> Void
    let quit: () -> Void

    private func command(_ key: String, icon: String, shortcut: String? = nil,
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
        .help(title + (shortcut.map { " (" + $0 + ")" } ?? ""))
    }

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 4) {
                // Equal side columns keep Time centred. Only the button itself highlights.
                command("Timeline", icon: InsightsView.symbol) { open(.timeline) }
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                command("Time", icon: "clock") { open(.time) }
                command("Settings", icon: "gearshape", shortcut: "⌘,") { open(.settings) }
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .trailing)
            }
            Divider().frame(height: 1).padding(.horizontal, 10)
            HStack(spacing: 7) {
                command("Open", icon: "macwindow", shortcut: "⌘1") { open(.overview) }
                Spacer(minLength: 8)
                refreshButton
                Divider().frame(height: 13)
                command("Quit", icon: "power", shortcut: "⌘Q", action: quit).foregroundStyle(.secondary)
            }
        }
        .buttonStyle(DetailRowStyle())
        .font(.system(size: 12.5))
        .padding(.horizontal, 6)
        .frame(height: Self.height)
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

    static let width: CGFloat = 332
    static let inset: CGFloat = 16
    static let padding: CGFloat = 7
    static let headerHeight: CGFloat = 20
    static let spacing: CGFloat = 5
    static let rowHeight: CGFloat = 26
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
            let period = model.isEmpty
                ? language.text(q.minutes == 300 ? "5-hour" : q.minutes == 10080 ? "Weekly" : "30 days")
                : language.text(q.minutes == 300 ? "5h" : "7d")
            let percentage = q.remainingPercent > 0 && q.remainingPercent < 1
                ? "<" + language.percent(1) : language.percent(q.remainingPercent)
            let stale = q.isLastKnown(at: now, cached: cached)
            let countdown = Self.countdown(to: q.resets, now: now, language: language)
            let fullLabel = model.isEmpty ? period : q.displayGroup + " · " + period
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

    static func countdown(to reset: Date?, now: Date, language: AppLanguage) -> String {
        guard let interval = reset?.timeIntervalSince(now), interval > 0, interval <= 366 * 86400 else { return "" }
        // No seconds or premature "0m" in a small, minute-resolution display.
        let minutes = Int(ceil(interval / 60))
        let seconds = minutes >= 1440 ? minutes / 60 * 3600 : minutes * 60
        let units: Set<Duration.UnitsFormatStyle.Unit> = minutes >= 1440 ? [.days, .hours] : [.hours, .minutes]
        let style = Duration.UnitsFormatStyle(allowedUnits: units, width: .narrow, maximumUnitCount: 2)
        return Duration.seconds(seconds).formatted(style.locale(language.locale))
    }
}

private struct LiveMenuGroup: View {
    @ObservedObject var store: AppStore
    let agent: Agent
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
            MenuQuotaCard(data: data, tint: store.profileColor(for: agent), action: action)
                .onChange(of: data, initial: true) { _, value in update(value) }
        }
    }
}

struct MenuQuotaCard: View {
    let data: MenuQuotaGroup
    let tint: Color
    let action: () -> Void
    @Environment(\.self) private var environment
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
        }
        .buttonStyle(DetailRowStyle())
        .padding(.horizontal, 6).padding(.vertical, 2)
        .accessibilityLabel(Text(verbatim: data.accessibleSummary))
    }

    private func quotaRow(_ row: MenuQuotaGroup.Row, showModel: Bool) -> some View {
        let low = row.fraction <= 0.1
        let ink = row.lastKnown ? Color.secondary : low ? .red : tint.chartTint(in: environment)
        let english = data.language == .english
        return HStack(spacing: 0) {
            HStack(spacing: 0) {
                if !row.id.model.isEmpty {
                    Text(verbatim: showModel ? row.id.model : "").frame(width: 55, alignment: .leading)
                }
                Text(verbatim: row.period).foregroundStyle(row.id.model.isEmpty ? Color.primary : .secondary)
            }
            .frame(width: english ? 88 : 102, alignment: .leading)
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
                .frame(width: 46, alignment: .trailing)
            HStack(spacing: 3) {
                if row.lastKnown { Image(systemName: "clock").font(.system(size: 10)) }
                Text(verbatim: row.countdown).minimumScaleFactor(0.85)
            }
            .font(.system(size: 11.5)).foregroundStyle(.secondary)
            .frame(width: english ? 70 : 88, alignment: .trailing)
            .padding(.leading, 8)
        }
        .monospacedDigit().frame(height: MenuQuotaGroup.rowHeight)
        .help(row.details)
    }
}
