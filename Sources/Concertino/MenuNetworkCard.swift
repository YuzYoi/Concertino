import SwiftUI

/// Only navigation and changes that can trigger a macOS permission dialog
/// are deferred until AppKit has left the menu tracking loop.
enum NetworkCommand: Equatable {
    case open(NetworkTab), access(NetworkAccess), restore
}

struct MenuNetworkCard: View {
    let proxy: NetworkProxy
    let lang: AppLanguage
    let command: (NetworkCommand) -> Void
    @Environment(\.colorScheme) private var scheme

    enum Screen: Equatable {
        case controls, profiles, groups, nodes, confirm(NetworkAccess)
    }

    @ViewState var screen: Screen = .controls
    @ViewState private var groupName = ""
    @ViewState private var page = 0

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
                case .profiles:
                    let profiles = proxy.library.profiles
                    choices(lang.text("Profiles"), names: profiles.map(\.name), selected: profile.name) { name in
                        if let target = profiles.first(where: { $0.name == name }), target.id != profile.id {
                            proxy.use(target.id)
                        }
                        show(.controls)
                    }
                case .groups:
                    choices(lang.text("Policy group"), names: proxy.selectors.map(\.name), selected: group?.name) { name in
                        groupName = name
                        show(.nodes)
                    }
                case .nodes:
                    if let group {
                        choices(proxy.selectors.count == 1 ? lang.text("Nodes") : group.name, names: group.proxies, selected: proxy.choice(group)) { name in
                            if name != proxy.choice(group) { proxy.choose(name, in: group) }
                            show(.controls)
                        }
                    } else { controls(profile) }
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
        .onChange(of: proxy.current?.mode) { _, _ in groupName = ""; show(.controls) }
        .onChange(of: proxy.library.currentID) { _, _ in groupName = ""; show(.controls) }
    }

    private func show(_ next: Screen) {
        screen = next
        if next == .nodes, let group, let index = group.proxies.firstIndex(of: proxy.choice(group)) {
            page = index / 4
        } else { page = 0 }
    }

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
            } else {
                Button {
                    if proxy.running && (proxy.ownsSystemProxy || proxy.tunEnabled) { show(.confirm(.stop)) }
                    else if proxy.running { proxy.stop() } else { proxy.start() }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: proxy.running ? "stop.fill" : "play.fill")
                            .font(.system(size: 9)).foregroundStyle(proxy.running ? AppPalette.emerald : Color.secondary)
                            .accessibilityHidden(true)
                        Text(lang.text(proxy.running ? "Stop" : "Start")).font(.system(size: 12, weight: .medium))
                    }.frame(height: MenuQuotaGroup.headerHeight)
                }
                .fixedSize()
                .foregroundStyle(.secondary)
                .help("Mihomo · " + lang.text(proxy.running ? "Running" : "Stopped") + " · 127.0.0.1:\(proxy.library.port)")
                .accessibilityValue("Mihomo · " + lang.text(proxy.running ? "Running" : "Stopped"))
                .disabled(proxy.locked)
            }
        }.frame(height: MenuQuotaGroup.headerHeight)

        VStack(spacing: 0) {
            HStack(spacing: 0) {
                label("Mode")
                modes(profile)
            }.frame(height: MenuQuotaGroup.rowHeight)

            Button { show(.nodes) } label: {
                HStack(spacing: 0) {
                    label("Node")
                    if let group {
                        Text(verbatim: lang.proxyLabel(proxy.choice(group))).truncationMode(.middle)
                        Spacer(minLength: 4)
                        delay(proxy.choice(group))
                        chevron.padding(.leading, 6)
                    } else {
                        Text(lang.text(profile.mode == .direct ? "Direct" : "Automatic")).foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }
                }.frame(height: MenuQuotaGroup.rowHeight)
            }
            .help(group.map { $0.name + " · " + proxy.choice($0) } ?? lang.text("Routing mode"))
            .disabled(group == nil)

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
            }.frame(height: MenuQuotaGroup.rowHeight)
            HStack(spacing: 0) {
                Text(lang.text("TUN"))
                Spacer(minLength: 4)
                access("TUN", active: proxy.tunEnabled) { on in
                    if on { show(.confirm(.tun)) } else { proxy.tunnel(false) }
                }
            }.frame(height: MenuQuotaGroup.rowHeight)
        }.disabled(proxy.locked)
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
        if let value = proxy.delays[name] {
            Text(verbatim: value > 0 ? "\(value) ms" : "—").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
    }

    // Avoid nested pop-up menus while NSMenu is tracking. Keep the enclosing
    // menu a constant size so the footer never moves under the pointer.
    private func choices(_ title: String, names: [String], selected: String?,
                         choose: @escaping (String) -> Void) -> some View {
        let pages = max(1, (names.count + 3) / 4)
        let index = min(page, pages - 1)
        let range = (index * 4)..<min(names.count, index * 4 + 4)
        return VStack(spacing: 1) {
            HStack(spacing: 5) {
                icon("chevron.backward", "Back") { show(.controls) }
                if screen == .nodes, proxy.selectors.count > 1 {
                    Button { show(.groups) } label: {
                        HStack(spacing: 4) {
                            Text(verbatim: title).truncationMode(.middle)
                            Image(systemName: "chevron.down").font(.caption2)
                        }.frame(height: 24)
                    }.help(lang.text("Policy group"))
                } else { Text(verbatim: title).truncationMode(.middle) }
                Spacer(minLength: 0)
                if screen == .nodes, proxy.current != nil {
                    if proxy.testing {
                        icon("xmark.circle", "Cancel") { proxy.cancelTests() }.foregroundStyle(.secondary)
                    } else {
                        icon("gauge.with.dots.needle.67percent", "Test all nodes") { proxy.testNodes() }
                            .disabled(proxy.locked || (proxy.ownsSystemProxy && !proxy.running)).foregroundStyle(.secondary)
                    }
                }
                if pages > 1 {
                    icon("chevron.left", "Previous page") { page = (index + pages - 1) % pages }
                    Text(verbatim: "\(index + 1)/\(pages)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    icon("chevron.right", "Next page") { page = (index + 1) % pages }
                }
            }.fontWeight(.medium).frame(height: 26)
            ForEach(range, id: \.self) { position in
                let name = names[position]
                Button { choose(name) } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                            .frame(width: 16).opacity(selected == name ? 1 : 0)
                        Text(verbatim: screen == .nodes ? lang.proxyLabel(name) : name).truncationMode(.middle)
                        Spacer(minLength: 0)
                        if screen == .nodes { delay(name) }
                    }.frame(height: 24)
                }
                .help(name).disabled(proxy.locked)
                .accessibilityAddTraits(selected == name ? [.isSelected] : [])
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
            Button(lang.text(operation == .stop ? "Stop" : "Enable")) {
                command(.access(operation))
            }.buttonStyle(.borderedProminent).disabled(proxy.locked)
        }.controlSize(.small)
    }
}
