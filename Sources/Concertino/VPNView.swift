import SwiftUI
import ConcertinoCore

struct NetworkVPNView: View {
    @Environment(\.appLanguage) private var lang
    @EnvironmentObject private var app: AppStore
    @ObservedObject var store: VPSStore
    private var proxy: NetworkProxy { store.network }
    private var advisor: RouteAdvisor { store.advisor }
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
    @ViewState private var sampledAt = Date()
    @ViewState private var traffic = ProxyTrafficHistory()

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
    }

    var body: some View {
        let visible = visible && app.networkTab == .proxy
        VStack(alignment: .leading, spacing: DetailLayout.pageSpacing) {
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
            if app.networkTab == .profiles {
                ProxyProfilesView(proxy: proxy, availableWidth: availableWidth)
            } else if app.networkTab == .rules {
                ProxyRulesView(proxy: proxy)
            } else {
                ProxyDashboard(proxy: proxy, status: status, availableWidth: availableWidth)
                if showsTraffic || showsSystemVPN {
                    SectionCard(padding: 13) {
                        HStack(spacing: 8) {
                            CardIcon(kind: .rhythm, color: AppPalette.ocean)
                            Text(lang.text("Network diagnostics")).font(AppTypography.sectionTitle)
                                .accessibilityAddTraits(.isHeader)
                            Spacer(minLength: 0)
                            if advisor.automatic {
                                SummaryLabel(text: lang.text("Automatic"), dot: AppPalette.emerald)
                            }
                        }.frame(minHeight: 22).padding(.bottom, 12)
                        diagnostics
                    }
                }
            }
        }
        .sheet(isPresented: $showingConnections, onDismiss: {
            paused = false
            connections = nil
        }) {
            NetworkConnectionsSheet(rows: connections, checking: checking, sampledAt: sampledAt, paused: $paused)
        }
        .onChange(of: proxy.revision) { _, _ in
            // A frozen sample must never carry over to a different route.
            connections = nil
            paused = false
            traffic = ProxyTrafficHistory()
        }
        .onChange(of: preferences) { _, _ in traffic = ProxyTrafficHistory() }
        .onChange(of: store.managed) { _, _ in traffic = ProxyTrafficHistory() }
        .task(id: Poll(visible: visible, preferences: preferences, revision: proxy.revision,
                       managed: store.managed, showsTraffic: showsTraffic, details: showingConnections,
                       paused: paused && showingConnections)) {
            let details = visible && showingConnections && showsTraffic
            guard !Task.isCancelled, !(details && paused) else { return }
            if !details {
                paused = false
                connections = nil
                connectionCount = nil
                routes = nil
            }
            checking = true
            guard visible else {
                traffic = ProxyTrafficHistory()
                return
            }
            var last: VPSApplicationSnapshot?
            var profile: VPSRouteProfileRevision?
            if preferences.source == .mihomo {
                do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
            }
            if !details, showsTraffic && !advisor.automatic && !Task.isCancelled {
                advisor.load(preferences)
            }
            while !Task.isCancelled {
                let network = await Task.detached(priority: .utility) { VPNStatus.read() }.value
                guard !Task.isCancelled else { return }
                if status != network { status = network }
                if preferences.source == .automatic && store.managed {
                    profile = await VPSDiagnostics.routeProfileRevision(store.probe, after: profile)
                }
                guard !Task.isCancelled else { return }
                if showsTraffic {
                    let inactive = preferences.source == .automatic && !store.managed
                    let sockets = inactive ? nil : await VPSDiagnostics.connections(to: [])
                    guard !Task.isCancelled else { return }
                    let sample = await preferences.applications(sockets: sockets, controller: profile?.controllerSocket,
                                                               managed: store.managed, includeDetails: details)
                    guard !Task.isCancelled else { return }
                    connectionCount = sample?.count
                    traffic.record(sample?.totals)
                    if details {
                        sampledAt = Date()
                        connections = sample?.details
                    }
                    routes = sample.map { VPNRoute.group($0.rates(since: last)) }
                    last = sample
                }
                checking = false
                do { try await Task.sleep(for: .seconds(last == nil ? 5 : 2)) } catch { return }
            }
        }
    }

    @ViewBuilder private var diagnostics: some View {
        if showsTraffic {
            VStack(alignment: .leading, spacing: 10) {
                if traffic.totals != nil {
                    ProxyTrafficChart(history: traffic)
                }
                HStack {
                    Text(lang.text("App traffic")).font(AppTypography.sectionTitle)
                    Spacer(minLength: 6)
                    Button {
                        checking = true
                        showingConnections = true
                    } label: {
                        HStack(spacing: 7) {
                            Text(lang.text("Connections"))
                            if let connectionCount {
                                Text(verbatim: lang.number(connectionCount)).foregroundStyle(.secondary).monospacedDigit()
                            }
                        }
                    }
                    .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 12, minimumHeight: 26))
                    .help(lang.text("Show active proxy and direct connections"))
                }
                if let routes, !routes.isEmpty {
                    ActiveVPNCard(nodes: routes)
                } else if checking {
                    ProgressView().controlSize(.small)
                } else {
                    Text(lang.text(routes != nil ? "No apps using proxy routes." :
                         preferences.source == .mihomo ? "Cannot read this socket. Check the path and client settings." :
                         "No compatible local controller detected."))
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if !(store.managed && preferences.source == .automatic && proxy.current?.mode == .direct) {
                Hairline().padding(.vertical, 12)
                RouteAdvisorView(advisor: advisor, preferences: preferences)
                    .disabled(proxy.busy || proxy.testing)
                    .onDisappear { advisor.cancelRead() }
                    .onChange(of: visible) { _, active in if !active { advisor.cancelRead() } }
            }
        }
        if showsSystemVPN {
            if showsTraffic { Hairline().padding(.vertical, 12) }
            statusRow("System VPN", status?.vpnLabel(in: lang))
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

struct VPNRoute: Identifiable {
    let name: String
    let apps: [VPSApplicationRate]
    var download: Double { apps.reduce(0) { $0 + $1.rate.download } }
    var upload: Double { apps.reduce(0) { $0 + $1.rate.upload } }
    var id: String { name }

    static func group(_ applications: [String: [String: VPSByteRate]]) -> [VPNRoute] {
        applications.compactMap { name, appMap -> VPNRoute? in
            guard !appMap.isEmpty else { return nil }
            let apps = appMap.map { VPSApplicationRate(bundlePath: $0.key, rate: $0.value) }
                .sorted { lhs, rhs in
                    let l = lhs.rate.download + lhs.rate.upload
                    let r = rhs.rate.download + rhs.rate.upload
                    return l == r ? lhs.bundlePath < rhs.bundlePath : l > r
                }
            return VPNRoute(name: name, apps: apps)
        }
        .sorted { lhs, rhs in
            let l = lhs.download + lhs.upload
            let r = rhs.download + rhs.upload
            return l == r ? lhs.name < rhs.name : l > r
        }
    }
}

private struct ActiveVPNCard: View {
    let nodes: [VPNRoute]

    var body: some View {
        VStack(spacing: 8) {
            ForEach(nodes) { node in
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 8) {
                        Circle().fill(AppPalette.emerald).frame(width: 6, height: 6)
                        Text(verbatim: node.name)
                            .font(.callout).foregroundStyle(.primary).lineLimit(1)
                        Spacer(minLength: 8)
                        HStack(spacing: 10) {
                            TransferSpeed(direction: .download, value: node.download)
                            TransferSpeed(direction: .upload, value: node.upload)
                        }
                        .font(.caption)
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 14) {
                            ForEach(node.apps) { app in
                                RouteAppLabel(path: app.bundlePath).equatable()
                            }
                        }
                    }
                }
                .padding(10)
                .background { CardSurface(nested: true) }
            }
        }
    }
}

/// Updating a rate should not ask the file system for each application's
/// localized name and icon on every poll.
private struct RouteAppLabel: View, Equatable {
    let path: String

    var body: some View {
        let name = FileManager.default.displayName(atPath: path)
        HStack(spacing: 5) {
            Image(nsImage: AppIconCache.icon(for: path))
                .resizable().scaledToFit().frame(width: 14, height: 14)
            Text(verbatim: name.hasSuffix(".app") ? String(name.dropLast(4)) : name)
                .font(.caption2).lineLimit(1)
        }
        .padding(.vertical, 2)
    }
}
