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
    @ViewState private var expanded = false

    private struct Poll: Equatable {
        let visible: Bool
        let preferences: VPNPreferences
        let revision: Int
        let expanded: Bool
    }

    var body: some View {
        let visible = visible && app.networkTab == .proxy
        VStack(alignment: .leading, spacing: DetailLayout.pageSpacing) {
            if let failure = proxy.failure {
                SectionCard {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                        Text(lang.text(failure.message)).fixedSize(horizontal: false, vertical: true)
                        Spacer()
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
                SectionCard(padding: 13) {
                    Button { expanded.toggle() } label: {
                        HStack(spacing: 8) {
                            CardIcon(kind: .rhythm, color: AppPalette.ocean)
                            Text(lang.text("Network diagnostics")).font(AppTypography.sectionTitle)
                            Spacer(minLength: 0)
                            if advisor.automatic {
                                SummaryLabel(text: lang.text("Automatic"), dot: AppPalette.emerald)
                            }
                            Image(systemName: expanded ? "chevron.up" : "chevron.down")
                                .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        }.contentShape(Rectangle()).frame(minHeight: 22)
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(lang.text(expanded ? "Expanded" : "Collapsed"))
                    if expanded {
                        Divider().padding(.vertical, 14)
                        diagnostics
                    }
                }
            }
        }
        .task(id: Poll(visible: visible, preferences: preferences, revision: proxy.revision, expanded: expanded)) {
            routes = nil
            checking = true
            guard visible else { return }
            var last: VPSApplicationSnapshot?
            var profile: VPSRouteProfileRevision?
            if expanded, preferences.source == .mihomo {
                do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
            }
            if expanded, preferences.source != .system && !advisor.automatic && !Task.isCancelled {
                advisor.load(preferences)
            }
            while !Task.isCancelled {
                let network = await Task.detached(priority: .utility) { VPNStatus.read() }.value
                guard !Task.isCancelled else { return }
                if status != network { status = network }
                if expanded, preferences.source == .automatic {
                    profile = await VPSDiagnostics.routeProfileRevision(store.probe, after: profile)
                }
                guard !Task.isCancelled else { return }
                if expanded, preferences.source != .system {
                    let sockets = last == nil ? nil : await VPSDiagnostics.connections(to: [])
                    guard !Task.isCancelled else { return }
                    let sample = await preferences.applications(sockets: sockets, controller: profile?.controllerSocket,
                                                               managed: store.managed)
                    guard !Task.isCancelled else { return }
                    routes = sample.map { VPNRoute.group($0.rates(since: last)) }
                    last = sample
                }
                checking = false
                do { try await Task.sleep(for: .seconds(last == nil ? 5 : 2)) } catch { return }
            }
        }
    }

    @ViewBuilder private var diagnostics: some View {
        if preferences.source != .system {
            RouteAdvisorView(advisor: advisor, preferences: preferences)
                .disabled(proxy.busy)
                .onDisappear { advisor.cancelRead() }
                .onChange(of: visible) { _, active in if !active { advisor.cancelRead() } }
            Divider().padding(.vertical, 14)
        }
        VStack(alignment: .leading, spacing: 0) {
            VPNSourcePicker()
            if preferences.source != .system {
                Divider().padding(.vertical, 14)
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
            Divider().padding(.vertical, 14)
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
    @Environment(\.appLanguage) private var lang
    let nodes: [VPNRoute]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                CardIcon(kind: .vpn, color: AppPalette.ocean)
                Text(lang.text("Proxy routes")).font(AppTypography.sectionTitle).lineLimit(1)
                SummaryLabel(
                    text: lang.text("%@ active", lang.number(nodes.count)),
                    dot: AppPalette.emerald
                )
                Spacer(minLength: 0)
            }
            VStack(spacing: 8) {
                ForEach(nodes) { node in
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 8) {
                            Circle().fill(AppPalette.emerald).frame(width: 6, height: 6)
                            Text(verbatim: node.name)
                                .font(.callout).foregroundStyle(.primary).lineLimit(1)
                            Spacer(minLength: 8)
                            HStack(spacing: 10) {
                                Text(verbatim: "↓ " + VPSByteRate.formatted(node.download, locale: lang.locale))
                                    .foregroundStyle(TransferColor(direction: .download))
                                Text(verbatim: "↑ " + VPSByteRate.formatted(node.upload, locale: lang.locale))
                                    .foregroundStyle(TransferColor(direction: .upload))
                            }
                            .font(.caption.monospacedDigit())
                        }
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 14) {
                                ForEach(node.apps) { app in
                                    let appName = FileManager.default.displayName(atPath: app.bundlePath)
                                        .replacingOccurrences(of: ".app", with: "")
                                    HStack(spacing: 5) {
                                        Image(nsImage: NSWorkspace.shared.icon(forFile: app.bundlePath))
                                            .resizable().frame(width: 14, height: 14)
                                        Text(verbatim: appName).font(.caption2).lineLimit(1)
                                    }
                                    .padding(.vertical, 2)
                                }
                            }
                        }
                    }
                    .padding(10)
                    .background(Surface.innerTile, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
        }
    }
}
