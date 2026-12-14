import SwiftUI
import ConcertinoCore

struct UsageOverview: View {
    static let symbol = "square.grid.2x2"
    @Environment(\.self) private var environment
    @Environment(\.appLanguage) private var lang
    @EnvironmentObject private var store: AppStore
    var availableWidth: CGFloat = 0
    let overviewIP: OverviewIPv4
    let revision: Int
    @ObservedObject var vps: VPSStore
    @ViewState private var pairsExpanded = false
    @ViewState private var projectsExpanded = false
    @ViewState private var handoffsExpanded = false

    @ViewState private var vpnStatus: VPNStatus?
    private var layout: WorkspaceLayout { store.layout(hasServers: !vps.servers.isEmpty) }
    private var network: [NetworkDestination] { layout.networks(on: .overview) }
    private func shows(_ item: WorkspaceItem) -> Bool { layout.shows(item, on: .overview) }
    private var twoColumns: Bool { availableWidth >= DesignTokens.twoColumnBreakpoint }

    var body: some View {
        DetailScrollView {
            VStack(alignment: .leading, spacing: DetailLayout.pageSpacing) {
                headerBar
                let agents = twoColumns ? AnyLayout(HStackLayout(alignment: .top, spacing: 14))
                                        : AnyLayout(VStackLayout(spacing: 14))
                let heroes = layout.agents(on: .overview)
                if !heroes.isEmpty {
                    agents {
                        ForEach(heroes, id: \.self) { agentHeroCard($0) }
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
                    if shows(.appActivity) { AppActivityView(monitor: store.appActivity, compact: true) }
                    if layout.agents.isEmpty && !layout.hasServers && store.workspace.recordedApps.isEmpty
                        && !store.workspace.enabledAgents.isEmpty
                        && store.workspace.isAutomaticLayout {
                        setup(title: "Local sessions appear here when detected.", tab: .sources)
                    } else if !layout.items.contains(where: shows) {
                        setup(title: "Choose what appears on your Overview.", tab: .layout)
                    }
                    if shows(.handoffs) || shows(.projects) {
                        // Keep the previews aligned. An open list gets the whole row so
                        // its height never leaves an empty column alongside it.
                        let sideBySide = twoColumns && shows(.handoffs) && shows(.projects)
                            && !handoffsExpanded && !projectsExpanded
                        let cards = sideBySide ? AnyLayout(HStackLayout(alignment: .top, spacing: 14))
                                               : AnyLayout(VStackLayout(spacing: 14))
                        cards {
                            if shows(.handoffs) {
                                LiveLoopsCard(expanded: $handoffsExpanded, paired: sideBySide, wide: twoColumns)
                            }
                            if shows(.projects) { projectsTileGrid }
                        }
                    }
                    if !network.isEmpty { networkSummary }
                    if shows(.activity) {
                        let request = ActivityRequest(refreshed: store.library.refreshed, agents: layout.agents)
                        CombinedActivityCard(availableWidth: availableWidth)
                            .task(id: store.isShowing(.overview) ? request : nil) {
                                guard store.isShowing(.overview) else { return }
                                for agent in request.agents { store.loadActivity(for: agent) }
                            }
                    }
                    if shows(.insights) { InsightsPreview() }
                    if shows(.linked) { pairedSessionsBento }
                }
            }
            .frame(maxWidth: DesignTokens.contentMaxWidth, alignment: .leading)
            .padding(.horizontal, DetailLayout.pageInset)
            .padding(.top, DetailLayout.pageTopInset)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity)
        }
        .onChange(of: shows(.handoffs)) { _, visible in if !visible { handoffsExpanded = false } }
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
        HStack(alignment: .center, spacing: 10) {
            DetailPageTitle(title: lang.text("Overview"), symbol: Self.symbol)
            Spacer(minLength: 8)
            if store.ready && availableWidth >= 520 {
                HStack(spacing: 16) {
                    let connected = store.connectedProjectCount
                    if connected > 0 && shows(.handoffs) {
                        SummaryLabel(
                            text: lang.connectedProjectCount(connected),
                            dot: AppPalette.emerald
                        )
                    }
                    if shows(.linked) && !store.resolvedPairs.isEmpty {
                        SummaryLabel(
                            text: lang.linkedPairCount(store.resolvedPairs.count),
                            symbol: "link", tint: AppPalette.cobalt
                        )
                    }
                }
            }
            HeaderIconButton { store.openSettings(.layout) } label: { Image(systemName: "slider.horizontal.3") }
                .accessibilityLabel(lang.text("Customize")).help(lang.text("Customize"))
        }
        .frame(height: DetailLayout.pageTitleHeight)
    }

