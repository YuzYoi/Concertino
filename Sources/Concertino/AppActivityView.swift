import SwiftUI
import ConcertinoCore

struct PersonalAppIcon: View {
    let app: PersonalApp
    var body: some View {
        if let path = app.installation?.path {
            Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().scaledToFit()
        } else {
            Image(systemName: "app")
        }
    }
}

struct AppActivityView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @ObservedObject var monitor: AppActivityMonitor
    var compact = false

    private var apps: [PersonalApp] { PersonalApp.allCases.filter(store.workspace.recordedApps.contains) }

    var body: some View {
        let days = TokenActivity.lastSevenDays(through: monitor.today)
        if compact {
            Button { store.select(.appActivity, recordHistory: true) } label: {
                SectionCard {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            CardIcon(kind: .recent, color: AppPalette.iris)
                            Text(lang.text("App activity")).font(.headline)
                            Spacer()
                            Text(lang.text("Today")).font(.callout).foregroundStyle(.secondary)
                            Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.secondary)
                        }
                        ForEach(apps, id: \.self) { app in
                            let today = record(app, on: days[6]) ?? AppActivityDay()
                            HStack(spacing: 8) {
                                appLabel(app)
                                Spacer(minLength: 0)
                                Text(lang.duration(today.seconds)).monospacedDigit()
                                Text(switchText(today.switches)).font(.callout).foregroundStyle(.secondary)
                            }
                        }
                    }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
        } else {
            DetailScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        DetailPageTitle(title: lang.text("App activity"), symbol: "clock")
                        Spacer()
                        Button(lang.text("Data sources")) { store.openSettings(.sources) }
                            .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 12))
                    }
                    Text(lang.text("Foreground time and switches while Concertino is running. Switches are not messages."))
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    ForEach(apps, id: \.self) { app in
                        SectionCard {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack(spacing: 8) { appLabel(app) }.font(.headline)
                                Grid(alignment: .trailing, horizontalSpacing: 16, verticalSpacing: 9) {
                                    GridRow {
                                        Text(lang.text("Last 7 Days")).frame(maxWidth: .infinity, alignment: .leading)
                                        Text(lang.text("Foreground time"))
                                        Text(lang.text("Switches"))
                                    }.font(.callout).foregroundStyle(.secondary)
                                    ForEach(days.reversed(), id: \.self) { date in
                                        let entry = record(app, on: date)
                                        GridRow {
                                            Text(date == days.last ? lang.text("Today") :
                                                    date.formatted(.dateTime.month(.abbreviated).day().locale(lang.locale)))
                                                .gridColumnAlignment(.leading)
                                            Text(entry.map { lang.duration($0.seconds) } ?? "—")
                                            Text(entry.map { lang.number($0.switches) } ?? "—")
                                        }.monospacedDigit()
                                    }
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: DesignTokens.contentMaxWidth, alignment: .leading)
                .padding(.horizontal, DetailLayout.pageInset)
                .padding(.top, DetailLayout.pageTopInset).padding(.bottom, 28)
                .frame(maxWidth: .infinity)
            }
        }
    }

    @ViewBuilder private func appLabel(_ app: PersonalApp) -> some View {
        PersonalAppIcon(app: app).frame(width: 20, height: 20).accessibilityHidden(true)
        Text(verbatim: app.name)
    }

    private func record(_ app: PersonalApp, on date: Date) -> AppActivityDay? {
        monitor.history[app]?[AppActivityDay.key(date, calendar: .current)]
    }

    private func switchText(_ count: Int) -> String {
        lang.text(count == 1 ? "%@ switch" : "%@ switches", lang.number(count))
    }
}
