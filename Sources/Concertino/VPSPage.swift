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
            }
            Text(lang.text("Each test measures ping loss and attempts four 4 MiB uploads and downloads per route."))
                .font(.caption).foregroundStyle(.secondary)
            if let error { Text(lang.text(error)).foregroundStyle(.red).font(.caption) }
            HStack {
                Spacer()
                Button(lang.text("Cancel")) { dismiss() }
                    .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 14))
                    .keyboardShortcut(.cancelAction)
                Button(lang.text(existing == nil ? "Add VPS" : "Save")) { save() }
                    .buttonStyle(InlineActionStyle(appearance: .primary, inset: 16))
                    .keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width: 400)
    }

    private func field(_ label: String, _ text: Binding<String>, _ hint: String) -> some View {
        GridRow { Text(lang.text(label)); TextField("", text: text, prompt: Text(verbatim: hint)).accessibilityLabel(lang.text(label)) }
    }

    private func save() {
        do {
            let trimmedPort = port.trimmingCharacters(in: .whitespacesAndNewlines)
            let number = UInt16(trimmedPort)
            guard trimmedPort.isEmpty || number != nil else { throw VPSEndpoint.Validation.invalidEndpoint }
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
    @ObservedObject var traffic: VPSLiveTraffic
    var visible: Bool
    var availableWidth: CGFloat = 0
    @ViewState private var editor: VPSEditDestination?
    @ViewState private var removing: VPSEndpoint?
    @ViewState private var failedRemoval: VPSEndpoint?

    private var columns: [GridItem] {
        availableWidth >= 860 && store.servers.count > 1
            ? [GridItem(.flexible(), spacing: 14, alignment: .top), GridItem(.flexible(), spacing: 14, alignment: .top)]
            : [GridItem(.flexible(), alignment: .top)]
    }

    var body: some View {
        NetworkPage(destination: .vps) {
            HStack(spacing: 8) {
                if !store.servers.isEmpty {
                    VPSAction(title: lang.text("Test all")) { store.refresh(.all) }
                        .keyboardShortcut("r")
                        .disabled(store.testing != nil)
                        .help(lang.text("Test all") + " ⌘R")
                }
                HeaderIconButton { editor = .add } label: {
                    Image(systemName: "plus")
                        .font(.system(size: DesignTokens.headerIconSize, weight: .medium))
                }
                .help(lang.text("Add VPS")).accessibilityLabel(lang.text("Add VPS"))
            }
        } content: {
            let vpnNodes = store.activeVPNNodes(in: traffic.applications)
            if !vpnNodes.isEmpty {
                SectionCard(accentTint: AppPalette.ocean) {
                    ActiveVPNCard(nodes: vpnNodes)
                }
            }
            if store.servers.isEmpty && vpnNodes.isEmpty {
                SectionCard {
                    Text(lang.text("Add a hostname, IP address or SSH alias to test a server from this Mac.")).foregroundStyle(.secondary)
                }
            } else if !store.servers.isEmpty {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
                    ForEach(store.servers) { server in
                        SectionCard {
                            VPSPanel(server: server, store: store, traffic: traffic, visible: visible,
                                     edit: { editor = .edit(server) }, remove: { removing = server })
                        }
                    }
                }
            }
        }
        .sheet(item: $editor) { item in VPSEditor(store: store, existing: item.server) }
        .onChange(of: visible, initial: true) { _, visible in store.setPageVisible(visible) }
        .onDisappear { store.setPageVisible(false) }
        .confirmationDialog(lang.text("Remove VPS and its test history?"), isPresented: Binding(get: { removing != nil },
                            set: { if !$0 { removing = nil } }), titleVisibility: .visible, presenting: removing) { server in
            Button(lang.text("Remove"), role: .destructive) {
                if !store.remove(server) { failedRemoval = server }
            }
            .disabled(store.testing == server.id)
        }
        .alert(lang.text("Could not remove the VPS and its test history."),
               isPresented: Binding(get: { failedRemoval != nil }, set: { if !$0 { failedRemoval = nil } }),
               presenting: failedRemoval) { server in
            Button(lang.text("Remove Configuration Only"), role: .destructive) {
                store.remove(server, includingHistory: false)
            }.disabled(store.testing == server.id)
            Button(lang.text("Cancel"), role: .cancel) {}
        } message: { _ in
            Text(lang.text("You can remove the server from this list and keep its test history."))
        }
    }
}

