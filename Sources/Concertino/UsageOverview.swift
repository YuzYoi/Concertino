import SwiftUI
import ConcertinoCore

/// A host's ICMP reply rate is independent of its ability to transfer data.
enum VPSTestSummary: Equatable {
    case routes(measured: Int, total: Int)
    case byDirection(download: Int, upload: Int, total: Int)
    case partial(measured: Int)
    case noRoutes, noSpeeds
    case pingLoss(Double)

    init?(_ sample: VPSSample?) {
        guard let sample else { return nil }
        // A transfer in only one direction is useful, but doesn't mean
        // both directions succeeded. Older logs may only record one test.
        func transfers(_ readings: [(down: [Double]?, up: [Double]?)], total: Int, incomplete: Bool) -> Self {
            let measured = readings.filter { $0.down?.isEmpty == false || $0.up?.isEmpty == false }
            guard !measured.isEmpty else { return .noSpeeds }
            if incomplete { return .partial(measured: measured.count) }
            if measured.contains(where: { $0.down?.isEmpty == true || $0.up?.isEmpty == true }) {
                return .byDirection(download: measured.filter { $0.down?.isEmpty == false }.count,
                                    upload: measured.filter { $0.up?.isEmpty == false }.count, total: total)
            }
            return .routes(measured: measured.count, total: total)
        }
        switch sample.routePlan {
        case .unavailable: self = .noRoutes
        case .proxy(let paths, let incomplete):
            let readings = paths.filter { $0.unavailable != true }.map { ($0.downloads, $0.uploads) }
            self = transfers(readings, total: paths.count, incomplete: incomplete)
        case .ssh:
            if sample.downloadMbps != nil || sample.uploadMbps != nil || sample.transferIssue != nil {
                self = transfers([(sample.downloadMbps, sample.uploadMbps)], total: 1, incomplete: false)
            } else if let loss = sample.measuredPingLoss { self = .pingLoss(loss) }
            else { self = .noSpeeds }
        }
    }

