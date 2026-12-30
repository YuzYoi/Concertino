import SwiftUI
import ConcertinoCore

struct ResponsivenessCard: View {
    @Environment(\.appLanguage) private var lang
    let report: Responsiveness?
    let running, checking: Bool
    var notice: String? = nil
    let action: () -> Void

    var body: some View {
        let transfer = lang.text("Compare latency to Cloudflare on your current connection while idle, downloading and uploading. Each transfer uses 8 MiB. ipify checks IPv4 and IPv6.")
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                CardIcon(kind: .latency, color: AppPalette.cobalt)
                Text(lang.text("Latency under load")).font(AppTypography.sectionTitle)
                Spacer(minLength: 0)
                if let report, !running {
                    Text(verbatim: report.measuredAt.formatted(.dateTime.hour().minute().locale(lang.locale)))
                        .font(.callout).foregroundStyle(.secondary)
                        .help(lang.text("Last checked %@", lang.timestamp(report.measuredAt)))
                }
                if running { ProgressView().controlSize(.small) }
                Button(lang.text(running ? "Cancel" : "Run test"), action: action)
                    .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 12))
                    .help(running ? lang.text("Cancel") : transfer)
            }
            if let report, !running {
                let longest = max(1, report.idle ?? 0, report.download.milliseconds ?? 0, report.upload.milliseconds ?? 0)
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 9) {
                    metric("Idle", report.idle, scale: longest)
                    metric("Downloading", report.download.milliseconds, scale: longest, impact: report.download.impact)
                    metric("Uploading", report.upload.milliseconds, scale: longest, impact: report.upload.impact)
                }
                .help(lang.text("HTTPS response time to %@ using this Mac’s network settings.", VPSTestTarget.host))
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 16) {
                        Text(verbatim: summary(report)).fixedSize()
                        Spacer(minLength: 0)
                        exits(report)
                    }
                    VStack(alignment: .leading, spacing: 7) {
                        Text(verbatim: summary(report)).fixedSize(horizontal: false, vertical: true)
                        exits(report)
                    }
                }
            } else if let status = running ? lang.text(checking ? "Pausing IP checks…" :
                "Checking IPv4 and IPv6 and measuring latency to Cloudflare…") : notice {
                Text(verbatim: status)
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func exits(_ result: Responsiveness) -> some View {
        HStack(spacing: 14) {
            Text(verbatim: "IPv4 " + time(result.ipv4))
            Text(verbatim: "IPv6 " + time(result.ipv6))
        }
        .font(.callout).monospacedDigit().foregroundStyle(.secondary).fixedSize()
        .help(lang.text("Exit check via ipify"))
    }

    private func time(_ value: Int?) -> String { value.map { "\($0) ms" } ?? "—" }

    private func metric(_ key: String, _ ms: Int?, scale: Int, impact: Responsiveness.Impact? = nil) -> some View {
        let tint = impact == .elevated ? AppPalette.amber : impact == .similar ? AppPalette.cobalt : Color.secondary
        return GridRow {
            Text(lang.text(key)).foregroundStyle(.secondary).fixedSize()
            GeometryReader { bounds in
                if let ms {
                    Capsule().fill(Color.secondary.opacity(0.10))
                    Capsule().fill(tint.opacity(0.83))
                        .frame(width: bounds.size.width * CGFloat(ms) / CGFloat(scale))
                }
            }.frame(height: 6).accessibilityHidden(true)
            Text(verbatim: time(ms)).monospacedDigit().gridColumnAlignment(.trailing)
        }.accessibilityElement(children: .combine)
    }

    private func summary(_ result: Responsiveness) -> String {
        if result.idle == nil { return lang.text("Could not measure idle response time.") }
        let down = result.download.impact, up = result.upload.impact
        if up == .elevated && down == .elevated { return lang.text("Both transfers slowed responses. Try limiting background transfers.") }
        if up == .elevated { return lang.text("Responses slowed during upload. Try pausing cloud backups and retest.") }
        if down == .elevated { return lang.text("Responses slowed during download. Try limiting large downloads and retest.") }
        if up == .unstable || down == .unstable { return lang.text("Response times varied. Retest on a quiet connection.") }
        if up == .inconclusive || down == .inconclusive { return lang.text("Not enough samples to compare both transfers.") }
        return lang.text("No large increase measured during either transfer.")
    }
}
