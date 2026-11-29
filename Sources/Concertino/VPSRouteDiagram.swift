import SwiftUI
import ConcertinoCore

struct VPSRouteDiagram: View {
    @Environment(\.appLanguage) private var lang
    let server: VPSEndpoint
    let routes: [VPSRouteReading]?
    let loss: Double?

    var body: some View {
        HStack(spacing: 0) {
            node("Mac", symbol: "laptopcomputer", detail: lang.text("Ping loss") + "  " + (loss.map(lang.percent) ?? "–"))
            VStack(spacing: 4) {
                if let routes, !routes.isEmpty {
                    ForEach(routes) { route in
                        edge(route.kind, detail: [
                            route.name + " · " + String(route.port),
                            lang.text("Download") + "  " + vpsRate(route.downloads, lang: lang),
                            lang.text("Upload") + "  " + vpsRate(route.uploads, lang: lang)
                        ].joined(separator: "\n"))
                    }
                } else {
                    edge(routes == nil ? "…" : "SSH", detail: server.id)
                }
            }
            node("VPS", symbol: "server.rack", detail: server.name + "\n" + server.id)
            edge("HTTPS", detail: lang.text("Transfers are measured end to end between this Mac and Cloudflare through the VPS."))
            node("Cloudflare", symbol: "cloud", detail: "speed.cloudflare.com\n4 MiB · HTTPS")
        }
        .padding(.vertical, 13).padding(.horizontal, 7)
        .background(Surface.selection.opacity(0.38), in: RoundedRectangle(cornerRadius: 10))
    }

    private func node(_ title: String, symbol: String, detail: String) -> some View {
        RouteControl(title: title, detail: detail) {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 16)).foregroundStyle(.secondary)
                Text(verbatim: title).font(.caption.weight(.medium))
            }
            .padding(.horizontal, 6).padding(.vertical, 5)
            .background(Surface.paper, in: RoundedRectangle(cornerRadius: 7))
            .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(Surface.rule) }
        }
    }

    private func edge(_ title: String, detail: String) -> some View {
        RouteControl(title: title, detail: detail) {
            HStack(spacing: 3) {
                Rectangle().fill(.tertiary).frame(height: 1)
                Text(verbatim: title).font(.caption2).foregroundStyle(.secondary).fixedSize()
                Rectangle().fill(.tertiary).frame(height: 1)
            }.frame(minHeight: 18)
        }
    }
}

private struct RouteControl<Label: View>: View {
    let title: String
    let detail: String
    @ViewBuilder let label: () -> Label
    @ViewState private var showing = false

    var body: some View {
        Button { showing.toggle() } label: { label().contentShape(Rectangle()) }
            .buttonStyle(.plain).accessibilityLabel(title).accessibilityHint(detail)
            .popover(isPresented: $showing) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: title).fontWeight(.semibold)
                    Text(verbatim: detail).foregroundStyle(.secondary).textSelection(.enabled)
                }.font(.callout).padding(12).frame(idealWidth: 190, maxWidth: 245, alignment: .leading)
            }
    }
}
