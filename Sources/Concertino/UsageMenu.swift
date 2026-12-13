import AppKit
import Combine
import SwiftUI
import ConcertinoCore

@MainActor
final class UsageMenu: NSObject, NSMenuDelegate {
    let menu = NSMenu(title: "Concertino")
    private let store: AppStore
    private var codexWindowUpdates = Set<AnyCancellable>()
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
        let now = Date()
        codexWindowUpdates.removeAll()
        menu.removeAllItems()
        for agent in store.detectedAgents {
            let readings = store.readings(for: agent, at: now).filter { [300, 10080].contains($0.minutes) }
            let groups: Set<String> = agent == .antigravity ? ["Gemini"] : Set(readings.map(\.displayGroup))
            for group in groups.isEmpty ? [""] : groups.sorted() {
                let heading = group.isEmpty ? agent.name : "\(agent.name) · \(group)"
                menu.addItem(.sectionHeader(title: heading))
                for minutes in [300, 10080] {
                    let window = lang.quotaWindow(minutes)
                    let row = NSMenuItem(title: window, action: #selector(openAgent(_:)), keyEquivalent: "")
                    row.target = self
                    row.representedObject = agent.rawValue
                    if agent == .codex && minutes == 300 {
                        // @Published delivers the incoming library before AppStore.library is replaced.
                        store.$library.combineLatest(store.$codexReport).map { [store] snapshot in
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
        menu.addItem(withTitle: lang.text("Open Concertino"), action: #selector(openWindow), keyEquivalent: "1").target = self
        let refresh = menu.addItem(withTitle: lang.text("Refresh"), action: #selector(self.refresh), keyEquivalent: "r")
        refresh.target = self
        refresh.isEnabled = !store.detectedAgents.isEmpty
        menu.addItem(.separator())
        menu.addItem(withTitle: lang.text("Quit Concertino"), action: #selector(quit), keyEquivalent: "q").target = self
    }

    private func addReading(_ content: some View, to item: NSMenuItem, in menu: NSMenu) {
        let view = NSHostingView(rootView: content.padding(.horizontal, 4))
        // Allow a clock and a three-digit percentage to appear while the menu is open.
        let width = max(184, ceil(view.fittingSize.width))
        view.sizingOptions = []
        view.frame = NSRect(x: 0, y: 0, width: width, height: 24)
        view.autoresizingMask = [.width]
        item.view = view
        menu.addItem(item)
    }

    func menuWillOpen(_ menu: NSMenu) {
        if store.detectedAgents.contains(.antigravity) { store.refreshGeminiQuotaIfStale(maxAge: 60) }
    }

    func menuDidClose(_ menu: NSMenu) {
        codexWindowUpdates.removeAll()
        for item in menu.items where item.view != nil { item.view = nil }
    }

    @objc private func openAgent(_ item: NSMenuItem) { open((item.representedObject as? String).flatMap(Agent.init(rawValue:))) }
    @objc private func openWindow() { open(nil) }
    @objc private func refresh() { store.refreshMenuQuotas() }
    @objc private func quit() { NSApp.terminate(nil) }
}

private extension View {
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

    var reading: (value: String, description: String, lastKnown: Bool) {
        let lang = store.language
        let now = Date()
        let reading = store.readings(for: agent, at: now).first { $0.minutes == minutes && $0.displayGroup == group }
        let current = reading.flatMap { $0.hasEnded(at: now) ? nil : $0 }
        let window = lang.quotaWindow(minutes)
        let value = current.map { lang.text("%@ left", lang.percent($0.remainingPercent)) } ?? "–"
        let lastKnown = current?.isLastKnown(at: now, cached: store.usesCachedQuota(for: agent)) == true
        var details = [agent.name, group, window, value]
        if lastKnown, let current {
            details.append(lang.text("Last recorded %@", lang.timestamp(current.observed)))
        }
        return (value, details.filter { !$0.isEmpty }.joined(separator: ", "), lastKnown)
    }

    var body: some View {
        let display = reading
        Button(action: action) {
            HStack(spacing: 0) {
                Text(store.language.quotaWindow(minutes))
                Spacer(minLength: 8)
                HStack(spacing: 4) {
                    if display.lastKnown { Image(systemName: "clock").font(.caption) }
                    Text(display.value).monospacedDigit()
                }
                .foregroundStyle(hovered ? Color(nsColor: .selectedMenuItemTextColor) :
                                    (display.lastKnown ? Color.secondary : .primary))
            }
            .menuReadingLine()
            .foregroundStyle(hovered ? Color(nsColor: .selectedMenuItemTextColor) : .primary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(hovered ? Color(nsColor: .selectedContentBackgroundColor) : .clear, in: Capsule())
        .onHover { hovered = $0 }
        .help(display.description)
        .accessibilityLabel(display.description)
        .onChange(of: display.description, initial: true) { _, next in updateLabel(next) }
    }
}
