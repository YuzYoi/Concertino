import SwiftUI
import ConcertinoCore

private struct InsightsRequest: Equatable {
    let revision: Int
    let date: Date
    let agents: Set<Agent>
    let visible: Bool

    @MainActor init(_ store: AppStore, on page: Route = .insights) {
        revision = store.libraryRevision
        date = store.insightsAsOf
        agents = Set(store.detectedAgents)
        visible = store.isShowing(page)
    }

    var period: ClosedRange<Date> { TokenActivity.lastSevenDays(through: date)[0]...date }
}

struct InsightsView: View {
    static let symbol = "clock.arrow.circlepath"
    @EnvironmentObject private var store: AppStore
    @ObservedObject var vps: VPSStore
    @ViewState private var report: Insights?
    @ViewState private var readingReplies = false

    private var network: [NetworkMoment] {
        var result = store.networkJournal.entries
        for (index, server) in vps.servers.enumerated() {
            for sample in vps.history[server.id] ?? [] {
                let label = server.name == server.host ? "VPS" : server.name
                result.append(NetworkMoment(server: label, loss: sample.measuredPingLoss,
                                            at: sample.id, id: "vps-\(index)-\(sample.id.timeIntervalSince1970)"))
            }
        }
        return result
    }

    var body: some View {
        let request = InsightsRequest(store)
        let latest = report ?? store.recentInsights
        let current = latest?.agents == request.agents ? latest : nil
        InsightsPage(data: current ?? Insights(loadingAt: request.date, agents: request.agents),
                     network: current != nil && store.insightTab == .timeline ? network : [],
                     hasServers: !vps.servers.isEmpty, readingReplies: current == nil || readingReplies)
        .task(id: request) {
            guard request.visible else { return }
            let library = store.library
            let reader = store.historyReader
            if let cached = store.recentInsights, cached.asOf == request.date, cached.agents == request.agents {
                report = cached
                readingReplies = false
                return
            }
            let period = request.period
            let preview = report == nil || report?.agents != request.agents
            let (history, written, summary) = await Task.detached(priority: .userInitiated) {
                let loops = request.agents.count > 1
                    ? AgentTurnMonitor.snapshot(now: request.date, limit: Insights.historyLimit + 1, since: period.lowerBound) : []
                // Show the indexed timeline immediately while older replies are decoded.
                let written = WorkSummary.read(agents: request.agents, during: period).map(SessionReply.init)
                return (loops, written, preview ? Insights(library: library, agents: request.agents, loops: loops,
                                                          replies: written, asOf: request.date) : nil)
            }.value
            guard !Task.isCancelled, reader === store.historyReader, request == InsightsRequest(store) else { return }
            if let summary { readingReplies = true; report = summary }
            let replies = await reader.read(library.sessions, agents: request.agents, during: period,
                                            includeProgress: true)
            guard !Task.isCancelled, reader === store.historyReader, request == InsightsRequest(store) else { return }
            let result = await Task.detached(priority: .utility) {
                Insights(library: library, agents: request.agents, loops: history, replies: replies + written, asOf: request.date)
            }.value
            guard !Task.isCancelled, reader === store.historyReader, request == InsightsRequest(store) else { return }
            readingReplies = false
            store.recentInsights = result
            report = result
        }
    }
}

struct InsightsPreview: View {
    @EnvironmentObject private var store: AppStore
    @ViewState private var rows: [RecentWork]?

    var body: some View {
        let request = InsightsRequest(store, on: .overview)
        // A source can disappear while a background read is still in flight.
        let current = rows?.filter { item in
            guard request.agents.contains(item.agent), let session = store.sessionsByID[item.id] else { return false }
            return SessionFilter().matches(session)
        }
        RecentWorkCard(rows: current, asOf: request.date)
            .task(id: request) {
                guard request.visible else { return }
                let sessions = store.library.sessions
                let latest = await Task.detached(priority: .utility) {
                    let period = request.period
                    let notes = WorkSummary.read(agents: request.agents, during: period)
                    return RecentWork.latest(in: sessions, agents: request.agents, notes: notes, during: period)
                }.value
                guard !Task.isCancelled, request == InsightsRequest(store, on: .overview) else { return }
                rows = latest
            }
    }
}

