import SwiftUI
import ConcertinoCore

enum NetworkAccess: String, Identifiable {
    case system, tun, stop
    var id: String { rawValue }
    @MainActor func apply(to proxy: NetworkProxy) {
        switch self {
        case .system: proxy.system(true)
        case .tun: proxy.tunnel(true)
        case .stop: proxy.stop()
        }
    }

    var title: String {
        switch self {
        case .system: "Use Concertino as the system proxy?"
        case .tun: "Enable TUN?"
        case .stop: "Stop Mihomo?"
        }
    }
    var detail: String {
        switch self {
        case .system: "This changes HTTP, HTTPS and SOCKS on this network. Quit other proxy clients first. Turning it off restores the previous settings."
        case .tun: "macOS will request administrator access. TUN routes traffic from apps that ignore the system proxy. Turn off other tunnels first."
        case .stop: "TUN will stop and Concertino will restore its system proxy changes."
        }
    }
}

struct ProxyDashboard: View {
    @Environment(\.appLanguage) private var lang
    @EnvironmentObject private var app: AppStore
    let proxy: NetworkProxy
    let status: VPNStatus?
    @ViewState private var confirm: NetworkAccess?
    var body: some View {
        SectionCard {
            VStack(alignment: .leading, spacing: 13) {
                HStack(spacing: 10) {
                    Image(systemName: proxy.running ? "bolt.shield.fill" : "shield")
                        .font(.system(size: 18, weight: .medium)).foregroundStyle(proxy.running ? AppPalette.emerald : .secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        if let profile = proxy.current {
                            Menu {
                                Picker(lang.text("Profiles"), selection: Binding(get: { profile.id }, set: { proxy.use($0) })) {
                                    ForEach(proxy.library.profiles) { item in
                                        Text(verbatim: item.name).tag(item.id)
                                    }
                                }.labelsHidden().pickerStyle(.inline)
                                Divider()
                                Button(lang.text("Manage profiles")) { app.networkTab = .profiles }
                            } label: {
                                HStack(spacing: 6) {
                                    Text(verbatim: profile.name).font(.headline).lineLimit(1)
                                    Image(systemName: "chevron.down").font(.caption2).foregroundStyle(.secondary)
                                }
                            }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                                .disabled(proxy.locked).accessibilityLabel(lang.text("Profiles")).accessibilityValue(profile.name)
                        } else {
                            Text(lang.text("No profiles yet")).font(.headline)
                        }
                        Text(verbatim: engineDetail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if proxy.current != nil {
                        Button {
                            if proxy.running && (proxy.ownsSystemProxy || proxy.tunEnabled) { confirm = .stop }
                            else if proxy.running { proxy.stop() } else { proxy.start() }
                        } label: {
                            Label(lang.text(proxy.running ? "Stop" : "Start"), systemImage: proxy.running ? "stop.fill" : "play.fill")
                        }
                        .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 13))
                        .disabled(proxy.locked).fixedSize()
                    } else {
                        Button(lang.text("Add profile")) { app.networkTab = .profiles }
                            .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 13))
                    }
                }
                if let profile = proxy.current {
                    Hairline()
                    HStack(spacing: 14) {
                        accessRow("System proxy", symbol: "globe", detail: systemDetail, active: proxy.systemMatches,
                                  enabled: Binding(get: { proxy.ownsSystemProxy }, set: { enabled in
                            if enabled { confirm = .system } else { proxy.system(false) }
                        }))
                        Divider().frame(height: 32)
                        accessRow("TUN", symbol: "point.3.connected.trianglepath.dotted",
                                  detail: proxy.bridge?.device ?? lang.text("Virtual interface"), active: proxy.tunEnabled,
                                  enabled: Binding(get: { proxy.tunEnabled }, set: { enabled in
                            if enabled { confirm = .tun } else { proxy.tunnel(false) }
                        }))
                    }
                    Hairline()
                    HStack(spacing: 8) {
                        Text(lang.text("Routing mode")).font(AppTypography.sectionTitle)
                        Spacer(minLength: 5)
                        Picker(lang.text("Routing mode"), selection: Binding(get: { profile.mode },
                            set: { proxy.change(mode: $0, profileID: profile.id) })) {
                            ForEach(ProxyMode.allCases, id: \.self) { Text(lang.text($0.title)).tag($0) }
                        }
                        .labelsHidden().pickerStyle(.segmented).frame(maxWidth: 255, alignment: .trailing)
                        .disabled(proxy.locked).help(lang.text("Choose how Mihomo routes the traffic it receives."))
                    }
                }
                if proxy.ownsSystemProxy && !proxy.systemMatches {
                    Button(lang.text("Restore previous proxy settings")) { proxy.system(false) }
                        .disabled(proxy.busy)
                }
            }
        }
        .confirmationDialog(Text(lang.text(confirm?.title ?? "Network")),
                            isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }),
                            titleVisibility: .visible, presenting: confirm) { operation in
            Button(lang.text(operation == .stop ? "Stop" : "Enable")) {
                operation.apply(to: proxy)
            }
            Button(lang.text("Cancel"), role: .cancel) {}
        } message: { operation in Text(lang.text(operation.detail)) }
        if let current = proxy.current, !proxy.selectors.isEmpty {
            ProxyNodes(proxy: proxy, groups: proxy.selectors).id(current.id)
        }
    }

    private var engineDetail: String {
        let state = lang.text(proxy.running ? "Running" : "Stopped")
        return "Mihomo \(MihomoFiles.version) · \(state) · 127.0.0.1:\(proxy.library.port)"
    }

    private var systemDetail: String {
        if proxy.systemMatches { return "Concertino" }
        if let port = status?.localPort { return "127.0.0.1:\(port)" }
        return status?.proxyLabel(in: lang) ?? "—"
    }

    private func accessRow(_ key: String, symbol: String, detail: String, active: Bool, enabled: Binding<Bool>) -> some View {
        HStack(spacing: 9) {
            Image(systemName: symbol).font(.title3).foregroundStyle(active ? AppPalette.emerald : .secondary)
            VStack(alignment: .leading, spacing: 3) {
                Text(lang.text(key)).font(AppTypography.sectionTitle)
                Text(verbatim: detail).font(.caption).foregroundStyle(.secondary)
            }.lineLimit(1).minimumScaleFactor(0.86)
            Spacer(minLength: 1)
            Toggle(lang.text(key), isOn: enabled).labelsHidden().toggleStyle(.switch).controlSize(.small)
                .disabled(proxy.locked).accessibilityValue(detail)
        }.frame(maxWidth: .infinity)
        .help(lang.text(key == "TUN" ? "Route traffic through a virtual interface, including apps that ignore the system proxy." :
                         "Use Mihomo for apps that follow the macOS proxy settings."))
    }
}

