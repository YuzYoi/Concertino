import SwiftUI
import ConcertinoCore

struct LayoutSettings: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    let layout: WorkspaceLayout
    let compact: Bool
    @ViewState private var editing: WorkspaceItem?

    var body: some View {
        let items = layout.items
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(lang.text("Section"))
                Spacer()
                Text(lang.text("Show in")).padding(.trailing, 18)
            }
            .font(.callout).foregroundStyle(.secondary)
            .frame(minHeight: 24)
            .accessibilityAddTraits(.isHeader)
            Divider().padding(.bottom, 4)
            ForEach(items, id: \.self) { item in
                placementMenu(item)
                if item != items.last { Hairline() }
            }
            Divider().padding(.top, 4)
            Button(lang.text("Reset layout")) { store.workspace.resetLayout() }
                .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 12, minimumHeight: 28))
                .disabled(store.workspace.isAutomaticLayout)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.top, 12)
        }
    }

    @ViewBuilder private func placementMenu(_ item: WorkspaceItem) -> some View {
        let choices = item.surfaces
        let locations = choices.filter { layout.shows(item, on: $0) }
        let value = locations.isEmpty ? lang.text("Hidden") : locations.map { lang.text($0.title) }.joined(separator: " · ")
        let label = HStack(spacing: 9) {
            OpticalIcon(source: icon(item), symbolSize: 13, agentSize: 16, weight: .regular, boxSize: 18)
                .foregroundStyle(.secondary)
            Text(verbatim: item.title(in: lang))
            Spacer(minLength: 6)
            Text(verbatim: value).foregroundStyle(.secondary)
            Image(systemName: "chevron.down").font(.system(size: 9, weight: .medium))
                .foregroundStyle(.secondary).frame(width: 10).accessibilityHidden(true)
        }
        .lineLimit(1)
        .frame(minHeight: compact ? 30 : 35)
        .padding(.horizontal, 6)
        Group {
            if choices.count == 1, let surface = choices.first {
                Menu {
                    Picker(lang.text("Show in"), selection: binding(item, surface)) {
                        Text(lang.text(surface.title)).tag(true)
                        Text(lang.text("Hidden")).tag(false)
                    }
                    .pickerStyle(.inline).labelsHidden()
                } label: { label }
                .menuStyle(.button).menuIndicator(.hidden)
            } else {
                // Allow several independent changes without reopening a menu.
                Button { editing = item } label: { label }
                    .popover(isPresented: Binding(
                        get: { editing == item },
                        set: { if !$0 && editing == item { editing = nil } }
                    ), attachmentAnchor: .point(UnitPoint(x: 0.83, y: 1)), arrowEdge: .top) {
                        locationsPicker(item, choices: choices)
                    }
            }
        }
        .buttonStyle(DetailRowStyle(selected: editing == item))
        .padding(.horizontal, -6)
        .accessibilityLabel(item.title(in: lang))
        .accessibilityValue(value)
    }

    private func locationsPicker(_ item: WorkspaceItem, choices: [WorkspaceSurface]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(choices, id: \.self) { surface in
                Toggle(lang.text(surface.title), isOn: binding(item, surface))
                    .frame(minHeight: 24)
            }
            if item == .network {
                let available = layout.shows(.network, on: .overview)
                Divider().padding(.vertical, 3)
                Toggle(lang.text("Check exit IP on Overview"), isOn: Binding(
                    get: { available && store.workspace.lookupOverviewIP },
                    set: { store.workspace.lookupOverviewIP = $0 }
                ))
                .frame(minHeight: 24)
                .disabled(!available)
                .help(lang.text(available ? "Check exit IP on Overview" : "Show Network on Overview to check the exit IP."))
            }
        }
        .toggleStyle(.checkbox)
        .tint(Color(nsColor: .systemBlue))
        .frame(minWidth: 124, alignment: .leading)
        .fixedSize()
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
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
        case .appActivity: .symbol("clock")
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
    let compact: Bool

    private var sectionDivider: some View {
        Divider().padding(.vertical, compact ? 10 : 14)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(lang.text("Sessions")).font(AppTypography.sectionTitle)
                .frame(minHeight: 22)
                .padding(.bottom, 4)
            ForEach(Agent.allCases, id: \.self) { agent in
                row(agent.name, status: sourceStatus(agent),
                    enabled: enabled(agent)) {
                    AgentIcon(agent: agent, size: 16)
                }
            }
            let apps = PersonalApp.allCases.filter {
                store.workspace.recordedApps.contains($0) || monitor.history[$0] != nil || $0.installation != nil
            }
            if !apps.isEmpty {
                sectionDivider
                HStack {
                    Text(lang.text("Time")).font(AppTypography.sectionTitle)
                    Spacer()
                    if !monitor.history.isEmpty {
                        Button(lang.text("Clear activity…")) { clearing = true }
                            .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 10, minimumHeight: 26))
                            .confirmationDialog(lang.text("Clear all recorded app time?"), isPresented: $clearing,
                                                titleVisibility: .visible) {
                                Button(lang.text("Clear activity"), role: .destructive) { monitor.clear() }
                                Button(lang.text("Cancel"), role: .cancel) {}
                            }
                    }
                }
                .frame(minHeight: 22)
                .padding(.bottom, 4)
                ForEach(apps, id: \.self) { app in
                    let installed = app.installation != nil
                    let enabled = Binding(get: { store.workspace.recordedApps.contains(app) }, set: { active in
                        if active { store.workspace.recordedApps.insert(app) } else { store.workspace.recordedApps.remove(app) }
                    })
                    row(app.name, status: installed ? lang.text("Recording") : nil, enabled: enabled) {
                        PersonalAppIcon(app: app)
                    }
                    .disabled(!installed && !enabled.wrappedValue)
                }
            }
            sectionDivider
            VPNSourcePicker()
            Toggle(lang.text("Keep network events for 7 days"), isOn: Binding(
                get: { store.networkJournal.saving },
                set: { store.networkJournal.setSaving($0) }
            ))
            .toggleStyle(AppSwitchStyle(labeled: true)).padding(.top, compact ? 6 : 12)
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
            Text(verbatim: name)
            Spacer(minLength: 4)
            Text(verbatim: enabled.wrappedValue ? status ?? lang.text("Not detected") : lang.text("Disabled"))
                .foregroundStyle(.secondary).font(.callout)
            Toggle("", isOn: enabled).labelsHidden().toggleStyle(AppSwitchStyle()).controlSize(.small)
                .accessibilityLabel(name)
        }.frame(minHeight: compact ? 36 : 40)
    }
}

struct VPNSourcePicker: View {
    @Environment(\.appLanguage) private var lang
    @EnvironmentObject private var store: AppStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(lang.text("App traffic")).font(AppTypography.sectionTitle)
                Spacer(minLength: 8)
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
            }
        }
    }

    private func title(_ source: VPNSource) -> String { source == .mihomo ? "Mihomo" : lang.text(source.rawValue) }

    private var sourceHint: String {
        switch store.workspace.vpn.source {
        case .automatic: "Use Concertino’s running core, then Clash Verge if available."
        case .system: "Show macOS network status without querying a proxy for app traffic."
        case .mihomo: "Local Mihomo Unix socket path"
        }
    }
}
