import SwiftUI
import ServiceManagement
import ConcertinoCore

enum NetworkAccess: String, Identifiable {
    case system, tun, restart
    var id: String { rawValue }
    @MainActor func apply(to proxy: NetworkProxy) {
        switch self {
        case .system: proxy.system(true)
        case .tun: proxy.tunnel(true)
        case .restart: proxy.restart()
        }
    }

    var title: String {
        switch self {
        case .system: "Use Concertino as the system proxy?"
        case .tun: "Enable TUN?"
        case .restart: "Restart Mihomo?"
        }
    }
    var detail: String {
        switch self {
        case .system: "Concertino will handle HTTP, HTTPS and SOCKS on this network. Turning it off restores the previous settings."
        case .tun: "macOS will request administrator access. TUN routes traffic from apps that ignore the system proxy. Turn off other tunnels first."
        case .restart: "Connections may pause briefly. Your profile, mode and node selection will stay the same."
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
            Button(lang.text(operation == .restart ? "Restart core" : "Enable")) { operation.apply(to: proxy) }
            Button(lang.text("Cancel"), role: .cancel) {}
        } message: { operation in Text(lang.text(operation.detail)) }
    }

    private func connection(_ profile: ProxyProfile) -> some View {
        SectionCard(padding: wide ? DesignTokens.cardPadding : 12,
                    accentTint: proxy.running ? AppPalette.cobalt : nil) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 14) {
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
                        SummaryLabel(text: "Mihomo · " + lang.text(proxy.preparingUpdate ? "Verifying update…" :
                                                                     proxy.running ? "Running" : "Stopped"),
                                     dot: proxy.running ? AppPalette.emerald : .secondary)
                    }
                    Spacer(minLength: 0)
                    Button {
                        if proxy.ownsSystemProxy { confirm = .restart }
                        else { proxy.restart() }
                    } label: {
                        Label(lang.text(proxy.running ? "Restart core" : "Start core"),
                              systemImage: proxy.running ? "arrow.clockwise" : "play.fill")
                            .font(.callout.weight(.medium)).lineLimit(1)
                    }
                    .buttonStyle(InlineActionStyle(inset: 12))
                    .fixedSize()
                    .disabled(proxy.locked || proxy.tunEnabled || (proxy.ownsSystemProxy && !proxy.systemMatches))
                    .help(lang.text(proxy.tunEnabled ? "Turn off TUN before restarting Mihomo." :
                        proxy.running ? "Restart core" : "Start Mihomo without changing system settings."))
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
                    if $0 { confirm = .tun } else { proxy.tunnel(false) }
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
                    Hairline()
                    policyMenu(group, policies: list.policies, selected: selected)
                }
                if expanded && canExpand {
                    LibrarySearchField(label: "Filter nodes", prompt: "Filter nodes", text: $filter, focused: $focused)
                        .padding(.bottom, 10)
                }
                Hairline()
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
        return Menu {
            ForEach(policies, id: \.self) { policy in
                Button {
                    if policy != active { proxy.choose(policy, in: group) }
                } label: {
                    if policy == active { Label(lang.proxyLabel(policy), systemImage: "checkmark") }
                    else { Text(verbatim: lang.proxyLabel(policy)) }
                }
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "arrow.triangle.branch").frame(width: 18)
                Text(lang.text("Routing policy"))
                Spacer(minLength: 4)
                Text(verbatim: active.map(lang.proxyLabel) ?? lang.text("Manual selection"))
                    .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                Image(systemName: "chevron.down").font(.caption2).frame(width: 18).foregroundStyle(.secondary)
            }
            .frame(minHeight: 38).contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(TextActionStyle()).menuIndicator(.hidden)
        .disabled(proxy.locked)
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
                Menu {
                    Picker(lang.text("Policy group"), selection: Binding(get: { group.name }, set: { picked = $0 })) {
                        ForEach(proxy.selectors) { Text(verbatim: $0.name).tag($0.name) }
                    }.labelsHidden().pickerStyle(.inline)
                } label: {
                    HStack(spacing: 5) {
                        Text(verbatim: group.name).lineLimit(1).truncationMode(.middle)
                        Image(systemName: "chevron.down").font(.caption2).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 7).frame(minHeight: 26)
                }
                .menuStyle(.button).buttonStyle(TextActionStyle()).menuIndicator(.hidden)
                .accessibilityLabel(lang.text("Policy group")).accessibilityValue(group.name)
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
            .buttonStyle(TextActionStyle())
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

