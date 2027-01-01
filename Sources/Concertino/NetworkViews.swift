import SwiftUI
import ConcertinoCore

enum NetworkTab: String, CaseIterable {
    case proxy = "Proxy", ip = "IP", profiles = "Profiles", rules = "Rules"

    static let sections: [Self] = [.proxy, .ip]
    var section: Self { self == .ip ? .ip : .proxy }

    static let symbol = "network"
}

enum NetworkAnchor: Hashable { case vps }

/// Only a gesture in the proxy page cancels a pending reveal. The sidebar and
/// popovers have separate scroll views, even when they share the same window.
private struct NetworkScrollObserver: NSViewRepresentable {
    let onScroll: () -> Void

    func makeNSView(context: Context) -> Marker { Marker() }
    func updateNSView(_ view: Marker, context: Context) { view.onScroll = onScroll }

    final class Marker: NSView {
        var onScroll: (() -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let event = NSScrollView.willStartLiveScrollNotification
            NotificationCenter.default.removeObserver(self, name: event, object: nil)
            guard window != nil, let scroll = enclosingScrollView else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(started(_:)), name: event, object: scroll)
        }

        @objc private func started(_ notification: Notification) { onScroll?() }
    }
}

struct NetworkHeading<Title: View, Actions: View>: View {
    @ViewBuilder let title: () -> Title
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack(spacing: 8) {
            title()
            Spacer(minLength: 6)
            HStack(spacing: 8) { actions() }
        }.frame(height: DetailLayout.networkControlSize)
    }
}

struct NetworkPage<Content: View>: View {
    @Environment(\.detailLayout) private var pageLayout
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let loading: Bool
    @ViewBuilder let content: (NetworkTab) -> Content

    var body: some View {
        let tab = store.networkTab
        VStack(spacing: 0) {
            if tab != tab.section {
                HStack(spacing: 8) {
                    HeaderIconButton { store.networkTab = .proxy } label: { Image(systemName: "chevron.backward") }
                        .help(lang.text("Back")).accessibilityLabel(lang.text("Back"))
                    Text(lang.text(tab.rawValue)).font(.body).lineLimit(1).accessibilityAddTraits(.isHeader)
                    Spacer()
                    DetailLoadingIndicator(active: loading).accessibilityLabel(lang.text("Checking network"))
                }
                .padding(.horizontal, DetailLayout.pageInset)
                .padding(.top, pageLayout.topInset)
            }
            ZStack(alignment: .top) {
                ScrollViewReader { reader in
                    DetailScrollView {
                        // An outgoing detail view must keep its own tab until its transition finishes.
                        VStack(alignment: .leading, spacing: pageLayout.gap) { content(tab) }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, DetailLayout.pageInset)
                            .padding(.top, tab == tab.section ? pageLayout.topInset : pageLayout.gap).padding(.bottom, 28)
                            .background {
                                if tab == .proxy, store.revealVPS {
                                    NetworkScrollObserver { store.revealVPS = false }
                                        .allowsHitTesting(false).accessibilityHidden(true)
                                }
                            }
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { _ in
                                // The live rules above VPS can arrive after the first layout.
                                if tab == .proxy, store.revealVPS { reader.scrollTo(NetworkAnchor.vps, anchor: .top) }
                            }
                    }
                    .task(id: store.revealVPS) {
                        guard tab == .proxy, store.revealVPS else { return }
                        await Task.yield()
                        guard !Task.isCancelled, store.route == .network, store.networkTab == .proxy, store.revealVPS else { return }
                        reader.scrollTo(NetworkAnchor.vps, anchor: .top)
                    }
                }
                .id(tab)
                .transition(reduceMotion ? .identity : AppMotion.replacement)
            }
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
    @Binding var selectedIP: String?
    var equalColumns = false
    var lastAddressCheck: String?
    var evidenceIsInline = false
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
                Text(verbatim: "IPv4").font(AppTypography.sectionTitle).foregroundStyle(.primary)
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
                if !evidenceIsInline {
                    InfoButton(label: lang.text("IP evidence")) {
                        if let current, let assessment {
                            IPEvidenceView(ip: current.ip, quality: assessment, server: server)
                        }
                    }
                    .disabled(assessment == nil)
                }
            }
            Text(verbatim: address).font(.system(.body, design: current == nil ? .default : .monospaced))
                .foregroundStyle(current == nil ? Color.secondary : .primary)
                .lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(address)
                .frame(height: 18, alignment: .leading)
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 10) {
                    metric("Location", location?.name, location?.detail).frame(width: equalColumns ? nil : locationWidth)
                    metric("Provider", current?.organization, reserveLine: !equalColumns || evidenceIsInline)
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
            }.padding(.vertical, 9)
            Text(lastAddressCheck ?? lang.text("Checking…")).font(.subheadline).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }.font(.subheadline).foregroundStyle(.secondary)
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

    private func metric(_ label: String, _ value: String?, _ detail: String? = nil, reserveLine: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(lang.text(label)).lineLimit(1)
            Text(verbatim: value ?? "–").font(.callout).foregroundStyle(.primary)
                .lineLimit(2, reservesSpace: reserveLine).truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)
        }.frame(minWidth: 0, maxWidth: .infinity, alignment: .topLeading)
            .help(detail ?? value ?? lang.text("Insufficient data"))
            .accessibilityElement(children: .combine)
    }
}

