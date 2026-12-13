import SwiftUI

struct AccountSources: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @ObservedObject var reader: GeminiPanelReader
    let apps: [PersonalApp]

    var body: some View {
        Text(lang.text("Account limits")).font(.headline)
        if apps.contains(.gemini) || store.workspace.readGeminiLimits == true {
            source(.gemini, path: "Settings → Usage Limits", url: "https://gemini.google.com/usage")
            HStack {
                Text(lang.text("Read the open Gemini usage panel")).font(.callout)
                Spacer()
                Toggle("", isOn: Binding(
                    get: { store.workspace.readGeminiLimits == true },
                    set: { store.workspace.readGeminiLimits = $0 }
                )).toggleStyle(.switch).controlSize(.small).labelsHidden()
                    .accessibilityLabel(lang.text("Read the open Gemini usage panel"))
            }
            .padding(.leading, 27).frame(minHeight: 24)
            .help(lang.text("Requires macOS Accessibility access. Only reads the open usage panel in Gemini."))
            if store.workspace.readGeminiLimits == true {
                if reader.reading == .needsPermission {
                    Link(lang.text("Open Accessibility settings"),
                         destination: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                }
                GeminiLimitStatus(reading: reader.reading)
            }
        }
        if apps.contains(.muse) {
            source(.muse, path: "Menu → Settings", url: "https://muse.ai/")
        }
    }

    private func source(_ app: PersonalApp, path: String, url: String) -> some View {
        HStack(spacing: 9) {
            PersonalAppIcon(app: app).frame(width: 18, height: 18)
            Text(verbatim: app.name)
            Spacer()
            Link(lang.text(path), destination: URL(string: url)!)
                .font(.callout)
                .accessibilityLabel(lang.text("View usage in %@", app.name))
                .help(lang.text("View usage in %@", app.name))
        }.frame(minHeight: 24)
    }
}

struct GeminiLimitsCard: View {
    @Environment(\.appLanguage) private var lang
    @EnvironmentObject private var store: AppStore
    @ObservedObject var reader: GeminiPanelReader

    var body: some View {
        SectionCard {
            HStack(spacing: 8) {
                PersonalAppIcon(app: .gemini).frame(width: 18, height: 18)
                Text(verbatim: "Gemini").font(.headline)
                Text(lang.text("Remaining quota")).foregroundStyle(.secondary)
                Spacer()
                if case .available(let snapshot) = reader.reading {
                    Text(lang.text("Updated %@", lang.timestamp(snapshot.updated)))
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    Button(lang.text("Data sources")) { store.openSettings(.sources) }
                        .buttonStyle(InlineActionStyle(minimumHeight: 22))
                }
            }
            GeminiLimitStatus(reading: reader.reading).padding(.top, 9)
        }
    }
}

private struct GeminiLimitStatus: View {
    @Environment(\.appLanguage) private var lang
    let reading: GeminiLimits.Reading

    var body: some View {
        Group {
            switch reading {
            case .waiting: Text(lang.text("Open Usage limits in Gemini settings."))
            case .needsPermission: Text(lang.text("Requires macOS Accessibility access. Only reads the open usage panel in Gemini."))
            case .unsupported: Text(lang.text("Couldn’t verify both limits in Gemini."))
            case .stale: Text(lang.text("Refresh the usage panel in Gemini."))
            case .available(let snapshot):
                Grid(horizontalSpacing: 12, verticalSpacing: 6) {
                    row("5-hour", snapshot.current)
                    row("Weekly", snapshot.weekly)
                }.monospacedDigit()
            }
        }.font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func row(_ title: String, _ window: GeminiLimits.Window) -> some View {
        GridRow {
            Text(lang.text(title)).frame(maxWidth: .infinity, alignment: .leading)
            Text(lang.text("%@ left", lang.percent(Double(100 - window.used))))
                .foregroundStyle(.primary).font(.body.weight(.medium)).gridColumnAlignment(.trailing)
            Text(lang.text("Resets %@", lang.timestamp(window.reset))).gridColumnAlignment(.trailing)
        }
    }
}
