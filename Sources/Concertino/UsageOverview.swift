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

    func display(in lang: AppLanguage, stackDirections: Bool = false) -> (value: String?, unit: String?, fallback: String) {
        switch self {
        case .routes(let measured, let total):
            ("\(measured)/\(total)", lang.text(total == 1 ? "route measured" : "routes measured"), "")
        case .byDirection(let down, let up, let total):
            (nil, nil, ["\(lang.text("Download")) \(down)/\(total)", "\(lang.text("Upload")) \(up)/\(total)"]
                .joined(separator: stackDirections ? "\n" : " · "))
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
    var ipMeasurements: IPMeasurements?
    @ObservedObject var vps: VPSStore
    @ViewState private var pairsExpanded = false
    @ViewState private var projectsExpanded = false

    private var twoColumns: Bool { availableWidth >= DesignTokens.twoColumnBreakpoint }

    var body: some View {
        DetailScrollView {
            VStack(alignment: .leading, spacing: 14) {
                headerBar
                let agents = twoColumns ? AnyLayout(HStackLayout(alignment: .top, spacing: 14))
                                        : AnyLayout(VStackLayout(spacing: 14))
                agents {
                    ForEach(Agent.allCases, id: \.self) { agentHeroCard($0) }
                }
                .fixedSize(horizontal: false, vertical: true)
                if let saved = store.startupUsage {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(lang.text("Reading local records…"))
                        Spacer(minLength: 0)
                        Text(lang.text("Last recorded %@", lang.timestamp(saved.period.upperBound)))
                    }
                    .font(.callout).foregroundStyle(.secondary)
                } else if twoColumns {
                    let hasHandoffs = !store.agentLoops.isEmpty
                    HStack(alignment: .top, spacing: 14) {
                        VStack(spacing: 14) {
                            LiveLoopsCard()
                            if !hasHandoffs { networkMetricPair }
                        }
                        .frame(maxWidth: .infinity, alignment: .top)

                        VStack(spacing: 14) {
                            projectsTileGrid
                            if hasHandoffs { networkMetricPair }
                        }
                        .frame(maxWidth: .infinity, alignment: .top)
                    }
                    CombinedActivityCard(availableWidth: availableWidth)
                    pairedSessionsBento
                } else {
                    LiveLoopsCard()
                    projectsTileGrid
                    CombinedActivityCard(availableWidth: availableWidth)
                    pairedSessionsBento
                    networkMetricPair
                }
            }
            .frame(maxWidth: DesignTokens.contentMaxWidth, alignment: .leading)
            .padding(.horizontal, DetailLayout.pageInset)
            .padding(.top, DetailLayout.pageTopInset)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity)
        }
        .task(id: store.library.refreshed) {
            for agent in Agent.allCases { store.loadActivity(for: agent) }
        }
    }

    private var headerBar: some View {
        HStack(alignment: .center, spacing: 10) {
            DetailPageTitle(title: lang.text("Overview"), symbol: Self.symbol)
            Spacer(minLength: 8)
            if store.ready && availableWidth >= 520 {
                HStack(spacing: 16) {
                    let connected = store.connectedProjectCount
                    if connected > 0 {
                        SummaryLabel(
                            text: lang.connectedProjectCount(connected),
                            dot: AppPalette.emerald
                        )
                    }
                    if !store.resolvedPairs.isEmpty {
                        SummaryLabel(
                            text: lang.linkedPairCount(store.resolvedPairs.count),
                            symbol: "link", tint: AppPalette.cobalt
                        )
                    }
                }
            }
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
        let previewLimit = 4
        let shown = projectsExpanded ? sortedProjects : Array(sortedProjects.prefix(previewLimit))
        return SectionCard(accentTint: AppPalette.emerald) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    CardIcon(kind: .projects, color: AppPalette.emerald)
                    Text(lang.text("Projects")).font(.headline).lineLimit(1)
                    Spacer()
                    Text(lang.number(store.library.projects.count))
                        .font(.caption.weight(.medium)).foregroundStyle(.secondary).monospacedDigit()
                }
                if shown.isEmpty {
                    Text(lang.text("No projects yet")).font(.subheadline).foregroundStyle(.secondary)
                } else {
                    LazyVGrid(
                        columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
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
                        }
                    }
                    if sortedProjects.count > previewLimit {
                        ExpandListButton(expanded: $projectsExpanded, hiddenCount: sortedProjects.count - previewLimit)
                    }
                }
            }
        }
    }

    // MARK: - Network KPI Tiles (IPv4 + VPS)

    private var networkMetricPair: some View {
        let checkingIP = ipMeasurements?.checking == true
        let currentIP = ipMeasurements?.addresses?.first
        let quality = currentIP.flatMap { ipMeasurements?.quality[$0.ip] }
        let location = currentIP?.location(in: lang, quality: quality)?.name
        let medianMS = ipMeasurements?.latencySummary?.median
        let ipTint: Color = medianMS.map { $0 < 300 ? AppPalette.emerald : ($0 < 1000 ? AppPalette.amber : AppPalette.coral) } ?? AppPalette.cobalt
        let ipFailure = ipMeasurements?.addressCheckFailed == true ? ipMeasurements?.addressStatus(in: lang) : nil
        let ipDetail = [location, quality?.networkType?.rawValue].compactMap { $0 }.joined(separator: " · ").nilIfEmpty
        let ipPlaceholder = checkingIP ? lang.text("Checking network") : ipFailure ?? lang.text("Open IP to check")
        let ipSubtitle: String? = if medianMS != nil {
            ipFailure ?? ipDetail ?? currentIP?.ip
        } else if currentIP != nil {
            ipFailure ?? ipDetail
        } else {
            nil
        }
        let latestVPS = vps.overviewServer
        let sample = latestVPS.flatMap { vps.history[$0.id]?.first }
        let result = vps.testing == nil ? VPSTestSummary(sample)?.display(in: lang, stackDirections: true) : nil

        return HStack(spacing: 12) {
            networkKPITile(
                route: .ip, title: "IPv4", icon: .ip, tint: ipTint, busy: checkingIP,
                value: medianMS.map(String.init), unit: medianMS != nil ? "ms" : nil,
                fallback: currentIP?.ip ?? ipPlaceholder,
                monospacedFallback: currentIP != nil,
                subtitle: ipSubtitle ?? "—"
            )
            networkKPITile(
                route: .vps, title: "VPS", icon: .vps, tint: AppPalette.ocean, busy: vps.testing != nil,
                value: result?.value, unit: result?.unit,
                fallback: result?.fallback ?? (vps.testing != nil ? lang.text("Testing…") : latestVPS?.name ?? lang.text("No VPS configured")),
                monospacedFallback: false,
                subtitle: (result != nil || vps.testing != nil ? latestVPS?.name : latestVPS?.host) ?? "—",
                lastTest: vps.testing == nil ? sample?.id : nil
            )
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func networkKPITile(
        route: Route, title: String, icon: CardIcon.Kind, tint: Color, busy: Bool,
        value: String?, unit: String?, fallback: String, monospacedFallback: Bool, subtitle: String,
        lastTest: Date? = nil
    ) -> some View {
        Button { store.select(route, recordHistory: true) } label: {
            SectionCard(padding: 13, accentTint: tint) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 5) {
                        CardIcon(kind: icon, color: tint)
                        Text(verbatim: title).font(.callout.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                        if let lastTest {
                            Text(lang.text("Last test")).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                                .minimumScaleFactor(0.9)
                                .help(lang.timestamp(lastTest))
                        }
                        Spacer(minLength: 0)
                        if busy { ProgressView().controlSize(.mini) }
                        else { Image(systemName: "chevron.forward").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary) }
                    }
                    Group {
                        if let value {
                            HStack(alignment: .firstTextBaseline, spacing: 3) {
                                Text(verbatim: value)
                                    .font(.system(size: 24, weight: .semibold, design: .rounded)).monospacedDigit()
                                    .foregroundStyle(route == .ip ? tint : .primary)
                                    .lineLimit(1).minimumScaleFactor(0.75)
                                if let unit {
                                    Text(verbatim: unit).font(.caption2).foregroundStyle(.secondary)
                                        .lineLimit(1).minimumScaleFactor(0.9)
                                }
                            }
                        } else {
                            Text(verbatim: fallback)
                                .font(monospacedFallback ? .system(.callout, design: .monospaced).weight(.semibold) : .callout.weight(.semibold))
                                .foregroundStyle(monospacedFallback ? .primary : .secondary)
                                .lineLimit(monospacedFallback ? 1 : 2).minimumScaleFactor(0.9)
                        }
                    }
                    .frame(height: 30, alignment: .leading)
                    Text(verbatim: subtitle)
                        .font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        .help(subtitle)
                }
                .frame(maxHeight: .infinity, alignment: .top)
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
