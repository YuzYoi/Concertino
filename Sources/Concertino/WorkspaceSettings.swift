import SwiftUI
import UniformTypeIdentifiers
import ConcertinoCore

struct SourceSettings: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @ViewState private var addingApps = false
    @ViewState private var skippedApps = false
    let metrics: SettingsMetrics

    // Leave room for the optional socket field without moving the sections when it appears.
    private var sectionDivider: some View { Hairline().padding(.vertical, 5) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsHeading(lang.text("Sessions"))
            ForEach(Agent.allCases, id: \.self) { agent in
                row(agent.name, status: sourceStatus(agent),
                    enabled: enabled(agent)) {
                    RailGlyph(icon: .agent(agent))
                }
            }
            sectionDivider
            SettingsHeading(lang.text("Time"))
            Toggle(lang.text("All apps on this Mac"), isOn: $store.workspace.recordAllApps)
                .toggleStyle(AppSwitchStyle(labeled: true))
                .frame(minHeight: metrics.rowHeight)
            if !store.workspace.recordAllApps {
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
                    HStack(spacing: 9) {
                        Image(systemName: "plus").frame(width: RailGlyph.side).accessibilityHidden(true)
                        Text(lang.text("Add apps…"))
                    }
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
            sectionDivider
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
            icon().frame(width: RailGlyph.side)
            Text(verbatim: name).lineLimit(1).help(name)
            Spacer(minLength: 4)
            Text(verbatim: enabled.wrappedValue ? status ?? lang.text("Not detected") : lang.text("Disabled"))
                .foregroundStyle(.secondary).font(.callout)
            Toggle("", isOn: enabled).labelsHidden().toggleStyle(AppSwitchStyle()).controlSize(.small)
                // The unlabeled style centers its 34 pt track in a 40 pt hit area.
                .padding(.trailing, -3)
                .accessibilityLabel(name)
        }.frame(minHeight: metrics.rowHeight)
    }
}

struct VPNSourcePicker: View {
    @Environment(\.appLanguage) private var lang
    @EnvironmentObject private var store: AppStore
    let metrics: SettingsMetrics

    var body: some View {
        let value = title(store.workspace.vpn.source)
        VStack(alignment: .leading, spacing: 0) {
            SettingsHeading(lang.text("App traffic")) {
                Menu {
                    Picker(lang.text("App traffic"), selection: $store.workspace.vpn.source) {
                        ForEach(VPNSource.allCases, id: \.self) { source in
                            Text(verbatim: title(source)).tag(source)
                        }
                    }.labelsHidden().pickerStyle(.inline)
                } label: {
                    SettingsMenuLabel(title: value, width: nil, height: 26)
                }
                .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain)
                .accessibilityLabel(lang.text("App traffic")).accessibilityValue(value)
                .help(lang.text(sourceHint))
            }
            if store.workspace.vpn.source == .mihomo {
                TextField("/path/to/mihomo.sock", text: $store.workspace.vpn.socket)
                    .textFieldStyle(FormFieldStyle()).accessibilityLabel(lang.text("Local socket path"))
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
