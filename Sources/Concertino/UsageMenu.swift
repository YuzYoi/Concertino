import AppKit
import SwiftUI
import ConcertinoCore

@MainActor
final class UsageMenu: NSObject {
    private let store: AppStore
    private let open: (Agent?) -> Void
    private let quit: @MainActor () -> Void

    init(store: AppStore, quit: @escaping @MainActor () -> Void = { NSApp.terminate(nil) },
         open: @escaping (Agent?) -> Void) {
        self.store = store
        self.quit = quit
        self.open = open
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
        let view = NSHostingView(rootView: MenuFooter(store: store, agents: agents, open: { [weak self, weak menu] in
            menu?.cancelTracking()
            self?.open(nil)
        }, quit: { [weak self, weak menu] in
            menu?.cancelTracking()
            self?.quit()
        }))
        view.sizingOptions = []
        view.frame = NSRect(x: 0, y: 0, width: MenuQuotaGroup.width, height: MenuFooter.height)
        view.autoresizingMask = [.width]
        footer.view = view
        menu.addItem(footer)
        // Keep both shortcuts in AppKit's tracking loop without drawing extra rows.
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
        return menu
    }

    private func openProfile(_ agent: Agent) {
        // A Claude quota alone does not create an Antigravity profile.
        open(store.detectedAgents.contains(agent) ? agent : nil)
    }

    @objc private func openAgent(_ item: NSMenuItem) {
        if let name = item.representedObject as? String, let agent = Agent(rawValue: name) { openProfile(agent) }
    }
    @objc private func openWindow() { open(nil) }
    @objc private func quitApplication() { quit() }
    @objc private func refresh(_ item: NSMenuItem) {
        if let agents = item.representedObject as? [Agent] { store.refreshMenuQuotas(agents) }
    }
}

struct MenuFooter: View {
    static let height: CGFloat = 36
    @ObservedObject var store: AppStore
    let agents: [Agent]
    let open: () -> Void
    let quit: () -> Void
    @ViewState private var hoverRefresh = false

    private func command(_ title: String, shortcut: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).lineLimit(1).padding(.horizontal, 10).frame(minWidth: 46, minHeight: 30)
        }
        .buttonStyle(DetailRowStyle())
        .help(title + " (" + shortcut + ")")
    }

    var body: some View {
        let refreshing = (agents.contains(.codex) && store.refreshingCodexQuota) ||
            (agents.contains(.antigravity) && store.refreshingGeminiQuota)
        let refresh = store.language.text("Refresh")
        HStack(spacing: 4) {
            command(store.language.text("Open"), shortcut: "⌘1", action: open)
            Hairline(axis: .vertical).frame(height: 13).accessibilityHidden(true)
            command(store.language.text("Quit"), shortcut: "⌘Q", action: quit)
            Spacer(minLength: 8)
            Button { store.refreshMenuQuotas(agents) } label: {
                Group {
                    if refreshing {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise").foregroundStyle(.secondary)
                    }
                }
                .frame(width: 30, height: 30)
                .background(Color.primary.opacity(hoverRefresh && !refreshing ? 0.07 : 0), in: Circle())
                .contentShape(Rectangle())
            }
            .disabled(agents.isEmpty || refreshing)
            .onHover { hoverRefresh = $0 }
            .accessibilityLabel(Text(refresh))
            .help(refresh + " (⌘R)")
        }
        .buttonStyle(.plain)
        .font(.system(size: 13))
        .padding(.horizontal, 6)
        .frame(height: Self.height)
    }
}

struct MenuQuotaGroup: Equatable {
    struct Row: Equatable, Identifiable {
        struct ID: Hashable {
            let model: String
            let minutes: Int
        }
        let id: ID
        let label: String
        let countdown: String
        let fraction: Double
        let percentage: String
        let lastKnown: Bool
        let details: String
    }

    static let width: CGFloat = 314
    let agent: Agent
    let plan: String?
    let rows: [Row]
    let language: AppLanguage

    var height: CGFloat { 50 + 28 * CGFloat(max(1, rows.count)) }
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
            let period = language.text(q.minutes == 300 ? "5h" : q.minutes == 10080 ? "7d" : "30d")
            let label = model.isEmpty ? period : model + " · " + period
            let percentage = q.remainingPercent > 0 && q.remainingPercent < 1
                ? "<" + language.percent(1) : language.percent(q.remainingPercent)
            let stale = q.isLastKnown(at: now, cached: cached)
            let countdown = Self.countdown(to: q.resets, now: now, language: language)
            let fullLabel = model.isEmpty ? period : q.displayGroup + " · " + period
            var details = [fullLabel, language.text("%@ left", percentage)]
            if let reset = q.resets, !countdown.isEmpty { details.append(language.text("Resets %@", language.timestamp(reset))) }
            if stale { details.append(language.text("Last recorded %@", language.timestamp(q.observed))) }
            return Row(id: .init(model: model, minutes: q.minutes), label: label, countdown: countdown,
                       fraction: q.remainingPercent / 100, percentage: percentage,
                       lastKnown: stale, details: details.joined(separator: ", "))
        }
        rows = groups.flatMap { group in
            periods.compactMap { minutes in
                group.readings.filter { $0.minutes == minutes }.max { $0.observed < $1.observed }
                    .map { row($0, model: group.model) }
            }
        }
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
    @ViewState private var hovered = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 7) {
                    AgentIcon(agent: data.agent, size: 15)
                    Text(verbatim: data.agent.name).font(.system(size: 13, weight: .medium))
                    if let plan = data.plan {
                        Text(verbatim: plan).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    if !data.rows.isEmpty {
                        Text(data.language.text("Remaining")).foregroundStyle(.secondary).font(.system(size: 11))
                    }
                }
                .lineLimit(1).frame(height: 19).padding(.horizontal, 5)
                VStack(spacing: 0) {
                    if data.rows.isEmpty {
                        Text(data.language.text("Usage unavailable"))
                            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading).foregroundStyle(.secondary)
                    } else {
                        ForEach(data.rows) { row in
                            quotaRow(row)
                        }
                    }
                }
                .padding(.horizontal, 10).padding(.vertical, 3)
                .background(Color.primary.opacity(hovered ? 0.085 : 0.042), in: RoundedRectangle(cornerRadius: 10))
            }
            .font(.system(size: 12))
            .padding(.horizontal, 10).padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel(Text(verbatim: data.accessibleSummary))
    }

    private func quotaRow(_ row: MenuQuotaGroup.Row) -> some View {
        let low = row.fraction <= 0.1
        let ink = row.lastKnown ? Color.secondary : low ? .red : tint
        return HStack(spacing: 6) {
            Text(verbatim: row.label).layoutPriority(1)
            HStack(spacing: 3) {
                if row.lastKnown { Image(systemName: "clock").font(.system(size: 10)) }
                Text(verbatim: row.countdown).minimumScaleFactor(0.86)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .foregroundStyle(.secondary).font(.system(size: 11.5))
            GeometryReader { geometry in
                Capsule().fill(Color.primary.opacity(0.09))
                    .overlay(alignment: .leading) {
                        if row.fraction > 0 {
                            Capsule().fill(ink).frame(width: max(2, geometry.size.width * row.fraction))
                        }
                    }
            }.frame(width: 56, height: 4)
            Text(verbatim: row.percentage)
                .foregroundStyle(row.lastKnown ? Color.secondary : low ? .red : .primary)
                .frame(width: 36, alignment: .trailing)
        }
        .lineLimit(1).monospacedDigit().frame(height: 28)
        .help(row.details)
    }
}
