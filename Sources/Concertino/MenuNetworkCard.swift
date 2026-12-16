import AppKit
import Observation
import SwiftUI
import ConcertinoCore

/// Presentation only. Control requests and saved selections use the original
/// string, including any separators supplied by the profile.
struct MenuNodeTitle: View {
    let name: String
    let transport: String?

    init(_ value: String) {
        let parts = value.split(omittingEmptySubsequences: false) { $0 == "|" || $0 == "｜" }
        let suffix = parts.last?.trimmingCharacters(in: .whitespaces) ?? ""
        let prefix = parts.first?.trimmingCharacters(in: .whitespaces) ?? ""
        if parts.count == 2, !prefix.isEmpty,
           ["anytls", "vless", "vmess", "trojan", "hysteria2", "hy2", "tuic", "ss", "shadowsocks", "wireguard", "snell"]
            .contains(suffix.lowercased()) {
            name = prefix
            transport = suffix
        } else {
            name = value
            transport = nil
        }
    }

    var label: String { name + (transport.map { "  " + $0 } ?? "") }

    var body: some View {
        // A single text run truncates in the middle, keeping the trailing
        // protocol visible even next to a wide timeout or error label.
        var title = AttributedString(name)
        if let transport {
            var detail = AttributedString("  " + transport)
            detail.font = .system(size: 11)
            detail.foregroundColor = .secondary
            title.append(detail)
        }
        return Text(title).lineLimit(1).truncationMode(.middle)
    }
}

/// A pull-down anchored to the control. AppKit handles keyboard navigation,
/// the checkmark, dismissal and scrolling without resizing the status menu.
private struct NetworkPullDown<Label: View>: View {
    let menu: () -> NSMenu
    @ViewBuilder let label: () -> Label
    @ViewState private var anchor = NSView()

    var body: some View {
        Button(action: present, label: label)
            .background { Anchor(view: anchor).allowsHitTesting(false).accessibilityHidden(true) }
            .accessibilityAction(.showMenu, present)
    }

    private func present() {
        guard anchor.window != nil else { return }
        let below = anchor.isFlipped ? anchor.bounds.maxY + 2 : anchor.bounds.minY - 2
        menu().popUp(positioning: nil, at: NSPoint(x: anchor.bounds.minX, y: below), in: anchor)
    }

    private struct Anchor: NSViewRepresentable {
        let view: NSView
        func makeNSView(context: Context) -> NSView { view }
        func updateNSView(_ view: NSView, context: Context) {}
    }
}

private final class NetworkOption: NSMenuItem {
    private let choose: () -> Void

