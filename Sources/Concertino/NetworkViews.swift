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
            .padding(.horizontal, 30).padding(.top, 20).padding(.bottom, 32)
            .frame(maxWidth: .infinity)
        }
    }
}

struct IPObservation {
    let ip: String
    let location: String?
    let asn: String?
    let organization: String?

    static func read(_ family: IPFamily, using session: URLSession) async -> [Self] {
        async let ping0 = NetworkDiagnostics.ping0(family, using: session)
        async let fallback = NetworkDiagnostics.address(family, using: session)
        let (primary, other) = await (ping0, fallback)
        var observations: [Self] = []
        if let primary {
            observations.append(Self(ip: primary.ip, location: primary.location,
                                     asn: primary.asn, organization: primary.organization))
        }
        if let (entry, _) = other, primary?.matches(entry.ip, family: family) != true {
            let place = [entry.city, entry.country].compactMap { $0 }.joined(separator: ", ")
            observations.append(Self(ip: entry.ip, location: place.isEmpty ? nil : place,
                                     asn: entry.asn.map { "AS\($0)" }, organization: entry.isp ?? entry.organization))
        }
        return observations
    }
}

struct IPAddressBlock: View {
    @Environment(\.appLanguage) private var lang
    let family: IPFamily
    let observations: [IPObservation]?
    let quality: [String: IPQuality]
    @ViewState private var selectedIP: String?
    @ScaledMetric(relativeTo: .caption) private var detailLineHeight: CGFloat = 14

    var body: some View {
        let entries = observations ?? []
        let current = entries.first { $0.ip == selectedIP } ?? entries.first
        let address = current?.ip ?? (observations == nil ? "…" : lang.text("Unavailable"))
        let place = [current?.location, current?.asn].compactMap { $0 }.joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(verbatim: family.rawValue).font(.headline).foregroundStyle(.primary)
                Spacer()
                if entries.count > 1 {
                    Menu {
                        ForEach(entries, id: \.ip) { entry in
                            Button { selectedIP = entry.ip } label: {
                                if current?.ip == entry.ip { Label(entry.ip, systemImage: "checkmark") }
                                else { Text(verbatim: entry.ip) }
                            }
                        }
                    } label: { Image(systemName: "arrow.left.arrow.right") }
                        .menuStyle(.borderlessButton).fixedSize().controlSize(.small)
                        .accessibilityLabel(lang.text("Switch exit address")).help(lang.text("Switch exit address"))
                }
            }.frame(height: 18)
            Text(verbatim: address).font(.system(.body, design: current == nil ? .default : .monospaced))
                .foregroundStyle(current == nil ? Color.secondary : .primary)
                .lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(address)
                .frame(height: 18, alignment: .leading)
            // Reserve the same text lines for pending, unavailable and populated results.
            Text(verbatim: place).lineLimit(1).help(place)
                .frame(height: detailLineHeight, alignment: .topLeading)
            Text(verbatim: current?.organization ?? "").lineLimit(2).help(current?.organization ?? "")
                .frame(height: 2 * detailLineHeight, alignment: .topLeading)
            let assessment = current.flatMap { quality[$0.ip] }
            HStack(alignment: .top, spacing: 10) {
                metric("IP type", assessment?.networkType.map { lang.text($0) }, assessment?.typeSource)
                metric("Risk score", assessment?.risk.score.map { "\($0)/100" }, assessment.map(riskExplanation))
                metric("Native IP", assessment?.likelyNative.map { lang.text($0 ? "Likely native" : "Country mismatch") },
                       assessment.map { lang.text("Registered %@ · Located %@", $0.registered ?? "–", $0.located ?? "–") + " (RDAP · " + ($0.locationSource ?? "–") + ")" })
            }.padding(.top, 2)
        }.font(.caption).foregroundStyle(.secondary)
    }

    private func riskExplanation(_ quality: IPQuality) -> String {
        let count = quality.risk.listings.map(String.init) ?? "–"
        let drop = quality.risk.dropped.map { lang.text($0 ? "Listed" : "Not listed") } ?? "–"
        return lang.text("IPsum lists: %@ · Spamhaus DROP: %@", count, drop)
            + "\n" + lang.text("Eight list hits or a DROP listing scores 100. Higher means more evidence of abuse.")
            + (family == .v6 && quality.risk.score == nil ? "\n" + lang.text("IPv6 has no comparable IPsum coverage.") : "")
    }

    private func metric(_ label: String, _ value: String?, _ detail: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(lang.text(label)).lineLimit(1)
            Text(verbatim: value ?? "–").font(.callout).foregroundStyle(.primary)
                .lineLimit(1).minimumScaleFactor(0.75)
        }.frame(maxWidth: .infinity, alignment: .leading)
            .help(detail ?? lang.text("Insufficient data"))
            .accessibilityElement(children: .combine)
    }
}

