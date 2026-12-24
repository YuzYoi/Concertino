import SwiftUI
import ConcertinoCore

struct UsageOverview: View {
    @Environment(\.detailLayout) private var pageLayout
    static let symbol = "square.grid.2x2"
    @Environment(\.colorScheme) private var scheme
    @Environment(\.appLanguage) private var lang
    @EnvironmentObject private var store: AppStore
    var availableWidth: CGFloat = 0
    let overviewIP: OverviewIPv4
    let revision: Int
    @ObservedObject var vps: VPSStore
    @ViewState private var projectsExpanded = false

    @ViewState private var proxyStatus: VPNStatus?
    private var layout: WorkspaceLayout { store.layout(hasServers: !vps.servers.isEmpty) }
    private func shows(_ item: WorkspaceItem) -> Bool { layout.shows(item, on: .overview) }
    private var twoColumns: Bool { availableWidth >= DesignTokens.twoColumnBreakpoint }

    var body: some View {
        DetailScrollView {
            VStack(alignment: .leading, spacing: pageLayout.gap) {
                headerBar
                let agents = twoColumns ? AnyLayout(HStackLayout(alignment: .top, spacing: pageLayout.gap))
                                        : AnyLayout(VStackLayout(spacing: pageLayout.gap))
                let heroes = layout.agents(on: .overview)
                if !heroes.isEmpty {
                    agents {
                        ForEach(heroes, id: \.self) { agent in
                            TimelineView(.everyMinute) { _ in
                                agentHeroCard(agent, now: Date(), expanded: heroes.count == 1 && twoColumns)
                            }
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                if let saved = store.startupUsage {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(lang.text("Reading local records…"))
                        Spacer(minLength: 0)
                        Text(lang.text("Last recorded %@", lang.timestamp(saved.period.upperBound)))
                    }
                    .font(.callout).foregroundStyle(.secondary)
                } else {
                    if shows(.insights) { AppActivityView(monitor: store.appActivity, compact: true) }
                    if layout.agents.isEmpty && !layout.hasServers && !store.recordsAppTime
                        && !store.workspace.enabledAgents.isEmpty
                        && store.workspace.isAutomaticLayout {
                        setup(title: "Local sessions appear here when detected.", tab: .sources)
                    } else if !layout.items.contains(where: shows) {
                        setup(title: "Choose what appears on your Overview.", tab: .layout)
                    }
                    if shows(.projects) { projectsTileGrid }
                    if shows(.network) { networkSummary }
                    if shows(.activity) {
                        let request = ActivityRequest(refreshed: store.library.refreshed, agents: layout.agents)
                        CombinedActivityCard(availableWidth: availableWidth)
                            .task(id: store.isShowing(.overview) ? request : nil) {
                                guard store.isShowing(.overview) else { return }
                                for agent in request.agents { store.loadActivity(for: agent) }
                            }
                    }
                }
            }
            .frame(maxWidth: pageLayout.dashboardWidth, alignment: .leading)
            .padding(.horizontal, DetailLayout.pageInset)
            .padding(.top, pageLayout.topInset)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity)
        }
        .onChange(of: shows(.projects)) { _, visible in if !visible { projectsExpanded = false } }
    }

    private func setup(title: String, tab: SettingsTab) -> some View {
        SectionCard {
            HStack(spacing: 12) {
                Text(lang.text(title)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button(lang.text(tab == .layout ? "Customize" : "Data sources")) { store.openSettings(tab) }
                    .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 12)).fixedSize()
            }
        }
    }

    private var headerBar: some View {
        DetailPageTitle(title: lang.text("Overview"), symbol: Self.symbol)
            .frame(height: DetailLayout.pageTitleHeight)
    }

    // MARK: - Row 1: Hero Agent Bento Cards

