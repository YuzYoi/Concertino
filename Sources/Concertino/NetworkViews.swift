import SwiftUI
import ConcertinoCore

enum NetworkDestination: String, CaseIterable {
    case ip = "IP"
    case vps = "VPS"

    var symbol: String { self == .ip ? "globe" : "server.rack" }
    var route: Route { self == .ip ? .ip : .vps }
}

struct NetworkHeading<Title: View, Actions: View>: View {
    var pageTitle = false
    @ViewBuilder let title: () -> Title
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack(spacing: 8) {
            title()
            Spacer(minLength: 6)
            HStack(spacing: 8) { actions() }
                .padding(.trailing, pageTitle ? -DetailLayout.networkControlSize / 2 : 0)
        }.frame(height: pageTitle ? 34 : DetailLayout.networkControlSize)
    }
}

struct NetworkPage<Actions: View, Content: View>: View {
    let destination: NetworkDestination
    @ViewBuilder let actions: () -> Actions
    @ViewBuilder let content: () -> Content

    var body: some View {
        DetailScrollView {
            VStack(alignment: .leading, spacing: 20) {
                NetworkHeading(pageTitle: true) {
                    DetailPageTitle(title: destination.rawValue, symbol: destination.symbol)
                } actions: {
                    actions().frame(width: DetailLayout.networkControlSize, height: DetailLayout.networkControlSize)
                }
                content()
            }
            .frame(maxWidth: DesignTokens.contentMaxWidth, alignment: .leading)
            .padding(.leading, DetailLayout.pageInset).padding(.trailing, DetailLayout.trailingControlCenter)
            .padding(.top, DetailLayout.pageTopInset).padding(.bottom, 32)
            .frame(maxWidth: .infinity)
        }
    }
}

struct IPPlace {
    let country: String
    let city: String?
    let language: AppLanguage

    init?(country: String?, city: String?, language: AppLanguage) {
        guard let code = country?.uppercased(), code.count == 2,
              !["EU", "UN", "ZZ"].contains(code),
              Locale.Region.isoRegions.contains(Locale.Region(code)) else { return nil }
        self.country = code
        self.city = city?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.language = language
    }

    func name(in lang: AppLanguage) -> String {
        let region = lang.locale.localizedString(forRegionCode: country) ?? country
        guard language == lang, var city, !city.isEmpty else { return region }
        if lang == .traditionalChinese || lang == .simplifiedChinese {
            let transform = lang == .traditionalChinese ? "Simplified-Traditional" : "Traditional-Simplified"
            city = city.applyingTransform(StringTransform(transform), reverse: false) ?? city
        }
        if city.caseInsensitiveCompare(region) == .orderedSame { return region }
        return lang == .english ? city + ", " + region : region + " · " + city
    }

    static func read(ip: String, language: AppLanguage, using session: URLSession) async -> Self? {
        struct Response: Decodable { let success: Bool; let ip: String; let country_code: String?; let city: String? }
        guard IPFamily.v4.accepts(ip), !Task.isCancelled else { return nil }
        let code = language == .simplifiedChinese || language == .traditionalChinese ? "zh-CN" : language.rawValue
        var url = URLComponents(string: "https://ipwho.is/" + ip)!
        url.queryItems = [URLQueryItem(name: "fields", value: "success,ip,country_code,city"), URLQueryItem(name: "lang", value: code)]
        guard let (data, response) = try? await session.data(from: url.url!),
              (response as? HTTPURLResponse)?.statusCode == 200, data.count < 32768,
              let place = try? JSONDecoder().decode(Response.self, from: data), place.success, place.ip == ip else { return nil }
        return Self(country: place.country_code, city: place.city, language: language)
    }
}

struct IPObservation {
    let ip: String
    var place: IPPlace?
    let asn: String?
    let organization: String?
    var ping0Location: String?

    func location(in language: AppLanguage, quality: IPQuality?) -> (name: String, detail: String?)? {
        if let structured = place ?? IPPlace(country: quality?.ipinfoCountry, city: quality?.englishCity, language: .english) {
            return (structured.name(in: language), nil)
        }
        return ping0Location.map { ($0, "Ping0 · " + $0) }
    }

