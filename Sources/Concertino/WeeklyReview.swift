import SwiftUI
import ConcertinoCore

struct WeeklyReview: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    let data: Insights
    @ObservedObject var monitor: AppActivityMonitor

    private var period: InsightPeriod { data.week }

    var body: some View {
        let dateRange = lang.usageDates(period.dates[0]...data.asOf)
        let enabled = store.workspace.recordedApps
        SectionCard {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: dateRange).foregroundStyle(.secondary)
                    Spacer()
                    if period.incomplete { Text(lang.text("Partial coverage")).foregroundStyle(.secondary) }
                }.font(.callout)
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    let total = WindowUsage(count: period.tokens, incomplete: period.incomplete)
                    Text(verbatim: total.compact(in: lang, includeUnit: true))
                        .font(AppTypography.total(23)).monospacedDigit()
                        .minimumScaleFactor(0.85).lineLimit(1).help(total.description(in: lang))
                    if let previous = data.previousTokens {
                        let difference = 100 * (Double(period.tokens) / Double(previous) - 1)
                        let change = (difference.rounded() > 0 ? "+" : "") + lang.percent(difference.rounded() == 0 ? 0 : difference)
                        Text(lang.text("%@ vs previous 7 days", change)).foregroundStyle(.secondary)
                            .help(lang.timestamp(data.previous.lowerBound) + " – " + lang.timestamp(data.previous.upperBound))
                    }
                }
                InsightWeekChart(period: period)
                Hairline()
                HStack(alignment: .top, spacing: 14) {
                    metric("Active days", "\(period.daily.count) / 7")
                    metric("Sessions", lang.number(period.sessions.count))
                    if store.canCollaborate && data.handoffs > 0 {
                        metric("Completed handoffs", "\(data.completed) / \(data.handoffs)")
                    }
                    if !enabled.isEmpty {
                        let time = AppActivityPeriod(monitor.history, enabled: enabled, range: .week, now: data.asOf)
                        metric("Foreground time", lang.duration(time.total().seconds, compact: true))
                    }
                }
            }
        }
        if !period.groups.isEmpty {
            SectionCard {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(lang.text("Usage by project")).font(AppTypography.sectionTitle)
                        Spacer()
                        Button(lang.text("All projects")) {
                            store.insightMonth = false
                            store.insightTab = .projects
                        }.buttonStyle(InlineActionStyle())
                    }
                    InsightProjectList(period: period, limit: 3)
                }
            }
        }
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(lang.text(title)).font(.callout).foregroundStyle(.secondary)
            Text(verbatim: value).font(.system(size: 16, weight: .medium, design: .rounded)).monospacedDigit()
                .minimumScaleFactor(0.8).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct InsightWeekChart: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @Environment(\.self) private var environment
    let period: InsightPeriod
    @ViewState private var hovered: Date?

    var body: some View {
        let color = store.combinedActivityColor.chartTint(in: environment)
        let maximum = max(1, period.daily.values.max() ?? 0)
        HStack(alignment: .bottom, spacing: 5) {
            ForEach(period.dates, id: \.self) { date in
                let tokens = period.daily[date] ?? 0
                let tallest = date == period.peak
                let shade = hovered == date || tallest ? color : color.opacity(0.5)
                let label = date.formatted(.dateTime.weekday(.abbreviated).locale(lang.locale))
                Button {
                    store.insightDay = date == period.dates.last ? nil : date
                    store.insightTab = .timeline
                } label: {
                    VStack(spacing: 8) {
                        Text(verbatim: tokens > 0 ? WindowUsage(count: tokens, incomplete: false).compact(in: lang) : "—")
                            .font(.callout).monospacedDigit().lineLimit(1).minimumScaleFactor(0.78)
                            .foregroundStyle(tallest ? .primary : .secondary)
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(tokens == 0 ? Color.secondary.opacity(0.12) : shade)
                            .frame(maxWidth: 42)
                            .frame(height: max(3, 78 * CGFloat(tokens) / CGFloat(maximum)))
                        Text(verbatim: label).font(.callout).foregroundStyle(tallest ? .primary : .secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 129, alignment: .bottom)
                    .contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .onHover { active in if active { hovered = date } else if hovered == date { hovered = nil } }
                    .help(lang.usageDates(date...date) + " · " + (tokens > 0 ? lang.tokens(tokens) : lang.text("No records")))
            }
        }
    }
}

struct ProjectInsightsView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    let data: Insights

    var body: some View {
        let period = store.insightMonth ? data.month : data.week
        SectionCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Text(verbatim: lang.usageDates(period.dates[0]...data.asOf)).foregroundStyle(.secondary)
                    Spacer()
                    ChartModeButton(title: lang.text("7 days"), selected: !store.insightMonth) { store.insightMonth = false }
                    ChartModeButton(title: lang.text("30 days"), selected: store.insightMonth) { store.insightMonth = true }
                }
                if period.groups.isEmpty {
                    Text(lang.text("No recorded token usage for this period.")).foregroundStyle(.secondary)
                } else {
                    InsightProjectList(period: period, limit: nil)
                }
                if period.incomplete { Text(lang.text("Partial coverage")).font(.callout).foregroundStyle(.secondary) }
            }
        }
    }
}

