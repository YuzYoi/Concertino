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
    @Environment(\.detailLayout) private var pageLayout
    @Environment(\.appLanguage) private var lang
    @EnvironmentObject private var app: AppStore
    let proxy: NetworkProxy
    let status: VPNStatus?
    var availableWidth: CGFloat = 0
    @ViewState private var confirm: NetworkAccess?

    private var wide: Bool { availableWidth >= DesignTokens.twoColumnBreakpoint }

    var body: some View {
        VStack(alignment: .leading, spacing: pageLayout.gap) {
            if let profile = proxy.current {
                let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: pageLayout.gap))
                                  : AnyLayout(VStackLayout(spacing: pageLayout.gap))
                layout {
                    connection(profile)
                    routing(profile)
                }
                .fixedSize(horizontal: false, vertical: true)
            } else if !proxy.damaged {
                SectionCard {
                    HStack(spacing: 10) {
                        CardIcon(kind: .profiles, color: AppPalette.cobalt)
                        Text(lang.text("No profiles yet")).font(AppTypography.sectionTitle)
                        Spacer()
                        Button(lang.text("Add profile")) { app.networkTab = .profiles }
                            .buttonStyle(InlineActionStyle(appearance: .primary, inset: 14))
                            .disabled(proxy.locked)
                    }
                }
            }
            if proxy.current != nil, !proxy.ownsSystemProxy, status?.proxies?.isEmpty == false {
                SummaryLabel(text: lang.text("Other proxy active"), symbol: "info.circle")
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
        let showStatus = proxy.preparingUpdate || !proxy.running
        let state = lang.text(proxy.preparingUpdate ? "Verifying update…" : proxy.running ? "Running" : "Stopped")
        let status = "Mihomo · " + state
        let description = showStatus ? profile.name : profile.name + "\n" + status
        return SectionCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Menu {
                        let profiles = proxy.library.profiles
                        Picker(lang.text("Profiles"), selection: Binding(get: { profile.id }, set: { id in
                            if let target = profiles.first(where: { $0.id == id }) { proxy.use(target, from: profile) }
                        })) {
                            ForEach(profiles) { item in Text(verbatim: item.name).tag(item.id) }
                        }.labelsHidden().pickerStyle(.inline).disabled(proxy.locked)
                        Divider()
                        Button(lang.text("Manage profiles") + " · " + lang.number(proxy.library.profiles.count)) {
                            app.networkTab = .profiles
                        }
                        Button(lang.text("Rules") + " · " + lang.number(profile.ruleCount)) { app.networkTab = .rules }
                    } label: {
                        HStack(spacing: 7) {
                            CardIcon(kind: .connection, color: proxy.running ? AppPalette.cobalt : .secondary)
                            Text(verbatim: profile.name).font(AppTypography.sectionTitle)
                                .lineLimit(1).truncationMode(.middle)
                            Image(systemName: "chevron.down").font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                        }
                    }
                    .menuStyle(.button).buttonStyle(TextActionStyle()).menuIndicator(.hidden)
                    .accessibilityLabel(lang.text("Profiles")).accessibilityValue(description).help(description)
                    Spacer(minLength: 0)
                    if showStatus {
                        SummaryLabel(text: state, dot: .secondary).fixedSize()
                    }
                    if profile.subscription != nil {
                        SubscriptionUsageButton(proxy: proxy, profileID: profile.id).id(profile.id)
                    }
                }.frame(height: 18)

                HStack(alignment: .lastTextBaseline, spacing: 14) {
                    subscriptionBalance(profile)
                    if proxy.trafficMonitor.saving {
                        ProfileTrafficTile(monitor: proxy.trafficMonitor, scope: profile.trafficScope)
                            .frame(maxWidth: 156)
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    private func subscriptionBalance(_ profile: ProxyProfile) -> some View {
        let left = profile.quota?.fractionLeft
        let stale = profile.quotaUpdated != nil
        let tint: Color = stale ? .secondary : (left ?? 1) < 0.1 ? AppPalette.amber : AppPalette.cobalt
        return VStack(spacing: 6) {
            QuotaRing(percent: left.map { $0 * 100 }, tint: tint, diameter: 52, lineWidth: 6, muted: stale)
            VStack(spacing: 2) {
                if let quota = profile.quota, quota.reported {
                    SubscriptionUsage(quota: quota, previous: profile.quotaUpdated, compact: true, valueFont: .callout)
                } else {
                    Text(lang.text("No usage data")).font(.callout).foregroundStyle(.secondary)
                }
                Group {
                    if let date = profile.quotaUpdated {
                        Text(lang.text("Last reported %@", lang.compactDateOrTime(date, relativeTo: Date())))
                    } else if let date = profile.quota?.expiration {
                        Text(lang.text(date < Date() ? "Expired %@" : "Expires %@",
                                       date.formatted(.dateTime.month(.abbreviated).day().locale(lang.locale))))
                    } else if let total = profile.quota?.total, total > 0 {
                        Text(lang.text("%@ total", trafficBytes(UInt64(total), in: lang)))
                    } else {
                        Text(verbatim: profile.updateLabel(in: lang, now: Date()))
                    }
                }
                .font(.subheadline).foregroundStyle(.secondary)
                .lineLimit(1).minimumScaleFactor(0.75).help(profile.updateDetails(in: lang))
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func routing(_ profile: ProxyProfile) -> some View {
        SectionCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    CardIcon(kind: .nodes, color: AppPalette.iris)
                    Text(lang.text("Nodes")).font(AppTypography.sectionTitle)
                    Spacer(minLength: 0)
                    ProxyAccessControl(proxy: proxy, lang: lang) { confirm = $0 }
                        .padding(.trailing, -8)
                }
                .frame(height: 18)
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 10) {
                    GridRow {
                        Text(lang.text("Selected route")).fixedSize()
                        ProxyNodePicker(proxy: proxy, profile: profile).id(profile.id)
                    }.frame(height: 34)
                    GridRow {
                        Text(lang.text("Routing mode")).fixedSize()
                        ProxyModeControl(proxy: proxy, profile: profile, lang: lang).controlSize(.small)
                    }.frame(height: 34)
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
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

    var searchable: Bool { names.count > 6 }

    func matching(_ query: String) -> [String] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard searchable, !term.isEmpty else { return names }
        return names.filter { $0.localizedCaseInsensitiveContains(term) }
    }
}

private struct NodeTestControl: View {
    @Environment(\.appLanguage) private var lang
    let proxy: NetworkProxy

    var body: some View {
        if proxy.testing {
            Button { proxy.cancelTests() } label: {
                HStack(spacing: 5) {
                    Text(verbatim: "\(proxy.testCount - proxy.pendingTests.count)/\(proxy.testCount)")
                        .font(.callout.monospacedDigit())
                    Image(systemName: "xmark.circle")
                }.foregroundStyle(.secondary)
            }
            .buttonStyle(InlineActionStyle()).fixedSize()
            .help(lang.text("Cancel")).accessibilityLabel(lang.text("Cancel"))
        } else {
            Button { [source = proxy.current] in
                if let source { proxy.testNodes(from: source) }
            } label: {
                Text(lang.text("Test all nodes")).font(.callout)
            }
            .buttonStyle(InlineActionStyle()).fixedSize()
            .disabled(!proxy.canTestNodes)
            .help(lang.text("Measure all nodes without switching your proxy."))
        }
    }
}

private struct ProxyNodePicker: View {
    @Environment(\.appLanguage) private var lang
    let proxy: NetworkProxy
    let profile: ProxyProfile
    @ViewState private var picked = ""
    @ViewState private var presented = false

    var body: some View {
        let group = proxy.selector(named: picked)
        let name = group.map(proxy.choice)
        let value = name.map(lang.proxyLabel) ?? lang.text(profile.mode == .direct ? "Direct" : "Automatic")
        GeometryReader { space in
            HStack(spacing: 8) {
                Button { presented.toggle() } label: {
                    HStack(spacing: 5) {
                        Text(verbatim: value).font(.body).lineLimit(1).truncationMode(.middle)
                        Image(systemName: "chevron.down").font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                    }.frame(minHeight: 24)
                }
                .buttonStyle(TextActionStyle(presented: presented))
                .help(value).accessibilityLabel(lang.text("Nodes")).accessibilityValue(value)
                .popover(isPresented: $presented, arrowEdge: .bottom) {
                    ProxyNodes(proxy: proxy, profile: profile, picked: $picked, presented: $presented)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let node = name.flatMap(proxy.measuredNode) {
                    let pending = proxy.pendingTests.contains(node)
                    Button { proxy.testNodes(only: node, from: profile) } label: {
                        // Reserve the same trailing slot while a new result is pending.
                        ZStack(alignment: .trailing) {
                            NodeLatency(result: .milliseconds(9999), lang: lang).hidden().accessibilityHidden(true)
                            if let delay = proxy.delays[node] {
                                NodeLatency(result: delay, lang: lang, pending: pending)
                            } else if pending {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "waveform.path.ecg").foregroundStyle(.secondary)
                            }
                        }
                        .frame(minHeight: 24).fixedSize().contentShape(Rectangle())
                    }
                    .buttonStyle(TextActionStyle()).disabled(!proxy.canTestNodes)
                    .help(lang.text(pending ? "Testing…" : "Test latency")).accessibilityLabel(lang.text("Test latency"))
                    .accessibilityValue(proxy.delays[node]?.label(lang) ?? "")
                }
            }.frame(height: space.size.height)
        }
    }
}

struct ProxyNodes: View {
    @Environment(\.appLanguage) private var lang
    let proxy: NetworkProxy
    let profile: ProxyProfile
    @Binding var picked: String
    @Binding var presented: Bool
    @ViewState private var filter = ""
    @FocusState private var focused: Bool

    var body: some View {
        let group = proxy.selector(named: picked)
        let list = ProxyNodeList(profile: profile, group: group,
                                 measured: Set(proxy.delays.keys).union(proxy.pendingTests))
        let selected = group.map(proxy.choice)
        let rows = list.matching(filter)
        let firstOutside = rows.first(where: list.outside.contains)
        let listHeight = CGFloat(max(1, list.names.count)) * 32 + (list.outside.isEmpty ? 0 : 24)
        let maxHeight: CGFloat = 9 * 32
        VStack(alignment: .leading, spacing: 6) {
            header(group, count: list.names.count)
            if let group, !list.policies.isEmpty {
                policyMenu(group, policies: list.policies, selected: selected)
            }
            if list.searchable {
                LibrarySearchField(label: "Filter nodes", prompt: "Filter nodes", text: $filter, focused: $focused)
            }
            Hairline()
            ScrollViewReader { scroll in
                DetailScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if rows.isEmpty {
                            Text(lang.text("No matching results")).foregroundStyle(.secondary).padding(.vertical, 8)
                        }
                        ForEach(rows, id: \.self) { name in
                            VStack(alignment: .leading, spacing: 0) {
                                if name == firstOutside {
                                    Text(lang.text("Outside this group")).font(.caption).foregroundStyle(.secondary)
                                        .frame(height: 24)
                                }
                                row(name, in: list.selectable.contains(name) ? group : nil, selected: name == selected)
                            }
                            .id(name)
                        }
                    }
                    // macOS overlay scrollers appear on top of the trailing unit.
                    .padding(.trailing, listHeight > maxHeight ? 10 : 0)
                }
                // Keep the popover still while typing, and scroll only the rows.
                .frame(height: min(maxHeight, listHeight))
                .scrollBounceBehavior(.basedOnSize)
                .onChange(of: filter, initial: true) { _, query in
                    if query.isEmpty, let selected, rows.contains(selected) {
                        scroll.scrollTo(selected, anchor: .center)
                    } else if let first = rows.first {
                        scroll.scrollTo(first, anchor: .top)
                    }
                }
                .id(group?.name)
            }
        }
        .padding(14).frame(width: 360)
        .onChange(of: group?.name) { _, _ in filter = "" }
    }

    private func policyMenu(_ group: ProxyGroup, policies: [String], selected: String?) -> some View {
        let active = selected.flatMap { policies.contains($0) ? $0 : nil }
        let policy = active.map(lang.proxyLabel) ?? lang.text("Manual selection")
        return HStack(spacing: 8) {
            Image(systemName: "signpost.right").frame(width: 18)
            Text(lang.text("Routing policy"))
            Spacer(minLength: 4)
            InlineValueMenu(title: lang.text("Routing policy"), value: policy) {
                ForEach(policies, id: \.self) { item in
                    Button {
                        if item != active, proxy.choose(item, in: group, from: profile) == nil { return }
                        presented = false
                    } label: {
                        if item == active { Label(lang.proxyLabel(item), systemImage: "checkmark") }
                        else { Text(verbatim: lang.proxyLabel(item)) }
                    }
                }
            }
            .disabled(proxy.locked)
        }
        .frame(minHeight: 32)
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
                    let selectors = proxy.selectors
                    Picker(lang.text("Policy group"), selection: Binding(get: { group.name }, set: { name in
                        guard let choice = selectors.first(where: { $0.name == name }),
                              proxy.offers(choice, from: profile) else { return }
                        picked = name
                    })) {
                        ForEach(selectors) { Text(verbatim: $0.name).tag($0.name) }
                    }.labelsHidden().pickerStyle(.inline)
                }
            }
            NodeTestControl(proxy: proxy)
        }.frame(height: 30)
    }

    private func row(_ name: String, in group: ProxyGroup?, selected: Bool) -> some View {
        HStack(spacing: 6) {
            Button {
                if let group, !selected, proxy.choose(name, in: group, from: profile) == nil { return }
                presented = false
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: selected ? "checkmark.circle.fill" : group == nil ? "minus" : "circle")
                        .font(.system(size: 13.5)).frame(width: 18)
                        .foregroundStyle(selected ? Color.accentColor : .secondary)
                        .accessibilityHidden(true)
                    Text(verbatim: lang.proxyLabel(name)).font(.body)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                }.frame(minHeight: 32).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(name).disabled(proxy.locked || group == nil)
            .accessibilityAddTraits(selected ? [.isSelected] : [])
            Button { proxy.testNodes(only: name, from: profile) } label: {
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
    private static let fast = AppPalette.dynamic(light: (0, 217, 104), dark: (58, 249, 138))
    let result: MihomoController.Delay
    let lang: AppLanguage
    var compactFont: Font?
    var pending = false

    private func compactColor(_ milliseconds: Int) -> Color {
        switch milliseconds {
        case ..<100: Self.fast
        case ...300: .secondary
        default: AppPalette.amber
        }
    }

    var body: some View {
        Group {
            switch result {
            case .milliseconds(let ms):
                if compactFont != nil {
                    Text(verbatim: result.label(lang)).foregroundStyle(compactColor(ms))
                } else {
                    HStack(spacing: 5) {
                        if pending {
                            ProgressView().controlSize(.mini)
                        } else {
                            Circle().fill(ms > 300 ? AppPalette.amber : AppPalette.emerald).frame(width: 6, height: 6)
                        }
                        Text(verbatim: lang.number(ms) + " ms")
                    }
                }
            case .timeout:
                Text(verbatim: result.label(lang)).foregroundStyle(AppPalette.amber)
            case .error:
                Text(verbatim: result.label(lang)).foregroundStyle(AppPalette.coral)
            }
        }
        .font(compactFont ?? .callout).monospacedDigit()
        .lineLimit(1).fixedSize()
    }
}

extension NetworkProxy.UsagePhase {
    var label: String {
        switch self {
        case .idle: "Refresh usage"
        case .loading: "Checking…"
        case .updated: "Refreshed"
        case .unavailable: "No usage data"
        case .failed: "Refresh failed"
        }
    }
}

private struct SubscriptionUsageButton: View {
    @Environment(\.appLanguage) private var lang
    let proxy: NetworkProxy
    let profileID: UUID

    var body: some View {
        let phase = proxy.usagePhase(for: profileID)
        let hint = lang.text("Refresh subscription usage without changing nodes or rules.")
        HeaderIconButton { proxy.refreshUsage(profileID) } label: {
            switch phase {
            case .idle: RefreshGlyph(placement: .toolbar)
            case .loading: ProgressView().controlSize(.mini)
            case .updated: Image(systemName: "checkmark")
            case .unavailable: Image(systemName: "info.circle")
            case .failed: Image(systemName: "exclamationmark.triangle").foregroundStyle(AppPalette.amber)
            }
        }
        .fixedSize()
        .disabled(proxy.locked || proxy.refreshingUsage != nil)
        .accessibilityLabel(lang.text("Refresh usage"))
        .accessibilityValue(phase == .idle ? "" : lang.text(phase.label))
        .help(phase == .idle ? hint : lang.text(phase.label))
    }
}
