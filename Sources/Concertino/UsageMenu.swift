import AppKit
import SwiftUI
import ConcertinoCore

@MainActor
final class UsageMenu: NSObject, NSMenuDelegate {
    let menu = NSMenu(title: "Concertino")
    private let store: AppStore
    private let onOpenMenu: () -> Void
    private let open: (Agent?) -> Void

    init(store: AppStore, onOpenMenu: @escaping () -> Void, open: @escaping (Agent?) -> Void) {
        self.store = store
        self.onOpenMenu = onOpenMenu
        self.open = open
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let lang = store.language
        let now = Date()
        menu.removeAllItems()
        for agent in Agent.allCases {
            let readings = store.readings(for: agent, at: now).filter { [300, 10080].contains($0.minutes) }
            let groups: Set<String> = agent == .antigravity ? ["Gemini"] : Set(readings.map(\.displayGroup))
            for group in groups.isEmpty ? [""] : groups.sorted() {
                let heading = group.isEmpty ? agent.name : "\(agent.name) · \(group)"
                menu.addItem(.sectionHeader(title: heading))
                let groupReadings = readings.filter { $0.displayGroup == group }
                for minutes in agent.usageWindowMinutes(for: groupReadings) {
                    let window = lang.quotaWindow(minutes)
                    let row = NSMenuItem(title: window, action: #selector(openAgent(_:)), keyEquivalent: "")
                    row.target = self
                    row.representedObject = agent.rawValue
                    let content = UsageMenuRow(store: store, agent: agent, group: group, minutes: minutes,
                                               updateItem: { [weak row] in $0.apply(to: row) }) { [weak self, weak menu] in
                        menu?.cancelTracking()
                        self?.open(agent)
                    }
                    let view = NSHostingView(rootView: content)
                    view.sizingOptions = []
                    view.frame = NSRect(x: 0, y: 0, width: 164, height: 24)
                    view.autoresizingMask = [.width]
                    row.view = view
                    content.reading.apply(to: row)
                    menu.addItem(row)
                }
            }
            menu.addItem(.separator())
        }
        menu.addItem(withTitle: lang.text("Open Concertino"), action: #selector(openWindow), keyEquivalent: "1").target = self
        menu.addItem(withTitle: lang.text("Refresh"), action: #selector(refresh), keyEquivalent: "r").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: lang.text("Quit Concertino"), action: #selector(quit), keyEquivalent: "q").target = self
    }

    func menuWillOpen(_ menu: NSMenu) {
        onOpenMenu()
        store.refresh(ifOlderThan: 30)
    }
    @objc private func openAgent(_ item: NSMenuItem) { open((item.representedObject as? String).flatMap(Agent.init(rawValue:))) }
    @objc private func openWindow() { open(nil) }
    @objc private func refresh() { store.refresh() }
    @objc private func quit() { NSApp.terminate(nil) }
}

private struct MenuReading: Equatable {
    let value: String
    let recorded: String?
    let description: String
    let hint: String?
    @MainActor func apply(to item: NSMenuItem?) {
        item?.setAccessibilityLabel(description)
        item?.toolTip = hint
        item?.view?.frame.size.height = recorded == nil ? 24 : 36
    }
}

private struct UsageMenuRow: View {
    @ObservedObject var store: AppStore
    let agent: Agent
    let group: String
    let minutes: Int
    let updateItem: (MenuReading) -> Void
    let action: () -> Void
    @ViewState private var hovered = false

    var reading: MenuReading {
        let lang = store.language
        let now = Date()
        let reading = store.readings(for: agent, at: now).first { $0.minutes == minutes && $0.displayGroup == group }
        let current = reading.flatMap { $0.hasEnded(at: now) ? nil : $0 }
        let window = lang.quotaWindow(minutes)
        let value = current.map { lang.text("%@ left", lang.percent($0.remainingPercent)) } ?? "–"
        let recorded = agent == .antigravity ? current.map { lang.text("Recorded %@", lang.timestamp($0.observed)) } : nil
        let description = [agent.name, group.isEmpty ? nil : group, window, value, recorded].compactMap { $0 }.joined(separator: ", ")
        return MenuReading(value: value, recorded: recorded, description: description, hint: reading?.observationLabel(in: lang))
    }

    var body: some View {
        let display = reading
        Button(action: action) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 12) {
                    Text(store.language.quotaWindow(minutes))
                    Spacer(minLength: 0)
                    Text(display.value).monospacedDigit()
                }
                .font(.system(size: NSFont.menuFont(ofSize: 0).pointSize))
                if let recorded = display.recorded {
                    Text(recorded).font(.caption2).lineLimit(1).minimumScaleFactor(0.85)
                        .foregroundStyle(hovered ? Color(nsColor: .selectedMenuItemTextColor) : .secondary)
                }
            }
            .foregroundStyle(hovered ? Color(nsColor: .selectedMenuItemTextColor) : .primary)
            .padding(.horizontal, 12).frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(hovered ? Color(nsColor: .selectedContentBackgroundColor) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .onHover { hovered = $0 }
        .padding(.horizontal, 4)
        .accessibilityLabel(display.description)
        .onChange(of: display) { _, next in updateItem(next) }
    }
}