private struct ProxyNodes: View {
    @Environment(\.appLanguage) private var lang
    let proxy: NetworkProxy
    let groups: [ProxyGroup]
    @ViewState private var picked = ""
    @ViewState private var filter = ""
    @ViewState private var expanded = false
    private var group: ProxyGroup? { proxy.selector(named: picked) }

    var body: some View {
        if let group {
            SectionCard {
                VStack(alignment: .leading, spacing: 12) {
                    header(group)
                    let names = group.proxies.filter { filter.isEmpty || $0.localizedCaseInsensitiveContains(filter) }
                    let selected = proxy.choice(group)
                    let short = !expanded && filter.isEmpty && names.count > 8
                    let options = short ? Array(([selected] + names.filter { $0 != selected }).prefix(6)) : names
                    if expanded && group.proxies.count > 8 {
                        TextField(lang.text("Filter nodes"), text: $filter).textFieldStyle(.roundedBorder)
                    }
                    LazyVGrid(columns: columns(for: options.count), spacing: 8) {
                        ForEach(options, id: \.self) { name in
                            node(name, group, selected: name == selected)
                        }
                    }
                    if group.proxies.count > 8 {
                        Button(lang.text(expanded ? "Show less" : "Show all nodes")) {
                            filter = ""
                            expanded.toggle()
                        }
                        .buttonStyle(.plain).foregroundStyle(Color.accentColor).font(.callout)
                    }
                }
            }
            .onChange(of: group.name) { _, _ in filter = ""; expanded = false }
        }
    }

