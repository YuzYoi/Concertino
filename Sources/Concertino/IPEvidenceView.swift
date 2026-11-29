import SwiftUI
import ConcertinoCore

struct IPEvidenceView: View {
    @Environment(\.appLanguage) private var lang
    let ip: String
    let quality: IPQuality
    let server: VPSEndpoint?

    var body: some View {
        ViewThatFits(in: .vertical) {
            details.fixedSize(horizontal: false, vertical: true)
            ScrollView { details }
        }
        .frame(width: 350).frame(maxHeight: 520).fixedSize(horizontal: false, vertical: true)
        .padding(16)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(lang.text("IP evidence")).font(.headline)
                Spacer()
                Text(verbatim: ip).monospacedDigit().foregroundStyle(.secondary)
            }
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
            VStack(alignment: .leading, spacing: 4) {
                Text(lang.text("Native IP")).fontWeight(.semibold)
                row("RIR allocation", registry(quality.allocated, range: quality.allocationPrefix))
                row("RDAP registration", registry(quality.registered, range: quality.registeredRange))
                row("IPinfo", quality.anycast ? "Anycast" : region(quality.ipinfoCountry))
                row("MaxMind", region(quality.maxmindCountry))
                Text(lang.text(quality.originExplanation)).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(lang.text("Routing")).fontWeight(.semibold)
                row("BGP · RIPE RIS", quality.route.map { $0.prefix + " · " + $0.origins.map { "AS\($0)" }.joined(separator: ", ") })
                row("RPKI", authorization)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(lang.text("Risk")).fontWeight(.semibold)
                row("IPsum", quality.risk.listings.map { lang.text("List hits: %@", String($0)) }, date: quality.risk.ipsumPublished)
                row("Spamhaus DROP", quality.risk.dropped.map { lang.text($0 ? "Listed" : "Not listed") }, date: quality.risk.dropPublished)
                row("SANS ISC (30 days)", quality.risk.recentISCReport.map { lang.text($0 ? "Recent reports" : "No recent reports") }
                    .map { [$0, quality.risk.lastReported].compactMap { $0 }.joined(separator: " · ") })
                Text(lang.text("%@ of 3 reputation sources checked", String(quality.risk.sourcesChecked))).foregroundStyle(.secondary)
                if let credit = quality.risk.dropCopyright {
                    Text(verbatim: credit).font(.caption).foregroundStyle(.secondary)
                }
            }
            Text(lang.text("Last checked %@", lang.timestamp(quality.checkedAt))).font(.caption).foregroundStyle(.secondary)
        }
        .font(.callout).foregroundStyle(.primary)
        .textSelection(.enabled)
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
        }.joined(separator: "\n")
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
        return LabeledContent {
            Text(verbatim: [value ?? "–", stamp].compactMap { $0 }.joined(separator: " · "))
                .multilineTextAlignment(.trailing)
        } label: {
            Text(lang.text(label)).foregroundStyle(.secondary)
        }
    }
}
