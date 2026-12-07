import SwiftUI
import ConcertinoCore

struct UsageOverview: View {
    static let symbol = "square.grid.2x2"
    @Environment(\.appLanguage) private var lang
    @EnvironmentObject private var store: AppStore
    var availableWidth: CGFloat = 0
    var ipMeasurements: IPMeasurements?
    @ObservedObject var vps: VPSStore
    @ViewState private var checkingIP = false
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
        .task(id: store.libraryVisible) {
            guard store.libraryVisible, let ipMeasurements, ipMeasurements.updated == nil, !checkingIP else { return }
            checkingIP = true
            await ipMeasurements.measure(language: lang)
            checkingIP = false
        }
    }

    private var headerBar: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            DetailPageTitle(title: lang.text("Overview"), symbol: Self.symbol)
            Spacer(minLength: 8)
            if store.ready && availableWidth >= 520 {
                HStack(spacing: 8) {
                    if store.connectedProjectCount > 0 {
                        SummaryPill(
                            text: lang.text("%@ connected", lang.number(store.connectedProjectCount)),
                            dot: AppPalette.emerald, tint: AppPalette.emerald
                        )
                    }
                    if !store.resolvedPairs.isEmpty {
                        SummaryPill(
                            text: lang.text("%@ linked pairs", lang.number(store.resolvedPairs.count)),
                            symbol: "link", tint: AppPalette.cobalt
                        )
                    }
                }
            }
        }
    }

    // MARK: - Row 1: Hero Agent Bento Cards

    private func agentHeroCard(_ agent: Agent) -> some View {
        let now = Date()
        let ref = store.library.refreshed
        let profile = store.library.profiles[agent]
        let quotas = store.readings(for: agent, at: now)
        let windows = agent.usageWindowMinutes(for: quotas)
        let cached = agent == .antigravity ? !store.geminiReportIsLive : store.codexQuotaRefreshFailed
        let tint = store.profileColor(for: agent)
        let todayTokens = profile?.tokens(since: Calendar.current.startOfDay(for: ref), through: ref, includingStart: true)
        let weekTokens = profile?.tokens(since: ref.addingTimeInterval(-7 * 86_400), through: ref)

        return SectionCard(accentTint: tint) {
            VStack(alignment: .leading, spacing: 14) {
                Button { store.select(.profile(agent), recordHistory: true) } label: {
                    HStack(spacing: 9) {
                        BentoIconBadge(tint: tint, size: 28) { AgentIcon(agent: agent, size: 16) }
                        Text(verbatim: agent.name).font(.headline).lineLimit(1)
                        if (agent == .antigravity && store.refreshingGeminiQuota) || (agent == .codex && store.refreshingCodexQuota) {
                            ProgressView().controlSize(.mini)
                        }
                        Spacer(minLength: 8)
                        if let profile {
                            Text(lang.text("%@ sessions", lang.number(profile.sessions)))
                                .font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                        }
                        Image(systemName: "chevron.forward").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }.buttonStyle(.plain)

                HStack(alignment: .center, spacing: 14) {
                    HStack(spacing: 16) {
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
                            Text(verbatim: todayTokens.map { $0.formatted(.number.notation(.compactName).locale(lang.locale)) } ?? "—")
                                .font(.system(size: 24, weight: .semibold, design: .rounded)).monospacedDigit()
                                .lineLimit(1).minimumScaleFactor(0.75)
                            Text(lang.text("Today")).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                        if let activity = store.activity[agent] {
                            SevenDayBarChart(activity: activity, tint: tint)
                        }
                        if let weekTokens {
                            HStack(spacing: 4) {
                                Text(lang.text("Last 7 Days")).foregroundStyle(.tertiary)
                                Text(verbatim: weekTokens.formatted(.number.notation(.compactName).locale(lang.locale)))
                                    .fontWeight(.medium).foregroundStyle(.secondary).monospacedDigit()
                            }
                            .font(.caption2).lineLimit(1)
                        }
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
                    BentoIconBadge(tint: AppPalette.cobalt) {
                        Image(systemName: "link").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(AppPalette.cobalt)
                    }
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
                                    Text(lang.timestamp(pair.updated)).font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                                    Button { store.setLinked(false, between: pair.left, and: pair.right) } label: {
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
                                    pairChip(pair.left)
                                    Image(systemName: "arrow.left.arrow.right")
                                        .font(.system(size: 8, weight: .semibold)).foregroundStyle(.tertiary)
                                        .accessibilityHidden(true)
                                    pairChip(pair.right)
                                }
                            }
                            .padding(9)
                            .background(Surface.innerTile, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.045), lineWidth: 0.7)
                            }
                            .contextMenu {
                                Button(lang.text("Unlink session")) { store.setLinked(false, between: pair.left, and: pair.right) }
                            }
                        }
                    }
                    if hiddenCount > 0 || (pairsExpanded && allPairs.count > 2) {
                        ExpandPillButton(expanded: $pairsExpanded, hiddenCount: hiddenCount)
                    }
                }
            }
        }
    }

    private func pairChip(_ session: Session) -> some View {
        Button { store.openInLibrary(session.id) } label: {
            HStack(spacing: 5) {
                AgentIcon(agent: session.agent, size: 12)
                Text(session.title == "Untitled session" ? lang.text("Untitled session") : session.title)
                    .font(.caption2.weight(.medium)).foregroundStyle(.primary).lineLimit(1)
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 7).padding(.vertical, 5)
            .background(Surface.card, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.6)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(session.title)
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
        let connectedCount = store.connectedProjectCount

        return SectionCard(accentTint: connectedCount > 0 ? AppPalette.emerald : nil) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    BentoIconBadge(tint: connectedCount > 0 ? AppPalette.emerald : .secondary) {
                        Image(systemName: "folder.fill")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(connectedCount > 0 ? AppPalette.emerald : Color.secondary)
                    }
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
        let currentIP = ipMeasurements?.addresses?.first
        let quality = currentIP.flatMap { ipMeasurements?.quality[$0.ip] }
        let location = currentIP?.location(in: lang, quality: quality)?.name
        let latencies = (ipMeasurements?.sites.values.compactMap { $0.reading?.successfulMilliseconds } ?? []).sorted()
        let medianMS = latencies.isEmpty ? nil : latencies[latencies.count / 2]
        let ipTint: Color = medianMS.map { $0 < 300 ? AppPalette.emerald : ($0 < 1000 ? AppPalette.amber : AppPalette.coral) } ?? AppPalette.cobalt
        let latestVPS = vps.servers.first
        let vpsRTT = latestVPS.flatMap { vps.samples[$0.id] }.flatMap { VPSSample.median($0.tcpMilliseconds) }

        return HStack(spacing: 12) {
            networkKPITile(
                route: .ip, title: "IPv4", symbol: "globe", tint: ipTint, busy: checkingIP,
                value: medianMS.map(String.init), unit: medianMS != nil ? "ms" : nil,
                fallback: currentIP?.ip ?? lang.text(checkingIP ? "Checking network" : "Open IP to check"),
                monospacedFallback: currentIP != nil,
                subtitle: [location, quality?.networkType?.rawValue].compactMap { $0 }.joined(separator: " · ").nilIfEmpty ?? currentIP?.ip ?? "—"
            )
            networkKPITile(
                route: .vps, title: "VPS", symbol: "server.rack", tint: AppPalette.ocean, busy: false,
                value: vpsRTT.map { String(Int($0.rounded())) }, unit: vpsRTT != nil ? "ms" : nil,
                fallback: latestVPS?.name ?? lang.text("No VPS configured"),
                monospacedFallback: false,
                subtitle: vpsRTT != nil ? (latestVPS?.name ?? "—") : (latestVPS?.host ?? "—")
            )
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func networkKPITile(
        route: Route, title: String, symbol: String, tint: Color, busy: Bool,
        value: String?, unit: String?, fallback: String, monospacedFallback: Bool, subtitle: String
    ) -> some View {
        Button { store.select(route, recordHistory: true) } label: {
            SectionCard(padding: 13, accentTint: tint) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 7) {
                        BentoIconBadge(tint: tint, size: 24) {
                            Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(tint)
                        }
                        Text(verbatim: title).font(.callout.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                        Spacer(minLength: 4)
                        if busy { ProgressView().controlSize(.mini) }
                        else { Image(systemName: "chevron.forward").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary) }
                    }
                    if let value {
                        HStack(alignment: .firstTextBaseline, spacing: 3) {
                            Text(verbatim: value)
                                .font(.system(size: 24, weight: .semibold, design: .rounded)).monospacedDigit()
                                .foregroundStyle(route == .ip ? tint : .primary)
                            if let unit { Text(verbatim: unit).font(.caption2).foregroundStyle(.secondary) }
                        }
                    } else {
                        Text(verbatim: fallback)
                            .font(monospacedFallback ? .system(.callout, design: .monospaced).weight(.semibold) : .callout.weight(.medium))
                            .foregroundStyle(monospacedFallback ? .primary : .secondary)
                            .lineLimit(1).truncationMode(.middle)
                    }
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
