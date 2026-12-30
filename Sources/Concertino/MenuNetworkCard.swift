import AppKit
import Observation
import SwiftUI
import ConcertinoCore

/// A pull-down anchored to the control. AppKit handles keyboard navigation,
/// the checkmark, dismissal and scrolling without resizing the status menu.
private struct NetworkPullDown<Label: View>: View {
    let ink: MenuInk
    var trailing = false
    var labelInset: CGFloat = 0
    let menu: () -> NSMenu
    @ViewBuilder let label: () -> Label
    @ViewState private var anchor = NSView()

    @ViewState private var presenting = false

    var body: some View {
        Button(action: present) {
            label().padding(.horizontal, labelInset)
        }
        .buttonStyle(TextActionStyle(color: ink.primary, labelInset: labelInset, presented: presenting))
        .background { Anchor(view: anchor).allowsHitTesting(false).accessibilityHidden(true) }
        .accessibilityAction(.showMenu, present)
    }

    private func present() {
        guard !presenting, let window = anchor.window else { return }
        let panel = window as? UsageControlsPanel
        presenting = true
        panel?.selecting = true
        defer {
            presenting = false
            panel?.selecting = false
        }
        let options = menu()
        let below = anchor.isFlipped ? anchor.bounds.maxY + 2 : anchor.bounds.minY - 2
        let x = trailing ? anchor.bounds.maxX - options.size.width : anchor.bounds.minX
        options.popUp(positioning: nil, at: NSPoint(x: x, y: below), in: anchor)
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
    case open(NetworkTab), access(NetworkAccess), restore, enableTUN, recoverTUN(TunnelRecovery)
}

/// System proxy and TUN can be active together. Restoration is a separate
/// action, never an invitation to take ownership of another proxy.
struct MenuProxyAccess: Equatable {
    enum System { case off, on, restore }
    enum Control: CaseIterable { case off, system, tun }
    enum Action: Equatable { case enableSystem, restoreSystem, enableTUN, disableTUN, confirmOff }
    let system: System
    let tun: Bool

    @MainActor static func current(_ proxy: NetworkProxy) -> Self {
        let system: System = proxy.systemMatches ? .on : proxy.ownsSystemProxy ? .restore : .off
        return Self(system: system, tun: proxy.tunEnabled)
    }

    var badge: ScoreMark.Badge? {
        if tun { return .tun }
        return system == .on ? .system : nil
    }

    /// A selected profile or a pending restore alone does not carry traffic.
    func activeProfileName(_ name: String?, running: Bool) -> String? {
        running && (system == .on || tun) ? name : nil
    }

    func selected(_ control: Control) -> Bool {
        switch control {
        case .off: system == .off && !tun
        case .system: system == .on
        case .tun: tun
        }
    }

    func action(_ control: Control) -> Action? {
        switch control {
        case .system: return system == .off ? .enableSystem : .restoreSystem
        case .tun: return tun ? .disableTUN : .enableTUN
        case .off:
            if system == .restore { return nil }
            if system == .on { return tun ? .confirmOff : .restoreSystem }
            return tun ? .disableTUN : nil
        }
    }

    typealias Label = (title: String, symbol: String)

    func item(_ control: Control) -> Label {
        switch control {
        case .off: ("Off", "network.slash")
        case .system where system == .restore: ("Restore proxy", "exclamationmark.triangle")
        case .system: ("System proxy", "arrow.triangle.swap")
        case .tun: ("TUN", "point.bottomleft.forward.to.point.topright.scurvepath")
        }
    }

    var summary: Label {
        switch (system, tun) {
        case (.off, false): ("Proxy off", item(.off).symbol)
        case (.off, true): item(.tun)
        case (.on, true): ("Proxy + TUN", "square.2.layers.3d")
        case (.restore, true): ("TUN · Restore", item(.system).symbol)
        case (_, false): item(.system)
        }
    }

