import SwiftUI
import ConcertinoCore

enum SiteIcons {
    static let images: [String: NSImage] = {
        let monochrome: Set<String> = ["chatgpt", "github"]
        var images: [String: NSImage] = [:]
        for site in NetworkDiagnostics.sites {
            if let file = AppResources.bundle.url(forResource: site.id, withExtension: "png", subdirectory: "Marks/Sites"),
               let image = NSImage(contentsOf: file) {
                image.isTemplate = monochrome.contains(site.id)
                images[site.id] = image
            }
        }
        return images
    }()
}

struct WebsiteResponseRow: View {
    @Environment(\.appLanguage) private var lang
    let site: NetworkSite
    let report: SiteReport?
    let inline: Bool
    @ViewState private var expanded = false

    static func resultText(_ reading: HTTPReading?, finished: Bool, language: AppLanguage) -> String {
        guard let reading else { return finished ? language.text("Failed") : "…" }
        if let elapsed = reading.successfulMilliseconds { return "\(elapsed) ms" }
        return "HTTP \(reading.status)"
    }

    // The main number is the follow-up median. Only annotate a hidden reason for an amber signal.
    static func context(for report: SiteReport, in lang: AppLanguage) -> String? {
        switch report.finding {
        case .firstRequest: return report.first.map { lang.text("First") + " " + String($0) + " ms" }
        case .variable: return lang.text("Variable")
        default: return nil
        }
    }

    private var dot: Color {
        switch report?.finding {
        case .failed, .slow: .red
        case .variable, .firstRequest: AppPalette.amber
        case .normal: report?.reading?.signal == .fast ? .green : AppPalette.amber
        case nil: Color(nsColor: .tertiaryLabelColor)
        }
    }

    var body: some View {
        let value = report?.reading
        let result = report?.failure.map { lang.text($0.rawValue) }
            ?? Self.resultText(value, finished: report != nil, language: lang)
        let diagnosis = report.map { TimingDetail.summary(for: $0, in: lang) } ?? ""
        let explanation = diagnosis.isEmpty || diagnosis == result ? nil : diagnosis
        let first = report?.first.map { lang.text("First request") + " \($0) ms" }
        let reading = value?.successfulMilliseconds == nil ? result : lang.text("Next 3 · median") + " " + result
        Button { expanded.toggle() } label: {
            HStack(spacing: 8) {
                if let logo = SiteIcons.images[site.id] {
                    Image(nsImage: logo).resizable().interpolation(.high).scaledToFit()
                        .frame(width: 16, height: 16).accessibilityHidden(true)
                }
                Text(lang.text(site.name)).lineLimit(1)
                Spacer(minLength: 0)
                if let report, let context = Self.context(for: report, in: lang) {
                    ViewThatFits(in: .horizontal) {
                        Text(verbatim: context).font(.subheadline).foregroundStyle(.secondary).fixedSize()
                        Color.clear.frame(width: 0, height: 0)
                    }
                }
                if inline, let elapsed = value?.successfulMilliseconds {
                    GeometryReader { geo in
                        Capsule().fill(Color.secondary.opacity(0.11))
                        Capsule().fill(dot.opacity(0.82))
                            .frame(width: min(geo.size.width, max(4, geo.size.width * CGFloat(elapsed) / 1200)))
                    }.frame(width: 64, height: 5).accessibilityHidden(true)
                }
                HStack(spacing: 6) {
                    Text(verbatim: result).foregroundStyle(value?.successfulMilliseconds == nil ? .secondary : .primary)
                    Circle().fill(dot).frame(width: 6, height: 6).accessibilityHidden(true)
                }.frame(minWidth: inline ? 71 : 0, alignment: .trailing)
            }
            .lineLimit(1).monospacedDigit()
            .frame(minHeight: 27).padding(.horizontal, 6).contentShape(Rectangle())
        }
        .buttonStyle(DetailRowStyle(selected: expanded))
        .padding(.horizontal, -6)
        .popover(isPresented: $expanded, attachmentAnchor: .rect(.bounds)) {
            if let report { TimingDetail(report: report, site: site) }
        }
        .onChange(of: report == nil) { _, missing in if missing { expanded = false } }
        .disabled(report == nil)
        .help([site.url.host(), explanation ?? lang.text(expanded ? "Hide timing" : "Show timing")]
            .compactMap { $0 }.joined(separator: " · "))
        .accessibilityLabel(lang.text(site.name))
        .accessibilityValue([first, reading, value?.signal == .httpError ? nil : explanation]
            .compactMap { $0 }.joined(separator: ", "))
        .accessibilityHint(lang.text(expanded ? "Hide timing" : "Show timing"))
    }
}

struct TimingDetail: View {
    @Environment(\.appLanguage) private var lang
    let report: SiteReport
    let site: NetworkSite

    static func summary(for report: SiteReport, in lang: AppLanguage) -> String {
        if let failure = report.failure { return lang.text(failure.rawValue) }
        if let reading = report.reading, reading.signal == .httpError {
            return lang.text("The site returned HTTP %@.", String(reading.status))
        }
        if let stage = report.dominantStage, report.finding == .firstRequest {
            return lang.text("Most of the first request was spent on %@.", lang.text(stage.rawValue))
        }
        switch report.finding {
        case .firstRequest: return lang.text("The first request took longer.")
        case .slow: return lang.text("Follow-up responses are slow.")
        case .variable: return lang.text("Response times varied.")
        case .normal: return report.reading?.signal == .moderate ? lang.text("Moderate · 300–999 ms") : ""
        case .failed: return ""
        }
    }

