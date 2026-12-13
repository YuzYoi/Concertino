import SwiftUI
import ConcertinoCore

struct InsightsView: View {
    static let symbol = "chart.xyaxis.line"
    @EnvironmentObject private var store: AppStore
    let measurements: IPMeasurements
    @ObservedObject var vps: VPSStore
    @ViewState private var report: Insights?
    @ViewState private var readingReplies = false

    private struct Request: Equatable {
        let revision: Int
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
        let request = Request(revision: store.libraryRevision, date: store.insightsAsOf,
                              agents: Set(store.detectedAgents), visible: store.contentVisible)
        Group {
            if let report = report ?? store.recentInsights, report.agents == request.agents {
                InsightsPage(data: report, network: store.insightTab == .timeline ? network : [],
                             hasServers: !vps.servers.isEmpty, readingReplies: readingReplies)
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: request) {
            guard request.visible else { return }
            let library = store.library
            let reader = store.historyReader
            if let cached = store.recentInsights, cached.asOf == request.date, cached.agents == request.agents {
                report = cached
                readingReplies = false
                return
            }
            let start = TokenActivity.lastSevenDays(through: request.date)[0]
            let preview = report == nil || report?.agents != request.agents
            let (history, written, summary) = await Task.detached(priority: .userInitiated) {
                let loops = request.agents.count > 1
                    ? AgentTurnMonitor.snapshot(now: request.date, limit: Insights.historyLimit + 1, since: start) : []
                // Show the indexed timeline immediately while older replies are decoded.
                let written = WorkSummary.read(agents: request.agents, during: start...request.date).map(SessionReply.init)
                return (loops, written, preview ? Insights(library: library, agents: request.agents, loops: loops,
                                                          replies: written, asOf: request.date) : nil)
            }.value
            guard !Task.isCancelled, reader === store.historyReader, store.libraryRevision == request.revision,
                  store.insightsAsOf == request.date else { return }
            if let summary { readingReplies = true; report = summary }
            let replies = await reader.read(library.sessions, agents: request.agents, during: start...request.date,
                                            includeProgress: true)
            guard !Task.isCancelled, reader === store.historyReader, store.libraryRevision == request.revision,
                  store.insightsAsOf == request.date else { return }
            let result = await Task.detached(priority: .utility) {
                Insights(library: library, agents: request.agents, loops: history, replies: replies + written, asOf: request.date)
            }.value
            guard !Task.isCancelled, reader === store.historyReader, store.libraryRevision == request.revision,
                  store.insightsAsOf == request.date else { return }
            readingReplies = false
            store.recentInsights = result
            report = result
        }
    }
}

struct InsightsPreview: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @ViewState private var rhythm: SessionRhythm?

    var body: some View {
        let library = store.library
        let agents = Set(store.detectedAgents)
        return Button {
            store.insightDay = nil
            store.insightProject = nil
            store.insightFilter = .all
            store.insightTab = .timeline
            store.select(.insights, recordHistory: true)
        } label: {
            SectionCard(castsShadow: false) {
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 7) {
                            Image(systemName: InsightsView.symbol).foregroundStyle(store.combinedActivityColor)
                            Text(lang.text("Today’s activity")).font(AppTypography.sectionTitle)
                        }
                        HStack(spacing: 6) {
                            if let rhythm {
                                Text(lang.sessionCount(rhythm.count))
                                if let peak = rhythm.hours.max(), peak > 0, let hour = rhythm.hours.firstIndex(of: peak),
                                   rhythm.hours.lastIndex(of: peak) == hour {
                                    Text("·")
                                    Text(lang.text("Peak at %@", String(format: "%02d:00", hour)))
                                }
                            }
                        }.font(.callout).foregroundStyle(.secondary)
                    }.fixedSize()
                    Spacer(minLength: 0)
                    if let rhythm, let peak = rhythm.hours.max(), peak > 0 {
                        HStack(alignment: .bottom, spacing: 4) {
                            ForEach(rhythm.hours.indices, id: \.self) { hour in
                                let count = rhythm.hours[hour]
                                Capsule().fill(count == 0 ? Color.secondary.opacity(0.18) : store.combinedActivityColor.opacity(count == peak ? 1 : 0.52))
                                    .frame(maxWidth: 8)
                                    .frame(height: count == 0 ? 3 : max(5, 32 * CGFloat(count) / CGFloat(peak)))
                                    .help(String(format: "%02d:00", hour) + " · " + lang.sessionCount(count))
                            }
                        }.frame(maxWidth: 284, minHeight: 32, alignment: .bottomTrailing)
                    }
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                }
            }
        }.buttonStyle(.plain)
        .task(id: Refresh(date: library.refreshed, agents: agents)) {
            let summary = await Task.detached(priority: .utility) { SessionRhythm(library, agents: agents) }.value
            if !Task.isCancelled { rhythm = summary }
        }
    }

    private struct Refresh: Equatable { let date: Date, agents: Set<Agent> }
}

