import AppKit
import Combine
import SwiftUI
import ConcertinoCore

@MainActor
final class UsageMenu: NSObject, NSMenuDelegate {
    let menu = NSMenu(title: "Concertino")
    private let store: AppStore
    private var codexWindowUpdates = Set<AnyCancellable>()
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
        codexWindowUpdates.removeAll()
        routeTitleUpdates = nil
        menu.removeAllItems()
        for agent in Agent.allCases {
            let readings = store.readings(for: agent, at: now).filter { [300, 10080].contains($0.minutes) }
            let groups: Set<String> = agent == .antigravity ? ["Gemini"] : Set(readings.map(\.displayGroup))
            for group in groups.isEmpty ? [""] : groups.sorted() {
                let heading = Self.sectionTitle(agent.name, detail: group)
                menu.addItem(.sectionHeader(title: heading))
                for minutes in [300, 10080] {
                    let window = lang.quotaWindow(minutes)
                    let row = NSMenuItem(title: window, action: #selector(openAgent(_:)), keyEquivalent: "")
                    row.target = self
                    row.representedObject = agent.rawValue
                    if agent == .codex && minutes == 300 {
                        // @Published delivers the incoming library before AppStore.library is replaced.
                        store.$library.map { [store] snapshot in
                            store.readings(for: .codex, at: Date(), in: snapshot)
                                .contains { $0.minutes == minutes && $0.displayGroup == group }
                        }
                        .removeDuplicates()
                        .sink { [weak row] visible in row?.isHidden = !visible }
                        .store(in: &codexWindowUpdates)
                    }
                    let content = UsageMenuRow(store: store, agent: agent, group: group, minutes: minutes,
                                               updateLabel: { [weak row] in row?.setAccessibilityLabel($0) }) { [weak self, weak menu] in
                        menu?.cancelTracking()
                        self?.open(agent)
                    }
                    row.setAccessibilityLabel(content.reading.description)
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
    @ObservedObject var store: AppStore
    let agent: Agent
    let group: String
    let minutes: Int
    let updateLabel: (String) -> Void
    let action: () -> Void
    @ViewState private var hovered = false

    var reading: (value: String, description: String) {
        let lang = store.language
        let now = Date()
        let reading = store.readings(for: agent, at: now).first { $0.minutes == minutes && $0.displayGroup == group }
        let current = reading.flatMap { $0.hasEnded(at: now) ? nil : $0 }
        let window = lang.quotaWindow(minutes)
        let value = current.map { lang.text("%@ left", lang.percent($0.remainingPercent)) } ?? "–"
        let description = [agent.name, group, window, value].filter { !$0.isEmpty }.joined(separator: ", ")
        return (value, description)
    }

    var body: some View {
        let display = reading
        Button(action: action) {
            HStack(spacing: 12) {
                Text(store.language.quotaWindow(minutes))
                Spacer(minLength: 0)
                Text(display.value).monospacedDigit()
            }
            .menuReadingLine()
            .foregroundStyle(hovered ? Color(nsColor: .selectedMenuItemTextColor) : .primary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(hovered ? Color(nsColor: .selectedContentBackgroundColor) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .onHover { hovered = $0 }
        .accessibilityLabel(display.description)
        .onChange(of: display.description, initial: true) { _, next in updateLabel(next) }
    }
}