    static func read(using session: URLSession, language: AppLanguage) async -> [Self] {
        async let ping0 = NetworkDiagnostics.ping0(.v4, using: session)
        async let fallback = NetworkDiagnostics.address(.v4, using: session)
        let (primary, other) = await (ping0, fallback)
        let secondary = other.map { entry, _ in
            Self(ip: entry.ip, place: IPPlace(country: entry.country_code, city: entry.city, language: .english),
                 asn: entry.asn.map { "AS\($0)" }, organization: entry.isp ?? entry.organization)
        }
        var exits: [Self] = []
        if let primary {
            let same = secondary.flatMap { primary.matches($0.ip, family: .v4) ? $0 : nil }
            exits.append(Self(ip: primary.ip, place: same?.place, asn: primary.asn ?? same?.asn,
                              organization: primary.organization ?? same?.organization, ping0Location: primary.location))
        }
        if let secondary, primary?.matches(secondary.ip, family: .v4) != true { exits.append(secondary) }
        for index in exits.indices {
            if let place = exits[index].place, place.language == language, place.city?.isEmpty == false { continue }
            if let localized = await IPPlace.read(ip: exits[index].ip, language: language, using: session) {
                exits[index].place = localized
            }
        }
        return exits
    }
}

struct IPAddressBlock: View {
    @Environment(\.appLanguage) private var lang
    let servers: [VPSEndpoint]
    let observations: [IPObservation]?
    let quality: [String: IPQuality]
    var equalColumns = false
    @ViewState private var selectedIP: String?
    @ViewState private var showingEvidence = false
    @ScaledMetric(relativeTo: .callout) private var locationWidth: CGFloat = 94
    @ScaledMetric(relativeTo: .callout) private var asnWidth: CGFloat = 78

    var body: some View {
        let entries = observations ?? []
        let current = entries.first { $0.ip == selectedIP } ?? entries.first
        let address = current?.ip ?? (observations == nil ? "…" : lang.text("Unavailable"))
        let assessment = current.flatMap { quality[$0.ip] }
        let server = current.flatMap { IPQualityService.savedVPS(ip: $0.ip, servers: servers) }
        let type = assessment?.networkType?.rawValue ?? server.map { _ in lang.text("IDC (estimated)") }
        let routedASNs = assessment?.route?.origins.map { "AS\($0)" }.joined(separator: ", ")
        let location = current?.location(in: lang, quality: assessment)
        let typeSource = assessment?.typeSource ?? server.map { lang.text("Estimated from %@ in your VPS list.", $0.name) }
        return VStack(alignment: .leading, spacing: 3) {
            NetworkHeading {
                Text(verbatim: "IPv4").font(.headline).foregroundStyle(.primary)
            } actions: {
                if entries.count > 1 {
                    HeaderIconMenu {
                        ForEach(entries, id: \.ip) { entry in
                            Button { selectedIP = entry.ip } label: {
                                if current?.ip == entry.ip { Label(entry.ip, systemImage: "checkmark") }
                                else { Text(verbatim: entry.ip) }
                            }
                        }
                    } label: {
                        Image(systemName: "arrow.left.arrow.right")
                            .font(.system(size: DesignTokens.headerIconSize, weight: .medium))
                    }
                        .accessibilityLabel(lang.text("Switch exit address")).help(lang.text("Switch exit address"))
                }
                HeaderIconButton {
                    showingEvidence.toggle()
                } label: {
                    Image(systemName: "info.circle")
                        .font(.system(size: DesignTokens.headerIconSize, weight: .medium))
                }
                .disabled(assessment == nil)
                .accessibilityLabel(lang.text("IP evidence")).help(lang.text("IP evidence"))
                .popover(isPresented: $showingEvidence) {
                    if let current, let assessment {
                        IPEvidenceView(ip: current.ip, quality: assessment, server: server)
                    }
                }
            }
            Text(verbatim: address).font(.system(.body, design: current == nil ? .default : .monospaced))
                .foregroundStyle(current == nil ? Color.secondary : .primary)
                .lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(address)
                .frame(height: 18, alignment: .leading)
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 10) {
                    metric("Location", location?.name, location?.detail).frame(width: equalColumns ? nil : locationWidth)
                    metric("Provider", current?.organization)
                    metric("ASN", routedASNs ?? current?.asn).frame(width: equalColumns ? nil : asnWidth)
                }
                HStack(alignment: .top, spacing: 10) {
                    metric("IP type", type, typeSource).frame(width: equalColumns ? nil : locationWidth)
                    metric("Risk", assessment.flatMap { item in
                        item.risk.finding.map { lang.text($0, String(item.risk.listings ?? 0)) }
                    }, assessment.map(riskExplanation))
                    metric("Native IP", assessment?.origin.map { lang.text($0.rawValue) }, assessment.map(originExplanation))
                        .frame(width: equalColumns ? nil : asnWidth)
                }
            }.padding(.top, 8)
        }.font(.caption).foregroundStyle(.secondary)
        .onChange(of: assessment == nil) { _, missing in if missing { showingEvidence = false } }
    }

    private func originExplanation(_ quality: IPQuality) -> String {
        lang.text(quality.originExplanation) + "\n" + lang.text("Allocation %@ · RDAP %@", quality.allocated ?? "–", quality.registered ?? "–")
            + "\n" + "IPinfo " + (quality.ipinfoCountry ?? "–") + " · MaxMind " + (quality.maxmindCountry ?? "–")
    }

    private func riskExplanation(_ quality: IPQuality) -> String {
        let risk = quality.risk
        let count = risk.listings.map(String.init) ?? "–"
        let drop = risk.dropped.map { lang.text($0 ? "Listed" : "Not listed") } ?? "–"
        let isc = risk.recentISCReport.map { $0 ? (risk.lastReported ?? "–") : lang.text("No recent reports") } ?? "–"
        return lang.text("IPsum lists: %@ · Spamhaus DROP: %@", count, drop)
            + "\n" + lang.text("SANS ISC (30 days): %@", isc)
    }

    private func metric(_ label: String, _ value: String?, _ detail: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(lang.text(label)).lineLimit(1)
            Text(verbatim: value ?? "–").font(.callout).foregroundStyle(.primary)
                .lineLimit(2, reservesSpace: true).truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)
        }.frame(minWidth: 0, maxWidth: .infinity, alignment: .topLeading)
            .help(detail ?? value ?? lang.text("Insufficient data"))
            .accessibilityElement(children: .combine)
    }
}