struct InsightsPage: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    let data: Insights
    let network: [NetworkMoment]
    var hasServers = false
    var readingReplies = false

    var body: some View {
        DetailScrollView {
            VStack(alignment: .leading, spacing: DetailLayout.pageSpacing) {
                HStack {
                    DetailPageTitle(title: lang.text("Insights"), symbol: InsightsView.symbol)
                    if readingReplies, store.insightTab == .timeline { ProgressView().controlSize(.small) }
                    Spacer(minLength: 4)
                    SettingsModePicker(selection: $store.insightTab, modes: InsightTab.allCases,
                                       label: lang.text("Insights"), symbol: nil) { lang.text($0.rawValue) }
                        .frame(width: lang == .japanese ? 226 : lang == .english ? 218 : 156)
                }.frame(height: DetailLayout.pageTitleHeight)

                SectionCard(padding: 20, castsShadow: false) {
                    filters.padding(.bottom, 12)
                    Hairline()
                    switch store.insightTab {
                    case .timeline:
                        InsightTimeline(data: data, network: network, hasServers: hasServers, readingReplies: readingReplies)
                    case .weekly:
                        if readingReplies {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text(lang.text("Loading completed work…")).font(.callout).foregroundStyle(.secondary)
                            }.padding(.top, 18)
                        } else {
                            WeeklyReview(data: data)
                        }
                    }
                }
                if data.limitedHistory, store.insightTab == .timeline {
                    Text(lang.text("Showing up to %@ handoffs.", lang.number(Insights.historyLimit)))
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: DesignTokens.contentMaxWidth, alignment: .leading)
            .padding(.horizontal, DetailLayout.pageInset)
            .padding(.top, DetailLayout.pageTopInset).padding(.bottom, 28)
            .frame(maxWidth: .infinity)
        }
        .id(store.insightTab)
        .onChange(of: readingReplies ? nil : data.asOf, initial: true) { _, stamp in
            guard stamp != nil else { return }
            if let day = store.insightDay, !data.dates.contains(day) { store.insightDay = nil }
            if let selected = store.insightProject, !data.projects.contains(selected) { store.insightProject = nil }
        }
    }

    private var filters: some View {
        let period = lang.usageDates(data.dates[0]...data.asOf)
        return HStack(spacing: 16) {
            if store.insightTab == .timeline {
                Menu {
                    Picker(lang.text("Timeline"), selection: $store.insightDay) {
                        Text(lang.text("Last 7 Days")).tag(nil as Date?)
                        Divider()
                        ForEach(data.dates.reversed(), id: \.self) { date in
                            Text(verbatim: date == data.dates.last ? lang.text("Today") : lang.usageDates(date...date))
                                .tag(Optional(date))
                        }
                    }.pickerStyle(.inline)
                } label: {
                    Text(verbatim: store.insightDay.map { lang.usageDates($0...$0) } ?? period)
                }.fixedSize()
            } else {
                HStack(spacing: 10) {
                    Text(lang.text("Completed work")).font(.body.weight(.medium)).foregroundStyle(.primary)
                    Text(verbatim: period).foregroundStyle(.secondary)
                }.fixedSize()
            }
            Spacer(minLength: 0)
            Menu {
                Picker(lang.text("Projects"), selection: $store.insightProject) {
                    Text(lang.text("All projects")).tag(nil as UsageProject?)
                    Divider()
                    ForEach(data.projects, id: \.self) { project in
                        Text(verbatim: store.insightTitle(project, in: lang)).tag(Optional(project))
                    }
                }.pickerStyle(.inline)
            } label: {
                Text(verbatim: store.insightProject.map { store.insightTitle($0, in: lang) } ?? lang.text("All projects"))
                    .truncationMode(.middle).lineLimit(1)
            }.onChange(of: store.insightProject) { _, project in
                if project != nil, store.insightFilter == .network { store.insightFilter = .all }
            }
            if store.insightTab == .timeline {
                Menu {
                    Picker(lang.text("All events"), selection: $store.insightFilter) {
                        ForEach(TimelineFilter.allCases, id: \.self) { filter in
                            if store.insightProject == nil || filter != .network {
                                Text(lang.text(filter.rawValue)).tag(filter)
                            }
                        }
                    }.pickerStyle(.inline)
                } label: { Text(lang.text(store.insightFilter.rawValue)) }.fixedSize()
            }
        }.menuStyle(.borderlessButton).font(.callout).foregroundStyle(.secondary)
    }
}

