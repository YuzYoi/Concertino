import SwiftUI
import ConcertinoCore

private struct VPSEditor: View {
    @Environment(\.appLanguage) private var lang
    @Environment(\.dismiss) private var dismiss
    let store: VPSStore
    let existing: VPSEndpoint?
    @ViewState private var name: String
    @ViewState private var host: String
    @ViewState private var port: String
    @ViewState private var login: String
    @ViewState private var target: String
    @ViewState private var error: String?

    init(store: VPSStore, existing: VPSEndpoint?) {
        self.store = store
        self.existing = existing
        _name = ViewState(initialValue: existing?.name ?? "")
        _host = ViewState(initialValue: existing?.host ?? "")
        _port = ViewState(initialValue: existing?.port.map(String.init) ?? "")
        _target = ViewState(initialValue: (existing?.testTarget ?? .standard).address)
        _login = ViewState(initialValue: existing?.user ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(lang.text(existing == nil ? "Add VPS" : "Edit VPS")).font(.title2.bold())
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 9) {
                field("Host", $host, "example.com")
                field("Name", $name, lang.text("Optional"))
                field("SSH user", $login, lang.text("SSH configuration"))
                field("Port", $port, lang.text("SSH configuration or 22"))
                field("Test target", $target, VPSTestTarget.standard.address)
                    .help(lang.text("Use an HTTPS service with GET /__down and POST /__up endpoints."))
            }
            Text(lang.text("Refresh checks packet loss and transfers 4 MiB four times in each direction per route."))
                .font(.caption).foregroundStyle(.secondary)
            if !target.isEmpty, target != VPSTestTarget.standard.address {
                Text(lang.text("Use an HTTPS service with GET /__down and POST /__up endpoints."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let error { Text(lang.text(error)).foregroundStyle(.red).font(.caption) }
            HStack {
                Spacer()
                Button(lang.text("Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(lang.text(existing == nil ? "Add VPS" : "Save")) { save() }.keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width: 400)
    }

    private func field(_ label: String, _ text: Binding<String>, _ hint: String) -> some View {
        GridRow { Text(lang.text(label)); TextField("", text: text, prompt: Text(verbatim: hint)).accessibilityLabel(lang.text(label)) }
    }

    private func save() {
        do {
            let number = UInt16(port)
            guard port.isEmpty || number != nil else { throw VPSEndpoint.Validation.invalidEndpoint }
            let target = try VPSEndpoint(name: name, host: host, port: number, user: login, testTarget: VPSTestTarget(target))
            if store.save(target, replacing: existing) { dismiss() }
            else { error = "This server already exists." }
        } catch VPSEndpoint.Validation.invalidTarget {
            error = "Enter an HTTPS test target, such as speed.cloudflare.com."
        } catch { self.error = "Check the host, SSH user and port (1–65535)." }
    }
}

private enum VPSEditDestination: Identifiable {
    case add, edit(VPSEndpoint)
    var server: VPSEndpoint? {
        if case .edit(let server) = self { return server }
        return nil
    }
    var id: String { server.map { "edit/" + $0.id } ?? "add" }
}

struct NetworkVPSView: View {
    @Environment(\.appLanguage) private var lang
    @ObservedObject var store: VPSStore
    var visible: Bool
    @ViewState private var editor: VPSEditDestination?
    @ViewState private var removing: VPSEndpoint?
    @ViewState private var connections: [String: [UInt16: VPSActivity]] = [:]

    var body: some View {
        NetworkPage(destination: .vps) {
            Button { editor = .add } label: {
                Image(systemName: "plus").frame(width: 26, height: 26)
            }
            .buttonStyle(HeaderIconStyle()).help(lang.text("Add VPS")).accessibilityLabel(lang.text("Add VPS"))
        } content: {
            if store.servers.isEmpty {
                Text(lang.text("Add a hostname, IP address or SSH alias to test a server from this Mac.")).foregroundStyle(.secondary)
            }
            ForEach(store.servers) { server in
                VPSPanel(server: server, store: store, visible: visible, connections: connections[server.id],
                         edit: { editor = .edit(server) }, remove: { removing = server })
            }
        }
        .sheet(item: $editor) { item in VPSEditor(store: store, existing: item.server) }
        .task(id: visible ? store.servers.map(\.id) : []) {
            connections = [:]
            guard visible, !store.servers.isEmpty else { return }
            await monitor(store.servers)
        }
        .onDisappear { connections = [:] }
        .confirmationDialog(lang.text("Remove VPS and its test history?"), isPresented: Binding(get: { removing != nil },
                            set: { if !$0 { removing = nil } }), titleVisibility: .visible, presenting: removing) { server in
            Button(lang.text("Remove"), role: .destructive) { store.remove(server) }
        }
    }

    @MainActor private func monitor(_ servers: [VPSEndpoint]) async {
        var previous: VPSSocketSnapshot?
        var addresses: [String: Set<String>] = [:]
        var resolveAfter = Date.distantPast
        while !Task.isCancelled {
            if Date() >= resolveAfter {
                for server in servers {
                    guard !Task.isCancelled else { return }
                    addresses[server.id] = await VPSDiagnostics.peerAddresses(for: server)
                }
                resolveAfter = Date().addingTimeInterval(60)
            }
            let peers = Set(addresses.values.joined())
            let snapshot = peers.isEmpty ? nil : await VPSDiagnostics.connections(to: peers)
            guard !Task.isCancelled else { return }
            var states: [String: [UInt16: VPSActivity]] = [:]
            if let activity = snapshot?.activity(since: previous) {
                for (id, hosts) in addresses where !hosts.isEmpty {
                    var ports: [UInt16: VPSActivity] = [:]
                    for (peer, state) in activity where hosts.contains(peer.address) {
                        ports[peer.port, default: .connected].formUnion(state)
                    }
                    states[id] = ports
                }
            }
            if connections != states { connections = states }
            previous = snapshot
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
        }
    }
}

private struct VPSPanel: View {
    @Environment(\.appLanguage) private var lang
    let server: VPSEndpoint
    @ObservedObject var store: VPSStore
    let visible: Bool
    let connections: [UInt16: VPSActivity]?
    let edit: () -> Void
    let remove: () -> Void
    @ViewState private var configured: VPSRoutePlan?
    @ViewState private var readingServer = false
    @ViewState private var routeMessage: String?

    var body: some View {
        let testing = store.testing == server.id
        let run = testing ? nil : store.samples[server.id]
        let plan = testing ? store.currentRoutes : (run?.routePlan ?? configured)
        let ping = testing ? store.currentPing : run?.ping
        let loss = ping?.loss ?? run?.pingLoss
        VStack(alignment: .leading, spacing: 12) {
            NetworkHeading {
                Text(verbatim: server.name).font(.headline).lineLimit(1).help(server.name)
            } actions: {
                if testing { ProgressView().controlSize(.small).accessibilityLabel(lang.text("Checking network")) }
                Menu {
                    Button(lang.text("Read routes via SSH")) { routeMessage = nil; readingServer = true }
                        .disabled(readingServer)
                    Button(lang.text("Edit"), action: edit)
                    Button(lang.text("Remove"), role: .destructive, action: remove)
                } label: {
                    Image(systemName: "ellipsis").frame(width: 26, height: 26)
                }.menuStyle(.button).menuIndicator(.hidden).buttonStyle(HeaderIconStyle()).fixedSize()
                    .frame(width: DetailLayout.networkControlSize, height: DetailLayout.networkControlSize)
                    .disabled(testing).help(lang.text("Server options"))
                    .accessibilityLabel(lang.text("Server options"))
            }
            VPSRouteDiagram(server: server, plan: testing ? store.currentRoutes : (configured ?? plan),
                            serverRoutes: store.importedRoutes(server), connections: visible && !testing ? connections : nil,
                            lastReadings: run?.routes ?? [], testing: testing, loss: loss, flow: visible && testing ? store.flow : nil)
            if readingServer || routeMessage != nil {
                Text(lang.text(readingServer ? "Reading server routes…" : (routeMessage ?? "")))
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Text(lang.text("Ping loss")).foregroundStyle(.secondary)
                Text(verbatim: loss.map(lang.percent) ?? "–").monospacedDigit()
                if let ping {
                    Text(lang.text("%@/%@ replies", String(ping.received), String(ping.sent)))
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 7) {
                GridRow {
                    Text(lang.text("Route")).frame(maxWidth: .infinity, alignment: .leading)
                    Text(lang.text("Download")).foregroundStyle(TransferColor(direction: .download)).gridColumnAlignment(.trailing)
                    Text(lang.text("Upload")).foregroundStyle(TransferColor(direction: .upload)).gridColumnAlignment(.trailing)
                }.font(.caption).foregroundStyle(.secondary)
                if case .proxy(let paths) = plan {
                    ForEach(paths) { route in
                        GridRow {
                            Text(verbatim: "\(route.kind) :\(route.port)").lineLimit(1).help(route.name)
                            rate(route.downloads, attempts: route.attempts, timeouts: route.downloadTimeouts)
                            rate(route.uploads, attempts: route.attempts, timeouts: route.uploadTimeouts)
                        }
                    }
                } else {
                    GridRow {
                        if case .ssh = plan { Text(verbatim: "SSH") } else { Text(verbatim: "–") }
                        rate(run?.downloadMbps, attempts: VPSSample.attempts, timeouts: run?.downloadTimeouts)
                        rate(run?.uploadMbps, attempts: VPSSample.attempts, timeouts: run?.uploadTimeouts)
                    }
                }
            }.font(.callout).monospacedDigit()
            if case .unavailable = plan {
                Text(lang.text("Could not read the proxy route configuration.")).font(.caption).foregroundStyle(.secondary)
            } else if let issue = run?.transferIssue {
                Text(lang.text(issue)).font(.caption).foregroundStyle(.secondary)
            }
            if let run {
                Text(lang.text("Last checked %@", lang.timestamp(run.id))).font(.caption).foregroundStyle(.secondary)
            }
        }
        .task(id: server) {
            configured = nil
            let routes = await store.configuredRoutes(server)
            if !Task.isCancelled { configured = routes }
        }
        .task(id: readingServer) {
            guard readingServer else { return }
            let message = await store.readServerRoutes(server)
            if !Task.isCancelled { routeMessage = message; readingServer = false }
        }
    }

    private func rate(_ values: [Double]?, attempts: Int?, timeouts: Int?) -> some View {
        let measured = values != nil && attempts != nil
        let empty = measured && values?.isEmpty == true
        let title = empty ? lang.text(timeouts == attempts ? "Timed out" : "Failed") : vpsRate(values, lang: lang)
        return VStack(alignment: .trailing, spacing: 2) {
            Text(verbatim: title).foregroundStyle(empty ? Color.secondary : .primary)
            if let values, let attempts, values.count < attempts {
                let count = "\(values.count)/\(attempts)"
                let detail = timeouts.flatMap { $0 > 0 && $0 < attempts ? lang.text("%@ timed out", String($0)) : nil }
                Text(verbatim: [count, detail].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.help(lang.text("Median of successful transfers"))
    }
}

func vpsRate(_ values: [Double]?, lang: AppLanguage) -> String {
    guard let median = values.flatMap(VPSSample.median) else { return "–" }
    return median.formatted(.number.precision(.fractionLength(0...1)).locale(lang.locale)) + " Mbps"
}