    private func agentHeroCard(_ agent: Agent, now: Date, expanded: Bool) -> some View {
        let quotas = store.readings(for: agent, at: now)
        let windows = agent.usageWindowMinutes(for: quotas)
        let cached = store.usesCachedQuota(for: agent)
        let tint = store.profileMark(for: .agent(agent), in: scheme)
        let entry = (store.startupUsage ?? store.combinedUsage).entries.first { $0.id == agent }
        let today = entry?.today ?? WindowUsage(combining: [])
        let week = entry?.week ?? WindowUsage(combining: [])
        let contentWidth = DetailLayout.cardContentWidth(in: availableWidth)
        let quotaWidth = windows.count > 1 ? min(360, contentWidth * 0.4) : min(240, contentWidth * 0.28)
        let totalWidth = expanded ? min(184, availableWidth * 0.19) : min(max(122, availableWidth * 0.13), 156)

        return SectionCard {
            VStack(alignment: .leading, spacing: 14) {
                Button { store.select(.profile(agent), recordHistory: true) } label: {
                    HStack(spacing: DesignTokens.cardTitleSpacing) {
                        RailGlyph(icon: .agent(agent))
                        Text(verbatim: agent.name).font(AppTypography.sectionTitle).lineLimit(1)
                        if (agent == .antigravity && store.refreshingGeminiQuota) || (agent == .codex && store.refreshingCodexQuota) {
                            ProgressView().controlSize(.mini)
                        }
                        Spacer(minLength: 8)
                        if let count = entry?.sessions {
                            Text(lang.sessionCount(count))
                                .font(.subheadline).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                        }
                        Image(systemName: "chevron.forward").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }.buttonStyle(.plain)

                HStack(alignment: expanded ? .center : .lastTextBaseline, spacing: expanded ? 18 : 14) {
                    HStack(alignment: .lastTextBaseline, spacing: twoColumns ? 8 : 16) {
                        ForEach(windows, id: \.self) { minutes in
                            let reading = quotas.first { $0.minutes == minutes }
                            QuotaRingTile(
                                label: lang.quotaWindow(minutes),
                                quota: reading, tint: tint, now: now, cached: cached,
                                outlook: reading.map { store.forecast($0, for: agent, at: now) }
                            )
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(width: expanded ? quotaWidth : nil)

                    if expanded { Hairline(axis: .vertical).frame(height: 66) }

                    VStack(alignment: .leading, spacing: expanded ? 8 : 6) {
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Text(verbatim: today.overviewCount(in: lang))
                                .font(AppTypography.total(24)).monospacedDigit()
                                .lineLimit(1).minimumScaleFactor(0.75)
                            Text(lang.text("Today")).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .accessibilityElement(children: .ignore).accessibilityLabel(lang.text("Today"))
                        .accessibilityValue(today.description(in: lang)).help(today.description(in: lang))
                        if !expanded { SevenDayBarChart(intervals: entry?.intervals ?? [], tint: tint) }
                        HStack(alignment: .lastTextBaseline, spacing: 4) {
                            Text(lang.text("Last 7 Days")).foregroundStyle(.secondary)
                            Text(verbatim: week.overviewCount(in: lang))
                                .foregroundStyle(.secondary).monospacedDigit()
                        }
                        .font(.subheadline).lineLimit(1).minimumScaleFactor(0.75)
                        .accessibilityElement(children: .ignore).accessibilityLabel(lang.text("Last 7 Days"))
                        .accessibilityValue(week.description(in: lang)).help(week.description(in: lang))
                    }
                    .frame(width: totalWidth, alignment: .leading)

                    if expanded {
                        SevenDayBarChart(
                            intervals: entry?.intervals ?? [], tint: tint, barWidth: nil,
                            maxHeight: 64, spacing: 8, showDayLabels: true, interactive: true
                        )
                    }
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .task(id: store.isShowing(.overview) ? agent : nil) {
            if store.isShowing(.overview), agent == .antigravity { store.refreshGeminiQuotaIfStale(maxAge: 90) }
        }
    }

    // MARK: - Projects Tile Grid

    static func projectColumns(in width: CGFloat) -> Int {
        let usable = DetailLayout.cardContentWidth(in: width)
        return min(4, max(1, Int((usable + 8) / 158)))
    }

    private var projectsTileGrid: some View {
        // Keep the same order as the project tree, even while MCP reconnects.
        let projects = store.tree.projects
        let previewLimit = Self.projectColumns(in: availableWidth)
        let shown = projectsExpanded ? projects : Array(projects.prefix(previewLimit))
        let columns = min(max(1, shown.count), previewLimit)
        let rows = (shown.count + columns - 1) / columns
        return SectionCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: DesignTokens.cardTitleSpacing) {
                    ProjectFolderGlyph(open: projectsExpanded && projects.count > previewLimit)
                        .foregroundStyle(.primary)
                    Text(lang.text("Projects")).font(AppTypography.sectionTitle).lineLimit(1)
                    Spacer()
                    Text(lang.number(store.tree.projects.count))
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    if projects.count > previewLimit {
                        OverviewDisclosure(expanded: $projectsExpanded, title: lang.text("Projects"))
                    }
                }.frame(height: OverviewDisclosure.headerHeight)
                if shown.isEmpty {
                    Text(lang.text("No projects yet")).font(.subheadline).foregroundStyle(.secondary)
                        .frame(height: OverviewDisclosure.previewHeight)
                } else {
                    LazyVGrid(
                        columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columns),
                        spacing: 8
                    ) {
                        ForEach(shown) { project in
                            ProjectBentoTile(
                                project: project,
                                title: store.treeLabel(project.path),
                                connected: false,
                                sessionSummary: store.sessionList(for: .project(project.path), overview: true).summary(in: lang)
                            ) {
                                store.openProject(project.path)
                            }
                            .frame(height: OverviewDisclosure.previewHeight)
                            .transition(.opacity)
                        }
                    }
                    .frame(height: CGFloat(rows) * (OverviewDisclosure.previewHeight + 8) - 8, alignment: .top)
                    .clipped()
                }
            }
        }
        .onChange(of: projects.count) { _, count in
            if count <= previewLimit { projectsExpanded = false }
        }
    }

    // MARK: - Network summaries

    private struct ActivityRequest: Equatable {
        let refreshed: Date
        let agents: [Agent]
    }

    private var networkSummary: some View {
        let proxy = vps.network
        let access = MenuProxyAccess.current(proxy)
        let lookup = store.workspace.lookupOverviewIP
        let address = lookup ? overviewIP.address : nil
        let server = vps.overviewServer
        let sample = server.flatMap { vps.history[$0.id]?.first }
        return SectionCard {
            VStack(alignment: .leading, spacing: 12) {
                Button {
                    store.openNetwork(.proxy)
                } label: {
                    HStack(spacing: DesignTokens.cardTitleSpacing) {
                        CardIcon(kind: .network, color: .primary)
                        Text(lang.text("Network")).font(AppTypography.sectionTitle).fixedSize()
                        if lookup && overviewIP.checking { ProgressView().controlSize(.mini) }
                        Spacer(minLength: 8)
                        if let name = access.activeProfileName(proxy.current?.name, running: proxy.running) {
                            Text(verbatim: name).font(.callout).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle)
                                .help(lang.text("Profiles") + " · " + name)
                        }
                        Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.secondary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                HStack(spacing: 16) {
                    reading(.proxy, title: lang.text("System proxy"),
                            value: proxyStatus?.proxyLabel(in: lang) ?? "—")
                    if lookup {
                        Divider()
                        reading(.ip, title: address?.location(in: lang, quality: nil)?.name ?? "IPv4",
                                value: address?.ip ?? lang.text(overviewIP.failed ? "Exit IP unavailable" : "Checking network"))
                    }
                    if let server {
                        Divider()
                        reading(.vps, title: server.name,
                                value: vps.testing != nil ? lang.text("Testing…") : sample?.measuredPingLoss.map {
                                    lang.text("Ping loss") + " " + lang.percent($0)
                                } ?? lang.text(sample == nil ? "No tests yet" : "Ping unavailable"))
                        .help(sample.map { lang.text("Last test") + " " + lang.timestamp($0.id) } ?? server.name)
                    }
                }.fixedSize(horizontal: false, vertical: true)
            }
        }
        .task(id: store.isShowing(.overview) && lookup ? revision : nil) {
            guard store.isShowing(.overview), lookup else { return }
            while !Task.isCancelled {
                await overviewIP.refresh(revision: revision)
                do { try await Task.sleep(for: .seconds(overviewIP.failed ? 60 : 300)) } catch { return }
            }
        }
        .task(id: store.isShowing(.overview)) {
            guard store.isShowing(.overview) else { return }
            while !Task.isCancelled {
                let reading = await Task.detached(priority: .utility) { VPNStatus.read(includingVPN: false) }.value
                guard !Task.isCancelled else { return }
                if reading != proxyStatus { proxyStatus = reading }
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
        }
    }

    private func reading(_ tab: NetworkTab, title: String, value: String) -> some View {
        Button {
            store.openNetwork(tab)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                Text(verbatim: title).font(.callout).foregroundStyle(.secondary)
                Text(verbatim: value).monospacedDigit().minimumScaleFactor(0.82)
            }
            .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityHint(lang.text(tab.rawValue))
    }
}

struct OverviewDisclosure: View {
    static let headerHeight: CGFloat = 28
    static let previewHeight: CGFloat = 80
    @Environment(\.appLanguage) private var lang
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var expanded: Bool
    let title: String

    var body: some View {
        let label = lang.text(expanded ? "Collapse %@" : "Expand %@", title)
        HeaderIconButton {
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.28)) { expanded.toggle() }
        } label: {
            Image(systemName: "chevron.down").font(.system(size: 11, weight: .semibold))
                .rotationEffect(.degrees(expanded ? 180 : 0))
        }.help(label).accessibilityLabel(label)
    }
}