struct RecentWorkCard: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    let rows: [RecentWork]?
    let asOf: Date

    var body: some View {
        SectionCard(castsShadow: false) {
            Button(action: store.openWorkTimeline) {
                HStack(spacing: 7) {
                    Image(systemName: InsightsView.symbol).foregroundStyle(store.combinedActivityColor)
                    Text(lang.text("Recent work")).font(AppTypography.sectionTitle)
                    Spacer(minLength: 8)
                    Text(lang.text("Timeline")).font(.callout).foregroundStyle(.secondary)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                }
                .padding(.vertical, 5).contentShape(Rectangle())
            }.buttonStyle(.plain).padding(.vertical, -5)
            if let rows {
                if rows.isEmpty {
                    Text(lang.text("No recent work to show")).font(.callout)
                        .foregroundStyle(.secondary).padding(.top, 8)
                } else {
                    ViewThatFits(in: .horizontal) {
                        records(rows, stacked: false)
                        records(rows, stacked: true)
                    }
                    .padding(.horizontal, -8).padding(.top, 7).padding(.bottom, -5)
                }
            }
        }
    }

    private func records(_ rows: [RecentWork], stacked: Bool) -> some View {
        VStack(spacing: 1) {
            ForEach(rows) { item in
                Button { store.openInLibrary(item.id, rememberRoute: true) } label: {
                    row(item, stacked: stacked).padding(.horizontal, 8).padding(.vertical, 7)
                }.buttonStyle(DetailRowStyle())
            }
        }
    }

    @ViewBuilder private func row(_ item: RecentWork, stacked: Bool) -> some View {
        let project = store.insightTitle(item.project, in: lang)
        let stamp = Calendar.current.isDate(item.date, inSameDayAs: asOf)
            ? item.date.formatted(.dateTime.hour().minute().locale(lang.locale))
            : item.date.formatted(.dateTime.month(.abbreviated).day().locale(lang.locale))
        let source = HStack(spacing: 7) {
            AgentIcon(agent: item.agent, size: 15).accessibilityLabel(item.agent.name).help(item.agent.name)
            Text(verbatim: project).lineLimit(1).truncationMode(.middle).help(project)
        }.font(.callout).foregroundStyle(.secondary)
        let description = Text(verbatim: item.text).lineSpacing(2).lineLimit(stacked ? 3 : 1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true).help(item.text)
        let time = Text(verbatim: stamp).font(.callout).monospacedDigit().foregroundStyle(.secondary)
            .fixedSize().help(lang.timestamp(item.date))
        if stacked {
            VStack(alignment: .leading, spacing: 5) {
                HStack { source; Spacer(minLength: 10); time }
                description
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                source.frame(width: 112, alignment: .leading)
                description
                time
            }
        }
    }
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
                    if readingReplies, store.insightTab == .timeline { DetailLoadingIndicator() }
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
            } else {
                WeeklyCopy(data: data, loading: readingReplies)
            }
        }.menuStyle(.borderlessButton).font(.callout).foregroundStyle(.secondary)
    }
}

extension AppStore {
    func openWorkTimeline() {
        insightDay = nil
        insightProject = nil
        insightFilter = .all
        insightTab = .timeline
        select(.insights, recordHistory: true)
    }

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
        case .check(.sites), .check(.load): .ip
        case .check: .vpn
        case .server: .vps
        }
    }

    var issue: Bool {
        switch self {
        case .check(.sites), .check(.load), .check(.rolledBack): true
        case .server(_, let loss): (loss ?? 0) > 0
        case .check: false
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
            case .check(.sites(let focus, let checks)):
                let count = checks > 1 ? " · " + lang.text("%@ consecutive checks", lang.number(checks)) : ""
                return (lang.text("HTTPS response time"), focus.label(in: lang) + count)
            case .check(.load(let down, let up)):
                return (lang.text("Slower under load"), lang.text(down && up ? "Both directions" : down ? "Download" : "Upload"))
            case .check(.switched): return (lang.text("VPN route"), lang.text("Switched and verified"))
            case .check(.restored): return (lang.text("VPN route"), lang.text("Restored"))
            case .check(.rolledBack):
                return (lang.text("VPN route"), lang.text("Could not confirm the gain. Original route is active."))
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