@MainActor @Observable final class IPMeasurements {
    struct SiteCheck { let reading: HTTPReading? }

    private enum Reading {
        case address(IPFamily, [IPObservation])
        case response(String, HTTPReading?)
    }

    private(set) var addresses: [IPFamily: [IPObservation]] = [:]
    private(set) var sites: [String: SiteCheck] = [:]
    private let intelligence = IPQualityService()
    private(set) var quality: [String: IPQuality] = [:]
    private(set) var updated: Date?

    func measure(using session: URLSession = NetworkDiagnostics.session()) async {
        defer { session.invalidateAndCancel() }
        await withTaskGroup(of: Reading.self) { group in
            for family in IPFamily.allCases {
                group.addTask { .address(family, await IPObservation.read(family, using: session)) }
            }
            var remaining = NetworkDiagnostics.sites.makeIterator()
            func scheduleNextSite() {
                guard let site = remaining.next(), !Task.isCancelled else { return }
                group.addTask {
                    .response(site.id, await NetworkDiagnostics.responseTime(site.url, using: session))
                }
            }
            // Keep the Mac's own request queue out of the timing as much as possible.
            for _ in 0..<4 { scheduleNextSite() }
            for await result in group {
                guard !Task.isCancelled else { return }
                switch result {
                case let .address(family, observations):
                    addresses[family] = observations
                case let .response(id, reading):
                    sites[id] = SiteCheck(reading: reading)
                    scheduleNextSite()
                }
            }
        }
        // Finish the latency samples before fetching threat feeds on the same connection.
        guard !Task.isCancelled else { return }
        let exits = addresses
        let activeIPs = Set(exits.values.flatMap { $0 }.map(\.ip))
        quality = quality.filter { activeIPs.contains($0.key) }
        await withTaskGroup(of: [String: IPQuality].self) { group in
            for (family, entries) in exits {
                group.addTask { [intelligence] in
                    var values: [String: IPQuality] = [:]
                    for entry in entries {
                        guard !Task.isCancelled else { break }
                        values[entry.ip] = await intelligence.lookup(ip: entry.ip, asn: entry.asn, family: family, using: session)
                    }
                    return values
                }
            }
            for await values in group {
                guard !Task.isCancelled else { return }
                quality.merge(values) { _, new in new }
            }
        }
        if !Task.isCancelled { updated = Date() }
    }
}

struct NetworkIPView: View {
    @Environment(\.appLanguage) private var lang
    let measurements: IPMeasurements
    let revision: Int
    let visible: Bool
    @ViewState private var checking = false

    var body: some View {
        NetworkPage(destination: .ip) {
            if checking {
                ProgressView().controlSize(.small).accessibilityLabel(lang.text("Checking network"))
            }
        } content: {
            ForEach(IPFamily.allCases, id: \.self) { family in
                IPAddressBlock(family: family, observations: measurements.addresses[family], quality: measurements.quality)
            }
            VStack(alignment: .leading, spacing: 12) {
                Text(lang.text("HTTPS response time")).font(.headline)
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
        .task(id: visible ? revision : nil) {
            guard visible else { checking = false; return }
            while !Task.isCancelled {
                checking = true
                await measurements.measure()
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