@MainActor @Observable final class IPMeasurements {
    struct SiteCheck { let reading: HTTPReading? }

    private enum Reading {
        case address([IPObservation])
        case response(String, HTTPReading?)
    }

    private(set) var addresses: [IPObservation]?
    private(set) var sites: [String: SiteCheck] = [:]
    private let intelligence = IPQualityService()
    private(set) var quality: [String: IPQuality] = [:]
    private(set) var updated: Date?
    private var lastMeasuredLanguage: AppLanguage?

    func localizePlaces(for language: AppLanguage, using session: URLSession = NetworkDiagnostics.session()) async {
        defer { session.invalidateAndCancel() }
        guard var current = addresses, !current.isEmpty else { return }
        for index in current.indices {
            if let place = current[index].place, place.language == language, place.city?.isEmpty == false { continue }
            if let localized = await IPPlace.read(ip: current[index].ip, language: language, using: session) {
                guard !Task.isCancelled else { return }
                current[index].place = localized
            }
        }
        guard !Task.isCancelled else { return }
        addresses = current
        lastMeasuredLanguage = language
    }

    func measure(using session: URLSession = NetworkDiagnostics.session(), language: AppLanguage = .english) async {
        defer { session.invalidateAndCancel() }
        var hadSuccess = false
        await withTaskGroup(of: Reading.self) { group in
            group.addTask { .address(await IPObservation.read(using: session, language: language)) }
            var remaining = NetworkDiagnostics.sites.makeIterator()
            func scheduleNextSite() {
                guard let site = remaining.next(), !Task.isCancelled else { return }
                group.addTask {
                    // Keep each site's warmed connection for its three samples, then release it.
                    let probe = URLSession(configuration: session.configuration)
                    defer { probe.invalidateAndCancel() }
                    return .response(site.id, await NetworkDiagnostics.responseTime(site.url, using: probe))
                }
            }
            // Keep the Mac's own request queue out of the timing as much as possible.
            for _ in 0..<4 { scheduleNextSite() }
            for await result in group {
                guard !Task.isCancelled else { return }
                switch result {
                case let .address(observations):
                    if !observations.isEmpty || addresses == nil {
                        addresses = observations
                        if !observations.isEmpty { hadSuccess = true }
                    }
                case let .response(id, reading):
                    if reading != nil { hadSuccess = true }
                    sites[id] = SiteCheck(reading: reading)
                    scheduleNextSite()
                }
            }
        }
        // Finish the latency samples before fetching threat feeds on the same connection.
        guard !Task.isCancelled else { return }
        let exits = addresses ?? []
        let activeIPs = Set(exits.map(\.ip))
        quality = quality.filter { activeIPs.contains($0.key) }
        let configuration = session.configuration
        configuration.timeoutIntervalForRequest = 14
        configuration.timeoutIntervalForResource = 24
        let evidenceSession = URLSession(configuration: configuration)
        defer { evidenceSession.invalidateAndCancel() }
        for entry in exits {
            let result = await intelligence.lookup(ip: entry.ip, using: evidenceSession)
            guard !Task.isCancelled else { return }
            quality[entry.ip] = result
        }
        if !Task.isCancelled, hadSuccess {
            updated = Date()
            lastMeasuredLanguage = language
        }
    }