@MainActor @Observable final class IPMeasurements {
    private enum Reading {
        case address([IPObservation])
        case response(String, SiteReport)
    }

    // Publish progress while keeping the previous complete set intact for cancellation.
    private struct Results {
        var addresses: [IPObservation]?
        var addressVerifiedAt: Date?
        var addressGeneration: Int?
        var addressCheckFailed = false
        var language: AppLanguage?
        var sites: [String: SiteReport] = [:]
        var sitesCheckedAt: Date?
        var trend: SiteTrend?

        var verifiedIPs: Set<String>? {
            guard !addressCheckFailed, let addresses, !addresses.isEmpty else { return nil }
            return Set(addresses.map(\.ip))
        }
    }
    private var lastResults = Results()
    private var pendingResults: Results?
    private var results: Results { pendingResults ?? lastResults }
    var addresses: [IPObservation]? { results.addresses }
    var addressVerifiedAt: Date? { results.addressVerifiedAt }
    var addressCheckFailed: Bool { results.addressCheckFailed }
    var sites: [String: SiteReport] { results.sites }
    var sitesCheckedAt: Date? { results.sitesCheckedAt }
    var trend: SiteTrend? { results.trend }
    private let intelligence = IPQualityService()
    private(set) var quality: [String: IPQuality] = [:]
    private struct LoadReport {
        let result: Responsiveness
        var exits: Set<String>?

        init(_ result: Responsiveness, verified: Set<String>?) {
            self.result = result
            if let verified, matches(verified) { exits = verified }
        }

        func matches(_ current: Set<String>) -> Bool {
            if let exits { return exits == current }
            // Only IPv4 is checked on the IP page. The load test's IPv6
            // timing cannot identify the IPv4 exit even when it succeeds.
            if let ip = result.observedIPv4 { return current.contains(ip) }
            // Keep a failed attempt's message when there are no readings at all.
            return result.ipv4 == nil && result.ipv6 == nil && result.idle == nil
        }
    }
    private var loadReport: LoadReport?
    // Only a new test awaiting its first confirmation can need an explanation.
    // An already verified report simply expires when the exit changes.
    private var showLoadNotice = false
    var responsiveness: Responsiveness? {
        guard let loadReport else { return nil }
        // A first visit can show the test on its own. Never put the report
        // next to a different exit or a previous address after a failed check.
        guard let exits = results.verifiedIPs else { return addressVerifiedAt == nil ? loadReport.result : nil }
        return loadReport.matches(exits) ? loadReport.result : nil
    }
    func loadStatus(in lang: AppLanguage) -> String? {
        guard loadTest == nil, showLoadNotice, responsiveness == nil else { return nil }
        if let loadReport {
            if !checking && addressCheckFailed { return nil }
            if checking || loadReport.result.observedIPv4 != nil {
                return lang.text("Test complete. Verifying the exit IP…")
            }
        }
        return lang.text("The test could not be matched to this exit. Run it again on the current connection.")
    }
    private(set) var loadTest: Task<Void, Never>?
    private var loadGeneration = 0
    private var refreshTask: Task<Void, Never>?
    var checking: Bool { refreshTask != nil }

    func cancelLoad() {
        loadGeneration &+= 1
        loadTest?.cancel()
        loadTest = nil
        showLoadNotice = false
    }

