import SwiftUI
import ConcertinoCore

enum NetworkDestination: String, CaseIterable {
    case ip = "IP"
    case vps = "VPS"

    var symbol: String { self == .ip ? "globe" : "server.rack" }
    var route: Route { self == .ip ? .ip : .vps }
}

private struct NetworkPage<Actions: View, Content: View>: View {
    let destination: NetworkDestination
    @ViewBuilder let actions: () -> Actions
    @ViewBuilder let content: () -> Content

    var body: some View {
        DetailScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 10) {
                    Image(systemName: destination.symbol).foregroundStyle(.secondary).accessibilityHidden(true)
                    Text(verbatim: destination.rawValue).font(.system(size: 27, weight: .semibold))
                    Spacer()
                    actions()
                }
                content()
            }
            .frame(maxWidth: 650, alignment: .leading)
            .padding(.horizontal, DetailLayout.trailingControlCenter).padding(.top, 20).padding(.bottom, 32)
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
                              organization: primary.organization ?? same?.organization))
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
    private static let infoButtonSize: CGFloat = 28
    @Environment(\.appLanguage) private var lang
    let servers: [VPSEndpoint]
    let observations: [IPObservation]?
    let quality: [String: IPQuality]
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
        let place = current?.place ?? IPPlace(country: assessment?.ipinfoCountry, city: assessment?.englishCity, language: .english)
        let typeSource = assessment?.typeSource ?? server.map { lang.text("Estimated from %@ in your VPS list.", $0.name) }
        return VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(verbatim: "IPv4").font(.headline).foregroundStyle(.primary)
                Spacer()
                if entries.count > 1 {
                    Menu {
                        ForEach(entries, id: \.ip) { entry in
                            Button { selectedIP = entry.ip } label: {
                                if current?.ip == entry.ip { Label(entry.ip, systemImage: "checkmark") }
                                else { Text(verbatim: entry.ip) }
                            }
                        }
                    } label: {
                        Image(systemName: "arrow.left.arrow.right").frame(width: 26, height: 26)
                    }
                        .menuStyle(.button).menuIndicator(.hidden).buttonStyle(HeaderIconStyle())
                        .fixedSize()
                        .accessibilityLabel(lang.text("Switch exit address")).help(lang.text("Switch exit address"))
                }
                Button {
                    showingEvidence.toggle()
                } label: {
                    Image(systemName: "info.circle")
                        .font(.system(size: 16))
                        .frame(width: Self.infoButtonSize, height: Self.infoButtonSize)
                }
                .buttonStyle(HeaderIconStyle()).disabled(assessment == nil)
                .accessibilityLabel(lang.text("IP evidence")).help(lang.text("IP evidence"))
                .popover(isPresented: $showingEvidence) {
                    if let current, let assessment {
                        IPEvidenceView(ip: current.ip, quality: assessment, server: server)
                    }
                }
            }
            // Center the trailing button on the content edge, directly under Refresh.
            .padding(.trailing, -Self.infoButtonSize / 2)
            .frame(height: 18)
            Text(verbatim: address).font(.system(.body, design: current == nil ? .default : .monospaced))
                .foregroundStyle(current == nil ? Color.secondary : .primary)
                .lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(address)
                .frame(height: 18, alignment: .leading)
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 10) {
                    metric("Location", place?.name(in: lang)).frame(width: locationWidth)
                    metric("Provider", current?.organization)
                    metric("ASN", routedASNs ?? current?.asn).frame(width: asnWidth)
                }
                HStack(alignment: .top, spacing: 10) {
                    metric("IP type", type, typeSource).frame(width: locationWidth)
                    metric("Risk", assessment.flatMap { item in
                        item.risk.finding.map { lang.text($0, String(item.risk.listings ?? 0)) }
                    }, assessment.map(riskExplanation))
                    metric("Native IP", assessment?.origin.map { lang.text($0.rawValue) }, assessment.map(originExplanation))
                        .frame(width: asnWidth)
                }
            }.padding(.top, 8)
        }.font(.caption).foregroundStyle(.secondary)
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

    func measure(using session: URLSession = NetworkDiagnostics.session(), language: AppLanguage = .english) async {
        defer { session.invalidateAndCancel() }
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
                    addresses = observations
                case let .response(id, reading):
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
        if !Task.isCancelled { updated = Date() }
    }
}

