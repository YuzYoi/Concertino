import AppKit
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
        menu.removeAllItems()
        for agent in Agent.allCases {
            let readings = store.readings(for: agent).filter { [300, 10080].contains($0.minutes) }
            let groups = Set(readings.map(\.displayGroup))
            for group in groups.isEmpty ? [""] : groups.sorted() {
                let heading = group.isEmpty ? agent.shortName : "\(agent.shortName) · \(group)"
                menu.addItem(.sectionHeader(title: heading))
                for minutes in [300, 10080] {
                    let q = readings.first { $0.displayGroup == group && $0.minutes == minutes }
                    let window = minutes == 300 ? "5-hour" : "Weekly"
                    let current = q.flatMap { $0.hasEnded(at: Date()) ? nil : $0 }
                    let value = current.map { $0.usedPercent.formatted(.number.precision(.fractionLength(0...1)).locale(Interface.locale)) + "% used" } ?? "–"
                    let text = "\(window)\t\(value)"
                    let row = NSMenuItem(title: text, action: #selector(openAgent(_:)), keyEquivalent: "")
                    row.attributedTitle = Self.columns(text)
                    row.target = self
                    row.representedObject = agent.rawValue
                    row.setAccessibilityLabel("\(heading), \(window), \(value)")
                    if let q { row.toolTip = "\(q.source) · \(Interface.timestamp(q.observed))" }
                    menu.addItem(row)
                }
            }
            menu.addItem(.separator())
        }
        action("Open Concertino", symbol: "macwindow", selector: #selector(openWindow), key: "1")
        action("Refresh", symbol: "arrow.clockwise", selector: #selector(refresh), key: "r")
        action("Settings…", symbol: "gearshape", selector: #selector(showSettings), key: ",")
        menu.addItem(.separator())
        action("Quit Concertino", symbol: "power", selector: #selector(quit), key: "q")
    }

    private static func columns(_ text: String) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.tabStops = [NSTextTab(textAlignment: .right, location: 108)]
        return NSAttributedString(string: text, attributes: [.paragraphStyle: style,
            .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)])
    }
    private func action(_ title: String, symbol: String, selector: Selector, key: String) {
        let item = menu.addItem(withTitle: title, action: selector, keyEquivalent: key)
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