private struct VPSAction: View {
    let title: String
    var appearance: InlineActionStyle.Appearance = .tinted
    let action: () -> Void

    var body: some View {
        Button(title, action: action)
            .font(.callout)
            .buttonStyle(InlineActionStyle(appearance: appearance, inset: appearance == .plain ? 6 : 12))
            .fixedSize()
    }
}

private struct VPSPanel: View {
    @ViewState private var showingHistory = false
    @Environment(\.appLanguage) private var lang
    let server: VPSEndpoint
    @ObservedObject var store: VPSStore
    @ObservedObject var traffic: VPSLiveTraffic
    let visible: Bool
    private var source: VPSRouteSource? { traffic.source(for: server) }
    let edit: () -> Void
    let remove: () -> Void
    private var configured: VPSRoutePlan? { store.cachedRoutes(for: server, source: source) }

    var body: some View {
        let testing = store.testing == server.id
        let history = store.history[server.id] ?? []
        let run = testing ? nil : history.first
        let diagramPlan = testing ? store.currentRoutes ?? configured : configured
        let imported = store.importedRoutes(server, supplementing: diagramPlan)
        let apps = visible && store.testing == nil ? liveApps : nil
        let ping = testing ? store.currentPing : run?.ping
        let loss = testing ? ping?.loss : run?.measuredPingLoss
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 9) {
                let name = Text(verbatim: server.name).font(.headline).lineLimit(1).help(server.name)
                let status = testStatus(testing: testing, imported: imported, apps: apps).fixedSize()
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { name.fixedSize(); Spacer(minLength: 0); status }
                    VStack(alignment: .leading, spacing: 3) { name; status }
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack(spacing: 8) {
                    if store.testing == nil {
                        VPSAction(title: lang.text("Test")) {
                            store.refresh(.server(server))
                        }
                        .help(lang.text("Test this server"))
                        .accessibilityLabel(lang.text("Test this server"))
                        .accessibilityHint(server.name)
                    }
                    HeaderIconMenu {
                        Button(lang.text("Edit"), action: edit)
                        Button(lang.text("Remove"), role: .destructive, action: remove)
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .disabled(testing).help(lang.text("Server options"))
                    .accessibilityLabel(lang.text("Server options"))
                }.fixedSize()
            }
            .frame(minHeight: 34)
            VPSRouteDiagram(server: server, plan: diagramPlan,
                            serverRoutes: imported, connections: visible && store.testing == nil ? traffic.connections[server.id] : nil,
                            applicationRates: apps,
                            showsApplicationOutlets: { if case .ssh = diagramPlan { return false }; return true }(),
                            lastTest: run, testing: testing, loss: loss, flow: visible && testing ? store.flow : nil)
                .frame(maxWidth: 500)
                .frame(maxWidth: .infinity, alignment: .center)
            if case .unavailable = diagramPlan {
                Text(lang.text("Could not read the proxy route configuration.")).font(.caption).foregroundStyle(.secondary)
            }
            Hairline()
            if let run {
                HStack {
                    Text(lang.text("Last test")).font(.callout.weight(.semibold))
                    Spacer()
                    Text(lang.timestamp(run.id)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    VPSAction(title: lang.text("History"), appearance: .plain) {
                        showingHistory.toggle()
                    }
                    .popover(isPresented: $showingHistory) {
                        VPSTestHistory(server: server, runs: history)
                    }
                }
            } else if !testing {
                Text(lang.text("No tests yet")).font(.callout).foregroundStyle(.secondary)
            }
            if testing || run != nil {
                VPSResults(plan: testing ? store.currentRoutes : run?.routePlan, run: run, ping: ping, loss: loss)
            }
        }
        .onChange(of: testing) { _, active in
            if active { showingHistory = false }
        }
        .task(id: visible ? source : nil) {
            guard visible, let source else { return }
            while !Task.isCancelled {
                let routes = await store.configuredRoutes(server, source: source)
                guard !Task.isCancelled, routes.needsRetry else { return }
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
            }
        }
    }

