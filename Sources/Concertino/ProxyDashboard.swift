import SwiftUI
import ConcertinoCore

enum NetworkAccess: String, Identifiable {
    case system, tun, off
    var id: String { rawValue }
    @MainActor func apply(to proxy: NetworkProxy) {
        switch self {
        case .system: proxy.system(true)
        case .tun: proxy.tunnel(true, setup: true)
        case .off: proxy.disableBoth()
        }
    }

    var buttonTitle: String {
        switch self {
        case .system: "Enable"
        case .tun: "Set up and enable"
        case .off: "Turn off"
        }
    }

    var title: String {
        switch self {
        case .off: "Turn off proxy and TUN"
        case .system: "Use Concertino as the system proxy?"
        case .tun: "Set up TUN?"
        }
    }
    var detail: String {
        switch self {
        case .off: "Concertino will stop TUN and restore your previous system proxy settings. Mihomo will keep running."
        case .system: "Concertino will handle HTTP, HTTPS and SOCKS on this network. Turning it off restores the previous settings."
        case .tun: "Approve the TUN service to route traffic from apps that ignore the system proxy. TUN stays off at launch."
        }
    }
}

struct ProxyDashboard: View {
    @Environment(\.appLanguage) private var lang
    @EnvironmentObject private var app: AppStore
    let proxy: NetworkProxy
    let status: VPNStatus?
    var availableWidth: CGFloat = 0
    @ViewState private var confirm: NetworkAccess?

    private var wide: Bool { availableWidth >= DesignTokens.twoColumnBreakpoint }

