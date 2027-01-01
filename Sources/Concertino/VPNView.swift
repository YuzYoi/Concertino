import SwiftUI
import ConcertinoCore

/// Keep the cards mounted when the window crosses the split. A second copy of
/// the VPS card would restart its live readings and lose an open editor.
struct ProxyPageLayout: Layout {
    let pane: CGFloat
    let gap: CGFloat
    let showsTraffic: Bool

    // The controls need room for all three modes, and the traffic chart needs
    // both sets of selectors plus the two sets of transfer readings.
    var controlsWidth: CGFloat? {
        let usable = DetailLayout.contentWidth(in: pane) - gap
        guard usable >= 420 + 660 else { return nil }
        return min(570, usable - 660, (usable * 0.39).rounded())
    }

    var dashboardPane: CGFloat {
        controlsWidth.map { $0 + 2 * DetailLayout.pageInset } ?? pane
    }

    var vpsPane: CGFloat {
        guard let controlsWidth else { return pane }
        return showsTraffic ? dashboardPane : pane - controlsWidth - gap
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? DetailLayout.contentWidth(in: pane)
        return arrange(width: width, subviews: subviews)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        _ = arrange(width: bounds.width, subviews: subviews, origin: bounds.origin)
    }

    private func arrange(width: CGFloat, subviews: Subviews, origin: CGPoint? = nil) -> CGSize {
        let side = controlsWidth.flatMap { width >= $0 + gap ? $0 : nil }
        var leading: CGFloat = 0, trailing: CGFloat = 0
        for (index, card) in subviews.enumerated() {
            // In a single column VPS follows the rules. With no traffic to
            // display, it can use the space beside the connection controls.
            let left = index == 0 || (showsTraffic && index == subviews.count - 1)
            let right = side != nil && !left
            let x = right ? (side ?? 0) + gap : 0
            // Let the plot use the height of both controls. Its minimum still
            // wins if the connection has no profile or diagnostics wrap.
            let plot = right && index == 1 && showsTraffic && leading > gap
            let proposal = ProposedViewSize(width: right ? width - x : side ?? width,
                                            height: plot ? leading - gap : nil)
            let height = card.sizeThatFits(proposal).height
            let y = right ? trailing : leading
            if let origin {
                card.place(at: CGPoint(x: origin.x + x, y: origin.y + y), anchor: .topLeading, proposal: proposal)
            }
            guard height > 0 else { continue }
            if right { trailing = y + height + gap } else { leading = y + height + gap }
        }
        return CGSize(width: width, height: max(0, max(leading, trailing) - gap))
    }
}

struct NetworkVPNView: View {
    @Environment(\.detailLayout) private var pageLayout
    @Environment(\.appLanguage) private var lang
    let tab: NetworkTab
    @ObservedObject var store: VPSStore
    private var proxy: NetworkProxy { store.network }
    let preferences: VPNPreferences
    let visible: Bool
    var availableWidth: CGFloat = 0
    @ViewState private var status: VPNStatus?
    @ViewState private var routes: [VPNRoute]?
    @ViewState private var checking = true
    @ViewState private var showingConnections = false
    @ViewState private var paused = false
    @ViewState private var connectionCount: Int?
    @ViewState private var connections: [MihomoConnection]?
    @ViewState private var ruleSample: RuleConnectionSample?
    @ViewState private var sampledAt = Date()
    @ViewState private var confirmCoreReconnect: MihomoRelease?

    private var showsTraffic: Bool {
        preferences.showsAppTraffic(hasProfile: proxy.current != nil, managed: store.managed)
    }

    private var showsSystemVPN: Bool {
        preferences.source == .system || status?.connected?.isEmpty == false
    }

    private struct Poll: Equatable {
        let visible: Bool
        let preferences: VPNPreferences
        let revision: Int
        let managed: Bool
        let showsTraffic: Bool
        let details: Bool
        let paused: Bool
        let targets: UUID?
    }