    private func columns(for count: Int) -> [GridItem] {
        switch count {
        case 1...3: Array(repeating: GridItem(.flexible(), spacing: 8), count: count)
        case 6: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3)
        default: [GridItem(.adaptive(minimum: 183), spacing: 8)]
        }
    }

    private func header(_ group: ProxyGroup) -> some View {
        HStack(spacing: 10) {
            Text(lang.text("Nodes")).font(AppTypography.sectionTitle)
            if let profile = proxy.current {
                let count = group.nodeCount(in: profile)
                if count > 0 { Text(verbatim: lang.number(count)).foregroundStyle(.secondary).font(.callout) }
            }
            Spacer(minLength: 0)
            if groups.count > 1 {
                Picker(lang.text("Policy group"), selection: Binding(get: { group.name }, set: { picked = $0 })) {
                    ForEach(groups) { Text(verbatim: $0.name).tag($0.name) }
                }.labelsHidden().frame(maxWidth: 190, alignment: .trailing)
            } else {
                Text(verbatim: group.name).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            if proxy.testing { ProgressView().controlSize(.small) }
            Button(lang.text("Test latency")) { proxy.test(group) }
                .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 12))
                .disabled(!proxy.running || proxy.testing || proxy.locked)
                .fixedSize().help(lang.text("Test this group through Mihomo without switching nodes."))
        }
    }

    private func node(_ name: String, _ group: ProxyGroup, selected: Bool) -> some View {
        let delay = proxy.delays[name]
        return Button { if !selected { proxy.choose(name, in: group) } } label: {
            HStack(spacing: 8) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? Color.accentColor : .secondary)
                Text(verbatim: name).font(.callout).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                if let delay {
                    Text(verbatim: delay > 0 ? "\(delay) ms" : "—")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10).frame(height: 36)
            .background(selected ? Color.accentColor.opacity(0.1) : Surface.innerTile, in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(name).disabled(proxy.locked)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

struct ProxySettingsButton: View {
    @Environment(\.appLanguage) private var lang
    let proxy: NetworkProxy
    @ViewState private var shown = false

    var body: some View {
        HeaderIconButton { shown = true } label: { Image(systemName: "slider.horizontal.3") }
            .help(lang.text("Mihomo settings")).accessibilityLabel(lang.text("Mihomo settings"))
            .disabled(proxy.locked)
            .popover(isPresented: $shown) {
                EngineOptions(proxy: proxy, port: String(proxy.library.port), start: proxy.library.startOnLaunch)
            }
    }

    private struct EngineOptions: View {
        @Environment(\.appLanguage) private var lang
        @Environment(\.dismiss) private var dismiss
        let proxy: NetworkProxy
        @ViewState var port: String
        @ViewState var start: Bool
        var body: some View {
            VStack(alignment: .leading, spacing: 13) {
                Text(lang.text("Mihomo settings")).font(.headline)
                HStack {
                    Text(lang.text("HTTP and SOCKS port"))
                    Spacer()
                    TextField("17897", text: $port).frame(width: 68).textFieldStyle(.roundedBorder)
                        .disabled(proxy.running || proxy.ownsSystemProxy)
                }
                Toggle(lang.text("Start Mihomo with Concertino"), isOn: $start)
                    .disabled(proxy.current == nil)
                Text(lang.text("System proxy and TUN stay off until you enable them."))
                    .foregroundStyle(.secondary).font(.caption).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button(lang.text("Save")) {
                        guard let value = Int(port) else { return }
                        proxy.configure(port: value, startOnLaunch: start)
                        dismiss()
                    }.keyboardShortcut(.defaultAction).disabled(!(1024...65535).contains(Int(port) ?? 0))
                }
            }.padding(18).frame(width: 316)
        }
    }
}
