import SwiftUI
import UniformTypeIdentifiers
import ConcertinoCore

struct LayoutSettings: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    let layout: WorkspaceLayout
    let metrics: SettingsMetrics

    var body: some View {
        let items = layout.items
        VStack(alignment: .leading, spacing: 0) {
            SettingsHeading(lang.text("Section")) {
                Text(lang.text("Show in")).font(AppTypography.sectionTitle)
                    .padding(.trailing, 19).accessibilityAddTraits(.isHeader)
            }
            ForEach(items, id: \.self) { item in
                placementRow(item)
            }
            metrics.divider
            Button(lang.text("Reset layout")) { store.workspace.resetLayout() }
                .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 12, minimumHeight: 28))
                .disabled(store.workspace.isAutomaticLayout)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private func placementRow(_ item: WorkspaceItem) -> some View {
        let choices = item.surfaces(in: layout.preferences)
        let locations = choices.filter { layout.shows(item, on: $0) }
        let value = locations.isEmpty ? lang.text("Hidden") : locations.map { lang.text($0.title) }.joined(separator: " · ")
        return HStack(spacing: 9) {
            OpticalIcon(source: icon(item), symbolSize: 13, weight: .regular, boxSize: 18)
                .foregroundStyle(.secondary)
            Text(verbatim: item.title(in: lang)).accessibilityHidden(true)
            Spacer(minLength: 6)
            // Only the trailing value is a control. Keep the spacer and
            // section name outside the menu's hit area and focus ring.
            Menu {
                if choices.count == 1, let surface = choices.first {
                    Picker(lang.text("Show in"), selection: binding(item, surface)) {
                        Text(lang.text(surface.title)).tag(true)
                        Text(lang.text("Hidden")).tag(false)
                    }
                    .pickerStyle(.inline).labelsHidden()
                } else {
                    ForEach(choices, id: \.self) { surface in
                        let title = item == .insights && surface == .overview ? "Overview (Time)" : surface.title
                        Toggle(lang.text(title), isOn: binding(item, surface))
                    }
                    if item == .network {
                        let available = layout.shows(.network, on: .overview)
                        Divider()
                        Toggle(lang.text("Check exit IP on Overview"), isOn: Binding(
                            get: { available && store.workspace.lookupOverviewIP },
                            set: { store.workspace.lookupOverviewIP = $0 }
                        ))
                        .disabled(!available)
                        .help(lang.text(available ? "Check exit IP on Overview" : "Show Network on Overview to check the exit IP."))
                        if !locations.isEmpty {
                            Divider()
                            Button(lang.text("Hide Network")) { store.workspace.hideNetwork() }
                                .help(lang.text("Hiding Network keeps your profiles and any active proxy."))
                        }
                    }
                }
            } label: {
                HStack(spacing: 9) {
                    Text(verbatim: value)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .medium))
                        .frame(width: 10).accessibilityHidden(true)
                }
                .frame(minHeight: 26)
            }
            .menuStyle(.button).menuIndicator(.hidden)
            .buttonStyle(TextActionStyle(color: .secondary))
            .accessibilityLabel(item.title(in: lang))
            .accessibilityValue(value)
        }
        .lineLimit(1)
        .frame(minHeight: metrics.rowHeight)
    }

    private func binding(_ item: WorkspaceItem, _ surface: WorkspaceSurface) -> Binding<Bool> {
        Binding(get: { layout.shows(item, on: surface) },
                set: { store.workspace.set(item, on: surface, visible: $0) })
    }

    private func icon(_ item: WorkspaceItem) -> AppIconSource {
        switch item {
        case .agent(let agent): .agent(agent)
        case .insights: .symbol(InsightsView.symbol)
        case .network: .symbol(NetworkTab.symbol)
        case .projects: .symbol(CardIcon.Kind.projects.symbolName)
        case .chats: .symbol("bubble.left.and.bubble.right")
        case .activity: .symbol("calendar")
        case .handoffs: .symbol(CardIcon.Kind.handoffs.symbolName)
        case .linked: .symbol(CardIcon.Kind.links.symbolName)
        }
    }
}

