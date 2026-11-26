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
        menu.minimumWidth = 340
        menu.autoenablesItems = false
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for agent in Agent.allCases {
            let readings = store.readings(for: agent).filter { [300, 10080].contains($0.minutes) }
            let groups = Set(readings.map(\.group))
            for group in groups.isEmpty ? [""] : groups.sorted() {
                let heading = group.isEmpty ? agent.shortName : "\(agent.shortName) · \(group)"
                menu.addItem(.sectionHeader(title: heading))
                for minutes in [300, 10080] {
                    let q = readings.first { $0.group == group && $0.minutes == minutes }
                    let window = minutes == 300 ? "5-hour" : "Weekly"
                    let ended = q.map { ($0.resets ?? $0.observed.addingTimeInterval(Double(minutes) * 60)) <= Date() } ?? false
                    let current = ended ? nil : q
                    let value = current.map { $0.usedPercent.formatted(.number.precision(.fractionLength(0...1)).locale(Interface.locale)) + "% used" } ?? "–"
                    let reset = current?.resets.map { "Resets " + Interface.timestamp($0) }
                    let text = [window, value, reset].compactMap { $0 }.joined(separator: "\t")
                    let row = NSMenuItem(title: text, action: #selector(openAgent(_:)), keyEquivalent: "")
                    row.attributedTitle = Self.columns(text)
                    row.target = self
                    row.representedObject = agent.rawValue
                    row.setAccessibilityLabel([heading, window, value, reset].compactMap { $0 }.joined(separator: ", "))
                    if let q { row.toolTip = "\(q.source) · \(Interface.timestamp(q.observed))" }
                    menu.addItem(row)
                }
            }
            menu.addItem(.separator())
        }
        action("Open Concertino", symbol: "macwindow", selector: #selector(openWindow), key: "1")
        action("Refresh Usage", symbol: "arrow.clockwise", selector: #selector(refresh), key: "r")
        action("Settings…", symbol: "gearshape", selector: #selector(showSettings), key: ",")
        menu.addItem(.separator())
        action("Quit Concertino", symbol: "power", selector: #selector(quit), key: "q")
    }

    private static func columns(_ text: String) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.tabStops = [NSTextTab(textAlignment: .right, location: 118),
                          NSTextTab(textAlignment: .left, location: 137)]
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