    var body: some View {
        VStack(alignment: .leading, spacing: DetailLayout.pageSpacing) {
            if let profile = proxy.current {
                let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: DetailLayout.pageSpacing))
                                  : AnyLayout(VStackLayout(spacing: DetailLayout.pageSpacing))
                layout {
                    connection(profile)
                    routing(profile)
                }
                .fixedSize(horizontal: false, vertical: true)
                ProxyNodes(proxy: proxy, profile: profile).id(profile.id)
            } else {
                SectionCard {
                    HStack(spacing: 10) {
                        CardIcon(kind: .profiles, color: AppPalette.cobalt)
                        Text(lang.text("No profiles yet")).font(AppTypography.sectionTitle)
                        Spacer()
                        Button(lang.text("Add profile")) { app.networkTab = .profiles }
                            .buttonStyle(InlineActionStyle(appearance: .primary, inset: 14))
                    }
                }
            }
            if proxy.ownsSystemProxy && !proxy.systemMatches {
                Button(lang.text("Restore previous proxy settings")) { proxy.system(false) }
                    .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 12)).disabled(proxy.busy)
            }
        }
        .confirmationDialog(Text(lang.text(confirm?.title ?? "Network")),
                            isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }),
                            titleVisibility: .visible, presenting: confirm) { operation in
            Button(lang.text(operation.buttonTitle)) { operation.apply(to: proxy) }
            Button(lang.text("Cancel"), role: .cancel) {}
        } message: { operation in Text(lang.text(operation.detail)) }
    }

    private func connection(_ profile: ProxyProfile) -> some View {
        SectionCard(padding: wide ? DesignTokens.cardPadding : 12,
                    accentTint: proxy.running ? AppPalette.cobalt : nil) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    if let quota = profile.quota, quota.fractionLeft != nil {
                        SubscriptionRing(quota: quota, previous: profile.quotaUpdated, diameter: 46)
                            .padding(.leading, 3)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Menu {
                            Picker(lang.text("Profiles"), selection: Binding(get: { profile.id }, set: { proxy.use($0) })) {
                                ForEach(proxy.library.profiles) { item in Text(verbatim: item.name).tag(item.id) }
                            }.labelsHidden().pickerStyle(.inline)
                            Divider()
                            Button(lang.text("Manage profiles")) { app.networkTab = .profiles }
                        } label: {
                            HStack(spacing: 7) {
                                if profile.quota?.fractionLeft == nil {
                                    CardIcon(kind: .connection, color: proxy.running ? AppPalette.cobalt : .secondary)
                                }
                                Text(verbatim: profile.name).font(.system(size: 16, weight: .medium))
                                    .lineLimit(1).truncationMode(.middle)
                                Image(systemName: "chevron.down").font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                            }
                        }
                        .menuStyle(.button).buttonStyle(TextActionStyle()).menuIndicator(.hidden)
                        .accessibilityLabel(lang.text("Profiles")).accessibilityValue(profile.name)
                        .help(profile.name).disabled(proxy.locked)
                        if let quota = profile.quota, quota.reported {
                            SubscriptionUsage(quota: quota, previous: profile.quotaUpdated, compact: true)
                        }
                        let state = lang.text(proxy.preparingUpdate ? "Verifying update…" :
                                              proxy.running ? "Running" : "Stopped")
                        let dot = proxy.running ? AppPalette.emerald : Color.secondary
                        ViewThatFits(in: .horizontal) {
                            SummaryLabel(text: "Mihomo · " + state, dot: dot).fixedSize()
                            SummaryLabel(text: state, dot: dot)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if profile.subscription != nil {
                        SubscriptionUsageButton(proxy: proxy, profileID: profile.id).id(profile.id)
                    }
                }
                .frame(minHeight: wide ? 74 : 58)
                .padding(.bottom, wide ? 6 : 8)
                Hairline()
                HStack(spacing: 14) {
                    destination(.profiles, proxy.library.profiles.count)
                    Hairline(axis: .vertical).frame(height: 14)
                    destination(.rules, profile.effectiveRules.count)
                }.frame(height: 32).padding(.top, wide ? 6 : 2)
            }
            .frame(minHeight: wide ? 119 : 0)
        }
    }

    private func destination(_ tab: NetworkTab, _ count: Int) -> some View {
        Button { app.networkTab = tab } label: {
            HStack(spacing: 7) {
                Text(lang.text(tab.rawValue)).font(AppTypography.sectionTitle)
                Spacer(minLength: 0)
                Text(lang.number(count)).font(.callout).monospacedDigit().foregroundStyle(.secondary)
                Image(systemName: "chevron.forward").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }.lineLimit(1).frame(maxWidth: .infinity, minHeight: 30).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func routing(_ profile: ProxyProfile) -> some View {
        SectionCard(padding: wide ? DesignTokens.cardPadding : 12) {
            VStack(alignment: .leading, spacing: wide ? 11.5 : 4) {
                HStack(spacing: 6) {
                    Text(lang.text("Routing mode")).font(AppTypography.sectionTitle).lineLimit(1)
                    Spacer(minLength: 0)
                    SettingsModePicker(selection: Binding(get: { profile.mode }, set: {
                        if $0 != profile.mode { proxy.change(mode: $0, profileID: profile.id) }
                    }), modes: ProxyMode.allCases, label: lang.text("Routing mode"), symbol: nil) { lang.text($0.title) }
                        .frame(maxWidth: lang == .japanese ? 222 : lang == .english ? 190 : 170)
                        .disabled(proxy.locked)
                        .help(lang.text("Choose how Mihomo routes the traffic it receives."))
                }.frame(height: 32)
                access("System proxy", detail: externalProxy, enabled: proxy.systemMatches) {
                    if !$0 { proxy.system(false) }
                    else if proxy.quickSystemSwitch { proxy.system(true) }
                    else { confirm = .system }
                }.disabled(proxy.ownsSystemProxy && !proxy.systemMatches)
                access("TUN", detail: nil, enabled: proxy.tunEnabled) {
                    if !$0 { proxy.tunnel(false) }
                    else if TunnelService.state() == .absent { confirm = .tun }
                    else { proxy.tunnel(true) }
                }
            }
        }
    }

    private var externalProxy: String? {
        guard !proxy.ownsSystemProxy, status?.proxies?.isEmpty == false else { return nil }
        return lang.text("Other proxy active")
    }

    private func access(_ key: String, detail: String?, enabled: Bool, action: @escaping (Bool) -> Void) -> some View {
        HStack(spacing: 9) {
            Text(lang.text(key)).font(.body).fixedSize()
            Spacer(minLength: 0)
            if let detail {
                Text(verbatim: detail).font(.callout).foregroundStyle(.secondary)
                    .lineLimit(1).minimumScaleFactor(0.86)
            }
            Toggle(lang.text(key), isOn: Binding(get: { enabled }, set: action))
                .toggleStyle(AppSwitchStyle()).labelsHidden().controlSize(.small)
                .accessibilityLabel(lang.text(key)).disabled(proxy.locked)
        }
        .frame(height: 32)
        .help(lang.text(key == "TUN" ? "Route traffic through a virtual interface, including apps that ignore the system proxy." :
                         "Use Mihomo for apps that follow the macOS proxy settings."))
    }
}

extension AppLanguage {
    /// Localize built-in actions only. Subscription and user-assigned names
    /// are data. Selection, search and controller calls keep the original keys.
    func proxyLabel(_ name: String) -> String {
        switch name {
        case "DIRECT": text("Direct")
        case "REJECT": text("Reject")
        case "GLOBAL": text("Global")
        default: name
        }
    }
}

/// Keep policies out of both node counts and latency measurements. Hosts
/// outside the current group can be measured but cannot be selected in it.
struct ProxyNodeList {
    let names: [String]
    let policies: [String]
    let selectable: Set<String>
    let outside: Set<String>

    init(profile: ProxyProfile, group: ProxyGroup?, measured: Set<String>) {
        let all = Set(profile.nodes)
        let options = group?.proxies ?? profile.nodes
        var seen = Set<String>()
        let unique = options.filter { seen.insert($0).inserted }
        let members = unique.filter(all.contains)
        policies = unique.filter { !all.contains($0) }
        selectable = group == nil ? [] : Set(members)
        let extra = all.subtracting(members).intersection(members.isEmpty ? all : measured)
        outside = extra
        names = members + profile.nodes.filter(extra.contains)
    }

    static let limit = 5

    func preview(selected: String?) -> [String] {
        let first = names.prefix(Self.limit)
        guard let selected, !first.contains(selected), selectable.contains(selected)
        else { return Array(first) }
        return [selected] + first.dropLast()
    }
}

private struct ProxyNodes: View {
    @Environment(\.appLanguage) private var lang
    let proxy: NetworkProxy
    let profile: ProxyProfile
    @ViewState private var picked = ""
    @ViewState private var filter = ""
    @ViewState private var expanded = false
    @FocusState private var focused: Bool
    private var group: ProxyGroup? { proxy.selector(named: picked) }

    var body: some View {
        let group = self.group
        let list = ProxyNodeList(profile: profile, group: group,
                                 measured: Set(proxy.delays.keys).union(proxy.pendingTests))
        let selected = group.map(proxy.choice)
        let canExpand = list.names.count > ProxyNodeList.limit + 1
        let matching = list.names.filter { name in
            !canExpand || filter.isEmpty || name.localizedCaseInsensitiveContains(filter)
        }
        let rows = canExpand && !expanded ? list.preview(selected: selected) : matching
        let firstOutside = rows.first(where: list.outside.contains)
        SectionCard {
            VStack(alignment: .leading, spacing: 0) {
                header(group, count: list.names.count)
                    .padding(.bottom, 8)
                if let group, !list.policies.isEmpty {
                    policyMenu(group, policies: list.policies, selected: selected)
                    Hairline().padding(.bottom, expanded && canExpand ? 10 : 0)
                }
                if expanded && canExpand {
                    LibrarySearchField(label: "Filter nodes", prompt: "Filter nodes", text: $filter, focused: $focused)
                        .padding(.bottom, 10)
                }
                LazyVStack(spacing: 0) {
                    ForEach(rows, id: \.self) { name in
                        if name == firstOutside {
                            Text(lang.text("Outside this group")).font(.caption).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 10)
                        }
                        row(name, in: list.selectable.contains(name) ? group : nil, selected: name == selected)
                        if name != rows.last { Hairline().padding(.leading, 26) }
                    }
                }
                if rows.isEmpty {
                    Text(lang.text("No matching results")).foregroundStyle(.secondary).padding(.vertical, 12)
                }
                if canExpand {
                    ExpandListButton(expanded: $expanded, hiddenCount: list.names.count - ProxyNodeList.limit)
                        .padding(.top, 5)
                }
            }
        }
        .onChange(of: group?.name) { _, _ in filter = ""; expanded = false }
        .onChange(of: expanded) { _, value in if !value { filter = "" } }
    }

    private func policyMenu(_ group: ProxyGroup, policies: [String], selected: String?) -> some View {
        let active = selected.flatMap { policies.contains($0) ? $0 : nil }
        let policy = active.map(lang.proxyLabel) ?? lang.text("Manual selection")
        return HStack(spacing: 8) {
            Image(systemName: "arrow.triangle.branch").frame(width: 18)
            Text(lang.text("Routing policy"))
            Spacer(minLength: 4)
            InlineValueMenu(title: lang.text("Routing policy"), value: policy) {
                ForEach(policies, id: \.self) { item in
                    Button {
                        if item != active { proxy.choose(item, in: group) }
                    } label: {
                        if item == active { Label(lang.proxyLabel(item), systemImage: "checkmark") }
                        else { Text(verbatim: lang.proxyLabel(item)) }
                    }
                }
            }
            .disabled(proxy.locked)
        }
        .frame(minHeight: 38)
    }

    private func header(_ group: ProxyGroup?, count: Int) -> some View {
        HStack(spacing: 8) {
            CardIcon(kind: .nodes, color: AppPalette.iris)
            Text(lang.text("Nodes")).font(AppTypography.sectionTitle)
            if count > 0 {
                Text(lang.number(count)).foregroundStyle(.secondary).font(.callout).monospacedDigit()
            }
            Spacer(minLength: 4)
            if proxy.selectors.count > 1, let group {
                InlineValueMenu(title: lang.text("Policy group"), value: group.name) {
                    Picker(lang.text("Policy group"), selection: Binding(get: { group.name }, set: { picked = $0 })) {
                        ForEach(proxy.selectors) { Text(verbatim: $0.name).tag($0.name) }
                    }.labelsHidden().pickerStyle(.inline)
                }
            }
            if proxy.testing {
                ProgressView().controlSize(.small)
                Text(verbatim: "\(proxy.testCount - proxy.pendingTests.count)/\(proxy.testCount)")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Button(lang.text("Cancel")) { proxy.cancelTests() }
                    .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 12))
            } else {
                Button {
                    if proxy.testNodes() != nil {
                        filter = ""
                        expanded = profile.nodes.count > ProxyNodeList.limit + 1
                    }
                } label: {
                    Text(lang.text("Test all nodes")).font(.callout)
                }
                .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 12))
                .disabled(!proxy.canTestNodes)
                .fixedSize().help(lang.text("Measure all nodes without switching your proxy."))
                .accessibilityLabel(lang.text("Test all nodes"))
            }
        }.frame(height: 30)
    }

    private func row(_ name: String, in group: ProxyGroup?, selected: Bool) -> some View {
        HStack(spacing: 6) {
            Button {
                if let group, !selected { proxy.choose(name, in: group) }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: selected ? "checkmark.circle.fill" : group == nil ? "minus" : "circle")
                        .font(.system(size: 13.5)).frame(width: 18)
                        .foregroundStyle(selected ? Color.accentColor : .secondary)
                        .accessibilityHidden(true)
                    Text(verbatim: lang.proxyLabel(name)).font(.body.weight(selected ? .medium : .regular))
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                }.frame(minHeight: 38).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(name).disabled(proxy.locked || group == nil)
            .accessibilityAddTraits(selected ? [.isSelected] : [])
            Button { proxy.testNodes(only: name) } label: {
                Group {
                    if let delay = proxy.delays[name] {
                        NodeLatency(result: delay, lang: lang)
                    } else {
                        Image(systemName: proxy.pendingTests.contains(name) ? "ellipsis" : "waveform.path.ecg")
                            .font(.system(size: 13)).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 4).frame(minWidth: 28, minHeight: 26)
            }
            .buttonStyle(TextActionStyle(labelInset: 4))
            .disabled(!proxy.canTestNodes)
            .help(lang.text("Test latency")).accessibilityLabel(lang.text("Test latency") + " · " + name)
        }
    }
}

