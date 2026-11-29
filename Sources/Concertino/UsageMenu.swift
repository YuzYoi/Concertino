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
            let groups = Set(readings.map(\.displayGroup))
            for group in groups.isEmpty ? [""] : groups.sorted() {
                let heading = group.isEmpty ? agent.name : "\(agent.name) · \(group)"
                menu.addItem(.sectionHeader(title: heading))
                let groupReadings = readings.filter { $0.displayGroup == group }
                for minutes in agent.usageWindowMinutes(for: groupReadings) {
                    let q = groupReadings.first { $0.minutes == minutes }
                    let current = q.flatMap { $0.hasEnded(at: now) ? nil : $0 }
                    let window = lang.quotaWindow(minutes)
                    let value = current.map { lang.text("%@ left", lang.percent($0.remainingPercent)) } ?? "–"
                    let row = NSMenuItem(title: window, action: #selector(openAgent(_:)), keyEquivalent: "")
                    row.target = self
                    row.representedObject = agent.rawValue
                    let recorded = agent == .antigravity ? current.map { lang.text("Recorded %@", lang.timestamp($0.observed)) } : nil
                    let description = [heading, window, value, recorded].compactMap { $0 }.joined(separator: ", ")
                    row.setAccessibilityLabel(description)
                    let view = NSHostingView(rootView: UsageMenuRow(window: window, value: value, recorded: recorded, description: description) { [weak self, weak menu] in
                        menu?.cancelTracking()
                        self?.open(agent)
                    })
                    view.sizingOptions = []
                    view.frame = NSRect(x: 0, y: 0, width: 164, height: recorded == nil ? 24 : 36)
                    view.autoresizingMask = [.width]
                    row.view = view
                    row.toolTip = q?.observationLabel(in: lang)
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

private struct UsageMenuRow: View {
    let window: String
    let value: String
    let recorded: String?
    let description: String
    let action: () -> Void
    @ViewState private var hovered = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 12) {
                    Text(window)
                    Spacer(minLength: 0)
                    Text(value).monospacedDigit()
                }
                .font(.system(size: NSFont.menuFont(ofSize: 0).pointSize))
                if let recorded {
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
        .accessibilityLabel(description)
    }
}