    var body: some View {
        let visible = visible && tab == .proxy
        let targets = visible && !showingConnections ? store.liveTargets : nil
        VStack(alignment: .leading, spacing: pageLayout.gap) {
            if let phase = proxy.corePhase {
                SectionCard { MihomoDownload.progress(phase, in: lang, cancel: proxy.cancelCoreDownload) }
            } else if let failure = proxy.failure {
                SectionCard {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                        Text(lang.text(failure.message)).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        if failure == .coreRequired {
                            Button(lang.text("Download Mihomo")) { proxy.installCore() }
                                .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 10, minimumHeight: 25))
                                .fixedSize().disabled(proxy.locked)
                        } else if failure == .coreInUse, let release = proxy.pendingCoreUpdate,
                                  proxy.running, !proxy.tunEnabled {
                            Button(lang.text("Update and reconnect")) { confirmCoreReconnect = release }
                                .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 10, minimumHeight: 25))
                                .fixedSize().disabled(proxy.locked)
                        } else if let recovery = TunnelRecovery(failure) {
                            Button(lang.text(recovery.actionTitle)) { recovery.apply(to: proxy) }
                                .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 10, minimumHeight: 25))
                                .fixedSize().disabled(proxy.locked)
                        }
                        if !proxy.damaged {
                            Button { proxy.clearFailure() } label: { Image(systemName: "xmark") }
                                .buttonStyle(.plain).accessibilityLabel(lang.text("Close"))
                        }
                    }.font(.callout)
                }
            }
            if tab == .profiles {
                ProxyProfilesView(proxy: proxy, availableWidth: availableWidth)
            } else if tab == .rules {
                ProxyRulesView(proxy: proxy)
            } else {
                let layout = ProxyPageLayout(pane: availableWidth, gap: pageLayout.gap, showsTraffic: showsTraffic)
                layout {
                    ProxyDashboard(proxy: proxy, status: status, availableWidth: layout.dashboardPane)
                    if showsTraffic {
                        SectionCard(padding: 13) {
                            ProxyTrafficPanel(monitor: proxy.trafficMonitor)
                                .padding(.bottom, 10)
                            diagnostics
                        }
                        if visible, !showingConnections, let ruleSample {
                            LiveRuleConnections(sample: ruleSample)
                        }
                    } else if showsSystemVPN {
                        SectionCard(padding: 13) { diagnostics }
                    }
                    NetworkVPSView(store: store, traffic: store.traffic, visible: visible && !showingConnections,
                                   availableWidth: layout.vpsPane)
                        .id(NetworkAnchor.vps)
                }
            }
        }
        .sheet(isPresented: $showingConnections, onDismiss: {
            paused = false
            connections = nil
        }) {
            NetworkConnectionsSheet(rows: connections, checking: checking, sampledAt: sampledAt, paused: $paused)
        }
        .alert(lang.text("Update while the proxy is in use?"),
               isPresented: Binding(get: { confirmCoreReconnect != nil }, set: { if !$0 { confirmCoreReconnect = nil } }),
               presenting: confirmCoreReconnect) { release in
            Button(lang.text("Cancel"), role: .cancel) {}
            Button(lang.text("Update and reconnect")) {
                guard proxy.running, !proxy.tunEnabled, !proxy.locked,
                      proxy.pendingCoreUpdate == release else { return }
                proxy.restart(update: release, allowReconnect: true)
            }
        } message: { _ in
            Text(lang.text("New connections stay online through a temporary proxy. Active chats and downloads may disconnect briefly."))
        }
        .onChange(of: preferences) { _, _ in
            connections = nil
            routes = nil
            connectionCount = nil
            ruleSample = nil
            paused = false
        }
        .onChange(of: proxy.revision) { _, _ in
            // A frozen sample must never carry over to a different route.
            connections = nil
            routes = nil
            connectionCount = nil
            ruleSample = nil
            paused = false
        }
        .task(id: Poll(visible: visible, preferences: preferences, revision: proxy.revision,
                       managed: store.managed, showsTraffic: showsTraffic, details: showingConnections,
                       paused: paused && showingConnections, targets: targets?.id)) {
            let details = visible && showingConnections && showsTraffic
            guard !Task.isCancelled else { return }
            if !visible || details || !showsTraffic { ruleSample = nil }
            guard !(details && paused) else { return }
            if !details {
                paused = false
                connections = nil
                if !visible || !showsTraffic {
                    connectionCount = nil
                    routes = nil
                }
            }
            checking = routes == nil || details
            guard visible else { return }
            var profile: VPSRouteProfileRevision?
            if preferences.source == .mihomo {
                do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
            }
            while !Task.isCancelled {
                let network = await Task.detached(priority: .utility) { VPNStatus.read() }.value
                guard !Task.isCancelled else { return }
                if status != network { status = network }
                if targets != nil || (preferences.source == .automatic && store.managed) {
                    profile = await VPSDiagnostics.routeProfileRevision(store.probe, after: profile)
                }
                guard !Task.isCancelled else { return }
                // One socket table serves both app ownership and the visible VPS routes.
                let peers = targets?.peers ?? []
                let readApps = showsTraffic && (preferences.source != .automatic || store.managed)
                let sockets = readApps || !peers.isEmpty ? await VPSDiagnostics.connections(to: peers) : nil
                guard !Task.isCancelled else { return }
                var sample: VPSApplicationSnapshot?
                if showsTraffic {
                    let path = preferences.trafficSocket(controller: profile?.controllerSocket, managed: store.managed)
                    let controller = details ? nil : MihomoController.local(configured: path)
                    sample = await preferences.applications(sockets: sockets, controller: profile?.controllerSocket,
                                                           managed: store.managed, includeDetails: details,
                                                           includeRuleMatches: controller != nil,
                                                           outbounds: proxy.trafficMonitor.outbounds)
                    guard !Task.isCancelled else { return }
                    if let sample, let controller, controller.isCurrent {
                        let next = RuleConnectionSample(controller: controller, matches: sample.ruleMatches)
                        if ruleSample != next { ruleSample = next }
                    } else {
                        ruleSample = nil
                    }
                    if connectionCount != sample?.count { connectionCount = sample?.count }
                    proxy.trafficMonitor.supplement(sample?.totals)
                    if details {
                        sampledAt = Date()
                        connections = sample?.details
                    }
                    let next = sample.map { VPNRoute.group($0.applicationsByRoute) }
                    if routes != next { routes = next }
                }
                if let targets, let profile {
                    store.observe(targets, profile: profile, sockets: sockets, applications: sample)
                }
                checking = false
                do { try await Task.sleep(for: .seconds(sample != nil || targets != nil ? 2 : 5)) } catch { return }
            }
        }
    }

    @ViewBuilder private var diagnostics: some View {
        if showsTraffic {
            HStack(alignment: .top, spacing: 12) {
                Group {
                    if let routes, !routes.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(routes) { route in
                                ActiveVPNRow(route: route).equatable()
                            }
                        }
                        .accessibilityElement(children: .contain)
                        .accessibilityLabel(lang.text("App traffic"))
                    } else if checking {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(lang.text(routes != nil ? "No apps using proxy routes." :
                             preferences.source == .mihomo ? "Cannot read this socket. Check the path and client settings." :
                             "No compatible local controller detected."))
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                Button {
                    checking = true
                    showingConnections = true
                } label: {
                    HStack(spacing: 6) {
                        Text(lang.text("Connections"))
                        if let connectionCount {
                            Text(verbatim: lang.number(connectionCount)).foregroundStyle(.secondary).monospacedDigit()
                        }
                        Image(systemName: "chevron.right").font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(InlineActionStyle(appearance: .plain, inset: 6, minimumHeight: 28))
                .fixedSize().padding(.trailing, -5)
                .help(lang.text("Show active proxy and direct connections"))
            }
        }
        if showsSystemVPN {
            statusRow("System VPN", status?.vpnLabel(in: lang))
                .padding(.top, showsTraffic ? 18 : 0)
                .help(lang.text("macOS may omit app-managed tunnels."))
        }
    }

    private func statusRow(_ label: String, _ detail: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(lang.text(label)).font(.body).fixedSize()
            Spacer(minLength: 0)
            Text(verbatim: detail ?? "—").foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct VPNRoute: Identifiable, Equatable {
    let name: String
    let apps: [String]
    var id: String { name }

    // A change in throughput should not reshuffle the visible icons.
    static func group(_ applications: [String: Set<String>]) -> [VPNRoute] {
        applications.compactMap { name, paths in
            paths.isEmpty ? nil : VPNRoute(name: name, apps: paths.sorted())
        }.sorted { $0.name < $1.name }
    }
}

private struct ActiveVPNRow: View, Equatable {
    let route: VPNRoute

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 7) {
                Circle().fill(AppPalette.emerald).frame(width: 6, height: 6)
                Text(verbatim: route.name).font(.callout).lineLimit(1)
                    .truncationMode(.middle).help(route.name)
                    .frame(maxWidth: 172, alignment: .leading).fixedSize(horizontal: true, vertical: false)
            }
            .layoutPriority(1)
            ViewThatFits(in: .horizontal) {
                applications(labeled: true).fixedSize()
                ScrollView(.horizontal, showsIndicators: false) {
                    applications(labeled: false)
                }
                .frame(height: 26)
            }
            .frame(minWidth: 66, maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 28)
    }

    private func applications(labeled: Bool) -> some View {
        HStack(spacing: labeled ? 14 : 10) {
            ForEach(route.apps, id: \.self) { path in
                RouteAppLabel(path: path, labeled: labeled).equatable()
            }
        }
    }
}

private struct RouteAppLabel: View, Equatable {
    let path: String
    let labeled: Bool

    var body: some View {
        let name = FileManager.default.displayName(atPath: path)
        let title = name.hasSuffix(".app") ? String(name.dropLast(4)) : name
        HStack(spacing: 5) {
            Image(nsImage: AppIconCache.icon(for: path))
                .resizable().scaledToFit().frame(width: 17, height: 17)
            if labeled { Text(verbatim: title).font(.caption).lineLimit(1) }
        }
        .help(title).accessibilityElement(children: .ignore).accessibilityLabel(title)
    }
}
