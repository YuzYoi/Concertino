import AppKit
import Combine
import SwiftUI
import ConcertinoCore

@MainActor
final class UsageMenu: NSObject, NSMenuDelegate {
    let menu = NSMenu(title: "Concertino")
    private let store: AppStore
    private let vps: VPSStore
    private var routeTitleUpdates: AnyCancellable?
    private let onOpenMenu: () -> Void
    private let open: (Agent?) -> Void

    init(store: AppStore, vps: VPSStore, onOpenMenu: @escaping () -> Void, open: @escaping (Agent?) -> Void) {
        self.store = store
        self.vps = vps
        self.onOpenMenu = onOpenMenu
        self.open = open
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let lang = store.language
        let now = Date()
        routeTitleUpdates = nil
        menu.removeAllItems()
        for agent in Agent.allCases {
            let readings = store.readings(for: agent, at: now).filter { [300, 10080].contains($0.minutes) }
            let groups = Set(readings.map(\.displayGroup))
            for group in groups.isEmpty ? [""] : groups.sorted() {
                let heading = Self.sectionTitle(agent.name, detail: group)
                menu.addItem(.sectionHeader(title: heading))
                let groupReadings = readings.filter { $0.displayGroup == group }
                for minutes in agent.usageWindowMinutes(for: groupReadings) {
                    let q = groupReadings.first { $0.minutes == minutes }
                    let current = q.flatMap { $0.hasEnded(at: now) || store.isCachedObservation($0) ? nil : $0 }
                    let window = lang.quotaWindow(minutes)
                    let value = current.map { lang.text("%@ left", lang.percent($0.remainingPercent)) } ?? "–"
                    let row = NSMenuItem(title: window, action: #selector(openAgent(_:)), keyEquivalent: "")
                    row.target = self
                    row.representedObject = agent.rawValue
                    let description = "\(heading), \(window), \(value)"
                    row.setAccessibilityLabel(description)
                    let content = UsageMenuRow(window: window, value: value, description: description) { [weak self, weak menu] in
                        menu?.cancelTracking()
                        self?.open(agent)
                    }
                    row.toolTip = q?.observationLabel(in: lang)
                    addReading(content, to: row, in: menu)
                }
            }
            menu.addItem(.separator())
        }
        if !vps.servers.isEmpty {
            let header = NSMenuItem.sectionHeader(title: "VPS")
            routeTitleUpdates = vps.traffic.$speed
                .map { Self.sectionTitle("VPS", detail: $0?.route.kind) }
                .removeDuplicates()
                .sink { [weak header] title in
                    if header?.title != title { header?.title = title }
                }
            menu.addItem(header)
            addReading(VPSMenuSpeed(traffic: vps.traffic, lang: lang), to: NSMenuItem(), in: menu)
            menu.addItem(.separator())
        }
        menu.addItem(withTitle: lang.text("Open Concertino"), action: #selector(openWindow), keyEquivalent: "1").target = self
        menu.addItem(withTitle: lang.text("Refresh"), action: #selector(refresh), keyEquivalent: "r").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: lang.text("Quit Concertino"), action: #selector(quit), keyEquivalent: "q").target = self
    }

    private static func sectionTitle(_ name: String, detail: String?) -> String {
        guard let detail, !detail.isEmpty else { return name }
        return "\(name) · \(detail)"
    }

    private func addReading(_ content: some View, to item: NSMenuItem, in menu: NSMenu) {
        let view = NSHostingView(rootView: content.padding(.horizontal, 4))
        view.sizingOptions = []
        view.frame = NSRect(x: 0, y: 0, width: 164, height: 24)
        view.autoresizingMask = [.width]
        item.view = view
        menu.addItem(item)
    }

    func menuWillOpen(_ menu: NSMenu) {
        onOpenMenu()
        vps.watch(.menu, visible: true)
        store.refresh(ifOlderThan: 30)
    }
    func menuDidClose(_ menu: NSMenu) { vps.watch(.menu, visible: false) }
    @objc private func openAgent(_ item: NSMenuItem) { open((item.representedObject as? String).flatMap(Agent.init(rawValue:))) }
    @objc private func openWindow() { open(nil) }
    @objc private func refresh() { store.refresh() }
    @objc private func quit() { NSApp.terminate(nil) }
}

extension View {
    func menuReadingLine() -> some View {
        font(.system(size: NSFont.menuFont(ofSize: 0).pointSize))
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct UsageMenuRow: View {
    let window: String
    let value: String
    let description: String
    let action: () -> Void
    @ViewState private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Text(window)
                Spacer(minLength: 0)
                Text(value).monospacedDigit()
            }
            .menuReadingLine()
            .foregroundStyle(hovered ? Color(nsColor: .selectedMenuItemTextColor) : .primary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(hovered ? Color(nsColor: .selectedContentBackgroundColor) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .onHover { hovered = $0 }
        .accessibilityLabel(description)
    }
}