    func display(in lang: AppLanguage) -> (value: String?, unit: String?, fallback: String) {
        switch self {
        case .routes(let measured, let total):
            ("\(measured)/\(total)", lang.text(total == 1 ? "route measured" : "routes measured"), "")
        case .byDirection(let down, let up, let total):
            (nil, nil, ["\(lang.text("Download")) \(down)/\(total)", "\(lang.text("Upload")) \(up)/\(total)"]
                .joined(separator: " · "))
        case .partial(let measured): (String(measured), lang.text("measured · partial"), "")
        case .noRoutes: (nil, nil, lang.text("Routes unavailable"))
        case .noSpeeds: (nil, nil, lang.text("No speed data"))
        case .pingLoss(let loss): (lang.percent(loss), lang.text("Ping loss"), "")
        }
    }
}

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
            VStack(alignment: .leading, spacing: 14) {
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
                            if shows(.handoffs) { LiveLoopsCard(expanded: $handoffsExpanded, paired: sideBySide) }
                            if shows(.projects) { projectsTileGrid }
                        }
                    }
                    if !network.isEmpty { networkMetricPair }
                    if shows(.activity) {
                        let request = ActivityRequest(refreshed: store.library.refreshed, agents: layout.agents)
                        CombinedActivityCard(availableWidth: availableWidth)
                            .task(id: request) {
                                for agent in request.agents { store.loadActivity(for: agent) }
                            }
                    }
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
        .frame(height: 34)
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
                        Text(verbatim: agent.name).font(.headline).lineLimit(1)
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
                            QuotaRingTile(
                                label: lang.quotaWindow(minutes),
                                quota: quotas.first(where: { $0.minutes == minutes }),
                                tint: tint, now: now, cached: cached
                            )
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Text(verbatim: today.overviewCount(in: lang))
                                .font(.system(size: 24, weight: .semibold, design: .rounded)).monospacedDigit()
                                .lineLimit(1).minimumScaleFactor(0.75)
                            Text(lang.text("Today")).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .accessibilityElement(children: .ignore).accessibilityLabel(lang.text("Today"))
                        .accessibilityValue(today.description(in: lang)).help(today.description(in: lang))
                        SevenDayBarChart(intervals: entry?.intervals ?? [], tint: tint)
                        HStack(alignment: .lastTextBaseline, spacing: 4) {
                            Text(lang.text("Last 7 Days")).foregroundStyle(.secondary)
                            Text(verbatim: week.overviewCount(in: lang))
                                .fontWeight(.medium).foregroundStyle(.secondary).monospacedDigit()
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
        .task(id: agent) {
            if agent == .antigravity { store.refreshGeminiQuotaIfStale(maxAge: 90) }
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
                    Text(lang.text("Linked sessions")).font(.headline).lineLimit(1)
                    Spacer()
                    if !allPairs.isEmpty {
                        Text(lang.number(allPairs.count))
                            .font(.caption.weight(.medium)).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                if pairs.isEmpty {
                    Text(lang.text("Link a conversation to share its title and link with the other agent."))
                        .font(.subheadline).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    VStack(spacing: 8) {
                        ForEach(pairs) { pair in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    if let project = pair.project {
                                        Text(verbatim: project).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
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
                        .font(.callout.weight(.medium)).foregroundStyle(.primary).lineLimit(1)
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
                    Text(lang.text("Projects")).font(.headline).lineLimit(1)
                    Spacer()
                    Text(lang.number(store.library.projects.count))
                        .font(.caption.weight(.medium)).foregroundStyle(.secondary).monospacedDigit()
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

    private var networkMetricPair: some View {
        let currentIP = overviewIP.address
        let location = currentIP?.location(in: lang, quality: nil)?.name ?? currentIP?.organization
        let latestVPS = vps.overviewServer
        let sample = latestVPS.flatMap { vps.history[$0.id]?.first }
        let loss = vps.testing == nil ? sample?.measuredPingLoss : nil
        let placeholder = latestVPS == nil ? "No VPS configured" : (sample == nil ? "No tests yet" : "Ping unavailable")
        let tiles = network.count == 3 && availableWidth < 650
            ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
        return tiles {
            if network.contains(.ip) {
                networkKPITile(
                    route: .ip, title: "IPv4", icon: .ip, tint: AppPalette.cobalt, busy: overviewIP.checking,
                    value: currentIP?.ip, unit: nil,
                    fallback: lang.text(overviewIP.failed ? "Exit IP unavailable" : "Checking network"),
                    subtitle: location ?? currentIP?.asn ?? ""
                )
            }
            if network.contains(.vpn) {
                networkKPITile(
                    route: .vpn, title: "VPN", icon: .vpn, tint: AppPalette.iris, busy: false, value: nil, unit: nil,
                    fallback: vpnStatus?.vpnLabel(in: lang) ?? "—",
                    subtitle: lang.text("System proxy") + " · " + (vpnStatus?.proxyLabel(in: lang) ?? "—")
                )
            }
            if network.contains(.vps) {
                networkKPITile(
                    route: .vps, title: "VPS", icon: .vps, tint: AppPalette.ocean, busy: vps.testing != nil,
                    value: loss.map(lang.percent), unit: loss == nil ? nil : lang.text("Ping loss"),
                    fallback: lang.text(vps.testing != nil ? "Testing…" : placeholder),
                    subtitle: latestVPS?.name ?? "",
                    lastTest: vps.testing == nil ? sample?.id : nil
                )
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .task(id: store.libraryVisible && network.contains(.ip) ? revision : nil) {
            guard store.libraryVisible, network.contains(.ip) else { return }
            while !Task.isCancelled {
                await overviewIP.refresh(revision: revision)
                do { try await Task.sleep(for: .seconds(overviewIP.failed ? 60 : 300)) } catch { return }
            }
        }
        .task(id: store.libraryVisible && network.contains(.vpn)) {
            guard store.libraryVisible && network.contains(.vpn) else { return }
            while !Task.isCancelled {
                let reading = await Task.detached(priority: .utility) { VPNStatus.read() }.value
                guard !Task.isCancelled else { return }
                if reading != vpnStatus { vpnStatus = reading }
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
        }
    }

    private func networkKPITile(
        route: Route, title: String, icon: CardIcon.Kind, tint: Color, busy: Bool,
        value: String?, unit: String?, fallback: String, subtitle: String,
        lastTest: Date? = nil
    ) -> some View {
        Button { store.select(route, recordHistory: true) } label: {
            SectionCard(padding: 13, accentTint: tint) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 5) {
                        CardIcon(kind: icon, color: tint)
                        Text(verbatim: title).font(.callout.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                        Spacer(minLength: 0)
                        if busy { ProgressView().controlSize(.mini) }
                        else { Image(systemName: "chevron.forward").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary) }
                    }
                    Group {
                        if let value {
                            HStack(alignment: .firstTextBaseline, spacing: 3) {
                                Text(verbatim: value)
                                    .font(.system(size: route == .ip ? 20 : 22, weight: .semibold, design: .rounded))
                                    .monospacedDigit().foregroundStyle(.primary)
                                    .lineLimit(1).minimumScaleFactor(0.75)
                                if let unit {
                                    Text(verbatim: unit).font(.caption2).foregroundStyle(.secondary)
                                        .lineLimit(1).minimumScaleFactor(0.9)
                                }
                            }
                        } else {
                            Text(verbatim: fallback).font(.callout.weight(.semibold))
                                .foregroundStyle(.secondary).lineLimit(2).minimumScaleFactor(0.9)
                        }
                    }
                    .frame(height: 30, alignment: .leading)
                    Text(verbatim: subtitle)
                        .font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                .frame(maxHeight: .infinity, alignment: .top)
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
        .help(lastTest.map { subtitle + " · " + lang.text("Last test") + " " + lang.timestamp($0) } ?? subtitle)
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