struct NetworkIPView: View {
    @Environment(\.appLanguage) private var lang
    let measurements: IPMeasurements
    let revision: Int
    let visible: Bool
    var servers: [VPSEndpoint] = []
    @ViewState private var checking = false

    var body: some View {
        NetworkPage(destination: .ip) {
            if checking {
                ProgressView().controlSize(.small).fixedSize()
                    .frame(width: 0, alignment: .center)
                    .accessibilityLabel(lang.text("Checking network"))
            }
        } content: {
            IPAddressBlock(servers: servers, observations: measurements.addresses, quality: measurements.quality)
            VStack(alignment: .leading, spacing: 12) {
                Text(lang.text("HTTPS response time")).font(.headline)
                    .help(lang.text("Warms up once, then shows the median of three HTTPS HEAD response times."))
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 12) {
                    ForEach(NetworkDiagnostics.sites) { site in
                        let check = measurements.sites[site.id]
                        WebsiteResponseRow(site: site, reading: check?.reading, finished: check != nil)
                    }
                }
            }
            Text(measurements.updated.map { lang.text("Last checked %@", lang.timestamp($0)) } ?? " ")
                .font(.caption).lineLimit(1, reservesSpace: true).foregroundStyle(.secondary)
                .accessibilityHidden(measurements.updated == nil)
        }
        .task(id: visible ? "\(revision)/\(lang.rawValue)" : nil) {
            guard visible else { checking = false; return }
            while !Task.isCancelled {
                checking = true
                await measurements.measure(language: lang)
                guard !Task.isCancelled else { return }
                checking = false
                do { try await Task.sleep(for: .seconds(300)) } catch { return }
            }
        }
    }
}

@MainActor final class VPSStore: ObservableObject {
    private struct Saved: Codable {
        var servers: [VPSEndpoint] = []
        var history: [String: [VPSSample]] = [:]
    }

    @Published private var saved: Saved
    @Published private(set) var testing: String?
    private let defaults: UserDefaults
    private let key = "network.vps.v1"
    var servers: [VPSEndpoint] { saved.servers }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        saved = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
    }

    func history(_ server: VPSEndpoint) -> [VPSSample] { saved.history[server.id] ?? [] }
    private func persist() { defaults.set(try? JSONEncoder().encode(saved), forKey: key) }

    func save(_ server: VPSEndpoint, replacing old: VPSEndpoint? = nil) -> Bool {
        let existing = Set(saved.servers.filter { $0.id != old?.id }.map(\.id))
        guard !existing.contains(server.id) else { return false }
        if let old, let index = saved.servers.firstIndex(of: old) {
            saved.servers[index] = server
            if old.id != server.id {
                saved.history[old.id] = nil
            }
        } else { saved.servers.append(server) }
        persist()
        return true
    }

    func remove(_ server: VPSEndpoint) {
        saved.servers.removeAll { $0.id == server.id }
        saved.history[server.id] = nil
        persist()
    }

    func test(_ server: VPSEndpoint) {
        guard testing == nil else { return }
        testing = server.id
        Task {
            let sample = await VPSDiagnostics.test(server)
            saved.history[server.id] = Array(([sample] + history(server)).prefix(5))
            persist()
            testing = nil
        }
    }
}

struct NetworkVPSView: View {
    @Environment(\.appLanguage) private var lang
    @ObservedObject var store: VPSStore
    @ViewState private var editing = false
    @ViewState private var selected: VPSEndpoint?
    @ViewState private var removing: VPSEndpoint?