extension MihomoController.Delay {
    func label(_ lang: AppLanguage) -> String {
        switch self {
        case .milliseconds(let ms): return "\(ms) ms"
        case .timeout: return lang.text("Timeout")
        case .error: return lang.text("Error")
        }
    }
}

struct NodeLatency: View {
    let result: MihomoController.Delay
    let lang: AppLanguage
    var compact = false

    var body: some View {
        Group {
            switch result {
            case .milliseconds(let ms):
                if compact {
                    Text(verbatim: result.label(lang))
                        .foregroundStyle(ms > 300 ? AppPalette.amber : Color.secondary)
                } else {
                    HStack(spacing: 5) {
                        Circle().fill(ms > 300 ? AppPalette.amber : AppPalette.emerald).frame(width: 6, height: 6)
                        Text(verbatim: lang.number(ms) + " ms")
                    }
                }
            case .timeout:
                Text(verbatim: result.label(lang)).foregroundStyle(AppPalette.amber)
            case .error:
                Text(verbatim: result.label(lang)).foregroundStyle(AppPalette.coral)
            }
        }
        .font((compact ? Font.system(size: 11.5) : .callout).monospacedDigit())
        .lineLimit(1).fixedSize()
    }
}

private struct SubscriptionUsageButton: View {
    @Environment(\.appLanguage) private var lang
    let proxy: NetworkProxy
    let profileID: UUID
    @ViewState private var phase: Phase = .idle