    @MainActor func menu(in lang: AppLanguage, choose: @escaping (Action) -> Void) -> NSMenu {
        let menu = NSMenu(title: lang.text("Proxy"))
        menu.autoenablesItems = false
        for control in Control.allCases {
            let label = item(control)
            let action = action(control)
            let option = NetworkOption(lang.text(label.title), selected: selected(control)) {
                if let action { choose(action) }
            }
            option.image = NSImage(systemSymbolName: label.symbol, accessibilityDescription: nil)
            option.isEnabled = action != nil || selected(control)
            menu.addItem(option)
        }
        return menu
    }
}

/// The dashboard and status menu share the same choices, including
/// simultaneous system proxy + TUN and the pending restore state.
struct ProxyAccessControl: View {
    let proxy: NetworkProxy
    let lang: AppLanguage
    var ink = MenuInk()
    var command: ((NetworkCommand) -> Void)?
    var networkEnabled: () -> Bool = { true }
    let confirm: (NetworkAccess) -> Void

    var body: some View {
        let status = MenuProxyAccess.current(proxy)
        let profileID = proxy.library.currentID
        let label = status.summary
        NetworkPullDown(ink: ink, trailing: true, labelInset: 8, menu: {
            status.menu(in: lang) { action in
                guard networkEnabled(), !proxy.locked, status == .current(proxy), profileID == proxy.library.currentID else { return }
                choose(action)
            }
        }) {
            HStack(spacing: 5) {
                Image(systemName: label.symbol)
                    .font(.system(size: 11, weight: .medium)).frame(width: 13)
                    .foregroundStyle(status.system == .restore ? Color.orange : ink.secondary)
                    .accessibilityHidden(true)
                Text(lang.text(label.title))
                    .lineLimit(1).minimumScaleFactor(0.92)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .medium)).foregroundStyle(ink.secondary)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 22)
        }
        .disabled(proxy.locked)
        .accessibilityLabel(lang.text("Proxy"))
        .accessibilityValue(lang.text(label.title))
        .help(lang.text("Choose system proxy, TUN or both."))
    }

    private func choose(_ action: MenuProxyAccess.Action) {
        // The status panel must close before showing macOS permission dialogs.
        switch action {
        case .enableSystem:
            if !proxy.quickSystemSwitch { confirm(.system) }
            else if let command { command(.access(.system)) }
            else { proxy.system(true) }
        case .restoreSystem:
            if let command { command(.restore) }
            else { proxy.system(false) }
        case .enableTUN:
            if TunnelService.state() == .absent { confirm(.tun) }
            else if let command { command(.enableTUN) }
            else { TunnelRecovery.enable(proxy, in: lang) }
        case .disableTUN: proxy.tunnel(false)
        case .confirmOff: confirm(.off)
        }
    }
}

struct ProxyModeControl: View {
    let proxy: NetworkProxy
    let profile: ProxyProfile
    let lang: AppLanguage
    var onLastLabelInset: ((CGFloat) -> Void)?

    var body: some View {
        SettingsModePicker(selection: Binding(get: { profile.mode }, set: {
            if $0 != profile.mode { proxy.change(mode: $0, profileID: profile.id) }
        }), modes: ProxyMode.allCases, label: lang.text("Routing mode"),
           symbol: SettingsPickerIcon.routing,
           presentation: .plain, locked: proxy.locked, onLastLabelInset: onLastLabelInset) { lang.text($0.title) }
            .help(lang.text("Choose how Mihomo routes the traffic it receives."))
    }
}

/// Keep the one-second redraw local to the two values. The selected node,
/// profile and controls don't need to be rebuilt for every sample.
private struct MenuTrafficRow: View {
    let controller: MihomoController?
    let monitor: ProxyTrafficMonitor
    @ViewState private var rate: VPSByteRate?

    var body: some View {
        let shared = controller.map { monitor.suppliesMenu(for: $0) } ?? false
        let value = shared ? monitor.history.live : (controller == nil ? nil : rate)
        HStack(spacing: 6) {
            TransferSpeed(direction: .download, value: value?.download)
                .frame(maxWidth: .infinity, alignment: .leading)
            TransferSpeed(direction: .upload, value: value?.upload)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: shared ? nil : controller) {
            rate = nil
            guard !shared, let controller else { return }
            while !Task.isCancelled && controller.isCurrent {
                await controller.observeTraffic { reading in
                    await MainActor.run {
                        if !Task.isCancelled && rate != reading { rate = reading }
                    }
                }
                guard !Task.isCancelled else { return }
                rate = nil
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
            }
        }
    }
}

