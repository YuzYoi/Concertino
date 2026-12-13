import SwiftUI
import ConcertinoCore

struct InsightsView: View {
    static let symbol = "chart.xyaxis.line"
    @EnvironmentObject private var store: AppStore
    let measurements: IPMeasurements
    @ObservedObject var vps: VPSStore
    @ViewState private var report: Insights?

    private struct Request: Equatable {
        let date: Date
        let agents: Set<Agent>
        let visible: Bool
    }

    private var network: [NetworkMoment] {
        var result = measurements.journal.entries + vps.advisor.journal.entries
        for (index, server) in vps.servers.enumerated() {
            for sample in vps.history[server.id] ?? [] {
                let label = server.name == server.host ? "VPS" : server.name
                result.append(NetworkMoment(.server(name: label, loss: sample.measuredPingLoss),
                                            at: sample.id, id: "vps-\(index)-\(sample.id.timeIntervalSince1970)"))
            }
        }
        return result
    }

    var body: some View {
        let request = Request(date: store.library.refreshed, agents: Set(store.detectedAgents), visible: store.contentVisible)
        Group {
            if let report {
                InsightsPage(data: report, network: store.insightTab == .timeline ? network : [])
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: request) {
            guard request.visible else { return }
            let library = store.library
            let task = Task.detached(priority: .utility) {
                let start = APIEstimate.period(through: request.date).lowerBound
                let history = request.agents.count > 1
                    ? AgentTurnMonitor.snapshot(now: request.date, limit: Insights.historyLimit + 1, since: start) : []
                return Insights(library: library, agents: request.agents, loops: history)
            }
            let result = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
            if !Task.isCancelled { report = result }
        }
    }
}

struct InsightsPreview: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    var body: some View {
        Button {
            store.insightTab = .weekly
            store.select(.insights, recordHistory: true)
        } label: {
            SectionCard {
                HStack(spacing: 10) {
                    Image(systemName: InsightsView.symbol).foregroundStyle(store.combinedActivityColor)
                    Text(lang.text("Weekly review")).font(AppTypography.sectionTitle)
                    Spacer(minLength: 4)
                    Text(verbatim: store.combinedUsage.week.compact(in: lang, includeUnit: true))
                        .foregroundStyle(.secondary).lineLimit(1)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                }
            }
        }.buttonStyle(.plain)
    }
}

struct InsightsPage: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    let data: Insights
    let network: [NetworkMoment]

    var body: some View {
        DetailScrollView {
            VStack(alignment: .leading, spacing: DetailLayout.pageSpacing) {
                HStack {
                    DetailPageTitle(title: lang.text("Insights"), symbol: InsightsView.symbol)
                    Spacer(minLength: 4)
                    HStack(spacing: 2) {
                        ForEach(InsightTab.allCases, id: \.self) { tab in
                            ChartModeButton(title: lang.text(tab.rawValue), selected: store.insightTab == tab) {
                                store.insightTab = tab
                            }
                        }
                    }
                }.frame(height: DetailLayout.pageTitleHeight)
                switch store.insightTab {
                case .timeline:
                    InsightTimeline(data: data, network: network)
                case .projects:
                    ProjectInsightsView(data: data)
                case .weekly:
                    WeeklyReview(data: data, monitor: store.appActivity)
                }
                if data.limitedHistory {
                    Text(lang.text("Showing up to %@ handoffs.", lang.number(Insights.historyLimit)))
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: DesignTokens.contentMaxWidth, alignment: .leading)
            .padding(.horizontal, DetailLayout.pageInset)
            .padding(.top, DetailLayout.pageTopInset).padding(.bottom, 28)
            .frame(maxWidth: .infinity)
        }
    }
}

extension AppStore {
    func insightTitle(_ project: UsageProject, in lang: AppLanguage) -> String {
        switch project {
        case .project(let path): projectLabel(for: path)
        case .chats: lang.text("Outside Projects")
        case .unidentified: lang.text("Unidentified")
        }
    }

    func insightDestination(_ project: UsageProject) -> Route? {
        switch project {
        case .project(let path): projectsByPath[path] == nil ? nil : .project(path)
        case .chats: .chats
        case .unidentified: nil
        }
    }
}