    @ViewBuilder
    private func testStatus(testing: Bool, imported: [VPSServerRoute], apps: [VPSApplicationRate]?) -> some View {
        if testing {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini).accessibilityHidden(true)
                SummaryLabel(text: lang.text("Testing…"))
            }
        } else if store.testing != nil {
            SummaryLabel(text: lang.text("Monitoring paused"))
        } else if visible {
            trafficLabel(imported: imported, apps: apps)
        }
    }

    private func trafficLabel(imported: [VPSServerRoute], apps: [VPSApplicationRate]?) -> SummaryLabel {
        var ports = imported.map(\.port)
        if case .proxy(let routes, _) = configured { ports += routes.map(\.port) }
        switch traffic.status(for: server.id, ports: ports, apps: apps) {
        case .live: return SummaryLabel(text: lang.text("Live"), dot: AppPalette.emerald)
        case .idle: return SummaryLabel(text: lang.text("Idle"))
        case .unavailable: return SummaryLabel(text: lang.text("No live data"))
        }
    }

    private var liveApps: [VPSApplicationRate]? {
        guard let applications = traffic.applications, case .proxy(let routes, _) = configured else { return nil }
        return VPSApplicationRate.matching(Set(routes.map(\.name)), in: applications)
    }
}

private struct VPSTestHistory: View {
    @Environment(\.appLanguage) private var lang
    let server: VPSEndpoint
    let runs: [VPSSample]
    private let horizontalInset: CGFloat = 20

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(lang.text("Recent tests")).font(.headline)
                Spacer()
                Text(verbatim: server.name).lineLimit(1).foregroundStyle(.secondary)
            }
            .padding(.horizontal, horizontalInset)
            ViewThatFits(in: .vertical) {
                readings.fixedSize(horizontal: false, vertical: true)
                ScrollView { readings }
            }.frame(maxHeight: 395, alignment: .top)
        }
        .padding(.vertical, 16).frame(width: 426).fixedSize(horizontal: false, vertical: true)
    }

    private var readings: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(runs) { run in
                Hairline()
                VPSResults(plan: run.routePlan, run: run, ping: run.ping, loss: run.measuredPingLoss, historical: true)
            }
        }
        // Keep the trailing inset inside the scroll view, clear of the overlay scroller.
        .padding(.horizontal, horizontalInset)
    }
}

private struct VPSResults: View {
    @Environment(\.appLanguage) private var lang
    let plan: VPSRoutePlan?
    let run: VPSSample?
    let ping: VPSPing?
    let loss: Double?
    var historical = false

