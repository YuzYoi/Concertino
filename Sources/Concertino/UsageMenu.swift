import AppKit
import SwiftUI
import ConcertinoCore

@MainActor
final class UsageMenu: NSObject, NSMenuDelegate {
    let menu = NSMenu(title: "Concertino")
    private let store: AppStore
    private let open: (Agent?) -> Void

    init(store: AppStore, open: @escaping (Agent?) -> Void) {
        self.store = store
        self.open = open
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
    }

    static func shouldOpenOnReopen(hasVisibleWindows: Bool, active: Bool, event: NSAppleEventDescriptor?) -> Bool {
        guard !hasVisibleWindows else { return false }
        // Background reopens (e.g. open -g) omit the activation request. Starting
        // a tracking loop here can leave an unattended menu blocking later events.
        return event?.paramDescriptor(forKeyword: AEKeyword(kAEApplicationActivationExpected))?.booleanValue ?? active
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let lang = store.language
        menu.removeAllItems()
        let agents = store.detectedAgents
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
                self?.open(agent)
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
        // AppKit keeps native keyboard handling, focus, shortcuts and VoiceOver
        // for the commands below the live quota groups.
        menu.addItem(withTitle: lang.text("Open Concertino"), action: #selector(openWindow), keyEquivalent: "1").target = self
        let refresh = menu.addItem(withTitle: lang.text("Refresh"), action: #selector(self.refresh), keyEquivalent: "r")
        refresh.target = self
        refresh.isEnabled = !agents.isEmpty
        menu.addItem(.separator())
        menu.addItem(withTitle: lang.text("Quit Concertino"), action: #selector(quit), keyEquivalent: "q").target = self
    }

    func menuWillOpen(_ menu: NSMenu) { store.refreshMenuIfNeeded() }

    func menuDidClose(_ menu: NSMenu) {
        for item in menu.items where item.view != nil { item.view = nil }
    }

    @objc private func openAgent(_ item: NSMenuItem) { open((item.representedObject as? String).flatMap(Agent.init(rawValue:))) }
    @objc private func openWindow() { open(nil) }
    @objc private func refresh() { store.refreshMenuQuotas() }
    @objc private func quit() { NSApp.terminate(nil) }
}

struct MenuQuotaGroup: Equatable {
    struct Row: Equatable, Identifiable {
        let id: Int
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

    init(agent: Agent, quotas: [Quota], now: Date, cached: Bool, language: AppLanguage) {
        self.agent = agent
        self.language = language
        let periods = agent == .codex ? [300, 10080, 43200] : [300, 10080]
        let current = quotas.filter { quota in
            periods.contains(quota.minutes) && quota.observed <= now && !quota.hasEnded(at: now) && (0...100).contains(quota.usedPercent) &&
                (agent == .codex || Quota.isGeminiGroup(quota.group))
        }
        plan = current.max(by: { $0.observed < $1.observed })?.planName
        rows = periods.compactMap { minutes -> Row? in
            guard let q = current.filter({ $0.minutes == minutes }).max(by: { $0.observed < $1.observed }) else { return nil }
            let period = language.text(minutes == 300 ? "5h" : minutes == 10080 ? "7d" : "30d")
            let label = agent == .antigravity ? "Gemini · " + period : period
            let percentage = q.remainingPercent > 0 && q.remainingPercent < 1
                ? "<" + language.percent(1) : language.percent(q.remainingPercent)
            let stale = q.isLastKnown(at: now, cached: cached)
            let countdown = Self.countdown(to: q.resets, now: now, language: language)
            var details = [label, language.text("%@ left", percentage)]
            if let reset = q.resets, !countdown.isEmpty { details.append(language.text("Resets %@", language.timestamp(reset))) }
            if stale { details.append(language.text("Last recorded %@", language.timestamp(q.observed))) }
            return Row(id: minutes, label: label, countdown: countdown,
                       fraction: q.remainingPercent / 100, percentage: percentage,
                       lastKnown: stale, details: details.joined(separator: ", "))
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
                       cached: store.usesCachedQuota(for: agent), language: store.language)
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
        return HStack(spacing: 8) {
            Text(verbatim: row.label).layoutPriority(1)
            Spacer(minLength: 0)
            HStack(spacing: 3) {
                if row.lastKnown { Image(systemName: "clock").font(.system(size: 10)) }
                Text(verbatim: row.countdown)
            }
            .foregroundStyle(.secondary).font(.system(size: 11.5))
            GeometryReader { geometry in
                Capsule().fill(Color.primary.opacity(0.09))
                    .overlay(alignment: .leading) {
                        if row.fraction > 0 {
                            Capsule().fill(ink).frame(width: max(2, geometry.size.width * row.fraction))
                        }
                    }
            }.frame(width: 60, height: 4)
            Text(verbatim: row.percentage)
                .foregroundStyle(row.lastKnown ? Color.secondary : low ? .red : .primary)
                .frame(width: 39, alignment: .trailing)
        }
        .lineLimit(1).monospacedDigit().frame(height: 28)
        .help(row.details)
    }
}