struct ProxySettingsButton: View {
    @Environment(\.appLanguage) private var lang
    let proxy: NetworkProxy
    @ViewState private var shown = false

    var body: some View {
        HeaderIconButton { shown = true } label: { Image(systemName: "slider.horizontal.3") }
            .help(lang.text("Mihomo settings")).accessibilityLabel(lang.text("Mihomo settings"))
            .disabled(proxy.locked)
            .popover(isPresented: $shown) {
                EngineOptions(proxy: proxy, port: String(proxy.library.port), start: proxy.library.startOnLaunch,
                              resume: proxy.resumesProxy, keepLocal: proxy.library.compatibilityPort != nil)
            }
    }

    private struct EngineOptions: View {
        @Environment(\.appLanguage) private var lang
        @Environment(\.dismiss) private var dismiss
        let proxy: NetworkProxy
        @ViewState var port: String
        @ViewState var start: Bool
        @ViewState var resume: Bool
        @ViewState var keepLocal: Bool
        @ViewState private var loginStatus = ProxyBackground.Item.login.status
        @ViewState private var agentStatus = ProxyBackground.Item.proxy.status
        @ViewState private var serviceError = false
        @ViewState private var connected = false
        @ViewState private var checkingService = false
        @ViewState private var installed: String?
        @ViewState private var checking = false
        @ViewState private var check: ReleaseCheck?
        @ViewState private var confirm = false

        private var canInstall: Bool {
            proxy.running && !proxy.tunEnabled && !proxy.locked && (!proxy.ownsSystemProxy || proxy.systemMatches) &&
                port == String(proxy.library.port) && start == proxy.library.startOnLaunch &&
                resume == proxy.resumesProxy && keepLocal == (proxy.library.compatibilityPort != nil)
        }

        private func refreshService() {
            loginStatus = ProxyBackground.Item.login.status
            agentStatus = ProxyBackground.Item.proxy.status
            connected = false
            guard !checkingService, agentStatus == .enabled else { return }
            checkingService = true
            Task {
                let ok = await Task.detached { ProxyBackground.connect() }.value
                agentStatus = ProxyBackground.Item.proxy.status
                connected = ok && agentStatus == .enabled
                checkingService = false
            }
        }

        private func systemOption(_ item: ProxyBackground.Item, title: String) -> some View {
            let status = item == .login ? loginStatus : agentStatus
            return Toggle(lang.text(title), isOn: Binding(get: {
                status == .enabled || status == .requiresApproval
            }, set: { enabled in
                serviceError = false
                checkingService = true
                Task {
                    do { try await Task.detached { try item.set(enabled) }.value }
                    catch { serviceError = true }
                    checkingService = false
                    refreshService()
                    if item == .proxy && agentStatus != .enabled && !proxy.legacyHandoff { resume = false }
                }
            }))
            .toggleStyle(AppSwitchStyle(labeled: true))
            .disabled(checkingService || proxy.locked)
        }