    init(_ label: String, selected: Bool = false, choose: @escaping () -> Void) {
        self.choose = choose
        super.init(title: label, action: #selector(activate), keyEquivalent: "")
        target = self
        state = selected ? .on : .off
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    @objc private func activate() { choose() }
}

/// Only navigation and changes that can trigger a macOS permission dialog
/// are deferred until AppKit has left the menu tracking loop.
enum NetworkCommand: Equatable {
    case open(NetworkTab), access(NetworkAccess), restore
}

struct MenuNetworkCard: View {
    let proxy: NetworkProxy
    let lang: AppLanguage
    var resize: ((CGFloat) -> Void)? = nil
    let command: (NetworkCommand) -> Void

    enum Screen: Equatable {
        case controls, confirm(NetworkAccess)
    }

    @ViewState var screen: Screen = .controls
    @ViewState private var groupName = ""

    private var group: ProxyGroup? {
        proxy.selector(named: groupName)
    }

    var height: CGFloat {
        2 * MenuQuotaGroup.padding + MenuQuotaGroup.headerHeight + MenuQuotaGroup.spacing +
            (proxy.current == nil ? 1 : 4) * MenuQuotaGroup.rowHeight
    }

    var body: some View {
        VStack(alignment: .leading, spacing: MenuQuotaGroup.spacing) {
            if let profile = proxy.current {
                switch screen {
                case .controls: controls(profile)
                case .confirm(let operation): confirmation(operation)
                }
            } else {
                title
                Button {
                    command(.open(proxy.failure == nil ? .profiles : .proxy))
                } label: {
                    HStack {
                        Text(lang.text(proxy.failure?.message ?? "Add profile")).foregroundStyle(.secondary)
                        Spacer()
                        chevron
                    }.frame(height: MenuQuotaGroup.rowHeight)
                }
            }
        }
        .font(.system(size: 12.5)).lineLimit(1)
        .buttonStyle(TextActionStyle())
        .padding(.horizontal, MenuQuotaGroup.inset)
        .padding(.vertical, MenuQuotaGroup.padding)
        .frame(height: height, alignment: .top)
        .onChange(of: height) { _, value in resize?(value) }
        .onChange(of: proxy.current?.mode) { _, _ in groupName = ""; show(.controls) }
        .onChange(of: proxy.library.currentID) { _, _ in groupName = ""; show(.controls) }
    }

    private func show(_ next: Screen) { screen = next }

    private var chevron: some View {
        Image(systemName: "chevron.right").font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
    }

    private var title: some View {
        Button { command(.open(.proxy)) } label: {
            HStack(spacing: 7) {
                Image(systemName: NetworkTab.symbol).font(.system(size: 15)).frame(width: 16)
                Text(lang.text("Network")).font(.system(size: 13.5, weight: .medium))
            }.frame(height: MenuQuotaGroup.headerHeight)
        }.fixedSize()
    }

    @ViewBuilder private func controls(_ profile: ProxyProfile) -> some View {
        HStack(spacing: 3) {
            title
            NetworkPullDown(menu: { profileMenu(profile) }) {
                HStack(spacing: 4) {
                    Text(verbatim: profile.name).truncationMode(.middle)
                    if proxy.library.profiles.count > 1 {
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .medium))
                    }
                }
                .font(.system(size: 11.5))
                .padding(.horizontal, 4).frame(height: MenuQuotaGroup.headerHeight)
            }
            .buttonStyle(TextActionStyle(color: .secondary))
            .disabled(proxy.locked || proxy.library.profiles.count < 2).help(lang.text("Profiles") + " · " + profile.name)
            .accessibilityLabel(lang.text("Profiles")).accessibilityValue(profile.name)
            Spacer(minLength: 0)
            if let failure = proxy.failure {
                icon("exclamationmark.triangle.fill", failure.message) { command(.open(.proxy)) }
                    .foregroundStyle(.orange)
            }
            if proxy.busy {
                ProgressView().controlSize(.small).frame(width: 24, height: MenuQuotaGroup.headerHeight)
            }
        }.frame(height: MenuQuotaGroup.headerHeight)

        VStack(spacing: 0) {
            HStack(spacing: 0) {
                label("Mode")
                modes(profile)
            }.frame(height: MenuQuotaGroup.rowHeight).disabled(proxy.locked)

            HStack(spacing: 0) {
                label("Node")
                if let group {
                    nodeField(group)
                } else {
                    Text(lang.text(profile.mode == .direct ? "Direct" : "Automatic"))
                        .foregroundStyle(.secondary).frame(maxWidth: .infinity)
                }
            }.frame(height: MenuQuotaGroup.rowHeight)

            HStack(spacing: 0) {
                Text(lang.text("System proxy"))
                Spacer(minLength: 4)
                if proxy.ownsSystemProxy && !proxy.systemMatches {
                    Button(lang.text("Restore proxy")) { command(.restore) }
                        .foregroundStyle(.orange).help(lang.text("Restore previous proxy settings"))
                } else {
                    access("System proxy", active: proxy.systemMatches) { on in
                        if on { show(.confirm(.system)) } else { command(.restore) }
                    }
                }
            }.frame(height: MenuQuotaGroup.rowHeight).disabled(proxy.locked)
            HStack(spacing: 0) {
                Text(lang.text("TUN"))
                Spacer(minLength: 4)
                access("TUN", active: proxy.tunEnabled) { on in
                    if on { show(.confirm(.tun)) } else { proxy.tunnel(false) }
                }
            }.frame(height: MenuQuotaGroup.rowHeight).disabled(proxy.locked)
        }
    }