    private var summary: String? {
        guard let result = VPSTestSummary(run) else { return nil }
        if case .pingLoss = result { return nil }
        let label = result.display(in: lang)
        if let value = label.value, let unit = label.unit { return value + " " + unit }
        return label.fallback
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    readingTitle.fixedSize()
                    Spacer(minLength: 0)
                    pingResult.fixedSize()
                }
                VStack(alignment: .leading, spacing: 6) {
                    readingTitle
                    pingResult
                }
            }
            if case .unavailable = plan {
                if run != nil && historical {
                    Text(lang.text("The route configuration was unavailable during this test."))
                        .font(.callout).foregroundStyle(.secondary)
                }
            } else {
                transferTable(plan: plan, run: run)
                if case .proxy(_, true) = plan {
                    Text(lang.text("Some routes could not be identified.")).font(.caption).foregroundStyle(.secondary)
                }
            }
            if !historical, let issue = run?.transferIssue {
                Text(lang.text(issue)).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var readingTitle: some View {
        if historical, let run {
            Text(lang.timestamp(run.id)).font(.callout.weight(.semibold)).monospacedDigit()
        } else if let summary {
            Text(verbatim: summary).font(.callout.weight(.medium))
        }
    }

    private var pingResult: some View {
        HStack(spacing: 6) {
            Text(lang.text("Ping loss")).foregroundStyle(.secondary)
            Text(verbatim: loss.map(lang.percent) ?? "–")
            if let ping, !historical {
                Text(lang.text("%@/%@ replies", String(ping.received), String(ping.sent)))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.font(.callout).monospacedDigit().accessibilityElement(children: .combine)
    }

    private func transferTable(plan: VPSRoutePlan?, run: VPSSample?) -> some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 7) {
            GridRow {
                Text(lang.text("Route")).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                Text(lang.text("Download")).lineLimit(1).foregroundStyle(TransferColor(direction: .download)).gridColumnAlignment(.trailing)
                Text(lang.text("Upload")).lineLimit(1).foregroundStyle(TransferColor(direction: .upload)).gridColumnAlignment(.trailing)
            }.font(.caption).foregroundStyle(.secondary)
            if case .proxy(let paths, _) = plan {
                ForEach(paths) { route in
                    GridRow {
                        Text(verbatim: "\(route.kind) :\(route.port)").lineLimit(1).help(route.name)
                        if route.unavailable == true {
                            Text(lang.text("Unavailable")).foregroundStyle(.secondary)
                                .gridCellColumns(2).gridCellAnchor(.trailing)
                        } else {
                            rate(route.downloads, attempts: route.attempts, timeouts: route.downloadTimeouts)
                            rate(route.uploads, attempts: route.attempts, timeouts: route.uploadTimeouts)
                        }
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

private struct ActiveVPNCard: View {
    @Environment(\.appLanguage) private var lang
    let nodes: [VPSStore.ActiveVPNNode]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                CardIcon(kind: .vpn, color: AppPalette.ocean)
                Text(lang.text("Clash / VPN")).font(.headline).lineLimit(1)
                SummaryLabel(
                    text: lang.text("%@ active", lang.number(nodes.count)),
                    dot: AppPalette.emerald
                )
                Spacer(minLength: 0)
            }
            VStack(spacing: 8) {
                ForEach(nodes) { node in
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 8) {
                            Circle().fill(AppPalette.emerald).frame(width: 6, height: 6)
                            Text(verbatim: node.name)
                                .font(.callout.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                            Spacer(minLength: 8)
                            HStack(spacing: 10) {
                                Text(verbatim: "↓ " + VPSByteRate.formatted(node.download, locale: lang.locale))
                                    .foregroundStyle(TransferColor(direction: .download))
                                Text(verbatim: "↑ " + VPSByteRate.formatted(node.upload, locale: lang.locale))
                                    .foregroundStyle(TransferColor(direction: .upload))
                            }
                            .font(.caption.monospacedDigit())
                        }
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 14) {
                                ForEach(node.apps) { app in
                                    let appName = FileManager.default.displayName(atPath: app.bundlePath)
                                        .replacingOccurrences(of: ".app", with: "")
                                    HStack(spacing: 5) {
                                        Image(nsImage: NSWorkspace.shared.icon(forFile: app.bundlePath))
                                            .resizable().frame(width: 14, height: 14)
                                        Text(verbatim: appName).font(.caption2.weight(.medium)).lineLimit(1)
                                    }
                                    .padding(.vertical, 2)
                                }
                            }
                        }
                    }
                    .padding(10)
                    .background(Surface.innerTile, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
        }
    }
}

func vpsRate(_ values: [Double]?, lang: AppLanguage) -> String {
    guard let median = values.flatMap(VPSSample.median) else { return "–" }
    return median.formatted(.number.precision(.fractionLength(0...1)).locale(lang.locale)) + " Mbps"
}