    // MARK: - Row 1: Hero Agent Bento Cards

    private func agentHeroCard(_ agent: Agent) -> some View {
        let now = Date()
        let quotas = store.readings(for: agent, at: now)
        let windows = agent.usageWindowMinutes(for: quotas)
        let cached = store.usesCachedQuota(for: agent)
        let tint = store.profileColor(for: agent).chartTint(in: environment)
        let entry = (store.startupUsage ?? store.combinedUsage).entries.first { $0.id == agent }
        let today = entry?.today ?? WindowUsage(combining: [])
        let week = entry?.week ?? WindowUsage(combining: [])

        return SectionCard(accentTint: tint) {
            VStack(alignment: .leading, spacing: 14) {
                Button { store.select(.profile(agent), recordHistory: true) } label: {
                    HStack(spacing: 8) {
                        AgentIcon(agent: agent, size: 16).frame(width: 18, height: 18)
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

                HStack(alignment: .lastTextBaseline, spacing: 14) {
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

                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Text(verbatim: today.overviewCount(in: lang))
                                .font(AppTypography.total(24)).monospacedDigit()
                                .lineLimit(1).minimumScaleFactor(0.75)
                            Text(lang.text("Today")).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .accessibilityElement(children: .ignore).accessibilityLabel(lang.text("Today"))
                        .accessibilityValue(today.description(in: lang)).help(today.description(in: lang))
                        SevenDayBarChart(intervals: entry?.intervals ?? [], tint: tint)
                        HStack(alignment: .lastTextBaseline, spacing: 4) {
                            Text(lang.text("Last 7 Days")).foregroundStyle(.secondary)
                            Text(verbatim: week.overviewCount(in: lang))
                                .foregroundStyle(.secondary).monospacedDigit()
                        }
                        .font(.subheadline).lineLimit(1).minimumScaleFactor(0.75)
                        .accessibilityElement(children: .ignore).accessibilityLabel(lang.text("Last 7 Days"))
                        .accessibilityValue(week.description(in: lang)).help(week.description(in: lang))
                    }
                    .frame(width: min(max(122, availableWidth * 0.13), 156), alignment: .leading)
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .task(id: store.isShowing(.overview) ? agent : nil) {
            if store.isShowing(.overview), agent == .antigravity { store.refreshGeminiQuotaIfStale(maxAge: 90) }
        }
    }

    // MARK: - Linked Sessions

    private var pairedSessionsBento: some View {
        let allPairs = store.resolvedPairs
        let pairs = pairsExpanded ? allPairs : Array(allPairs.prefix(2))
        let hiddenCount = max(0, allPairs.count - pairs.count)

        return SectionCard(accentTint: AppPalette.cobalt) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    CardIcon(kind: .links, color: AppPalette.cobalt)
                    Text(lang.text("Linked sessions")).font(AppTypography.sectionTitle).lineLimit(1)
                    Spacer()
                    if !allPairs.isEmpty {
                        Text(lang.number(allPairs.count))
                            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                if pairs.isEmpty {
                    Text(lang.text("Share the title and link with the other agent."))
                        .font(.subheadline).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    VStack(spacing: 8) {
                        ForEach(pairs) { pair in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    if let project = pair.project {
                                        Text(verbatim: project).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    Spacer(minLength: 4)
                                    if let updated = pair.updated {
                                        Text(lang.timestamp(updated)).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    UnlinkSessionButton { store.unlink(pair.id) }
                                }
                                HStack(spacing: 5) {
                                    pairChip(pair.codex, id: pair.codexID, agent: .codex)
                                    Hairline(axis: .vertical).frame(height: 16)
                                    pairChip(pair.antigravity, id: pair.antigravityID, agent: .antigravity)
                                }
                            }
                            .padding(.horizontal, 9).padding(.vertical, 6)
                            .background(Surface.innerTile, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .contextMenu {
                                Button(lang.text("Unlink session")) { store.unlink(pair.id) }
                            }
                        }
                    }
                    if hiddenCount > 0 || (pairsExpanded && allPairs.count > 2) {
                        ExpandListButton(expanded: $pairsExpanded, hiddenCount: hiddenCount)
                    }
                }
            }
        }
    }

    @ViewBuilder private func pairChip(_ member: Session?, id: String, agent: Agent) -> some View {
        if let session = member {
            Button { store.openInLibrary(session.id) } label: {
                HStack(spacing: 5) {
                    AgentIcon(agent: session.agent, size: 14)
                    Text(session.title == "Untitled session" ? lang.text("Untitled session") : session.title)
                        .font(.callout).foregroundStyle(.primary).lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.forward").font(.subheadline).foregroundStyle(.secondary).accessibilityHidden(true)
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8).padding(.vertical, 6)
            }
            .buttonStyle(DetailRowStyle())
            .help(session.title)
        } else {
            UnavailableLinkedSession(id: id, agent: agent)
        }
    }

    // MARK: - Projects Tile Grid

    private var projectsTileGrid: some View {
        let sortedProjects = store.library.projects.sorted { lhs, rhs in
            let lc = store.isProjectConnected(lhs.path)
            let rc = store.isProjectConnected(rhs.path)
            if lc != rc { return lc }
            return (lhs.sessions.first?.updated ?? .distantPast) > (rhs.sessions.first?.updated ?? .distantPast)
        }
        let previewLimit = 2
        let shown = projectsExpanded ? sortedProjects : Array(sortedProjects.prefix(previewLimit))
        let columns = min(max(1, shown.count), projectsExpanded && twoColumns ? 4 : 2)
        let rows = (shown.count + columns - 1) / columns
        return SectionCard(accentTint: AppPalette.emerald) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    CardIcon(kind: .projects, color: AppPalette.emerald)
                    Text(lang.text("Projects")).font(AppTypography.sectionTitle).lineLimit(1)
                    Spacer()
                    Text(lang.number(store.library.projects.count))
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    if sortedProjects.count > previewLimit {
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
                                title: store.projectLabel(for: project.path),
                                connected: store.isProjectConnected(project.path),
                                sessionSummary: store.sessionList(for: .project(project.path), overview: true).summary(in: lang)
                            ) {
                                store.select(.project(project.path), recordHistory: true)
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
        .onChange(of: sortedProjects.count) { _, count in
            if count <= previewLimit { projectsExpanded = false }
        }
    }

    // MARK: - Network summaries

    private struct ActivityRequest: Equatable {
        let refreshed: Date
        let agents: [Agent]
    }

    private var networkSummary: some View {
        let destinations = network
        let usable = min(availableWidth, DesignTokens.contentMaxWidth) - 2 * DetailLayout.pageInset
        let stacked = (usable + 14) / CGFloat(destinations.count) < 282
        let columns = Array(repeating: GridItem(.flexible(minimum: 0), spacing: 14), count: destinations.count)
        return LazyVGrid(columns: columns, spacing: 14) {
            ForEach(destinations, id: \.self) { destination in
                networkReading(for: destination, stacked: stacked)
            }
        }
        .task(id: store.isShowing(.overview) && network.contains(.ip) ? revision : nil) {
            guard store.isShowing(.overview), network.contains(.ip) else { return }
            while !Task.isCancelled {
                await overviewIP.refresh(revision: revision)
                do { try await Task.sleep(for: .seconds(overviewIP.failed ? 60 : 300)) } catch { return }
            }
        }
        .task(id: store.isShowing(.overview) && network.contains(.vpn)) {
            guard store.isShowing(.overview) && network.contains(.vpn) else { return }
            while !Task.isCancelled {
                let reading = await Task.detached(priority: .utility) { VPNStatus.read() }.value
                guard !Task.isCancelled else { return }
                if reading != vpnStatus { vpnStatus = reading }
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
        }
    }

    private func networkReading(for destination: NetworkDestination, stacked: Bool) -> some View {
        var reading: NetworkReading
        switch destination {
        case .ip:
            let address = overviewIP.address
            let location = address?.location(in: lang, quality: nil)?.name ?? address?.organization ?? address?.asn
            reading = NetworkReading(destination: .ip, subtitle: location, value: address?.ip,
                                     placeholder: lang.text(overviewIP.failed ? "Exit IP unavailable" : "Checking network"),
                                     busy: overviewIP.checking)
        case .vpn:
            reading = NetworkReading(destination: .vpn,
                                     subtitle: vpnStatus.map { lang.text("System proxy") + " · " + $0.proxyLabel(in: lang) },
                                     value: vpnStatus?.vpnLabel(in: lang), placeholder: lang.text("Checking network"))
        case .vps:
            let server = vps.overviewServer
            let sample = server.flatMap { vps.history[$0.id]?.first }
            let busy = vps.testing != nil
            let placeholder = server == nil ? "No VPS configured" : (sample == nil ? "No tests yet" : "Ping unavailable")
            reading = NetworkReading(destination: .vps, subtitle: server?.name,
                                     value: busy ? nil : sample?.measuredPingLoss.map(lang.percent),
                                     placeholder: lang.text(busy ? "Testing…" : placeholder),
                                     busy: busy, lastTest: busy ? nil : sample?.id)
        }
        reading.stacked = stacked
        return Button { store.select(destination.route, recordHistory: true) } label: {
            reading
        }.buttonStyle(.plain)
    }
}

/// Both the label and the reading belong to a single navigation target.
struct NetworkReading: View {
    @Environment(\.appLanguage) private var lang
    let destination: NetworkDestination
    let subtitle: String?
    let value: String?
    let placeholder: String
    var busy = false
    var lastTest: Date?
    var stacked = false

    private var title: String { destination == .ip ? "IPv4" : destination.rawValue }
    private var label: String? { destination == .vps && value != nil ? lang.text("Ping loss") : nil }
    private var detail: String {
        let test = lastTest.map { lang.text("Last test") + " " + lang.timestamp($0) }
        return [subtitle, label, value ?? placeholder, test].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        SectionCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 7) {
                    switch destination {
                    case .ip: CardIcon(kind: .ip, color: AppPalette.cobalt)
                    case .vpn: CardIcon(kind: .vpn, color: AppPalette.iris)
                    case .vps: CardIcon(kind: .vps, color: AppPalette.ocean)
                    }
                    Text(verbatim: title).font(AppTypography.sectionTitle)
                    if busy { ProgressView().controlSize(.mini) }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.forward").font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary).accessibilityHidden(true)
                }
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    if let value {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(verbatim: value)
                                .font(destination == .vpn ? .body : .system(size: 17, weight: .regular))
                                .monospacedDigit()
                            if let label { Text(verbatim: label).font(.callout).foregroundStyle(.secondary) }
                        }
                        .layoutPriority(1).minimumScaleFactor(0.82)
                    } else {
                        Text(verbatim: placeholder).font(.callout).foregroundStyle(.secondary).layoutPriority(1)
                    }
                    Spacer(minLength: 0)
                    if !stacked, let subtitle, !subtitle.isEmpty {
                        Text(verbatim: subtitle).font(.callout).foregroundStyle(.secondary).truncationMode(.tail)
                    }
                }
                .frame(height: 22, alignment: .leading)
                if stacked {
                    Text(verbatim: subtitle ?? "").font(.callout).foregroundStyle(.secondary)
                        .frame(height: 14, alignment: .leading).truncationMode(.tail)
                }
            }
            .lineLimit(1)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(detail)
        .help(detail)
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
