import SwiftUI
import ConcertinoCore

/// A host's ICMP reply rate is independent of its ability to transfer data.
enum VPSTestSummary: Equatable {
    case routes(measured: Int, total: Int)
    case partial(measured: Int)
    case noRoutes, noSpeeds
    case pingLoss(Double)

    init?(_ sample: VPSSample?) {
        guard let sample else { return nil }
        func measured(_ down: [Double]?, _ up: [Double]?) -> Bool {
            down?.isEmpty == false || up?.isEmpty == false
        }
        switch sample.routePlan {
        case .unavailable: self = .noRoutes
        case .proxy(let paths, let incomplete):
            let count = paths.filter { $0.unavailable != true && measured($0.downloads, $0.uploads) }.count
            if count == 0 { self = .noSpeeds }
            else if incomplete { self = .partial(measured: count) }
            else { self = .routes(measured: count, total: paths.count) }
        case .ssh:
            if measured(sample.downloadMbps, sample.uploadMbps) { self = .routes(measured: 1, total: 1) }
            else if sample.downloadMbps != nil || sample.uploadMbps != nil || sample.transferIssue != nil { self = .noSpeeds }
            else if let loss = sample.measuredPingLoss { self = .pingLoss(loss) }
            else { self = .noSpeeds }
        }
    }

    func display(in lang: AppLanguage) -> (value: String?, unit: String?, fallback: String) {
        switch self {
        case .routes(let measured, let total):
            ("\(measured)/\(total)", lang.text(total == 1 ? "route measured" : "routes measured"), "")
        case .partial(let measured): (String(measured), lang.text("measured · partial"), "")
        case .noRoutes: (nil, nil, lang.text("Routes unavailable"))
        case .noSpeeds: (nil, nil, lang.text("No speed data"))
        case .pingLoss(let loss): (lang.percent(loss), lang.text("Ping loss"), "")
        }
    }
}

struct UsageOverview: View {
    static let symbol = "square.grid.2x2"
    @Environment(\.appLanguage) private var lang
    @EnvironmentObject private var store: AppStore
    var availableWidth: CGFloat = 0
    var ipMeasurements: IPMeasurements?
    @ObservedObject var vps: VPSStore
    @ViewState private var pairsExpanded = false

    private var twoColumns: Bool { availableWidth >= DesignTokens.twoColumnBreakpoint }

