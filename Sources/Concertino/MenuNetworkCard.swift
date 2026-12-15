import SwiftUI
import ConcertinoCore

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
    @Environment(\.colorScheme) private var scheme

    enum Screen: Equatable {
        case controls, profiles, groups, nodes, confirm(NetworkAccess)
    }

    @ViewState var screen: Screen = .controls
    @ViewState private var groupName = ""

    private var group: ProxyGroup? {
        proxy.selector(named: groupName)
    }

    private var pickerOpen: Bool { screen == .nodes || screen == .groups }

    private var pickerRows: Int {
        guard pickerOpen, let group else { return 0 }
        let count = screen == .groups ? proxy.selectors.count : group.proxies.count
        return min(5, count)
    }

    private var pickerHeight: CGFloat {
        pickerRows == 0 ? 0 : CGFloat(pickerRows) * 24 + 46
    }

    var height: CGFloat {
        2 * MenuQuotaGroup.padding + MenuQuotaGroup.headerHeight + MenuQuotaGroup.spacing +
            (proxy.current == nil ? 1 : 4) * MenuQuotaGroup.rowHeight + pickerHeight
    }

    var body: some View {
        VStack(alignment: .leading, spacing: MenuQuotaGroup.spacing) {
            if let profile = proxy.current {
                switch screen {
                case .controls, .nodes, .groups: controls(profile)
                case .profiles: profiles(profile)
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
        .buttonStyle(DetailRowStyle())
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
        HStack(spacing: 7) {
            title
            Button { show(.profiles) } label: {
                HStack(spacing: 4) {
                    Text(verbatim: profile.name).truncationMode(.middle)
                    if proxy.library.profiles.count > 1 {
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .medium))
                    }
                }.font(.system(size: 11.5)).foregroundStyle(.secondary).frame(height: MenuQuotaGroup.headerHeight)
            }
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

            if pickerOpen, let group { nodePicker(group) }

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
        HStack(spacing: 0) {
            ForEach(ProxyMode.allCases, id: \.self) { mode in
                let selected = profile.mode == mode
                Button {
                    if !selected { proxy.change(mode: mode, profileID: profile.id) }
                } label: {
                    Text(lang.text(mode.title))
                        .font(.system(size: 11.5, weight: selected ? .medium : .regular))
                        .minimumScaleFactor(0.8).padding(.horizontal, 3)
                        .frame(maxWidth: .infinity, minHeight: 18)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(scheme == .dark ? Color(white: 0.34) : .white)
                                    .shadow(color: .black.opacity(0.1), radius: 1, y: 0.5)
                            }
                        }
                }.accessibilityAddTraits(selected ? [.isSelected] : [])
            }
        }
        .padding(2)
        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .accessibilityElement(children: .contain).accessibilityLabel(lang.text("Routing mode"))
        .help(lang.text("Choose how Mihomo routes the traffic it receives."))
    }

    private func access(_ key: String, active: Bool, action: @escaping (Bool) -> Void) -> some View {
        Toggle(lang.text(key), isOn: Binding(get: { active }, set: action))
            .labelsHidden().toggleStyle(.switch).controlSize(.mini)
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
        return Button { show(pickerOpen ? .controls : .nodes) } label: {
            HStack(spacing: 4) {
                Text(verbatim: name).font(.system(size: 12.5)).truncationMode(.middle)
                Image(systemName: pickerOpen ? "chevron.up" : "chevron.down")
                    .font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary)
                    .fixedSize()
                Spacer(minLength: 0)
                delay(choice).fixedSize()
            }
            .frame(height: MenuQuotaGroup.rowHeight)
            .contentShape(Rectangle())
        }
        .disabled(proxy.locked && !pickerOpen)
        .help(group.name + " · " + name)
        .accessibilityLabel(lang.text("Node"))
        .accessibilityHint(lang.text(pickerOpen ? "Expanded" : "Collapsed"))
        .onChange(of: choice, initial: true) { _, route in proxy.measureIfNeeded(route) }
    }

    // An inline drop-down keeps the owning NSMenu in its one tracking loop.
    // Only the list of options scrolls, so mode and connection switches remain reachable.
    private func nodePicker(_ group: ProxyGroup) -> some View {
        let groups = screen == .groups
        let selectors = proxy.selectors
        let names = groups ? selectors.map(\.name) : group.proxies
        let selected = groups ? group.name : proxy.choice(group)
        return VStack(spacing: 0) {
            HStack(spacing: 5) {
                if groups {
                    icon("chevron.backward", "Back") { show(.nodes) }
                    Text(lang.text("Policy group"))
                } else if selectors.count > 1 {
                    Button { show(.groups) } label: {
                        HStack(spacing: 5) {
                            Text(verbatim: group.name).truncationMode(.middle)
                            Image(systemName: "chevron.down").font(.caption2)
                        }.frame(height: 24)
                    }.help(lang.text("Policy group"))
                } else {
                    Text(lang.text("%@ nodes", lang.number(proxy.current?.nodes.count ?? 0)))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 2)
                if !groups {
                    if proxy.testing {
                        Text(verbatim: "\(proxy.testCount - proxy.pendingTests.count)/\(proxy.testCount)")
                            .monospacedDigit().foregroundStyle(.secondary)
                        icon("xmark.circle", "Cancel") { proxy.cancelTests() }
                    } else {
                        Button { proxy.testNodes() } label: {
                            Label(lang.text("Test all"), systemImage: "gauge.with.dots.needle.67percent")
                        }
                        .help(lang.text("Test all nodes")).accessibilityLabel(lang.text("Test all nodes"))
                        .fixedSize().foregroundStyle(.secondary)
                        .disabled(proxy.locked || (proxy.ownsSystemProxy && !proxy.running))
                    }
                }
            }
            .font(.system(size: 11.5, weight: .medium)).frame(height: 26)
            Hairline()
            options(names, selected: selected, showDelays: !groups) { name in
                if groups {
                    groupName = name
                    show(.nodes)
                } else {
                    if name != selected { proxy.choose(name, in: group) }
                    show(.controls)
                }
            }
            .id(groups ? "groups" : "nodes/" + group.name)
            .frame(height: CGFloat(pickerRows) * 24)
            Hairline()
        }
        .frame(height: pickerHeight)
    }

    private func profiles(_ current: ProxyProfile) -> some View {
        let items = proxy.library.profiles
        return VStack(spacing: 1) {
            HStack(spacing: 5) {
                icon("chevron.backward", "Back") { show(.controls) }
                Text(lang.text("Profiles"))
                Spacer()
            }.fontWeight(.medium).frame(height: 26)
            options(items.map(\.name), selected: current.name) { name in
                if let profile = items.first(where: { $0.name == name }), profile.id != current.id {
                    proxy.use(profile.id)
                }
                show(.controls)
            }.frame(height: 96)
        }
    }

    private func options(_ names: [String], selected: String, showDelays: Bool = false,
                         choose: @escaping (String) -> Void) -> some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(names.indices, id: \.self) { index in
                        let name = names[index]
                        let label = showDelays ? lang.proxyLabel(name) : name
                        Button { choose(name) } label: {
                            HStack(spacing: 7) {
                                Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                                    .frame(width: 14).opacity(selected == name ? 1 : 0)
                                Text(verbatim: label).truncationMode(.middle)
                                Spacer(minLength: 0)
                                if showDelays { delay(name).fixedSize() }
                            }
                            .frame(height: 24).contentShape(Rectangle())
                        }
                        .help(label).disabled(proxy.locked)
                        .accessibilityAddTraits(selected == name ? [.isSelected] : [])
                    }
                }
            }
            .scrollIndicators(.hidden)
            .onAppear {
                if let index = names.firstIndex(of: selected) { scroll.scrollTo(index, anchor: .center) }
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
