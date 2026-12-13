import SwiftUI
import ConcertinoCore

struct LayoutSettings: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    let layout: WorkspaceLayout
    private let columns: [WorkspaceSurface] = [.sidebar, .overview]

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 0) {
                Text(lang.text("Show in")).font(AppTypography.sectionTitle)
                Spacer()
                ForEach(columns, id: \.self) { area in
                    Text(label(area)).font(.callout).foregroundStyle(.secondary).frame(width: 84)
                }
            }
            Divider()
            ForEach(layout.items, id: \.self) { item in
                if item == .network(.ip) && layout.items.first != item { Divider() }
                HStack(spacing: 0) {
                    Text(verbatim: item.title(in: lang))
                    Spacer()
                    ForEach(columns, id: \.self) { area in
                        if item.supports(area) {
                            Toggle("", isOn: Binding(
                                get: { layout.shows(item, on: area) },
                                set: { store.workspace.set(item, on: area, visible: $0) }
                            ))
                            .toggleStyle(.checkbox).labelsHidden()
                            .accessibilityLabel(item.title(in: lang) + ", " + label(area))
                            .frame(width: 84)
                        } else {
                            Color.clear.frame(width: 84, height: 1)
                        }
                    }
                }.frame(minHeight: 26)
            }
            Divider()
            Text(lang.text("Hiding an item keeps its data. Manage scanning in Data sources."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func label(_ surface: WorkspaceSurface) -> String {
        lang.text(surface == .sidebar ? "Sidebar" : "Overview")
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
                row(agent.name, status: store.detectedAgents.contains(agent) ? lang.text("Detected") : nil,
                    enabled: enabled(agent)) {
                    AgentIcon(agent: agent, size: 16)
                }
            }
            Text(lang.text("Turning off scans leaves MCP settings unchanged."))
                .font(.callout).foregroundStyle(.secondary)
                .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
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
                            .buttonStyle(InlineActionStyle(minimumHeight: 22))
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
        }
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
            Toggle("", isOn: enabled).labelsHidden().toggleStyle(.switch).controlSize(.small)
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
                        Image(systemName: "chevron.down").font(.caption).foregroundStyle(.secondary)
                        Text(verbatim: title(store.workspace.vpn.source))
                    }
                }
                .menuStyle(.button).buttonStyle(InlineActionStyle(appearance: .tinted, inset: 12)).menuIndicator(.hidden)
                .accessibilityLabel(lang.text("App traffic")).accessibilityValue(title(store.workspace.vpn.source))
            }
            switch store.workspace.vpn.source {
            case .automatic: note("Use Clash Verge when available. Otherwise show macOS network status.")
            case .system: note("Show macOS network status without querying a proxy for app traffic.")
            case .mihomo:
                TextField("/path/to/mihomo.sock", text: $store.workspace.vpn.socket)
                    .textFieldStyle(.roundedBorder).accessibilityLabel(lang.text("Local socket path"))
                note("Enter a local Mihomo Unix socket path. URLs and access tokens are not supported.")
            }
        }
    }

    private func title(_ source: VPNSource) -> String { source == .mihomo ? "Mihomo" : lang.text(source.rawValue) }

    private func note(_ key: String) -> some View {
        Text(lang.text(key)).font(.callout).foregroundStyle(.secondary)
            .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
    }
}