    var body: some View {
        NetworkPage(destination: .vps) {
            Button { selected = nil; editing = true } label: {
                Label(lang.text("Add VPS"), systemImage: "plus")
            }
        } content: {
            if store.servers.isEmpty {
                Text(lang.text("Add a hostname, IP address or SSH alias to test a server from this Mac."))
                    .foregroundStyle(.secondary)
            }
            ForEach(store.servers) { server in
                VStack(alignment: .leading, spacing: 9) {
                    HStack {
                        Text(verbatim: server.name).font(.headline)
                        Spacer()
                        if store.testing == server.id { ProgressView().controlSize(.small) }
                        Button(lang.text("Run test")) { store.test(server) }.disabled(store.testing != nil)
                        Menu {
                            Button(lang.text("Edit")) { selected = server; editing = true }
                            Button(lang.text("Remove"), role: .destructive) { removing = server }
                        } label: {
                            Image(systemName: "ellipsis").frame(width: 26, height: 26)
                        }
                            .menuStyle(.button).menuIndicator(.hidden).buttonStyle(HeaderIconStyle())
                            .fixedSize().disabled(store.testing == server.id)
                            .help(lang.text("Server options"))
                            .accessibilityLabel(lang.text("Server options"))
                    }
                    Text(verbatim: server.id).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                    let runs = store.history(server)
                    if let latest = runs.first {
                        sample(latest)
                        if runs.count > 1 {
                            DisclosureGroup(lang.text("Previous tests")) {
                                VStack(alignment: .leading, spacing: 12) {
                                    ForEach(runs.dropFirst()) { run in sample(run) }
                                }
                            }.font(.caption)
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $editing) {
            VPSEditor(store: store, existing: selected)
        }
        .confirmationDialog(lang.text("Remove VPS and its test history?"), isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { server in
            Button(lang.text("Remove"), role: .destructive) { store.remove(server) }
        }
    }

    private func sample(_ run: VPSSample) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(lang.timestamp(run.id)).font(.caption).foregroundStyle(.secondary)
            LabeledContent(lang.text("Ping loss"), value: run.pingLoss.map(lang.percent) ?? "–")
            metric("TCP connect", run.tcpMilliseconds, "ms")
            if let values = run.downloadMbps { metric("Download", values, "Mbps") }
            if let values = run.uploadMbps { metric("Upload", values, "Mbps") }
            if let issue = run.transferIssue { Text(lang.text(issue)).font(.caption).foregroundStyle(.secondary) }
        }.font(.callout).monospacedDigit()
    }

    private func metric(_ title: String, _ values: [Double], _ unit: String) -> some View {
        let median = VPSSample.median(values).map { $0.formatted(.number.precision(.fractionLength(0...1)).locale(lang.locale)) + " " + unit } ?? "–"
        let completed = "\(values.count)/\(VPSSample.attempts)"
        return LabeledContent(lang.text(title), value: median + " · " + completed)
            .help(lang.text("Median of successful attempts · completed/attempted"))
    }
}

private struct VPSEditor: View {
    @Environment(\.appLanguage) private var lang
    @Environment(\.dismiss) private var dismiss
    let store: VPSStore
    let existing: VPSEndpoint?
    @ViewState private var name = ""
    @ViewState private var host = ""
    @ViewState private var port = ""
    @ViewState private var login = ""
    @ViewState private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(lang.text(existing == nil ? "Add VPS" : "Edit VPS")).font(.title2.bold())
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 9) {
                field("Host", $host, "example.com")
                field("Name", $name, lang.text("Optional"))
                field("SSH user", $login, lang.text("SSH configuration"))
                field("Port", $port, lang.text("SSH configuration or 22"))
                GridRow {
                    Text(lang.text("Test target"))
                    Text(verbatim: "speed.cloudflare.com").foregroundStyle(.secondary)
                }
            }
            Text(lang.text("Each test checks Ping and TCP, then transfers 4 MiB four times in each direction through SSH."))
                .font(.caption).foregroundStyle(.secondary)
            if let error { Text(lang.text(error)).foregroundStyle(.red).font(.caption) }
            HStack {
                Spacer()
                Button(lang.text("Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(lang.text("Save")) { save() }.keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width: 400)
        .onAppear {
            if let existing {
                name = existing.name; host = existing.host; port = existing.port.map(String.init) ?? ""
                login = existing.user ?? ""
            }
        }
    }

    private func field(_ label: String, _ text: Binding<String>, _ hint: String) -> some View {
        GridRow { Text(lang.text(label)); TextField("", text: text, prompt: Text(verbatim: hint)).accessibilityLabel(lang.text(label)) }
    }

    private func save() {
        do {
            let number = UInt16(port)
            guard port.isEmpty || number != nil else { throw VPSEndpoint.Validation.invalidEndpoint }
            let target = try VPSEndpoint(name: name, host: host, port: number, user: login)
            if store.save(target, replacing: existing) { dismiss() }
            else { error = "This server already exists." }
        } catch { self.error = "Check the host, SSH user and port (1–65535)." }
    }
}
