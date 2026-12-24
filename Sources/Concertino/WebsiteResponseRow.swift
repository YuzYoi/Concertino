import SwiftUI
import ConcertinoCore

enum SiteIcons {
    static let images: [String: NSImage] = {
        let monochrome: Set<String> = ["chatgpt", "github"]
        var images: [String: NSImage] = [:]
        for site in NetworkDiagnostics.sites {
            if site.id == "apple" {
                images[site.id] = NSImage(systemSymbolName: "apple.logo", accessibilityDescription: nil)
                continue
            }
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
    static let minimumHeight: CGFloat = 27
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
            .frame(minHeight: Self.minimumHeight).padding(.horizontal, 6).contentShape(Rectangle())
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

extension SiteCheck.Focus {
    func label(in lang: AppLanguage, site: String? = nil, status: Int? = nil,
               failure: SiteFailure? = nil) -> String {
        let reason: String = switch symptom {
        case .offline: lang.text("Offline")
        case .dns: lang.text("DNS failed")
        case .tls: lang.text("TLS failed")
        case .interrupted: lang.text(failure?.rawValue ?? "Connection failed")
        case .slow: lang.text("Slow follow-ups")
        case .variable: lang.text("Variable")
        case .setup(let stage): lang.text("Slow start · %@", lang.text(stage.rawValue))
        case .firstRequest: lang.text("Slow start")
        case .http: status.map { "HTTP \($0)" } ?? lang.text("HTTP error")
        }
        if let site, affected == 1 { return site + " · " + reason }
        return reason + " · " + lang.text("%@/%@ sites", String(affected), String(total))
    }

    func guidance(in lang: AppLanguage, status: Int? = nil) -> String {
        let key: String = switch symptom {
        case .offline: widespread ? "Reconnect to the network and retry." : "Check the connection and retry."
        case .dns: widespread ? "Check the DNS resolver, then retry." : "Retry before changing DNS settings."
        case .tls: widespread ? "Check the system clock and proxy settings." : "Check the certificate in a browser."
        case .interrupted: widespread ? "Check the connection and proxy, then retry." : "Retry and check the site’s proxy rule if needed."
        case .slow, .variable: widespread ? "Check latency under load below to see if transfers slow responses." : "Repeat the check before changing routes."
        case .setup, .firstRequest: "Subsequent requests were faster. Check the first request for details."
        case .http:
            switch status ?? 0 {
            case 429: "Too many requests. Wait before retrying."
            case 500...599: "Check the service status and retry later."
            default: "The server responded. Check access in a browser."
            }
        }
        return lang.text(key)
    }
}

struct ResponseBoard: View {
    @Environment(\.appLanguage) private var lang
    let sites: [String: SiteReport]
    let checkedAt: Date?
    let twoColumns: Bool
    var trend: SiteTrend?
    @ScaledMetric(relativeTo: .callout) private var messageHeight: CGFloat = 50
    @Environment(\.pixelLength) private var pixel
    private let rowSpacing: CGFloat = 2
    private let sectionSpacing: CGFloat = 10
    @ViewState private var onlyIssues = false

    var body: some View {
        let all = NetworkDiagnostics.sites
        let check = SiteCheck(checkedAt == nil ? [:] : sites)
        let canFilter = !check.attention.isEmpty && check.attention.count < all.count
        let filtered = canFilter && onlyIssues
        let items = filtered ? all.filter { check.attention.contains($0.id) } : all
        let splitColumns = twoColumns && items.count >= 4
        let rows = twoColumns ? (all.count + 1) / 2 : all.count
        let listHeight = CGFloat(rows) * (WebsiteResponseRow.minimumHeight + rowSpacing) - rowSpacing
        VStack(alignment: .leading, spacing: sectionSpacing) {
            HStack(alignment: .firstTextBaseline) {
                Text(lang.text("HTTPS response time")).font(AppTypography.sectionTitle)
                    .help(lang.text("First request and median of the next three. Select a site for timing details."))
                Spacer(minLength: 4)
                if let stats = IPMeasurements.latencySummary(for: sites), !filtered {
                    ViewThatFits(in: .horizontal) {
                        if checkedAt != nil && (check.focus != nil || !canFilter) {
                            Text(lang.text("Median %@ ms · %@/%@ fast", String(stats.median), String(stats.fast), String(stats.total))).fixedSize()
                        }
                        Text(lang.text("Median %@ ms", String(stats.median))).fixedSize()
                    }.font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                }
                if check.focus == nil && canFilter {
                    filterButton(filtered, count: check.attention.count)
                }
            }.frame(minHeight: DetailLayout.networkControlSize)
            VStack(alignment: .leading, spacing: sectionSpacing) {
                if let focus = check.focus {
                    HStack(alignment: .top, spacing: 10) {
                        diagnosis(focus, check: check)
                        if canFilter {
                            filterButton(filtered, count: check.attention.count)
                        }
                    }
                    .frame(minHeight: messageHeight, alignment: .topLeading)
                    Hairline()
                }
                if splitColumns {
                    let split = (items.count + 1) / 2
                    HStack(alignment: .top, spacing: 22) {
                        column(Array(items.prefix(split)), fill: !filtered)
                        column(Array(items.dropFirst(split)), fill: !filtered)
                    }
                } else {
                    column(items, inline: true, fill: !filtered)
                }
            }
            // Let healthy rows share the room reserved for a two-line recommendation.
            // When filtering, keep the remaining sites together at the top.
            .frame(minHeight: listHeight + messageHeight + 2 * sectionSpacing + pixel,
                   maxHeight: .infinity, alignment: .topLeading)
            footer(filtered: filtered)
        }.onChange(of: checkedAt) { _, _ in onlyIssues = false }
    }

    private func footer(filtered: Bool) -> some View {
        HStack(spacing: 8) {
            if let checkedAt {
                let stamp = lang.text("Last checked %@", lang.timestamp(checkedAt))
                ViewThatFits(in: .horizontal) {
                    Text(stamp).fixedSize()
                    Text(lang.text("Last checked %@", lang.timeTick(checkedAt)))
                        .fixedSize().help(stamp).accessibilityLabel(stamp)
                    Text(verbatim: lang.timeTick(checkedAt)).help(stamp).accessibilityLabel(stamp)
                }.foregroundStyle(.secondary)
                if let trend, !filtered {
                    Spacer(minLength: 0)
                    let key = trend.delta > 0 ? "%@/%@ sites slower · +%@ ms" : "%@/%@ sites faster · −%@ ms"
                    Text(lang.text(key, String(trend.agreeing), String(trend.compared), String(abs(trend.delta))))
                        .monospacedDigit().fixedSize()
                        .help(lang.text("Median change since %@ across sites in both checks.", lang.timestamp(trend.since)))
                }
            } else {
                Text(lang.text("Checking…")).foregroundStyle(.secondary)
            }
        }.font(.subheadline)
    }

    private func filterButton(_ filtered: Bool, count: Int) -> some View {
        Button {
            onlyIssues.toggle()
        } label: {
            Text(filtered ? lang.text("All sites") : lang.text("Issues · %@", String(count))).font(.callout)
        }.buttonStyle(InlineActionStyle(appearance: .tinted, inset: 10, minimumHeight: 25))
            .fixedSize().accessibilityLabel(lang.text(filtered ? "All sites" : "Show only affected sites"))
    }

    private func diagnosis(_ focus: SiteCheck.Focus, check: SiteCheck) -> some View {
        let site = focus.affected == 1 ? NetworkDiagnostics.sites.first { check.issues[$0.id] == focus.symptom } : nil
        let reports = check.issues.compactMap { id, issue in issue == focus.symptom ? sites[id] : nil }
        let codes = Set(reports.compactMap { $0.reading?.status })
        let failures = Set(reports.compactMap(\.failure))
        let status = codes.count == 1 ? codes.first : nil
        let failure = failures.count == 1 ? failures.first : nil
        return VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: focus.label(in: lang, site: site.map { lang.text($0.name) }, status: status, failure: failure))
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: focus.guidance(in: lang, status: status)).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func column(_ items: [NetworkSite], inline: Bool = false, fill: Bool) -> some View {
        VStack(alignment: .leading, spacing: rowSpacing) {
            ForEach(items) { site in
                WebsiteResponseRow(site: site, report: sites[site.id], inline: inline)
                    .frame(maxHeight: fill ? .infinity : nil)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