    var body: some View {
        DetailScrollView {
            VStack(alignment: .leading, spacing: 14) {
                headerBar
                if twoColumns {
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(Agent.allCases, id: \.self) { agentHeroCard($0) }
                    }
                    .fixedSize(horizontal: false, vertical: true)

                    CombinedActivityCard(availableWidth: availableWidth)

                    HStack(alignment: .top, spacing: 14) {
                        VStack(spacing: 14) {
                            LiveLoopsCard()
                            networkMetricPair
                        }
                        .frame(maxWidth: .infinity, alignment: .top)

                        VStack(spacing: 14) {
                            projectsTileGrid
                            pairedSessionsBento
                        }
                        .frame(maxWidth: .infinity, alignment: .top)
                    }
                } else {
                    VStack(spacing: 14) {
                        ForEach(Agent.allCases, id: \.self) { agentHeroCard($0) }
                        CombinedActivityCard(availableWidth: availableWidth)
                        LiveLoopsCard()
                        pairedSessionsBento
                        projectsTileGrid
                        networkMetricPair
                    }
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
                    if store.connectedProjectCount > 0 {
                        SummaryLabel(
                            text: lang.text("%@ connected", lang.number(store.connectedProjectCount)),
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
        let ref = store.library.refreshed
        let profile = store.library.profiles[agent]
        let quotas = store.readings(for: agent, at: now)
        let windows = agent.usageWindowMinutes(for: quotas)
        let cached = store.usesCachedQuota(for: agent)
        let tint = store.profileColor(for: agent)
        let today = WindowUsage(profile, since: Calendar.current.startOfDay(for: ref), through: ref, includingStart: true)
        let week = WindowUsage(profile, since: ref.addingTimeInterval(-7 * 86_400), through: ref)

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
                        if let profile {
                            Text(lang.sessionCount(profile.sessions))
                                .font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                        }
                        Image(systemName: "chevron.forward").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }.buttonStyle(.plain)

                HStack(alignment: .center, spacing: 14) {
                    HStack(spacing: twoColumns ? 8 : 16) {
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
                            Text(verbatim: today.compact(in: lang))
                                .font(.system(size: 24, weight: .semibold, design: .rounded)).monospacedDigit()
                                .lineLimit(1).minimumScaleFactor(0.75)
                            Text(lang.text("Today")).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .accessibilityElement(children: .ignore).accessibilityLabel(lang.text("Today"))
                        .accessibilityValue(today.description(in: lang)).help(today.description(in: lang))
                        if let activity = store.activity[agent] {
                            SevenDayBarChart(activity: activity, tint: tint)
                        }
                        HStack(spacing: 4) {
                            Text(lang.text("Last 7 Days")).foregroundStyle(.tertiary)
                            Text(verbatim: week.compact(in: lang))
                                .fontWeight(.medium).foregroundStyle(.secondary).monospacedDigit()
                        }
                        .font(.caption2).lineLimit(1).minimumScaleFactor(0.75)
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
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    VStack(spacing: 8) {
                        ForEach(pairs) { pair in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 6) {
                                    if let project = pair.project {
                                        Text(verbatim: project).font(.caption2.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    Spacer(minLength: 4)
                                    if let updated = pair.updated {
                                        Text(lang.timestamp(updated)).font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                                    }
                                    Button { store.unlink(pair.id) } label: {
                                        Image(systemName: "xmark")
                                            .font(.system(size: 8.5, weight: .bold)).foregroundStyle(.secondary)
                                            .frame(width: 18, height: 18)
                                            .background(Surface.card, in: Circle())
                                            .overlay { Circle().strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5) }
                                            .contentShape(Circle())
                                    }
                                    .buttonStyle(.plain)
                                    .help(lang.text("Unlink session")).accessibilityLabel(lang.text("Unlink session"))
                                }
                                HStack(spacing: 5) {
                                    pairChip(pair.codex, id: pair.codexID, agent: .codex)
                                    Image(systemName: "arrow.left.arrow.right")
                                        .font(.system(size: 8, weight: .semibold)).foregroundStyle(.tertiary)
                                        .accessibilityHidden(true)
                                    pairChip(pair.antigravity, id: pair.antigravityID, agent: .antigravity)
                                }
                            }
                            .padding(9)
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
                    AgentIcon(agent: session.agent, size: 12)
                    Text(session.title == "Untitled session" ? lang.text("Untitled session") : session.title)
                        .font(.caption2.weight(.medium)).foregroundStyle(.primary).lineLimit(1)
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 9).padding(.vertical, 5)
                .background(Surface.card, in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help(session.title)
        } else {
            UnavailableLinkedSession(id: id, agent: agent)
        }
    }

    // MARK: - Projects Tile Grid

    private var projectsTileGrid: some View {
        let sortedProjects = store.library.projects.sorted { lhs, rhs in
            let lc = store.projectLinks[lhs.path] == .connected
            let rc = store.projectLinks[rhs.path] == .connected
            if lc != rc { return lc }
            return (lhs.sessions.first?.updated ?? .distantPast) > (rhs.sessions.first?.updated ?? .distantPast)
        }
        let shown = Array(sortedProjects.prefix(4))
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
                    Text(lang.text("No matching results")).font(.caption).foregroundStyle(.secondary)
                } else {
                    LazyVGrid(
                        columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
                        spacing: 8
                    ) {
                        ForEach(shown) { project in
                            ProjectBentoTile(
                                project: project,
                                connected: store.projectLinks[project.path] == .connected,
                                activeCount: store.activeSessionCount(in: project)
                            ) {
                                store.select(.project(project.path), recordHistory: true)
                            }
                        }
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
        let ipSubtitle = ipMeasurements?.addressCheckFailed == true ? ipMeasurements?.addressStatus(in: lang) : nil
        let latestVPS = vps.overviewServer
        let sample = latestVPS.flatMap { vps.samples[$0.id] }
        let result = vps.testing == nil ? VPSTestSummary(sample)?.display(in: lang) : nil

        return HStack(spacing: 12) {
            networkKPITile(
                route: .ip, title: "IPv4", icon: .ip, tint: ipTint, busy: checkingIP,
                value: medianMS.map(String.init), unit: medianMS != nil ? "ms" : nil,
                fallback: currentIP?.ip ?? lang.text(checkingIP ? "Checking network" : "Open IP to check"),
                monospacedFallback: currentIP != nil,
                subtitle: ipSubtitle ?? [location, quality?.networkType?.rawValue].compactMap { $0 }.joined(separator: " · ").nilIfEmpty ?? currentIP?.ip ?? "—"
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
                            Text(lang.text("Last test")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                .minimumScaleFactor(0.9)
                                .help(lang.timestamp(lastTest))
                        }
                        Spacer(minLength: 0)
                        if busy { ProgressView().controlSize(.mini) }
                        else { Image(systemName: "chevron.forward").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary) }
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