private struct InsightProjectList: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @Environment(\.self) private var environment
    let period: InsightPeriod
    let limit: Int?

    var body: some View {
        let projects = period.projects.prefix(limit ?? Int.max)
        let agents = store.detectedAgents.filter { agent in period.groups.values.contains { $0.byAgent[agent] != nil } }
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 16) {
                ForEach(agents, id: \.self) { agent in
                    HStack(spacing: 6) {
                        Circle().fill(tint(agent)).frame(width: 7, height: 7)
                        let tokens = period.groups.values.reduce(0) { $0 + ($1.byAgent[agent] ?? 0) }
                        Text(verbatim: agent.name).font(.callout)
                        Text(verbatim: WindowUsage(count: tokens, incomplete: false).compact(in: lang))
                            .font(.callout).monospacedDigit().foregroundStyle(.secondary).help(lang.tokens(tokens))
                    }
                }
                Spacer(minLength: 0)
                if limit == nil {
                    let total = WindowUsage(count: period.tokens, incomplete: period.incomplete)
                    Text(verbatim: total.compact(in: lang, includeUnit: true)).font(.callout)
                        .foregroundStyle(.secondary).help(total.description(in: lang))
                }
            }
            Hairline()
            ForEach(projects) { group in
                if let destination = store.insightDestination(group.id) {
                    Button { store.select(destination, recordHistory: true) } label: { line(group, agents: agents) }
                        .buttonStyle(DetailRowStyle())
                } else {
                    line(group, agents: agents)
                }
            }
        }
    }

    private func tint(_ agent: Agent) -> Color {
        // Profiles can share a color. Only use the app-time palette when the series would blend.
        let a = store.profileColor(for: .codex).chartTint(in: environment)
        let b = store.profileColor(for: .antigravity).chartTint(in: environment)
        let first = a.resolve(in: environment), second = b.resolve(in: environment)
        let distance = abs(first.red - second.red) + abs(first.green - second.green) + abs(first.blue - second.blue)
        if distance < 0.25 { return agent == .codex ? AppPalette.timeViolet : AppPalette.timeCloud }
        return agent == .codex ? a : b
    }

    private func line(_ group: ProjectInsight, agents: [Agent]) -> some View {
        let name = store.insightTitle(group.id, in: lang)
        let share = lang.usageShare(group.tokens, total: period.tokens)
        let breakdown = agents.map { $0.name + " " + lang.tokens(group.byAgent[$0] ?? 0) }.joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(verbatim: name).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                Text(verbatim: WindowUsage(count: group.tokens, incomplete: false).compact(in: lang, includeUnit: true)).monospacedDigit().fixedSize()
                Text(verbatim: share).monospacedDigit().foregroundStyle(.secondary).frame(width: 48, alignment: .trailing)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Color.secondary.opacity(0.10)
                    HStack(spacing: 0) {
                        ForEach(agents, id: \.self) { agent in
                            let ratio = CGFloat(group.byAgent[agent] ?? 0) / CGFloat(max(period.tokens, 1))
                            tint(agent).frame(width: geo.size.width * ratio)
                        }
                    }
                }.clipShape(Capsule())
            }.frame(height: 5)
            if limit == nil {
                HStack(spacing: 8) {
                    Text(verbatim: lang.sessionCount(group.sessions.count))
                    Text("·")
                    Text(lang.text("Active days") + " " + String(group.days.count))
                    if group.handoffs > 0 {
                        Text("·")
                        Text(lang.text("Handoffs") + " " + String(group.handoffs))
                    }
                }.font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 6).contentShape(Rectangle())
        .help((group.id.path.map(displayPath) ?? name) + "\n" + breakdown)
        .accessibilityElement(children: .combine).accessibilityHint(breakdown)
    }
}