private struct InsightTimeline: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @ViewState private var limit = 24
    let data: Insights
    let network: [NetworkMoment]

    var body: some View {
        let days = data.week.dates
        let selected = store.insightDay.flatMap { days.contains($0) ? $0 : nil } ?? days[6]
        let events = data.events(on: selected, network: network)
        SectionCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 4) {
                    ForEach(days, id: \.self) { day in
                        let active = selected == day
                        let label = day == days.last ? lang.text("Today") : day.formatted(.dateTime.weekday(.abbreviated).locale(lang.locale))
                        Button { store.insightDay = day == days.last ? nil : day } label: {
                            VStack(spacing: 4) {
                                Text(verbatim: label).font(.callout).foregroundStyle(active ? .primary : .secondary)
                                Text(verbatim: day.formatted(.dateTime.day().locale(lang.locale)))
                                    .font(.system(size: 16, weight: .medium, design: .rounded))
                            }
                            .frame(maxWidth: .infinity).padding(.vertical, 7)
                            .background(store.combinedActivityColor.opacity(active ? 0.13 : 0), in: RoundedRectangle(cornerRadius: 10))
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
                            .help(lang.usageDates(day...day))
                    }
                }
                Hairline()
                HStack {
                    Text(verbatim: lang.usageDates(selected...selected)).font(AppTypography.sectionTitle)
                    Spacer()
                    if let tokens = data.week.daily[selected] {
                        Text(verbatim: WindowUsage(count: tokens, incomplete: false).compact(in: lang, includeUnit: true)).monospacedDigit()
                    }
                    if data.week.incomplete { Text(lang.text("Partial")).foregroundStyle(.secondary) }
                }
                if events.isEmpty {
                    Text(lang.text("No activity recorded for this day.")).foregroundStyle(.secondary).padding(.vertical, 14)
                } else {
                    VStack(spacing: 2) {
                        ForEach(events.prefix(limit)) { event in InsightEventRow(event: event) }
                    }
                    if events.count > limit {
                        Button(lang.text("Show more")) { limit += 24 }.buttonStyle(InlineActionStyle(appearance: .tinted))
                    }
                }
            }.onChange(of: selected) { _, _ in limit = 24 }
        }
    }
}

private struct InsightEventRow: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    let event: InsightEvent

    private var sessionID: String? {
        switch event.detail {
        case .usage(let id, _, _), .updated(let id, _): id
        case .handoff(_, _, _, let id): id
        case .network: nil
        }
    }

    private var labels: (String, String) {
        let name = sessionID.flatMap { store.sessionsByID[$0]?.title }
        switch event.detail {
        case let .usage(_, _, tokens):
            return (name ?? lang.text("Session"), WindowUsage(count: tokens, incomplete: false).compact(in: lang, includeUnit: true))
        case .updated:
            return (name ?? lang.text("Session"), lang.text("Updated"))
        case let .handoff(_, _, phase, _):
            return (name ?? lang.text("Handoffs"), phase.label(in: lang))
        case .network(let kind):
            switch kind {
            case let .sites(failed, slow):
                return (lang.text("HTTPS response time"), lang.text("%@ failed · %@ delayed", String(failed), String(slow)))
            case let .load(down, up):
                return (lang.text("Slower under load"), lang.text(down && up ? "Both directions" : down ? "Download" : "Upload"))
            case .switched: return (lang.text("VPN route"), lang.text("Switched"))
            case .restored: return (lang.text("VPN route"), lang.text("Restored"))
            case let .server(name, loss):
                return (name, loss.map { lang.text("Ping loss") + " " + lang.percent($0) } ?? lang.text("VPS test"))
            }
        }
    }

    @ViewBuilder private var icon: some View {
        switch event.detail {
        case .usage(_, let agent, _), .updated(_, let agent): AgentIcon(agent: agent, size: 16)
        case .handoff: Image(systemName: "arrow.left.arrow.right").foregroundStyle(AppPalette.iris)
        case .network: Image(systemName: "waveform.path.ecg").foregroundStyle(AppPalette.ocean)
        }
    }

    private var row: some View {
        let (title, value) = labels
        let time = event.time.formatted(.dateTime.hour().minute().locale(lang.locale))
        return HStack(spacing: 11) {
            Text(verbatim: time).font(.callout).monospacedDigit().foregroundStyle(.secondary).frame(width: lang == .english ? 68 : lang == .traditionalChinese ? 61 : 42, alignment: .leading)
            icon.frame(width: 19)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: title).lineLimit(1).truncationMode(.tail)
                HStack(spacing: 6) {
                    if case let .handoff(from, to, _, _) = event.detail {
                        Text(verbatim: from.name + " → " + to.name).lineLimit(1)
                        if event.project != nil { Text("·") }
                    }
                    if let project = event.project {
                        Text(verbatim: store.insightTitle(project, in: lang)).lineLimit(1).truncationMode(.middle)
                    }
                }.font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Text(verbatim: value).font(.callout).monospacedDigit()
                .foregroundStyle(.secondary).fixedSize()
        }.frame(minHeight: 43).contentShape(Rectangle())
            .help(title + (event.project?.path.map { " · " + displayPath($0) } ?? ""))
    }

    var body: some View {
        if let id = sessionID, store.sessionsByID[id] != nil {
            Button { store.openInLibrary(id, rememberRoute: true) } label: { row }
                .buttonStyle(DetailRowStyle())
        } else { row }
    }
}
