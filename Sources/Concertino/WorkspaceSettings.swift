import SwiftUI
import ConcertinoCore

struct MenuShortcutSettings: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(lang.text("Menu bar shortcuts")).font(AppTypography.sectionTitle)
            HStack(spacing: 8) {
                ForEach(store.workspace.menuShortcuts.indices, id: \.self) { index in
                    let slot = lang.text("Shortcut %@", String(index + 1))
                    let selected = store.workspace.menuShortcuts[index]
                    let title = lang.text(selected?.title ?? "None")
                    Menu {
                        Picker(slot, selection: Binding(
                            get: { store.workspace.menuShortcuts[index] },
                            set: { store.workspace.setMenuShortcut($0, at: index) }
                        )) {
                            Text(lang.text("None")).tag(MenuShortcut?.none)
                            Divider()
                            ForEach(MenuShortcut.allCases, id: \.self) { item in
                                Label(lang.text(item.title), systemImage: item.symbol).tag(Optional(item))
                            }
                        }.labelsHidden().pickerStyle(.inline)
                    } label: {
                        SettingsMenuLabel(title: title, width: nil, height: 30)
                            .foregroundStyle(selected == nil ? .secondary : .primary)
                    }
                    .menuStyle(.button).buttonStyle(InlineActionStyle(appearance: .tinted, inset: 0))
                    .menuIndicator(.hidden)
                    .accessibilityLabel(slot).accessibilityValue(title)
                }
            }
        }
    }
}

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
            HStack {
                Text(lang.text("Keep network events for 7 days"))
                Spacer(minLength: 8)
                Toggle("", isOn: Binding(
                    get: { store.networkJournal.saving },
                    set: { store.networkJournal.setSaving($0) }
                ))
                .labelsHidden().toggleStyle(.switch).controlSize(.small)
                .accessibilityLabel(lang.text("Keep network events for 7 days"))
            }.frame(minHeight: 30).padding(.top, compact ? 6 : 12)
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
        case .automatic: "Use Clash Verge when available. Otherwise show macOS network status."
        case .system: "Show macOS network status without querying a proxy for app traffic."
        case .mihomo: "Local Mihomo Unix socket path"
        }
    }
}
