import AppKit
import SwiftUI
import ConcertinoCore

@MainActor
final class UsageMenu: NSObject, NSMenuDelegate {
    let menu = NSMenu(title: "Concertino")
    private let store: AppStore
    private let open: (Agent?) -> Void
    private let settings: () -> Void

    init(store: AppStore, open: @escaping (Agent?) -> Void, settings: @escaping () -> Void) {
        self.store = store
        self.open = open
        self.settings = settings
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let lang = store.language
        menu.removeAllItems()
        for agent in Agent.allCases {
            let readings = store.readings(for: agent).filter { [300, 10080].contains($0.minutes) }
            let groups = Set(readings.map(\.displayGroup))
            for group in groups.isEmpty ? [""] : groups.sorted() {
                let heading = group.isEmpty ? agent.name : "\(agent.name) · \(group)"
                menu.addItem(.sectionHeader(title: heading))
                for minutes in [300, 10080] {
                    let q = readings.first { $0.displayGroup == group && $0.minutes == minutes }
                    let window = lang.text(minutes == 300 ? "5-hour" : "Weekly")
                    let current = q.flatMap { $0.hasEnded(at: Date()) ? nil : $0 }
                    let value = current.map { lang.text("%@ used", lang.percent($0.usedPercent)) } ?? "–"
                    let row = NSMenuItem(title: window, action: #selector(openAgent(_:)), keyEquivalent: "")
                    row.target = self
                    row.representedObject = agent.rawValue
                    let description = "\(heading), \(window), \(value)"
                    row.setAccessibilityLabel(description)
                    let view = NSHostingView(rootView: UsageMenuRow(window: window, value: value, description: description) { [weak self, weak menu] in
                        menu?.cancelTracking()
                        self?.open(agent)
                    })
                    view.sizingOptions = []
                    view.frame = NSRect(x: 0, y: 0, width: 164, height: 24)
                    view.autoresizingMask = [.width]
                    row.view = view
                    if let q { row.toolTip = "\(q.source == "Manual" ? lang.text("Manual") : q.source) · \(lang.timestamp(q.observed))" }
                    menu.addItem(row)
                }
            }
            menu.addItem(.separator())
        }
        action("Open Concertino", symbol: "house", selector: #selector(openWindow), key: "1")
        action("Refresh", symbol: "arrow.clockwise", selector: #selector(refresh), key: "r")
        action("Settings…", symbol: "gearshape", selector: #selector(showSettings), key: ",")
        menu.addItem(.separator())
        action("Quit Concertino", symbol: "power", selector: #selector(quit), key: "q")
    }

    private func action(_ title: String, symbol: String, selector: Selector, key: String) {
        let item = menu.addItem(withTitle: store.language.text(title), action: selector, keyEquivalent: key)
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        item.target = self
    }
    func menuWillOpen(_ menu: NSMenu) { store.refresh(ifOlderThan: 30) }
    @objc private func openAgent(_ item: NSMenuItem) { open((item.representedObject as? String).flatMap(Agent.init(rawValue:))) }
    @objc private func openWindow() { open(nil) }
    @objc private func showSettings() { settings() }
    @objc private func refresh() { store.refresh() }
    @objc private func quit() { NSApp.terminate(nil) }
}

private struct UsageMenuRow: View {
    let window: String
    let value: String
    let description: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Text(window)
                Spacer(minLength: 0)
                Text(value).monospacedDigit()
            }
            .font(.system(size: NSFont.menuFont(ofSize: 0).pointSize))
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
