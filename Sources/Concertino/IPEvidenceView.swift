import SwiftUI
import ConcertinoCore

struct IPEvidenceView: View {
    @Environment(\.appLanguage) private var lang
    let ip: String
    let quality: IPQuality
    let server: VPSEndpoint?
    var inline = false

    var body: some View {
        if inline {
            details
        } else {
            ViewThatFits(in: .vertical) {
                details.fixedSize(horizontal: false, vertical: true)
                ScrollView { details }
            }
            .frame(width: 350).frame(maxHeight: 520)
            .padding(16)
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                Text(lang.text("IP evidence")).font(.headline)
                Spacer()
                if inline, let server {
                    Text(lang.text("Matches saved VPS: %@", server.name))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                } else if !inline {
                    Text(verbatim: ip).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            if !inline {
                VStack(alignment: .leading, spacing: 3) {
                    Text(lang.text("IP type")).fontWeight(.semibold)
                    if let type = quality.networkType, let source = quality.typeSource {
                        Text(verbatim: type.rawValue + " · " + source)
                    }
                    if let server {
                        Text(lang.text("Matches saved VPS: %@", server.name))
                    } else if quality.networkType == nil {
                        Text(lang.text("Insufficient data"))
                    }
                }
            }
            section("Native IP") {
                row("RIR allocation", registry(quality.allocated, range: quality.allocationPrefix))
                row("RDAP registration", registry(quality.registered, range: quality.registeredRange))
                row("IPinfo", quality.anycast ? "Anycast" : region(quality.ipinfoCountry))
                row("MaxMind", region(quality.maxmindCountry))
                if !inline {
                    Text(lang.text(quality.originExplanation)).foregroundStyle(.secondary)
                }
            }
            if inline { Divider().opacity(0.45) }
            section("Routing") {
                row("BGP · RIPE RIS", quality.route.map { $0.prefix + " · " + $0.origins.map { "AS\($0)" }.joined(separator: ", ") })
                row("RPKI", authorization)
            }
            if inline { Divider().opacity(0.45) }
            section("Risk") {
                row("IPsum", quality.risk.listings.map { lang.text("List hits: %@", String($0)) }, date: inline ? nil : quality.risk.ipsumPublished)
                row("Spamhaus DROP", quality.risk.dropped.map { lang.text($0 ? "Listed" : "Not listed") }, date: inline ? nil : quality.risk.dropPublished)
                row("SANS ISC (30 days)", quality.risk.recentISCReport.map { lang.text($0 ? "Recent reports" : "No recent reports") }
                    .map { [$0, quality.risk.lastReported].compactMap { $0 }.joined(separator: " · ") })
                if !inline {
                    Text(lang.text("%@ of 3 reputation sources checked", String(quality.risk.sourcesChecked))).foregroundStyle(.secondary)
                    if let credit = quality.risk.dropCopyright {
                        Text(verbatim: credit).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if !inline {
                Text(lang.text("Last checked %@", lang.timestamp(quality.checkedAt))).font(.caption).foregroundStyle(.secondary)
            }
        }
        .font(inline ? .caption : .callout).foregroundStyle(.primary)
        .textSelection(.enabled)
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: inline ? 5 : 4) {
            Text(lang.text(title))
                .font(inline ? .caption.weight(.semibold) : .callout.weight(.semibold))
                .foregroundStyle(inline ? .secondary : .primary)
            content()
        }
    }

    private var authorization: String? {
        guard let route = quality.route else { return nil }
        return route.origins.map { asn in
            let status: String
            switch route.authorizations[asn] {
            case .valid: status = lang.text("Origin authorized")
            case .invalidASN: status = lang.text("Origin ASN unauthorized")
            case .invalidLength: status = lang.text("Prefix exceeds authorized length")
            case .noRecord: status = lang.text("No covering authorization")
            case nil: status = "–"
            }
            return route.origins.count == 1 ? status : "AS\(asn) · " + status
        }.joined(separator: inline ? ", " : "\n")
    }

    private func region(_ code: String?) -> String? {
        code.flatMap { lang.locale.localizedString(forRegionCode: $0) ?? $0 }
    }

    private func registry(_ code: String?, range: String?) -> String? {
        let parts = [region(code), range].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func row(_ label: String, _ value: String?, date: Date? = nil) -> some View {
        let stamp = date.map { $0.formatted(.dateTime.year().month(.abbreviated).day().locale(lang.locale)) }
        let formatted = [value ?? "–", stamp].compactMap { $0 }.joined(separator: " · ")
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(lang.text(label)).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 8)
            Text(verbatim: formatted)
                .multilineTextAlignment(.trailing)
                .lineLimit(inline ? 1 : 3)
                .truncationMode(.middle)
        }
    }
}