struct SourceSettings: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @EnvironmentObject private var monitor: AppActivityMonitor
    @ViewState private var clearing = false
    @ViewState private var addingApps = false
    @ViewState private var skippedApps = false
    let metrics: SettingsMetrics

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsHeading(lang.text("Sessions"))
            ForEach(Agent.allCases, id: \.self) { agent in
                row(agent.name, status: sourceStatus(agent),
                    enabled: enabled(agent)) {
                    AgentIcon(agent: agent)
                }
            }
            metrics.divider
            SettingsHeading(lang.text("Time")) {
                if !monitor.history.isEmpty || !monitor.recent.isEmpty {
                    Button(lang.text("Clear activity…")) { clearing = true }
                        .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 10, minimumHeight: 26))
                        .confirmationDialog(lang.text("Clear all recorded app time?"), isPresented: $clearing,
                                            titleVisibility: .visible) {
                            Button(lang.text("Clear activity"), role: .destructive) { monitor.clear() }
                            Button(lang.text("Cancel"), role: .cancel) {}
                        }
                }
            }
            Toggle(lang.text("All apps on this Mac"), isOn: $store.workspace.recordAllApps)
                .toggleStyle(AppSwitchStyle(labeled: true))
                .frame(minHeight: metrics.rowHeight)
            Text(lang.text("Foreground time and app switches stay on this Mac for 30 days."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 5)
            if store.workspace.recordAllApps {
                Text(lang.text("Turn this off to resume tracking only the apps you selected."))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                let apps = PersonalApp.ordered(Set(store.appInstallations.keys))
                ForEach(apps, id: \.self) { app in
                    let enabled = Binding(get: { store.workspace.recordedApps.contains(app) }, set: { active in
                        if active { store.workspace.recordedApps.insert(app) } else { store.workspace.recordedApps.remove(app) }
                    })
                    row(store.timeSource(app).name, status: lang.text("Recording"), enabled: enabled) {
                        PersonalAppIcon(app: app)
                    }
                }
                Button { addingApps = true } label: {
                    Label(lang.text("Add apps…"), systemImage: "plus")
                }
                .buttonStyle(TextActionStyle(color: .secondary))
                .frame(minHeight: metrics.rowHeight)
                .fileImporter(isPresented: $addingApps, allowedContentTypes: [.applicationBundle],
                              allowsMultipleSelection: true) { result in
                    if case .success(let urls) = result { skippedApps = !store.addTimeSources(urls) }
                }
                .fileDialogDefaultDirectory(URL(fileURLWithPath: "/Applications", isDirectory: true))
                if skippedApps {
                    Text(lang.text("Some apps couldn’t be added. Choose apps that run in the foreground."))
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            metrics.divider
            VPNSourcePicker(metrics: metrics)
            Toggle(lang.text("Keep traffic totals for 7 days"), isOn: $store.workspace.keepTrafficHistory)
                .toggleStyle(AppSwitchStyle(labeled: true))
                .frame(minHeight: metrics.rowHeight)
                .help(lang.text("Save five minutes of speeds and seven days of totals on this Mac. Turning this off clears saved traffic."))
            Toggle(lang.text("Keep network events for 7 days"), isOn: Binding(
                get: { store.networkJournal.saving },
                set: { store.networkJournal.setSaving($0) }
            ))
            .toggleStyle(AppSwitchStyle(labeled: true))
            .frame(minHeight: metrics.rowHeight)
            .help(lang.text("Saves up to 48 issues and route changes on this Mac. Turning this off clears the saved history."))
        }
    }

    private func sourceStatus(_ agent: Agent) -> String? {
        if let profile = store.library.profiles[agent], !profile.issues.isEmpty {
            return lang.text(profile.sessions > 0 ? "Partial coverage" : "Unavailable")
        }
        return store.detectedAgents.contains(agent) ? lang.text("Detected") : nil
    }

    private func enabled(_ agent: Agent) -> Binding<Bool> {
        Binding(get: { !store.workspace.disabledAgents.contains(agent) }, set: { enabled in
            if enabled { store.workspace.disabledAgents.remove(agent) } else { store.workspace.disabledAgents.insert(agent) }
        })
    }

    private func row(_ name: String, status: String?, enabled: Binding<Bool>, @ViewBuilder icon: () -> some View) -> some View {
        HStack(spacing: 9) {
            icon().frame(width: 18)
            Text(verbatim: name).lineLimit(1).help(name)
            Spacer(minLength: 4)
            Text(verbatim: enabled.wrappedValue ? status ?? lang.text("Not detected") : lang.text("Disabled"))
                .foregroundStyle(.secondary).font(.callout)
            Toggle("", isOn: enabled).labelsHidden().toggleStyle(AppSwitchStyle()).controlSize(.small)
                .accessibilityLabel(name)
        }.frame(minHeight: metrics.rowHeight)
    }
}

struct VPNSourcePicker: View {
    @Environment(\.appLanguage) private var lang
    @EnvironmentObject private var store: AppStore
    let metrics: SettingsMetrics

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsHeading(lang.text("App traffic")) {
                Menu {
                    Picker(lang.text("App traffic"), selection: $store.workspace.vpn.source) {
                        ForEach(VPNSource.allCases, id: \.self) { source in
                            Text(verbatim: title(source)).tag(source)
                        }
                    }.labelsHidden().pickerStyle(.inline)
                } label: {
                    HStack(spacing: 6) {
                        Text(verbatim: title(store.workspace.vpn.source))
                        Image(systemName: "chevron.down").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .menuStyle(.button).buttonStyle(InlineActionStyle(appearance: .tinted, inset: 12)).menuIndicator(.hidden)
                .accessibilityLabel(lang.text("App traffic")).accessibilityValue(title(store.workspace.vpn.source))
                .help(lang.text(sourceHint))
            }
            if store.workspace.vpn.source == .mihomo {
                TextField("/path/to/mihomo.sock", text: $store.workspace.vpn.socket)
                    .textFieldStyle(.roundedBorder).accessibilityLabel(lang.text("Local socket path"))
                    .frame(minHeight: metrics.rowHeight)
            }
        }
    }

    private func title(_ source: VPNSource) -> String { source == .mihomo ? "Mihomo" : lang.text(source.rawValue) }

    private var sourceHint: String {
        switch store.workspace.vpn.source {
        case .automatic: "Use Concertino’s running Mihomo core."
        case .system: "Show macOS network status without querying a proxy for app traffic."
        case .mihomo: "Local Mihomo Unix socket path"
        }
    }
}