extension AppStore {
    func insightTitle(_ project: UsageProject, in lang: AppLanguage) -> String {
        switch project {
        case .project(let path): projectLabel(for: path)
        case .chats: lang.text("Standalone")
        case .unidentified: lang.text("Unidentified")
        }
    }

}

private extension NetworkMoment.Kind {
    var destination: Route {
        switch self {
        case .sites, .load: .ip
        case .switched, .restored: .vpn
        case .server: .vps
        }
    }

    var issue: Bool {
        switch self {
        case .sites, .load: true
        case .server(_, let loss): (loss ?? 0) > 0
        case .switched, .restored: false
        }
    }
}

private struct InsightTimeline: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @ViewState private var collapsed = Set<Date>()
    @ViewState private var limits: [Date: Int] = [:]
    let data: Insights
    let network: [NetworkMoment]
    let hasServers: Bool
    let readingReplies: Bool

    private struct Day: Identifiable {
        let id: Date
        let entries: [InsightEvent]
    }
    private var days: [Day] {
        data.dates.reversed().compactMap { day in
            guard store.insightDay == nil || store.insightDay == day else { return nil }
            let entries = data.events(on: day, network: network, project: store.insightProject, filter: store.insightFilter)
            return entries.isEmpty ? nil : Day(id: day, entries: entries)
        }
    }

    var body: some View {
        let visible = days
        if visible.isEmpty && readingReplies {
            EmptyView()
        } else if visible.isEmpty {
            Text(lang.text(store.insightDay == nil ? "No events match this filter." : "No activity recorded for this day."))
                .foregroundStyle(.secondary).padding(.top, 18)
        } else {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(visible) { day in
                    let hidden = collapsed.contains(day.id)
                    let limit = limits[day.id] ?? 18
                    Button {
                        if hidden { collapsed.remove(day.id) } else { collapsed.insert(day.id) }
                    } label: {
                        HStack(spacing: 7) {
                            Text(verbatim: day.id == data.dates.last ? lang.text("Today") : lang.usageDates(day.id...day.id))
                                .font(.body.weight(.medium))
                            Image(systemName: hidden ? "chevron.right" : "chevron.down")
                                .font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
                        }.padding(.top, 18).padding(.bottom, hidden ? 0 : 17).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityValue(lang.text(hidden ? "Expand" : "Collapse"))
                    if !hidden {
                        ForEach(day.entries.prefix(limit)) { event in
                            InsightEventRow(event: event, hasServers: hasServers,
                                            last: event.id == day.entries.last?.id)
                        }
                        if day.entries.count > limit {
                            Button(lang.text("Show more")) { limits[day.id] = limit + 24 }
                                .buttonStyle(InlineActionStyle(appearance: .tinted)).padding(.top, 5)
                        }
                    }
                }
            }
            .onChange(of: store.insightDay) { _, _ in collapsed.removeAll() }
            .onChange(of: store.insightProject) { _, _ in collapsed.removeAll() }
            .onChange(of: store.insightFilter) { _, _ in collapsed.removeAll() }
        }
    }
}

