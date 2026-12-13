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
    let expanded: Bool
    let inline: Bool
    let toggle: () -> Void

    static func resultText(_ reading: HTTPReading?, finished: Bool, language: AppLanguage) -> String {
        guard let reading else { return finished ? language.text("Failed") : "…" }
        if let elapsed = reading.successfulMilliseconds { return "\(elapsed) ms" }
        return "HTTP \(reading.status)"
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
        Button(action: toggle) {
            HStack(spacing: 8) {
                if let logo = SiteIcons.images[site.id] {
                    Image(nsImage: logo).resizable().interpolation(.high).scaledToFit()
                        .frame(width: 16, height: 16).accessibilityHidden(true)
                }
                Text(lang.text(site.name)).lineLimit(1)
                Spacer(minLength: 0)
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
            .frame(minHeight: 27).contentShape(Rectangle())
        }
        .buttonStyle(DetailRowStyle())
        .background { if expanded { RoundedRectangle(cornerRadius: 6).fill(Surface.innerTile).padding(.horizontal, -5) } }
        .disabled(report == nil)
        .help([site.url.host(), lang.text(expanded ? "Hide timing" : "Show timing")].compactMap { $0 }.joined(separator: " · "))
        .accessibilityLabel(lang.text(site.name))
        .accessibilityValue([report?.first.map { lang.text("First request") + " \($0) ms" }, result].compactMap { $0 }.joined(separator: ", "))
        if inline, expanded, let report { TimingDetail(report: report) }
    }
}

private struct TimingDetail: View {
    @Environment(\.appLanguage) private var lang
    let report: SiteReport
    var site: NetworkSite?

    private var summary: String {
        if let failure = report.failure { return lang.text(failure.rawValue) }
        if let reading = report.reading, reading.signal == .httpError {
            return lang.text("The site returned HTTP %@.", String(reading.status))
        }
        if let stage = report.dominantStage, report.finding == .firstRequest || report.finding == .slow {
            return lang.text("Most of the first request was spent on %@.", lang.text(stage.rawValue))
        }
        switch report.finding {
        case .firstRequest: return lang.text("The first request took longer.")
        case .slow: return lang.text("Follow-up responses are slow.")
        case .variable: return lang.text("Response times varied.")
        case .normal, .failed: return ""
        }
    }

    var body: some View {
        let phases = report.firstPhases
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if let site { Text(lang.text(site.name)).fontWeight(.medium) }
                Text(verbatim: summary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if let name = phases.transport { Text(verbatim: name).foregroundStyle(.secondary) }
            }
            if let first = report.first {
                HStack(spacing: 6) {
                    phase("First request", first)
                    phase("Next 3 · median", report.reading?.successfulMilliseconds)
                    phase("Response variation", report.variation)
                        .help(lang.text("Mean change between consecutive follow-up responses."))
                }
                Hairline()
                HStack(spacing: 6) {
                    phase("DNS", phases.dns)
                    phase("Connect", phases.connection)
                    phase("TLS", phases.tls)
                    phase("First byte", phases.firstByte)
                }
                let flags = [
                    phases.reused == true ? lang.text("Connection reused") : nil,
                    phases.proxied == true ? lang.text("Via proxy") : nil,
                    report.samples.first.map { "HTTP " + String($0.status) }
                ].compactMap { $0 }
                Text(verbatim: flags.joined(separator: " · ")).foregroundStyle(.secondary)
            }

        }.font(.callout)
            .padding(11)
            .background(Surface.innerTile, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .padding(.vertical, 4)
    }

    private func phase(_ title: String, _ value: Int?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(lang.text(title)).foregroundStyle(.secondary)
            Text(verbatim: value.map { "\($0) ms" } ?? "—").monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading).lineLimit(2).minimumScaleFactor(0.86)
    }
}

struct ResponseBoard: View {
    @Environment(\.appLanguage) private var lang
    let sites: [String: SiteReport]
    let checkedAt: Date?
    let twoColumns: Bool
    @ViewState var expandedID: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(lang.text("HTTPS response time")).font(AppTypography.sectionTitle)
                    .help(lang.text("First request and median of the next three. Select a site for timing details."))
                Spacer(minLength: 4)
                let readings = sites.values.compactMap(\.reading)
                if let median = IPMeasurements.medianLatency(readings) {
                    let fast = readings.filter { $0.signal == .fast }.count
                    ViewThatFits(in: .horizontal) {
                        Text(lang.text("Median %@ ms · %@/%@ fast", String(median), String(fast), String(sites.count))).fixedSize()
                        Text(lang.text("Median %@ ms", String(median))).fixedSize()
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
                if let id = expandedID, let site = all.first(where: { $0.id == id }), let report = sites[id] {
                    TimingDetail(report: report, site: site)
                }
            } else {
                column(NetworkDiagnostics.sites)
            }
            if let checkedAt {
                Text(lang.text("Last checked %@", lang.timestamp(checkedAt)))
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    private func column(_ items: [NetworkSite]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(items) { site in
                WebsiteResponseRow(site: site, report: sites[site.id], expanded: site.id == expandedID, inline: !twoColumns) {
                    withAnimation(AppMotion.page) { expandedID = expandedID == site.id ? nil : site.id }
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
