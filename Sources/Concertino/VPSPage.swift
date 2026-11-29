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
    @ViewState private var error: String?

    init(store: VPSStore, existing: VPSEndpoint?) {
        self.store = store
        self.existing = existing
        _name = ViewState(initialValue: existing?.name ?? "")
        _host = ViewState(initialValue: existing?.host ?? "")
        _port = ViewState(initialValue: existing?.port.map(String.init) ?? "")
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
                GridRow {
                    Text(lang.text("Test target"))
                    Text(verbatim: "speed.cloudflare.com").foregroundStyle(.secondary)
                }
            }
            Text(lang.text("Refresh checks packet loss and transfers 4 MiB four times in each direction per route."))
                .font(.caption).foregroundStyle(.secondary)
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
            let target = try VPSEndpoint(name: name, host: host, port: number, user: login)
            if store.save(target, replacing: existing) { dismiss() }
            else { error = "This server already exists." }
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
                VPSPanel(server: server, store: store, edit: { editor = .edit(server) }, remove: { removing = server })
            }
        }
        .onChange(of: visible, initial: true) { _, visible in
            if visible { store.beginVisit() }
        }
        .sheet(item: $editor) { item in VPSEditor(store: store, existing: item.server) }
        .confirmationDialog(lang.text("Remove VPS and its test history?"), isPresented: Binding(get: { removing != nil },
                            set: { if !$0 { removing = nil } }), titleVisibility: .visible, presenting: removing) { server in
            Button(lang.text("Remove"), role: .destructive) { store.remove(server) }
        }
    }
}

private struct VPSPanel: View {
    @Environment(\.appLanguage) private var lang
    let server: VPSEndpoint
    @ObservedObject var store: VPSStore
    let edit: () -> Void
    let remove: () -> Void
    @ViewState private var configured: [VPSRouteReading]?

    var body: some View {
        let run = store.samples[server.id]
        let paths = run.map { $0.routes ?? [] } ?? configured
        let loss = run?.pingLoss ?? store.losses[server.id]
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(verbatim: server.name).font(.headline)
                Spacer()
                if store.testing == server.id { ProgressView().controlSize(.small).accessibilityLabel(lang.text("Checking network")) }
                Menu {
                    Button(lang.text("Edit"), action: edit)
                    Button(lang.text("Remove"), role: .destructive, action: remove)
                } label: {
                    Image(systemName: "ellipsis").frame(width: 26, height: 26)
                }.menuStyle(.button).menuIndicator(.hidden).buttonStyle(HeaderIconStyle()).fixedSize()
                    .disabled(store.testing == server.id).help(lang.text("Server options"))
                    .accessibilityLabel(lang.text("Server options"))
            }
            VPSRouteDiagram(server: server, routes: paths, loss: loss)
            HStack {
                Text(lang.text("Ping loss")).foregroundStyle(.secondary)
                Text(verbatim: loss.map(lang.percent) ?? "–").monospacedDigit()
            }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 7) {
                GridRow {
                    Text(lang.text("Route")).frame(maxWidth: .infinity, alignment: .leading)
                    Text(lang.text("Download")).gridColumnAlignment(.trailing)
                    Text(lang.text("Upload")).gridColumnAlignment(.trailing)
                }.font(.caption).foregroundStyle(.secondary)
                if let paths, !paths.isEmpty {
                    ForEach(paths) { route in
                        GridRow {
                            Text(verbatim: "\(route.kind) :\(route.port)").lineLimit(1).help(route.name)
                            rate(route.downloads, attempts: route.attempts)
                            rate(route.uploads, attempts: route.attempts)
                        }
                    }
                } else {
                    GridRow {
                        Text(verbatim: paths == nil ? "–" : "SSH")
                        rate(run?.downloadMbps, attempts: VPSSample.attempts)
                        rate(run?.uploadMbps, attempts: VPSSample.attempts)
                    }
                }
            }.font(.callout).monospacedDigit()
            if let issue = run?.transferIssue {
                Text(lang.text(issue)).font(.caption).foregroundStyle(.secondary)
            }
        }
        .task(id: server) {
            let routes = await store.configuredRoutes(server)
            if !Task.isCancelled { configured = routes }
        }
    }

    private func rate(_ values: [Double]?, attempts: Int?) -> some View {
        Text(verbatim: vpsRate(values, lang: lang))
            .help(values.map { "\($0.count)/\(attempts ?? 0) · " + lang.text("Median of successful transfers") } ?? "–")
    }
}

func vpsRate(_ values: [Double]?, lang: AppLanguage) -> String {
    guard let median = values.flatMap(VPSSample.median) else { return "–" }
    return median.formatted(.number.precision(.fractionLength(0...1)).locale(lang.locale)) + " Mbps"
}