extension InsightEvent.Activity {
    func summary(through end: Date, in lang: AppLanguage) -> String {
        if let reply { return reply.preview }
        let clock = Date.FormatStyle.dateTime.hour().minute().locale(lang.locale)
        let first = start.formatted(clock), last = end.formatted(clock)
        if first != last { return lang.text("%@ activity from %@ to %@", agent.name, first, last) }
        return lang.text("Session updated in %@", agent.name)
    }
}

private struct InsightEventRow: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    let event: InsightEvent
    let hasServers: Bool
    let last: Bool

    private var sessionID: String? {
        switch event.detail {
        case .session(let activity): activity.sessionID
        case .handoff(_, _, _, let id): id
        case .network: nil
        }
    }

    private var labels: (String, String?) {
        let name = SessionReply.meaningfulTitle(sessionID.flatMap { store.sessionsByID[$0]?.title })
        switch event.detail {
        case .session(let activity):
            let topic = activity.reply?.topic ?? name
            if let reply = activity.reply {
                if let topic, reply.preview != topic { return (topic, reply.preview) }
                return (reply.preview, nil)
            }
            return (topic ?? event.project.map { store.insightTitle($0, in: lang) } ?? activity.agent.name, nil)
        case let .handoff(from, to, phase, _):
            return (lang.text("Handoffs") + " · " + phase.label(in: lang), name ?? "\(from.name) → \(to.name)")
        case .network(let kind):
            switch kind {
            case let .sites(failed, slow):
                let issues = [
                    failed == 0 ? nil : failed == 1 ? lang.text("One site did not respond.") : lang.text("%@ sites did not respond.", lang.number(failed)),
                    slow == 0 ? nil : slow == 1 ? lang.text("One site responded slowly.") : lang.text("%@ sites responded slowly.", lang.number(slow))
                ]
                return (lang.text("HTTPS response time"), issues.compactMap { $0 }.joined(separator: " "))
            case let .load(down, up):
                return (lang.text("Slower under load"), lang.text(down && up ? "Both directions" : down ? "Download" : "Upload"))
            case .switched: return (lang.text("VPN route"), lang.text("Switched"))
            case .restored: return (lang.text("VPN route"), lang.text("Restored"))
            case let .server(name, loss):
                return (name, loss.map { lang.text("Ping loss") + " " + lang.percent($0) } ?? lang.text("VPS test"))
            }
        }
    }

    @ViewBuilder private func origin(title: String) -> some View {
        HStack(spacing: 6) {
            switch event.detail {
            case .session(let entry):
                if let from = entry.handedOffBy {
                    AgentIcon(agent: from, size: 14).accessibilityLabel(from.name)
                    Image(systemName: "arrow.right").font(.caption2)
                }
                AgentIcon(agent: entry.agent, size: 14)
                    .accessibilityLabel(entry.agent.name).help(entry.agent.name)
                if entry.reply == nil {
                    Text(verbatim: entry.agent.name)
                    if event.time.timeIntervalSince(entry.start) >= 60 {
                        let clock = Date.FormatStyle.dateTime.hour().minute().locale(lang.locale)
                        Text(verbatim: entry.start.formatted(clock) + " – " + event.time.formatted(clock))
                    }
                } else if store.insightProject != nil { Text(verbatim: entry.agent.name) }
            case .handoff(let from, let to, _, _):
                AgentIcon(agent: from, size: 14)
                Image(systemName: "arrow.right").font(.caption2)
                AgentIcon(agent: to, size: 14)
            case .network(let kind):
                Image(systemName: "waveform.path.ecg").foregroundStyle(kind.issue ? Color.orange : .secondary)
                Text(lang.text("Network"))
            }
            if let project = event.project, store.insightProject == nil, store.insightTitle(project, in: lang) != title {
                Text(verbatim: store.insightTitle(project, in: lang)).lineLimit(1).truncationMode(.middle)
            }
        }.font(.subheadline).foregroundStyle(.secondary)
    }

    private func amount(_ activity: InsightEvent.Activity) -> some View {
        let tokens = WindowUsage(count: activity.tokens, incomplete: false)
        return VStack(alignment: .trailing, spacing: 5) {
            Text(verbatim: tokens.compact(in: lang, includeUnit: true)).foregroundStyle(.secondary)
            HStack(spacing: 4) {
                if activity.unpriced && activity.dollars != nil { Text(lang.text("Partial")).font(.caption) }
                Text(verbatim: CombinedUsage.approximateUSD(activity.dollars))
            }.foregroundStyle(.secondary)
        }
        .font(.callout).monospacedDigit().fixedSize()
        .help(lang.text(activity.dollars == nil ? "No API price for this interval." :
                        "Tokens and estimated API cost in USD for this activity."))
    }

    private let rowSpacing: CGFloat = 22

    private var row: some View {
        let (title, summary) = labels
        let time = event.time.formatted(.dateTime.hour().minute().locale(lang.locale))
        return HStack(alignment: .top, spacing: 11) {
            Text(verbatim: time).font(.callout).monospacedDigit().foregroundStyle(.secondary)
                .lineLimit(1).frame(width: lang == .english ? 64 : lang == .traditionalChinese ? 66 : 46,
                                    height: 18, alignment: .trailing)
            Color.clear.frame(width: 7)
                .overlay(alignment: .top) {
                    if !last {
                        Rectangle().fill(Color.primary.opacity(0.11)).frame(width: 1)
                            .padding(.top, 13).padding(.bottom, -rowSpacing - 5)
                    }
                }
                .overlay(alignment: .top) {
                    Circle().fill(Color.secondary.opacity(0.72)).frame(width: 6, height: 6).padding(.top, 6)
                }.accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: title).font(.body.weight(.medium)).lineLimit(summary == nil ? 3 : 2).help(title)
                    .frame(minHeight: 18, alignment: .leading)
                if let summary {
                    Text(verbatim: summary).font(.body).foregroundStyle(.secondary)
                        .lineSpacing(2).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                        .help(summary)
                }
                origin(title: title)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if case .session(let entry) = event.detail, entry.tokens > 0 {
                amount(entry)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 8).padding(.vertical, 5)
    }

    @ViewBuilder private var action: some View {
        if let id = sessionID, store.sessionsByID[id] != nil {
            Button {
                if case .session(let entry) = event.detail {
                    store.openInLibrary(id, rememberRoute: true, reply: entry.reply)
                } else {
                    store.openInLibrary(id, rememberRoute: true)
                }
            } label: { row }
        } else if case .network(let kind) = event.detail, store.layout(hasServers: hasServers).hasEntry(for: kind.destination) {
            Button { store.select(kind.destination, recordHistory: true) } label: {
                row
            }
        } else {
            row
        }
    }

    var body: some View {
        action.buttonStyle(DetailRowStyle())
            .padding(.horizontal, -8).padding(.vertical, -5)
            .padding(.bottom, last ? 0 : rowSpacing)
    }
}