struct MenuNetworkCard: View {
    private static let rowFont = Font.system(size: 12, weight: .regular)
    private static let latencyPadding: CGFloat = 8
    @Environment(\.colorScheme) private var scheme
    @Environment(\.pageIvory) private var pageIvory
    let proxy: NetworkProxy
    let lang: AppLanguage
    var presentation: MenuPresentation? = nil
    // AppKit can deliver a selection after the parent panel was dismissed.
    var networkEnabled: () -> Bool = { true }
    var resize: ((CGFloat) -> Void)? = nil
    let command: (NetworkCommand) -> Void

    enum Screen: Equatable {
        case controls, confirm(NetworkAccess)
    }

    @ViewState var screen: Screen = .controls
    @ViewState private var groupName = ""
    @ViewState private var modeLabelInset = Self.latencyPadding

    private var group: ProxyGroup? {
        proxy.selector(named: groupName)
    }

    private var labelWidth: CGFloat { lang == .japanese ? 78 : 54 }
    private var ivory: Bool { presentation?.ivory ?? pageIvory }
    private var ink: MenuInk { MenuInk(ivory: ivory, scheme: scheme) }

    var height: CGFloat {
        var rows: CGFloat = proxy.current == nil ? 1 : 3
        if proxy.current?.subscription != nil { rows += 1 }
        if proxy.current != nil && proxy.api != nil { rows += 1 }
        return 2 * MenuQuotaGroup.padding + MenuQuotaGroup.headerHeight + MenuQuotaGroup.spacing +
            rows * MenuQuotaGroup.rowHeight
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
                        Text(lang.text(proxy.failure?.message ?? "Add profile")).foregroundStyle(ink.secondary)
                        chevron
                    }.frame(height: MenuQuotaGroup.rowHeight)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .font(Self.rowFont).lineLimit(1)
        .foregroundStyle(ink.primary)
        .buttonStyle(TextActionStyle(color: ink.primary))
        .environment(\.pageIvory, ivory)
        .environment(\.appLanguage, lang)
        .padding(.horizontal, MenuQuotaGroup.inset)
        .padding(.vertical, MenuQuotaGroup.padding)
        .frame(height: height, alignment: .top)
        .onChange(of: height) { _, value in resize?(value) }
        .onChange(of: access) { _, _ in show(.controls) }
        .onChange(of: proxy.current?.mode) { _, _ in groupName = ""; show(.controls) }
        .onChange(of: proxy.library.currentID) { _, _ in groupName = ""; show(.controls) }
    }

    private func show(_ next: Screen) { screen = next }

    private var chevron: some View {
        Image(systemName: "chevron.right").font(.system(size: 10, weight: .medium)).foregroundStyle(ink.secondary)
    }

    private var title: some View {
        Button { command(.open(.proxy)) } label: {
            HStack(spacing: 7) {
                Image(systemName: NetworkTab.symbol).font(.system(size: 15)).frame(width: 16)
                Text(lang.text("Network")).font(.system(size: 13.5))
            }.frame(height: MenuQuotaGroup.headerHeight)
        }.fixedSize()
    }

    @ViewBuilder private func controls(_ profile: ProxyProfile) -> some View {
        HStack(spacing: 0) {
            title
            Spacer(minLength: 6)
            ProxyAccessControl(proxy: proxy, lang: lang, ink: ink, command: command, networkEnabled: networkEnabled) {
                show(.confirm($0))
            }
        }.frame(height: MenuQuotaGroup.headerHeight)

        VStack(spacing: 0) {
            profileField(profile)
            HStack(spacing: 0) {
                label("Mode")
                ProxyModeControl(proxy: proxy, profile: profile, lang: lang, onLastLabelInset: { modeLabelInset = $0 })
                    .controlSize(.mini)
            }.frame(height: MenuQuotaGroup.rowHeight)

            HStack(spacing: 0) {
                label("Node")
                if let group {
                    nodeField(group)
                } else {
                    Text(lang.text(profile.mode == .direct ? "Direct" : "Automatic"))
                        .foregroundStyle(ink.secondary).frame(maxWidth: .infinity, alignment: .leading)
                }
            }.frame(height: MenuQuotaGroup.rowHeight)
            if profile.subscription != nil {
                let phase = proxy.usagePhase(for: profile.id)
                HStack(spacing: 0) {
                    label("Usage")
                    if let quota = profile.quota, quota.reported {
                        SubscriptionUsage(quota: quota, previous: profile.quotaUpdated, compact: true,
                                          valueFont: Self.rowFont)
                    } else {
                        Text(lang.text("No usage data")).foregroundStyle(ink.secondary)
                    }
                    Spacer(minLength: 0)
                    if phase == .loading {
                        ProgressView().controlSize(.mini)
                            .accessibilityLabel(lang.text(phase.label))
                    } else if phase == .failed || phase == .unavailable {
                        Image(systemName: "info.circle").foregroundStyle(ink.secondary)
                            .accessibilityLabel(lang.text(phase.label)).help(lang.text(phase.label))
                    }
                }
                .frame(height: MenuQuotaGroup.rowHeight)
            }
            if let api = proxy.api {
                HStack(spacing: 0) {
                    label("Speed")
                    MenuTrafficRow(controller: presentation?.isOpen == true ? api : nil, monitor: proxy.trafficMonitor)
                        .id(profile.id)
                }
                .frame(height: MenuQuotaGroup.rowHeight)
            }
        }
    }

    private func selectionLabel(_ name: String) -> some View {
        HStack(spacing: 4) {
            Text(verbatim: name).lineLimit(1).truncationMode(.middle)
            Image(systemName: "chevron.down")
                .font(.system(size: 8.5, weight: .semibold)).foregroundStyle(ink.secondary)
                .fixedSize()
        }
        .frame(minHeight: MenuQuotaGroup.rowHeight)
    }

    private func profileField(_ profile: ProxyProfile) -> some View {
        HStack(spacing: 0) {
            label("Profile")
            if proxy.library.profiles.count > 1 {
                NetworkPullDown(ink: ink, menu: { profileMenu(profile) }) { selectionLabel(profile.name) }
                    .disabled(proxy.locked)
                    .accessibilityLabel(lang.text("Profiles")).accessibilityValue(profile.name)
                    .help(lang.text("Profiles") + " · " + profile.name)
            } else {
                Text(verbatim: profile.name).truncationMode(.middle).help(profile.name)
            }
            Spacer(minLength: 5)
            if let recovery = TunnelRecovery(proxy.failure) {
                Button(lang.text(recovery == .repair ? "Repair TUN" : "Settings")) { command(.recoverTUN(recovery)) }
                    .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 8, minimumHeight: 22))
                    .fixedSize().disabled(proxy.locked)
                    .help(lang.text(proxy.failure?.message ?? "TUN service"))
            } else if let failure = proxy.failure {
                icon("exclamationmark.triangle.fill", failure.message) { command(.open(.proxy)) }
                    .foregroundStyle(.orange)
            }
            if proxy.busy {
                ProgressView().controlSize(.small).frame(width: 24, height: MenuQuotaGroup.headerHeight)
            }
        }
        .frame(height: MenuQuotaGroup.rowHeight)
    }

    private var access: MenuProxyAccess {
        .current(proxy)
    }

    private func label(_ key: String) -> some View {
        Text(lang.text(key)).foregroundStyle(ink.secondary)
            .frame(width: labelWidth, alignment: .leading)
    }

    private func icon(_ symbol: String, _ key: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(width: 24, height: 24) }
            .buttonStyle(TextActionStyle(color: ink.primary, labelInset: 6))
            .accessibilityLabel(lang.text(key)).help(lang.text(key))
    }

    private func latencyButton<Label: View>(hasResult: Bool = false, action: @escaping () -> Void,
                                            @ViewBuilder label: () -> Label) -> some View {
        Button(action: action) {
            label()
                .padding(.horizontal, Self.latencyPadding)
                .frame(minWidth: 42, minHeight: MenuQuotaGroup.rowHeight, alignment: hasResult ? .trailing : .center)
        }
        .buttonStyle(TextActionStyle(color: ink.primary, labelInset: 6))
        .fixedSize()
        // Align the text, not the padded hit target, with the localized Direct label.
        .padding(.trailing, hasResult ? modeLabelInset - Self.latencyPadding : 0)
    }

    private func nodeField(_ group: ProxyGroup) -> some View {
        let choice = proxy.choice(group)
        let name = choice.isEmpty ? "—" : lang.proxyLabel(choice)
        return HStack(spacing: 0) {
            NetworkPullDown(ink: ink, menu: { nodeMenu(group) }) { selectionLabel(name) }
                .disabled(proxy.locked)
                .help(group.name + " · " + name)
                .accessibilityLabel(lang.text("Node"))
                .accessibilityValue(name)
            Spacer(minLength: 8)

            if proxy.testing, proxy.testCount > 1 {
                latencyButton(action: { proxy.cancelTests() }) {
                    HStack(spacing: 3) {
                        Text(verbatim: "\(proxy.testCount - proxy.pendingTests.count)/\(proxy.testCount)").monospacedDigit()
                        Image(systemName: "xmark.circle")
                    }
                    .foregroundStyle(ink.secondary)
                }
                .help(lang.text("Cancel")).accessibilityHint(lang.text("Cancel"))
            } else if let node = proxy.measuredNode(for: choice) {
                let pending = proxy.pendingTests.contains(node)
                let result = proxy.delays[node]
                latencyButton(hasResult: result != nil, action: { proxy.testNodes(only: node) }) {
                    HStack(spacing: 4) {
                        if pending { ProgressView().controlSize(.mini) }
                        if let result {
                            NodeLatency(result: result, lang: lang, compactFont: Self.rowFont)
                        } else if !pending {
                            Image(systemName: "waveform.path.ecg").foregroundStyle(ink.secondary)
                        }
                    }
                }
                .disabled(!proxy.canTestNodes)
                .help(lang.text(pending ? "Testing…" : "Test latency"))
                .accessibilityLabel(lang.text(pending ? "Testing…" : "Test latency"))
                .accessibilityValue(result?.label(lang) ?? "")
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
                guard networkEnabled(), !proxy.locked, proxy.current?.id == current.id, id != current.id else { return }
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
                    guard networkEnabled(), proxy.current?.id == profileID, proxy.selectors.contains(selector) else { return }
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
            let option = NetworkOption(label, selected: selected == name) {
                guard networkEnabled(), !proxy.locked, proxy.current?.id == profileID, proxy.choice(group) != name else { return }
                proxy.choose(name, in: group)
            }
            option.toolTip = label
            option.representedObject = name
            menu.addItem(option)
        }
        menu.addItem(.separator())
        let test = NetworkOption(lang.text("Test all")) {
            guard networkEnabled(), proxy.current?.id == profileID else { return }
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
        let refresh: @MainActor @Sendable () -> Void = { [weak menu, weak proxy] in
            guard let menu, let proxy else { return }
            refreshMeasurements(in: menu, proxy: proxy, lang: lang)
        }
        withObservationTracking {
            let testing = proxy.testing
            test.title = testing ? lang.text("Cancel") : lang.text("Test all")
            test.badge = testing ? NSMenuItemBadge(string: "\(proxy.testCount - proxy.pendingTests.count)/\(proxy.testCount)") : nil
            test.image = NSImage(systemSymbolName: testing ? "xmark.circle" : "gauge.with.dots.needle.67percent",
                                 accessibilityDescription: nil)
            test.isEnabled = testing || proxy.canTestNodes
            for option in menu.items {
                guard let name = option.representedObject as? String, let node = proxy.measuredNode(for: name) else { continue }
                let text = proxy.delays[node]?.label(lang) ?? (proxy.pendingTests.contains(node) ? "…" : "—")
                guard option.badge?.stringValue != text else { continue }
                option.badge = NSMenuItemBadge(string: text)
                option.setAccessibilityLabel(lang.proxyLabel(name) + " " + text)
            }
        } onChange: {
            // Observation fires before the write. Read the committed value on
            // the next turn, even inside NSMenu's nested tracking loop.
            RunLoop.main.perform(inModes: [.eventTracking, .default]) {
                MainActor.assumeIsolated { refresh() }
            }
        }
    }

    @ViewBuilder private func confirmation(_ operation: NetworkAccess) -> some View {
        Text(lang.text(operation.title)).font(.system(size: 13)).lineLimit(2)
        Text(lang.text(operation.detail)).font(.system(size: 11.5)).lineLimit(5).foregroundStyle(ink.secondary)
            .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
        HStack {
            Spacer()
            Button(lang.text("Cancel")) { show(.controls) }.buttonStyle(.bordered)
            Button(lang.text(operation.buttonTitle)) {
                command(.access(operation))
            }.buttonStyle(.borderedProminent)
                .tint(ivory ? PagePalette.color(.accent, dark: scheme == .dark) : nil)
                .disabled(proxy.locked)
        }.controlSize(.small)
    }
}