    private enum Phase {
        case idle, loading, updated, unavailable, failed

        var label: String {
            switch self {
            case .idle, .loading: "Refresh usage"
            case .updated: "Refreshed"
            case .unavailable: "No usage data"
            case .failed: "Refresh failed"
            }
        }

        var symbol: String {
            switch self {
            case .idle, .loading: "arrow.clockwise"
            case .updated: "checkmark"
            case .unavailable: "info.circle"
            case .failed: "exclamationmark.triangle"
            }
        }
    }

    var body: some View {
        Button { phase = .loading } label: {
            Label {
                ZStack {
                    ForEach([Phase.idle, .updated, .unavailable, .failed], id: \.self) {
                        Text(lang.text($0.label)).hidden()
                    }
                    Text(lang.text(phase.label))
                }
                .lineLimit(1)
            } icon: {
                Group {
                    if phase == .loading { ProgressView().controlSize(.mini) }
                    else { Image(systemName: phase.symbol) }
                }.frame(width: 14, height: 14)
            }
            .font(.callout.weight(.medium))
        }
        .buttonStyle(InlineActionStyle(inset: 8))
        .fixedSize()
        .disabled(proxy.locked || proxy.refreshingUsage != nil || phase == .loading)
        .help(lang.text("Refresh subscription usage without changing nodes or rules."))
        .task(id: phase) {
            switch phase {
            case .idle: break
            case .loading:
                do {
                    let refreshed = try await proxy.refreshUsage(profileID)
                    if !Task.isCancelled { phase = refreshed ? .updated : .unavailable }
                } catch {
                    if !Task.isCancelled { phase = .failed }
                }
            default:
                try? await Task.sleep(for: .seconds(2))
                if !Task.isCancelled { phase = .idle }
            }
        }
        .onDisappear { phase = .idle }
    }
}