        private var backgroundOptions: some View {
            VStack(alignment: .leading, spacing: 5) {
                systemOption(.login, title: "Open Concertino at login")
                systemOption(.proxy, title: "Background proxy service")
                if loginStatus == .requiresApproval || agentStatus == .requiresApproval {
                    Button(lang.text("Allow in Login Items & Extensions")) { SMAppService.openSystemSettingsLoginItems() }
                        .buttonStyle(TextActionStyle(color: .accentColor))
                } else if serviceError || (agentStatus == .enabled && !connected && !checkingService) {
                    Text(lang.text("Check Concertino in Login Items & Extensions."))
                        .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(lang.text("Uses your account’s network permissions. TUN always asks separately."))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .onAppear(perform: refreshService)
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                refreshService()
            }
        }

        private var releaseMessage: String {
            switch check {
            case .available(let version):
                return lang.text("Mihomo v%@ is available. Tested versions come with Concertino.", version)
            case .current:
                return installed.flatMap { MihomoFiles.builds[$0] } == MihomoFiles.version ?
                    lang.text("You’re up to date!") : lang.text("Update available")
            case .rateLimited: return lang.text("GitHub rate limit reached. Try again later.")
            case .noPublicRelease, .failed: return lang.text("Couldn’t check for updates")
            case nil: return ""
            }
        }

        private var updates: some View {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text("Mihomo").font(.headline)
                    if let installed, let version = MihomoFiles.builds[installed] {
                        Text(verbatim: version).font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 5)
                    Button(lang.text(checking ? "Checking…" : "Check for Updates")) {
                        checking = true
                        check = nil
                        Task {
                            check = await ReleaseCheck.checkMihomo()
                            checking = false
                        }
                    }
                    .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 12))
                    .disabled(checking || proxy.locked)
                }
                if check != nil {
                    Text(verbatim: releaseMessage).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let installed, installed != MihomoFiles.official {
                        if proxy.tunEnabled {
                            Text(lang.text("Turn off TUN before restarting Mihomo.")).font(.callout)
                        } else if proxy.running {
                            Button(lang.text("Install official build %@", MihomoFiles.version)) { confirm = true }
                                .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 12))
                                .disabled(!canInstall)
                        }
                    }
                }
            }
            .task(id: proxy.revision) {
                let file = proxy.files.binary
                let hash = await Task.detached(priority: .utility) { MihomoFiles.fingerprint(file) }.value
                if !Task.isCancelled { installed = hash }
            }
            .confirmationDialog(lang.text("Install official build %@", MihomoFiles.version), isPresented: $confirm,
                                titleVisibility: .visible) {
                Button(lang.text("Install and restart")) {
                    guard canInstall else { return }
                    dismiss()
                    proxy.restart(update: true)
                }
                Button(lang.text("Cancel"), role: .cancel) {}
            } message: {
                Text(lang.text("Concertino will test the new core before restarting. Connections may pause briefly. If verification fails, the current core will be restored."))
            }
        }

        var body: some View {
            VStack(alignment: .leading, spacing: 10) {
                updates
                Divider()
                HStack {
                    Text(lang.text("HTTP and SOCKS port"))
                    Spacer()
                    if proxy.running || proxy.ownsSystemProxy {
                        Text(verbatim: port).monospacedDigit().foregroundStyle(.secondary)
                    } else {
                        TextField("17897", text: $port).frame(width: 68).textFieldStyle(.roundedBorder)
                            .accessibilityLabel(lang.text("HTTP and SOCKS port"))
                    }
                }.frame(minHeight: 26)
                Toggle(lang.text("Start Mihomo with Concertino"), isOn: $start)
                    .toggleStyle(AppSwitchStyle(labeled: true))
                    .disabled(proxy.current == nil)
                if proxy.legacyHandoff, let existing = proxy.library.existingProxy {
                    Toggle(lang.text("Resume system proxy on port %@", String(existing.port)), isOn: $resume)
                        .toggleStyle(AppSwitchStyle(labeled: true))
                        .disabled(!start || proxy.current == nil)
                } else {
                    if connected || resume {
                        Toggle(lang.text("Resume proxy on this network"), isOn: $resume)
                            .toggleStyle(AppSwitchStyle(labeled: true))
                            .disabled(!start || (!resume && (!connected || !proxy.systemMatches)))
                            .help(lang.text("Enable the system proxy first. Turning it off also cancels automatic resumption."))
                    }
                    if let existing = proxy.library.existingProxy, existing.parked == nil {
                        Toggle(lang.text("Keep local port %@", String(existing.port)), isOn: $keepLocal)
                            .toggleStyle(AppSwitchStyle(labeled: true))
                            .help(lang.text("For apps with a fixed proxy address. Only listens on this Mac."))
                        if keepLocal && proxy.library.compatibilityPort != nil && proxy.running && proxy.listeningCompatibilityPort == nil {
                            Text(lang.text("Port %@ is in use.", String(existing.port)))
                                .font(.caption).foregroundStyle(.orange)
                        }
                    }
                }
                Divider()
                backgroundOptions
                HStack {
                    if proxy.running && !proxy.ownsSystemProxy && !proxy.tunEnabled {
                        Button(lang.text("Stop core")) {
                            dismiss()
                            proxy.stop()
                        }
                        .disabled(proxy.locked).help(lang.text("Stop Mihomo"))
                    }
                    Spacer()
                    Button(lang.text("Save")) {
                        guard let value = Int(port) else { return }
                        proxy.configure(port: value, startOnLaunch: start, resume: resume, keepLocal: keepLocal)
                        dismiss()
                    }.keyboardShortcut(.defaultAction).disabled(proxy.locked || !(1024...65535).contains(Int(port) ?? 0))
                }
            }.padding(18).frame(width: 344)
        }
    }
}
