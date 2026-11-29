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

struct NetworkIPView: View {
    private enum Reading {
        case address(IPFamily, ExitAddress?, String?)
        case response(String, Int?, Int?)
    }

    @Environment(\.appLanguage) private var lang
    let revision: Int
    let visible: Bool
    @ViewState private var addresses: [IPFamily: ExitAddress] = [:]
    @ViewState private var sources: [IPFamily: String] = [:]
    @ViewState private var times: [String: Int] = [:]
    @ViewState private var codes: [String: Int] = [:]
    @ViewState private var finished: Set<String> = []
    @ViewState private var updated: Date?

    var body: some View {
        NetworkPage(destination: .ip) {
            if finished.count < IPFamily.allCases.count + NetworkDiagnostics.sites.count {
                ProgressView().controlSize(.small).accessibilityLabel(lang.text("Checking network"))
            }
        } content: {
            ForEach(IPFamily.allCases, id: \.self) { family in
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: family.rawValue).font(.headline)
                    if let entry = addresses[family] {
                        Text(verbatim: entry.ip).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                        let details = [entry.city, entry.country, entry.isp ?? entry.organization, entry.asn.map { "AS\($0)" }]
                        Text(verbatim: (details.compactMap { $0 } + [sources[family]].compactMap { $0 }).joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text(finished.contains(family.rawValue) ? lang.text("Unavailable") : "…").foregroundStyle(.secondary)
                    }
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 12) {
                Text(lang.text("HTTPS response time")).font(.headline)
                ForEach(NetworkDiagnostics.sites, id: \.0) { name, _ in
                    HStack {
                        Text(verbatim: name)
                        Spacer()
                        if let ms = times[name], let code = codes[name] {
                            if code >= 400 { Text(verbatim: "HTTP \(code)").font(.caption).foregroundStyle(.secondary) }
                            Text(verbatim: "\(ms) ms").monospacedDigit()
                        } else {
                            Text(finished.contains(name) ? lang.text("Unavailable") : "…").foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if let updated { Text(lang.text("Last checked %@", lang.timestamp(updated))).font(.caption).foregroundStyle(.secondary) }
        }
        .task(id: visible ? revision : nil) {
            guard visible else { return }
            while !Task.isCancelled {
                await measure()
                do { try await Task.sleep(for: .seconds(300)) } catch { return }
            }
        }
    }

    @MainActor private func measure() async {
        let session = NetworkDiagnostics.session()
        defer { session.invalidateAndCancel() }
        finished = []; updated = nil
        addresses = [:]; times = [:]; codes = [:]; sources = [:]
        await withTaskGroup(of: Reading.self) { group in
            for family in IPFamily.allCases {
                group.addTask {
                    let result = await NetworkDiagnostics.address(family, using: session)
                    return .address(family, result?.0, result?.1)
                }
            }
            for (name, url) in NetworkDiagnostics.sites {
                group.addTask {
                    let result = await NetworkDiagnostics.responseTime(url, using: session)
                    return .response(name, result?.milliseconds, result?.status)
                }
            }
            for await result in group {
                guard !Task.isCancelled else { return }
                switch result {
                case let .address(family, value, source):
                    addresses[family] = value; sources[family] = source; finished.insert(family.rawValue)
                case let .response(name, ms, code):
                    times[name] = ms; codes[name] = code; finished.insert(name)
                }
            }
        }
        if !Task.isCancelled { updated = Date() }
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
                Divider()
                VStack(alignment: .leading, spacing: 9) {
                    HStack {
                        Text(verbatim: server.name).font(.headline)
                        Spacer()
                        if store.testing == server.id { ProgressView().controlSize(.small) }
                        Button(lang.text("Run test")) { store.test(server) }.disabled(store.testing != nil)
                        Menu {
                            Button(lang.text("Edit")) { selected = server; editing = true }
                            Button(lang.text("Remove"), role: .destructive) { removing = server }
                        } label: { Image(systemName: "ellipsis") }
                            .menuStyle(.borderlessButton).fixedSize().disabled(store.testing == server.id)
                            .accessibilityLabel(lang.text("Server options"))
                    }
                    Text(verbatim: server.id).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                    let runs = store.history(server)
                    if let latest = runs.first {
                        sample(latest)
                        if runs.count > 1 {
                            DisclosureGroup(lang.text("Previous tests")) {
                                ForEach(runs.dropFirst()) { run in Divider(); sample(run) }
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