    func testLoad(configuration: URLSessionConfiguration = NetworkDiagnostics.probeConfiguration(),
                  journal: NetworkJournal? = nil) {
        guard loadTest == nil else { return }
        // A refresh initially displays the previous grid. Only take the full
        // set of exits if this generation has already verified it.
        let exits = results.addressGeneration == measurementGeneration ? results.verifiedIPs : nil
        // A manual test takes priority. Drain the old requests before measuring
        // idle latency, including shared reputation feeds that outlive a caller.
        let generation = loadGeneration, refresh = refreshTask
        refresh?.cancel()
        loadTest = Task {
            await refresh?.value
            guard !Task.isCancelled, generation == loadGeneration else { return }
            let result = try? await Responsiveness.check(configuration: configuration)
            guard !Task.isCancelled, generation == loadGeneration else { return }
            self.loadReport = result.map { LoadReport($0, verified: exits) }
            self.showLoadNotice = result != nil && self.loadReport?.exits == nil
            if let address = result?.observedIPv4, self.results.verifiedIPs?.contains(address) == false {
                // A cached IP can be recent yet belong to the previous network.
                // Let the normal post-test refresh confirm the new exit now.
                self.completedGeneration = nil
            }
            if let result {
                let down = result.download.impact == .elevated
                let up = result.upload.impact == .elevated
                if down || up { journal?.add(.load(down: down, up: up), at: result.measuredAt) }
            }
            self.loadTest = nil
        }
    }

    private var measurementGeneration = 0
    private var completedGeneration: Int?
    private var lastRevision = 0

    func localizePlaces(for language: AppLanguage, using session: URLSession = NetworkDiagnostics.session()) async {
        defer { session.invalidateAndCancel() }
        let generation = measurementGeneration
        guard !checking, loadTest == nil, let snapshot = addresses, !snapshot.isEmpty else { return }
        var localizedByIP: [String: IPPlace] = [:]
        for entry in snapshot {
            if let place = entry.place, place.language == language, place.city?.isEmpty == false { continue }
            if let localized = await IPPlace.read(ip: entry.ip, language: language, using: session) {
                guard !Task.isCancelled, generation == measurementGeneration else { return }
                localizedByIP[entry.ip] = localized
            }
        }
        guard !Task.isCancelled, generation == measurementGeneration, var current = addresses else { return }
        var changed = false
        for index in current.indices {
            if let localized = localizedByIP[current[index].ip] {
                current[index].place = localized
                changed = true
            }
        }
        if changed { lastResults.addresses = current }
        lastResults.language = language
    }

    // A newly mounted IP page can reuse the last manual refresh. Keep the
    // revision with its results so returning to the page won't replay a click.
    func needsMeasurement(revision: Int) -> Bool {
        revision != lastRevision || !isFresh(within: 60)
    }

    func measure(using session: URLSession = NetworkDiagnostics.session(), language: AppLanguage = .english,
                 revision: Int = 0, journal: NetworkJournal? = nil) async {
        guard !Task.isCancelled, loadTest == nil else { session.invalidateAndCancel(); return }
        refreshTask?.cancel()
        if loadReport == nil { showLoadNotice = false }
        let manual = revision != lastRevision
        lastRevision = revision
        measurementGeneration &+= 1
        let generation = measurementGeneration
        let refresh = Task {
            await collect(using: session, language: language, generation: generation, manual: manual, journal: journal)
        }
        refreshTask = refresh
        await withTaskCancellationHandler {
            await refresh.value
        } onCancel: {
            refresh.cancel()
        }
        if generation == measurementGeneration { refreshTask = nil }
    }