    func isFresh(within age: TimeInterval) -> Bool {
        guard let updated else { return false }
        return Date().timeIntervalSince(updated) < age
    }

    func needsPlaceLocalization(for language: AppLanguage) -> Bool {
        lastMeasuredLanguage != language && addresses?.isEmpty == false
    }
}

struct NetworkIPView: View {
    @Environment(\.appLanguage) private var lang
    let measurements: IPMeasurements
    let revision: Int
    let visible: Bool
    var servers: [VPSEndpoint] = []
    var availableWidth: CGFloat = 0
    @ViewState private var checking = false
    @ViewState private var lastRevision = 0

    private var wideLayout: Bool { availableWidth >= DesignTokens.networkTwoColumnBreakpoint }
    private var equalColumns: Bool { availableWidth >= DesignTokens.twoColumnBreakpoint }

    private var latencySummary: (median: Int, fast: Int, total: Int)? {
        let all = NetworkDiagnostics.sites
        let readings = all.compactMap { measurements.sites[$0.id]?.reading }
        let times = readings.compactMap(\.successfulMilliseconds).sorted()
        guard !times.isEmpty else { return nil }
        let fast = readings.filter { $0.signal == .fast }.count
        return (times[times.count / 2], fast, all.count)
    }

    var body: some View {
        let primaryIP = measurements.addresses?.first
        let primaryQuality = primaryIP.flatMap { measurements.quality[$0.ip] }
        let primaryServer = primaryIP.flatMap { IPQualityService.savedVPS(ip: $0.ip, servers: servers) }
        NetworkPage(destination: .ip) {
            if checking {
                ProgressView().controlSize(.small).fixedSize()
                    .accessibilityLabel(lang.text("Checking network"))
            }
        } content: {
            if wideLayout {
                HStack(alignment: .top, spacing: 14) {
                    VStack(spacing: 14) {
                        SectionCard {
                            IPAddressBlock(servers: servers, observations: measurements.addresses, quality: measurements.quality, equalColumns: true)
                        }
                        if let primaryIP, let primaryQuality {
                            SectionCard {
                                IPEvidenceInlineSection(ip: primaryIP.ip, quality: primaryQuality, server: primaryServer)
                            }
                        } else if primaryIP != nil {
                            SectionCard {
                                HStack(spacing: 8) {
                                    ProgressView().controlSize(.mini)
                                    Text(lang.text("IP evidence")).font(.callout).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .top)

                    SectionCard {
                        responseTimesCard(twoColumns: false, showBars: true)
                    }
                    .frame(width: min(max(340, availableWidth * 0.44), 440), alignment: .top)
                }
            } else {
                SectionCard {
                    IPAddressBlock(servers: servers, observations: measurements.addresses, quality: measurements.quality, equalColumns: equalColumns)
                }
                SectionCard {
                    responseTimesCard(twoColumns: equalColumns, showBars: !equalColumns)
                }
            }
            Text(measurements.updated.map { lang.text("Last checked %@", lang.timestamp($0)) } ?? " ")
                .font(.caption).lineLimit(1, reservesSpace: true).foregroundStyle(.secondary)
                .accessibilityHidden(measurements.updated == nil)
        }
        .task(id: visible ? revision : -1) {
            guard visible else { checking = false; return }
            let forced = revision != lastRevision
            lastRevision = revision
            var initial = true
            while !Task.isCancelled {
                if !initial || forced || !measurements.isFresh(within: 60) {
                    checking = true
                    await measurements.measure(language: lang)
                    guard !Task.isCancelled else { return }
                    checking = false
                } else if measurements.needsPlaceLocalization(for: lang) {
                    await measurements.localizePlaces(for: lang)
                    guard !Task.isCancelled else { return }
                }
                initial = false
                do { try await Task.sleep(for: .seconds(300)) } catch { return }
            }
        }
        .task(id: visible ? lang : nil) {
            guard visible, measurements.needsPlaceLocalization(for: lang) else { return }
            await measurements.localizePlaces(for: lang)
        }
    }

    private func responseTimesCard(twoColumns: Bool, showBars: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(lang.text("HTTPS response time")).font(.headline)
                    .help(lang.text("Warms up once, then shows the median of three HTTPS HEAD response times."))
                Spacer(minLength: 6)
                if let summary = latencySummary {
                    Text(lang.text("Median %@ ms · %@/%@ fast", String(summary.median), String(summary.fast), String(summary.total)))
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                }
            }
            if twoColumns {
                let all = NetworkDiagnostics.sites
                let split = (all.count + 1) / 2
                HStack(alignment: .top, spacing: 24) {
                    siteGrid(Array(all.prefix(split)), showBars: showBars)
                    siteGrid(Array(all.dropFirst(split)), showBars: showBars)
                }
            } else {
                siteGrid(NetworkDiagnostics.sites, showBars: showBars)
            }
        }
    }

    private func siteGrid(_ sites: [NetworkSite], showBars: Bool) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
            ForEach(sites) { site in
                let check = measurements.sites[site.id]
                WebsiteResponseRow(site: site, reading: check?.reading, finished: check != nil, showBar: showBars)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct IPEvidenceInlineSection: View {
    @Environment(\.appLanguage) private var lang
    let ip: String
    let quality: IPQuality
    let server: VPSEndpoint?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(lang.text("IP evidence")).font(.headline)
                Spacer()
                if let server {
                    Text(lang.text("Matches saved VPS: %@", server.name))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(lang.text("Native IP")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                kvRow("RIR allocation", registry(quality.allocated, range: quality.allocationPrefix))
                kvRow("RDAP registration", registry(quality.registered, range: quality.registeredRange))
                kvRow("IPinfo", quality.anycast ? "Anycast" : region(quality.ipinfoCountry))
                kvRow("MaxMind", region(quality.maxmindCountry))
            }
            Divider().opacity(0.45)
            VStack(alignment: .leading, spacing: 5) {
                Text(lang.text("Routing")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                kvRow("BGP · RIPE RIS", quality.route.map { $0.prefix + " · " + $0.origins.map { "AS\($0)" }.joined(separator: ", ") })
                kvRow("RPKI", authorization)
            }
            Divider().opacity(0.45)
            VStack(alignment: .leading, spacing: 5) {
                Text(lang.text("Risk")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                kvRow("IPsum", quality.risk.listings.map { lang.text("List hits: %@", String($0)) })
                kvRow("Spamhaus DROP", quality.risk.dropped.map { lang.text($0 ? "Listed" : "Not listed") })
                kvRow("SANS ISC (30 days)", quality.risk.recentISCReport.map { lang.text($0 ? "Recent reports" : "No recent reports") }
                    .map { [$0, quality.risk.lastReported].compactMap { $0 }.joined(separator: " · ") })
            }
        }
        .font(.callout)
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
        }.joined(separator: ", ")
    }

    private func region(_ code: String?) -> String? {
        code.flatMap { lang.locale.localizedString(forRegionCode: $0) ?? $0 }
    }

    private func registry(_ code: String?, range: String?) -> String? {
        let parts = [region(code), range].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func kvRow(_ label: String, _ value: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(lang.text(label)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 8)
            Text(verbatim: value ?? "–").font(.caption).foregroundStyle(.primary)
                .lineLimit(1).truncationMode(.middle)
        }
    }
}
