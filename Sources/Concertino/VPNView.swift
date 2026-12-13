import SwiftUI
import ConcertinoCore

struct NetworkVPNView: View {
    @Environment(\.appLanguage) private var lang
    let advisor: RouteAdvisor
    let preferences: VPNPreferences
    let visible: Bool
    let revision: Int
    @ViewState private var status: VPNStatus?
    @ViewState private var routes: [VPNRoute]?
    @ViewState private var checking = true

    private struct Poll: Equatable {
        let visible: Bool
        let preferences: VPNPreferences
        let revision: Int
    }

    var body: some View {
        NetworkPage(destination: .vpn) { EmptyView() } content: {
            SectionCard {
                VStack(alignment: .leading, spacing: 12) {
                    statusRow("System VPN", status?.vpnLabel(in: lang))
                    Divider()
                    statusRow("System proxy", status?.proxyLabel(in: lang))
                    Text(lang.text("Some apps manage their own tunnels and may not appear in macOS."))
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if preferences.source != .system {
                SectionCard { RouteAdvisorView(advisor: advisor, preferences: preferences) }
                    .onDisappear { advisor.cancelRead() }
                    .onChange(of: visible) { _, active in if !active { advisor.cancelRead() } }
            }
            SectionCard {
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
            }
        }
        .task(id: Poll(visible: visible, preferences: preferences, revision: revision)) {
            routes = nil
            checking = true
            guard visible else { return }
            var last: VPSApplicationSnapshot?
            var profile: VPSRouteProfileRevision?
            if preferences.source == .mihomo {
                // Wait for text editing to settle before checking a new socket path.
                do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
            }
            while !Task.isCancelled {
                let network = await Task.detached(priority: .utility) { VPNStatus.read() }.value
                guard !Task.isCancelled else { return }
                if status != network { status = network }
                if preferences.source == .automatic {
                    profile = await VPSDiagnostics.routeProfileRevision(VPSStore.vergeProbe, after: profile)
                }
                guard !Task.isCancelled else { return }
                if preferences.source != .system {
                    // Only sample process ownership after a controller actually responds.
                    let sockets = last == nil ? nil : await VPSDiagnostics.connections(to: [])
                    guard !Task.isCancelled else { return }
                    let sample = await preferences.applications(sockets: sockets, controller: profile?.controllerSocket)
                    guard !Task.isCancelled else { return }
                    routes = sample.map { VPNRoute.group($0.rates(since: last)) }
                    last = sample
                }
                checking = false
                do { try await Task.sleep(for: .seconds(last == nil ? 5 : 2)) } catch { return }
            }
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
