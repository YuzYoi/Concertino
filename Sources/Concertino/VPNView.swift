import SwiftUI
import ConcertinoCore

struct NetworkVPNView: View {
    @Environment(\.appLanguage) private var lang
    let preferences: VPNPreferences
    let visible: Bool
    let revision: Int
    @ViewState private var status: VPNStatus?
    @ViewState private var routes: [VPSStore.ActiveVPNNode]?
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
            SectionCard {
                VPNSourcePicker()
                if preferences.source != .system {
                    Divider().padding(.vertical, 14)
                    if let routes, !routes.isEmpty {
                        ActiveVPNCard(nodes: routes, title: "Proxy routes")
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
                    routes = sample.map { VPSStore.proxyNodes(in: $0.rates(since: last)) }
                    last = sample
                }
                checking = false
                do { try await Task.sleep(for: .seconds(last == nil ? 5 : 2)) } catch { return }
            }
        }
    }

    private func statusRow(_ label: String, _ detail: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(lang.text(label)).font(.body.weight(.medium)).fixedSize()
            Spacer(minLength: 0)
            Text(verbatim: detail ?? "—").foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
        }
    }
}