    private func collect(using session: URLSession, language: AppLanguage, generation: Int,
                         manual: Bool, journal: NetworkJournal?) async {
        defer {
            session.invalidateAndCancel()
            if generation == measurementGeneration { pendingResults = nil }
        }
        guard !Task.isCancelled, generation == measurementGeneration else { return }
        pendingResults = Results(addresses: lastResults.addresses, addressVerifiedAt: lastResults.addressVerifiedAt,
                                 addressCheckFailed: lastResults.addressCheckFailed, language: lastResults.language)
        var verifiedExits: [IPObservation] = []
        await withTaskGroup(of: Reading.self) { group in
            group.addTask { .address(await IPObservation.read(using: session, language: language)) }
            var remaining = NetworkDiagnostics.sites.makeIterator()
            func scheduleNextSite() {
                guard let site = remaining.next(), !Task.isCancelled else { return }
                group.addTask {
                    // Keep each site's warmed connection for its three samples, then release it.
                    let probe = URLSession(configuration: session.configuration)
                    defer { probe.invalidateAndCancel() }
                    return .response(site.id, await NetworkDiagnostics.siteReport(site.url, using: probe))
                }
            }
            // Keep the Mac's own request queue out of the timing as much as possible.
            for _ in 0..<4 { scheduleNextSite() }
            for await result in group {
                guard !Task.isCancelled, measurementGeneration == generation else { return }
                switch result {
                case let .address(observations):
                    pendingResults?.addressCheckFailed = observations.isEmpty
                    verifiedExits = observations
                    if !observations.isEmpty {
                        pendingResults?.addresses = observations
                        pendingResults?.addressVerifiedAt = Date()
                        pendingResults?.addressGeneration = generation
                        pendingResults?.language = language
                    } else if addresses == nil {
                        pendingResults?.addresses = []
                    }
                case let .response(id, reading):
                    pendingResults?.sites[id] = reading
                    scheduleNextSite()
                }
            }
        }
        // Finish the latency samples before fetching threat feeds on the same connection.
        guard !Task.isCancelled, measurementGeneration == generation, var completed = pendingResults else { return }
        let checkedAt = Date()
        completed.sitesCheckedAt = checkedAt
        let sameExit = !lastResults.addressCheckFailed && !completed.addressCheckFailed &&
            !verifiedExits.isEmpty && lastResults.addresses?.map(\.ip) == verifiedExits.map(\.ip)
        journal?.record(completed.sites, at: checkedAt, sameExit: sameExit)
        if let lastCheck = lastResults.sitesCheckedAt, sameExit {
            completed.trend = SiteTrend(from: lastResults.sites, at: lastCheck, to: completed.sites, at: checkedAt)
        }
        if let report = loadReport, let exits = completed.verifiedIPs {
            // An unavailable exit is inconclusive. Keep the report until a
            // successful check confirms or contradicts its original exit.
            if report.matches(exits) {
                loadReport?.exits = exits
                showLoadNotice = false
            } else { loadReport = nil }
        }
        lastResults = completed
        pendingResults = nil
        guard !verifiedExits.isEmpty else { return }
        let activeIPs = Set(verifiedExits.map(\.ip))
        quality = quality.filter { activeIPs.contains($0.key) }
        if manual {
            await intelligence.prepareManualRefresh(for: activeIPs)
            guard !Task.isCancelled, measurementGeneration == generation else { return }
        }
        let configuration = session.configuration
        configuration.timeoutIntervalForRequest = 14
        configuration.timeoutIntervalForResource = 24
        let evidenceSession = URLSession(configuration: configuration)
        defer { evidenceSession.invalidateAndCancel() }
        for entry in verifiedExits {
            let result = await intelligence.lookup(ip: entry.ip, using: evidenceSession)
            guard !Task.isCancelled, measurementGeneration == generation else { return }
            quality[entry.ip] = result
        }
        // The user can leave between the latency samples and the last exit lookup.
        // Even an older quality record for the same IP cannot complete this refresh.
        completedGeneration = generation
    }

    func addressStatus(in language: AppLanguage) -> String? {
        guard let addressVerifiedAt else { return addressCheckFailed ? language.text("Exit IP unavailable") : nil }
        return language.text(addressCheckFailed ? "Could not verify the exit IP. Last verified %@." : "Last checked %@",
                             language.timestamp(addressVerifiedAt))
    }

    func isFresh(within age: TimeInterval) -> Bool {
        guard completedGeneration == measurementGeneration, !addressCheckFailed,
              let addressVerifiedAt, let sitesCheckedAt else { return false }
        let elapsed = Date().timeIntervalSince(min(addressVerifiedAt, sitesCheckedAt))
        return elapsed >= 0 && elapsed < age
    }

    var latencySummary: (median: Int, fast: Int, total: Int)? {
        Self.latencySummary(for: sites)
    }

    static func latencySummary(for reports: [String: SiteReport]) -> (median: Int, fast: Int, total: Int)? {
        let visible = NetworkDiagnostics.sites.compactMap { reports[$0.id] }
        guard let median = medianLatency(visible.compactMap(\.reading)) else { return nil }
        let fast = visible.filter(\.fast).count
        return (median, fast, NetworkDiagnostics.sites.count)
    }

    static func medianLatency(_ readings: [HTTPReading]) -> Int? {
        let times = readings.compactMap(\.successfulMilliseconds).sorted()
        guard !times.isEmpty else { return nil }
        let lower = Double(times[(times.count - 1) / 2]), upper = Double(times[times.count / 2])
        return Int(((lower + upper) / 2).rounded())
    }