    static func protocolName(_ transport: String?) -> String? {
        switch transport?.lowercased() {
        case "h2": return "HTTP/2"
        case "h3": return "HTTP/3"
        case "http/1.1": return "HTTP/1.1"
        case "http/1.0": return "HTTP/1.0"
        default: return nil
        }
    }

    private struct Segment: Identifiable {
        let id: String
        let color: Color
        let ms: Int?
    }

    private var stages: [Segment] {
        let phases = report.firstPhases
        return [Segment(id: "DNS", color: AppPalette.sky, ms: phases.dns),
                Segment(id: "Connect", color: AppPalette.ocean, ms: phases.connection),
                Segment(id: "TLS", color: AppPalette.iris, ms: phases.tls),
                Segment(id: "First byte", color: AppPalette.amber, ms: phases.firstByte)]
    }

    var body: some View {
        let phases = report.firstPhases
        let summary = Self.summary(for: report, in: lang)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                if let image = SiteIcons.images[site.id] {
                    Image(nsImage: image).resizable().scaledToFit().frame(width: 17, height: 17).accessibilityHidden(true)
                }
                Text(lang.text(site.name)).font(AppTypography.sectionTitle)
            }
            if !summary.isEmpty {
                Text(verbatim: summary).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let first = report.first {
                VStack(alignment: .leading, spacing: 8) {
                    value("First request", first)
                    if stages.contains(where: { $0.ms != nil }) {
                        let total = max(first, stages.compactMap(\.ms).reduce(0, +), 1)
                        GeometryReader { bounds in
                            HStack(spacing: 0) {
                                ForEach(stages) { segment in
                                    segment.color.frame(width: bounds.size.width * CGFloat(segment.ms ?? 0) / CGFloat(total))
                                }
                            }
                        }
                        .frame(height: 7).background(Color.secondary.opacity(0.12)).clipShape(Capsule())
                        .accessibilityHidden(true)
                        ForEach(stages) { stage in
                            HStack(spacing: 7) {
                                Circle().fill(stage.color).frame(width: 6, height: 6).accessibilityHidden(true)
                                value(stage.id, stage.ms)
                            }.font(.callout)
                        }
                    }
                }
                if let median = report.reading?.successfulMilliseconds {
                    Hairline()
                    VStack(spacing: 7) {
                        value("Next 3 · median", median)
                        value("Response variation", report.variation)
                            .help(lang.text("Mean change between consecutive follow-up responses."))
                    }
                }
            }
            let flags = [
                phases.proxied == true ? lang.text("Via proxy") : nil,
                phases.reused == true ? lang.text("Connection reused") : nil,
                Self.protocolName(phases.transport),
                report.reading.map { lang.text("Status %@", String($0.status)) }
            ].compactMap { $0 }
            if !flags.isEmpty {
                Text(verbatim: flags.joined(separator: " · ")).font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }.padding(18).frame(width: 302, alignment: .leading)
    }

    private func value(_ title: String, _ milliseconds: Int?) -> some View {
        HStack(spacing: 10) {
            Text(lang.text(title)).foregroundStyle(.secondary)
            Spacer()
            Text(verbatim: milliseconds.map { "\($0) ms" } ?? "—").monospacedDigit()
        }
    }
}

struct ResponseBoard: View {
    @Environment(\.appLanguage) private var lang
    let sites: [String: SiteReport]
    let checkedAt: Date?
    let twoColumns: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(lang.text("HTTPS response time")).font(AppTypography.sectionTitle)
                    .help(lang.text("First request and median of the next three. Select a site for timing details."))
                Spacer(minLength: 4)
                if let stats = IPMeasurements.latencySummary(for: sites) {
                    ViewThatFits(in: .horizontal) {
                        if checkedAt != nil {
                            Text(lang.text("Median %@ ms · %@/%@ fast", String(stats.median), String(stats.fast), String(stats.total))).fixedSize()
                        }
                        Text(lang.text("Median %@ ms", String(stats.median))).fixedSize()
                    }.font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                }
            }.frame(minHeight: DetailLayout.networkControlSize)
            if twoColumns {
                let all = NetworkDiagnostics.sites
                let split = (all.count + 1) / 2
                HStack(alignment: .top, spacing: 22) {
                    column(Array(all.prefix(split)))
                    column(Array(all.dropFirst(split)))
                }
            } else {
                column(NetworkDiagnostics.sites)
            }
            if let checkedAt {
                let time = lang.text("Last checked %@", lang.timestamp(checkedAt))
                if let symptom = SiteDiagnosis.shared(in: sites) {
                    Hairline()
                    Text(verbatim: summary(symptom)).font(.callout)
                        .fixedSize(horizontal: false, vertical: true).help(time)
                } else {
                    Text(time).font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func summary(_ diagnosis: SiteDiagnosis) -> String {
        switch diagnosis {
        case .dns: lang.text("DNS failed on multiple sites. Check your DNS settings.")
        case .tls: lang.text("Several TLS handshakes failed. Check the system clock and proxy.")
        case .offline: lang.text("This Mac is offline.")
        case .interrupted: lang.text("Multiple connections failed. Check the network and proxy.")
        case .variable: lang.text("Several sites had uneven response times. Test under load to compare.")
        case .slow: lang.text("Follow-up requests took at least a second on several sites.")
        case .setup(let stage): lang.text("%@ accounted for most of the first request on several sites.", lang.text(stage.rawValue))
        }
    }

    private func column(_ items: [NetworkSite]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(items) { site in
                WebsiteResponseRow(site: site, report: sites[site.id], inline: !twoColumns)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