    private func label(_ key: String) -> some View {
        Text(lang.text(key)).frame(width: MenuQuotaGroup.labelWidth, alignment: .leading)
    }

    private func modes(_ profile: ProxyProfile) -> some View {
        SettingsModePicker(selection: Binding(get: { profile.mode }, set: {
            if $0 != profile.mode { proxy.change(mode: $0, profileID: profile.id) }
        }), modes: ProxyMode.allCases, label: lang.text("Routing mode"), symbol: nil) { lang.text($0.title) }
            .controlSize(.mini)
            .help(lang.text("Choose how Mihomo routes the traffic it receives."))
    }

    private func access(_ key: String, active: Bool, action: @escaping (Bool) -> Void) -> some View {
        Toggle(lang.text(key), isOn: Binding(get: { active }, set: action))
            .labelsHidden().toggleStyle(NetworkSwitchStyle()).controlSize(.mini)
            .accessibilityLabel(lang.text(key))
            .help(lang.text(key == "TUN" ? "Route traffic through a virtual interface, including apps that ignore the system proxy." :
                             "Use Mihomo for apps that follow the macOS proxy settings."))
    }

    private func icon(_ symbol: String, _ key: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(width: 24, height: 24) }
            .accessibilityLabel(lang.text(key)).help(lang.text(key))
    }

    @ViewBuilder private func delay(_ name: String) -> some View {
        if let node = proxy.measuredNode(for: name) {
            if let result = proxy.delays[node] {
                NodeLatency(result: result, lang: lang, compact: true)
            } else if proxy.pendingTests.contains(node) {
                Text("…").foregroundStyle(.secondary).accessibilityLabel(lang.text("Testing…"))
            }
        }
    }

    private func nodeField(_ group: ProxyGroup) -> some View {
        let choice = proxy.choice(group)
        let name = lang.proxyLabel(choice)
        return HStack(spacing: 6) {
            NetworkPullDown(menu: { nodeMenu(group) }) {
                HStack(spacing: 4) {
                    MenuNodeTitle(name)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold)).foregroundStyle(.secondary)
                        .fixedSize()
                }
                .padding(.leading, 6)
                .frame(maxWidth: .infinity, minHeight: MenuQuotaGroup.rowHeight, alignment: .leading)
                .contentShape(Rectangle())
            }
            .disabled(proxy.locked)
            .help(group.name + " · " + name)
            .accessibilityLabel(lang.text("Node"))
            .accessibilityValue(name)

            if proxy.testing, proxy.testCount > 1 {
                Button { proxy.cancelTests() } label: {
                    HStack(spacing: 3) {
                        Text(verbatim: "\(proxy.testCount - proxy.pendingTests.count)/\(proxy.testCount)").monospacedDigit()
                        Image(systemName: "xmark.circle")
                    }
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .frame(minHeight: MenuQuotaGroup.rowHeight).contentShape(Rectangle())
                }
                .fixedSize()
                .help(lang.text("Cancel")).accessibilityHint(lang.text("Cancel"))
            } else if let node = proxy.measuredNode(for: choice), proxy.delays[node] != nil {
                Button { proxy.testNodes(only: node) } label: {
                    delay(choice)
                        .frame(minWidth: 34, minHeight: MenuQuotaGroup.rowHeight, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .fixedSize()
                .disabled(proxy.locked || proxy.testing || (proxy.ownsSystemProxy && !proxy.running))
                .help(lang.text("Test latency"))
                .accessibilityHint(lang.text("Test latency"))
            } else {
                delay(choice).fixedSize()
            }
        }
        .onChange(of: choice, initial: true) { _, route in proxy.measureIfNeeded(route) }
    }

    func profileMenu(_ current: ProxyProfile) -> NSMenu {
        let menu = NSMenu(title: lang.text("Profiles"))
        menu.autoenablesItems = false
        for profile in proxy.library.profiles {
            let id = profile.id
            menu.addItem(NetworkOption(profile.name, selected: id == current.id) {
                guard !proxy.locked, proxy.current?.id == current.id, id != current.id else { return }
                proxy.use(id)
            })
        }
        return menu
    }

    func nodeMenu(_ group: ProxyGroup) -> NSMenu {
        let menu = NSMenu(title: lang.text("Node"))
        menu.autoenablesItems = false
        menu.minimumWidth = 172
        let profileID = proxy.current?.id
        let selectors = proxy.selectors
        if selectors.count > 1 {
            let groups = NSMenu(title: lang.text("Policy group"))
            groups.autoenablesItems = false
            for selector in selectors {
                groups.addItem(NetworkOption(selector.name, selected: selector == group) {
                    guard proxy.current?.id == profileID, proxy.selectors.contains(selector) else { return }
                    groupName = selector.name
                })
            }
            let header = NSMenuItem(title: group.name, action: nil, keyEquivalent: "")
            header.submenu = groups
            header.toolTip = groups.title
            menu.addItem(header)
            menu.addItem(.separator())
        }

        let selected = proxy.choice(group)
        for name in group.proxies {
            let label = lang.proxyLabel(name)
            let option = NetworkOption(MenuNodeTitle(label).label, selected: selected == name) {
                guard !proxy.locked, proxy.current?.id == profileID, proxy.choice(group) != name else { return }
                proxy.choose(name, in: group)
            }
            option.toolTip = label
            option.representedObject = name
            menu.addItem(option)
        }
        menu.addItem(.separator())
        let test = NetworkOption(lang.text("Test all")) {
            guard proxy.current?.id == profileID else { return }
            if proxy.testing { proxy.cancelTests() }
            else { proxy.testNodes() }
        }
        menu.addItem(test)
        Self.refreshMeasurements(in: menu, proxy: proxy, lang: lang)
        return menu
    }

    // AppKit menu items do not observe SwiftUI state. While a test is in
    // progress, update only the badges and the last command, preserving focus.
    private static func refreshMeasurements(in menu: NSMenu, proxy: NetworkProxy, lang: AppLanguage) {
        guard let test = menu.items.last else { return }
        withObservationTracking {
            let testing = proxy.testing
            test.title = testing ? lang.text("Cancel") : lang.text("Test all")
            test.badge = testing ? NSMenuItemBadge(string: "\(proxy.testCount - proxy.pendingTests.count)/\(proxy.testCount)") : nil
            test.image = NSImage(systemSymbolName: testing ? "xmark.circle" : "gauge.with.dots.needle.67percent",
                                 accessibilityDescription: nil)
            test.isEnabled = testing || (!proxy.locked && (!proxy.ownsSystemProxy || proxy.running))
            for option in menu.items {
                guard let name = option.representedObject as? String, let node = proxy.measuredNode(for: name) else { continue }
                let text = proxy.delays[node]?.label(lang) ?? (proxy.pendingTests.contains(node) ? "…" : "—")
                guard option.badge?.stringValue != text else { continue }
                option.badge = NSMenuItemBadge(string: text)
                option.setAccessibilityLabel(lang.proxyLabel(name) + " " + text)
            }
        } onChange: { [weak menu, weak proxy] in
            Task { @MainActor in
                guard let menu, let proxy else { return }
                refreshMeasurements(in: menu, proxy: proxy, lang: lang)
            }
        }
    }

    @ViewBuilder private func confirmation(_ operation: NetworkAccess) -> some View {
        Text(lang.text(operation.title)).font(.system(size: 13, weight: .medium)).lineLimit(2)
        Text(lang.text(operation.detail)).font(.system(size: 11.5)).lineLimit(5).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
        HStack {
            Spacer()
            Button(lang.text("Cancel")) { show(.controls) }.buttonStyle(.bordered)
            Button(lang.text("Enable")) {
                command(.access(operation))
            }.buttonStyle(.borderedProminent).disabled(proxy.locked)
        }.controlSize(.small)
    }
}