    func needsPlaceLocalization(for language: AppLanguage) -> Bool {
        !addressCheckFailed && results.language != language && addresses?.isEmpty == false
    }
}

struct NetworkIPView: View {
    @Environment(\.detailLayout) private var pageLayout
    @Environment(\.appLanguage) private var lang
    let measurements: IPMeasurements
    let journal: NetworkJournal
    let revision: Int
    let visible: Bool
    var servers: [VPSEndpoint] = []
    var availableWidth: CGFloat = 0
    @ViewState private var selectedIP: String?

    private var wideLayout: Bool { availableWidth >= DesignTokens.networkTwoColumnBreakpoint }
    private var equalColumns: Bool { availableWidth >= DesignTokens.twoColumnBreakpoint }

    var body: some View {
        let entries = measurements.addresses ?? []
        let selectedEntry = entries.first { $0.ip == selectedIP } ?? entries.first
        let selectedQuality = selectedEntry.flatMap { measurements.quality[$0.ip] }
        let selectedServer = selectedEntry.flatMap { IPQualityService.savedVPS(ip: $0.ip, servers: servers) }
        VStack(alignment: .leading, spacing: pageLayout.gap) {
            if wideLayout {
                HStack(alignment: .top, spacing: pageLayout.gap) {
                    VStack(spacing: pageLayout.gap) {
                        SectionCard {
                            IPAddressBlock(servers: servers, observations: measurements.addresses, quality: measurements.quality,
                                           selectedIP: $selectedIP, equalColumns: true, lastAddressCheck: measurements.addressStatus(in: lang),
                                           evidenceIsInline: true)
                        }
                        if let selectedEntry, let selectedQuality {
                            SectionCard {
                                IPEvidenceView(ip: selectedEntry.ip, quality: selectedQuality, server: selectedServer, inline: true)
                                    .frame(maxHeight: .infinity, alignment: .top)
                            }
                        } else {
                            SectionCard {
                                HStack(spacing: 8) {
                                    Text(lang.text("IP evidence")).font(AppTypography.sectionTitle)
                                    if measurements.addressCheckFailed {
                                        Text(lang.text("Insufficient data")).font(.callout).foregroundStyle(.secondary)
                                    } else {
                                        ProgressView().controlSize(.mini)
                                    }
                                }
                                .frame(maxHeight: .infinity, alignment: .top)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .top)

                    SectionCard {
                        ResponseBoard(sites: measurements.sites, checkedAt: measurements.sitesCheckedAt,
                                      twoColumns: false, trend: measurements.trend)
                    }
                    .frame(width: min(max(340, availableWidth * 0.44), 560), alignment: .top)
                }
                .fixedSize(horizontal: false, vertical: true)
            } else {
                SectionCard {
                    IPAddressBlock(servers: servers, observations: measurements.addresses, quality: measurements.quality,
                                   selectedIP: $selectedIP, equalColumns: equalColumns, lastAddressCheck: measurements.addressStatus(in: lang))
                }
                SectionCard {
                    ResponseBoard(sites: measurements.sites, checkedAt: measurements.sitesCheckedAt,
                                  twoColumns: equalColumns, trend: measurements.trend)
                }
            }
            SectionCard {
                let running = measurements.loadTest != nil
                ResponsivenessCard(report: measurements.responsiveness, running: running,
                                   checking: measurements.checking, notice: measurements.loadStatus(in: lang)) {
                    if running { measurements.cancelLoad() }
                    else { measurements.testLoad(journal: journal) }
                }
            }
        }
        .onDisappear { measurements.cancelLoad() }
        .onChange(of: visible) { _, visible in if !visible { measurements.cancelLoad() } }
        .task(id: visible && measurements.loadTest == nil ? revision : nil) {
            guard visible, measurements.loadTest == nil else { return }
            while !Task.isCancelled {
                if measurements.needsMeasurement(revision: revision) {
                    await measurements.measure(language: lang, revision: revision, journal: journal)
                    guard !Task.isCancelled else { return }
                }
                do { try await Task.sleep(for: .seconds(300)) } catch { return }
            }
        }
        .task(id: visible && !measurements.checking && measurements.loadTest == nil ? lang : nil) {
            guard visible, !measurements.checking, measurements.loadTest == nil,
                  measurements.needsPlaceLocalization(for: lang) else { return }
            await measurements.localizePlaces(for: lang)
        }
    }
}
