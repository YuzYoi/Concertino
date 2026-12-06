import SwiftUI
import ConcertinoCore

struct UsageOverview: View {
    static let symbol = "square.grid.2x2"
    @Environment(\.appLanguage) private var lang
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var store: AppStore
    var availableWidth: CGFloat = 0
    var ipMeasurements: IPMeasurements?
    @ObservedObject var vps: VPSStore
    @ViewState private var checkingIP = false
    @ViewState private var pairsExpanded = false

    private var twoColumns: Bool { availableWidth >= DesignTokens.twoColumnBreakpoint }

    private var connectedProjectCount: Int {
        store.library.projects.filter { store.projectLinks[$0.path] == .connected }.count
    }

    private var resolvedPairs: [(id: String, left: Session, right: Session, updated: Date, project: String?)] {
        let byID = Dictionary(uniqueKeysWithValues: store.library.sessions.map { ($0.id, $0) })
        return store.pairs.compactMap { pair in
            guard let a = byID[pair.first], let b = byID[pair.second], a.canLink, b.canLink else { return nil }
            let ordered = a.agent == .codex ? (a, b) : (b, a)
            let commonRoot = Set(a.roots).intersection(b.roots).first ?? a.roots.first ?? b.roots.first
            let project = commonRoot.map { URL(fileURLWithPath: $0).lastPathComponent }
            return (pair.first + "|" + pair.second, ordered.0, ordered.1, max(a.updated, b.updated), project)
        }
        .sorted { $0.updated > $1.updated }
    }

    var body: some View {
        DetailScrollView {
            VStack(alignment: .leading, spacing: 14) {
                headerBar
                if twoColumns {
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(Agent.allCases, id: \.self) { agent in
                            agentHeroCard(agent)
                        }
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
                        ForEach(Agent.allCases, id: \.self) { agent in
                            agentHeroCard(agent)
                        }
                        LiveLoopsCard()
                        pairedSessionsBento
                        projectsTileGrid
                        networkMetricPair
                    }
                }
            }
            .frame(maxWidth: DesignTokens.contentMaxWidth, alignment: .leading)
            .padding(.horizontal, DetailLayout.pageInset).padding(.top, DetailLayout.pageTopInset).padding(.bottom, 28)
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
                    if connectedProjectCount > 0 {
                        summaryPill(
                            text: lang.text("%@ connected", lang.number(connectedProjectCount)),
                            dot: .green,
                            tint: .green
                        )
                    }
                    if !resolvedPairs.isEmpty {
                        summaryPill(
                            text: lang.text("%@ linked pairs", lang.number(resolvedPairs.count)),
                            symbol: "link",
                            tint: .blue
                        )
                    }
                }
            }
        }
    }

    private func summaryPill(text: String, dot: Color? = nil, symbol: String? = nil, tint: Color) -> some View {
        HStack(spacing: 5) {
            if let dot {
                Circle().fill(dot).frame(width: 6, height: 6)
            } else if let symbol {
                Image(systemName: symbol).font(.system(size: 10, weight: .semibold)).foregroundStyle(tint)
            }
            Text(verbatim: text).font(.caption.weight(.medium)).foregroundStyle(.primary.opacity(0.78)).lineLimit(1)
        }
        .padding(.horizontal, 10).padding(.vertical, 4)
        .background(Surface.card, in: Capsule())
        .overlay { Capsule().strokeBorder(tint.opacity(0.22), lineWidth: 0.75) }
    }

    // MARK: - Row 1: Hero Agent Bento Cards (Ambient Tint + Circular Rings + Hero KPI + 7-Day Bar Chart)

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
                        BentoIconBadge(tint: tint, size: 28) {
                            AgentIcon(agent: agent, size: 16)
                        }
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
                    // Left: Circular Quota Ring Gauges
                    HStack(spacing: 16) {
                        ForEach(windows, id: \.self) { minutes in
                            let quota = quotas.first(where: { $0.minutes == minutes })
                            QuotaRingTile(
                                label: lang.quotaWindow(minutes),
                                quota: quota,
                                tint: tint,
                                now: now,
                                cached: cached
                            )
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    // Right: Hero Today Token KPI + 7-Day Mini Bar Chart
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Text(verbatim: todayTokens.map { $0.formatted(.number.notation(.compactName).locale(lang.locale)) } ?? "—")
                                .font(.system(size: 24, weight: .semibold, design: .rounded)).monospacedDigit().lineLimit(1)
                                .minimumScaleFactor(0.75)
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
                    .frame(width: min(max(122, availableWidth * 0.13), 160), alignment: .leading)
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .task(id: agent) {
            if agent == .antigravity { store.refreshGeminiQuotaIfStale(maxAge: 90) }
        }
    }

    // MARK: - Row 2 Left: Linked Sessions as Visual Pair Tiles

    private var pairedSessionsBento: some View {
        let allPairs = resolvedPairs
        let pairs = pairsExpanded ? allPairs : Array(allPairs.prefix(2))
        let hiddenCount = max(0, allPairs.count - pairs.count)
        return SectionCard(accentTint: .blue) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    BentoIconBadge(tint: .blue) {
                        Image(systemName: "link")
                            .font(.system(size: 12, weight: .semibold)).foregroundStyle(.blue)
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
                        ForEach(pairs, id: \.id) { pair in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 6) {
                                    if let project = pair.project {
                                        Text(verbatim: project)
                                            .font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 4)
                                    Text(lang.timestamp(pair.updated))
                                        .font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                                    Button { store.setLinked(false, between: pair.left, and: pair.right) } label: {
                                        Image(systemName: "xmark")
                                            .font(.system(size: 8.5, weight: .bold))
                                            .foregroundStyle(.secondary)
                                            .frame(width: 18, height: 18)
                                            .background(Surface.card, in: Circle())
                                            .overlay { Circle().strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5) }
                                            .contentShape(Circle())
                                    }
                                    .buttonStyle(.plain)
                                    .help(lang.text("Unlink session"))
                                    .accessibilityLabel(lang.text("Unlink session"))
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
                        Button {
                            withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
                                pairsExpanded.toggle()
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(pairsExpanded ? lang.text("Show less") : lang.text("Show %@ more", lang.number(hiddenCount)))
                                    .font(.caption.weight(.medium))
                                Image(systemName: pairsExpanded ? "chevron.up" : "chevron.down")
                                    .font(.system(size: 9, weight: .semibold))
                            }
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 9).padding(.vertical, 4)
                            .background(Surface.innerTile, in: Capsule())
                        }
                        .buttonStyle(.plain)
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

    // MARK: - Row 2 Right Top: Projects Tile Grid

    private var projectsTileGrid: some View {
        let activeFilter = SessionFilter()
        let sortedProjects = store.library.projects.sorted { lhs, rhs in
            let lc = store.projectLinks[lhs.path] == .connected
            let rc = store.projectLinks[rhs.path] == .connected
            if lc != rc { return lc }
            return (lhs.sessions.first?.updated ?? .distantPast) > (rhs.sessions.first?.updated ?? .distantPast)
        }
        let shown = Array(sortedProjects.prefix(4))
        return SectionCard(accentTint: connectedProjectCount > 0 ? .green : nil) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    BentoIconBadge(tint: connectedProjectCount > 0 ? .green : .secondary) {
                        Image(systemName: "folder.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(connectedProjectCount > 0 ? Color.green : Color.secondary)
                    }
                    Text(lang.text("Projects")).font(.headline).lineLimit(1)
                    Spacer()
                    Text(lang.number(store.library.projects.count))
                        .font(.caption.weight(.medium)).foregroundStyle(.secondary).monospacedDigit()
                }
                if shown.isEmpty {
                    Text(lang.text("No matching results"))
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    LazyVGrid(
                        columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
                        spacing: 8
                    ) {
                        ForEach(shown) { project in
                            let connected = store.projectLinks[project.path] == .connected
                            let activeCount = project.sessions.filter(activeFilter.matches).count
                            Button { store.select(.project(project.path), recordHistory: true) } label: {
                                VStack(alignment: .leading, spacing: 9) {
                                    HStack(spacing: 5) {
                                        Circle()
                                            .fill(connected ? Color.green : Color.secondary.opacity(0.32))
                                            .frame(width: 7, height: 7)
                                        Spacer()
                                        HStack(spacing: 4) {
                                            ForEach(Agent.allCases.filter { project.agents.contains($0) }, id: \.self) { agent in
                                                AgentIcon(agent: agent, size: 12)
                                            }
                                        }
                                    }
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(verbatim: project.name)
                                            .font(.callout.weight(.semibold)).foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text(lang.text("%@ active", lang.number(activeCount)))
                                            .font(.caption2).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                                    }
                                }
                                .padding(11)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(connected ? Color.green.opacity(0.08) : Surface.innerTile)
                                )
                                .overlay {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(connected ? Color.green.opacity(0.26) : Color.primary.opacity(0.05), lineWidth: 0.85)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(displayPath(project.path))
                        }
                    }
                }
            }
        }
    }

    // MARK: - Row 2 Right Bottom: Side-by-Side Network KPI Tiles (IPv4 + VPS)

    private var networkMetricPair: some View {
        let currentIP = ipMeasurements?.addresses?.first
        let quality = currentIP.flatMap { ipMeasurements?.quality[$0.ip] }
        let location = currentIP?.location(in: lang, quality: quality)?.name
        let latencies = (ipMeasurements?.sites.values.compactMap { $0.reading?.successfulMilliseconds } ?? []).sorted()
        let medianMS = latencies.isEmpty ? nil : latencies[latencies.count / 2]
        let ipTint: Color = {
            guard let medianMS else { return .blue }
            return medianMS < 300 ? .green : (medianMS < 1000 ? .orange : .red)
        }()
        let latestVPS = vps.servers.first
        let latestSample = latestVPS.flatMap { vps.samples[$0.id] }
        let vpsRTT = latestSample.flatMap { VPSSample.median($0.tcpMilliseconds) }

        return HStack(spacing: 12) {
            // IPv4 KPI Tile
            Button { store.select(.ip, recordHistory: true) } label: {
                SectionCard(padding: 13, accentTint: ipTint) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 7) {
                            BentoIconBadge(tint: ipTint, size: 24) {
                                Image(systemName: "globe").font(.system(size: 11, weight: .semibold)).foregroundStyle(ipTint)
                            }
                            Text(verbatim: "IPv4").font(.callout.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                            Spacer(minLength: 4)
                            if checkingIP {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "chevron.forward").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
                            }
                        }
                        if let medianMS {
                            HStack(alignment: .firstTextBaseline, spacing: 3) {
                                Text(verbatim: String(medianMS))
                                    .font(.system(size: 24, weight: .semibold, design: .rounded)).monospacedDigit()
                                    .foregroundStyle(ipTint)
                                Text(verbatim: "ms").font(.caption2).foregroundStyle(.secondary)
                            }
                        } else if let currentIP {
                            Text(verbatim: currentIP.ip)
                                .font(.system(.callout, design: .monospaced).weight(.semibold))
                                .foregroundStyle(.primary).lineLimit(1).truncationMode(.middle)
                        } else {
                            Text(lang.text(checkingIP ? "Checking network" : "Open IP to check"))
                                .font(.callout.weight(.medium)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Text(verbatim: [location, quality?.networkType?.rawValue].compactMap { $0 }.joined(separator: " · ").nilIfEmpty ?? currentIP?.ip ?? "—")
                            .font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    .frame(maxHeight: .infinity, alignment: .top)
                }
                .frame(maxHeight: .infinity, alignment: .top)
                .contentShape(Rectangle())
            }.buttonStyle(.plain)

            // VPS KPI Tile
            Button { store.select(.vps, recordHistory: true) } label: {
                SectionCard(padding: 13, accentTint: .teal) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 7) {
                            BentoIconBadge(tint: .teal, size: 24) {
                                Image(systemName: "server.rack").font(.system(size: 11, weight: .semibold)).foregroundStyle(.teal)
                            }
                            Text(verbatim: "VPS").font(.callout.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.forward").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
                        }
                        if let vpsRTT {
                            HStack(alignment: .firstTextBaseline, spacing: 3) {
                                Text(verbatim: String(Int(vpsRTT.rounded())))
                                    .font(.system(size: 24, weight: .semibold, design: .rounded)).monospacedDigit()
                                    .foregroundStyle(.primary)
                                Text(verbatim: "ms").font(.caption2).foregroundStyle(.secondary)
                            }
                        } else if let latestVPS {
                            Text(verbatim: latestVPS.name)
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(.primary).lineLimit(1).truncationMode(.tail)
                        } else {
                            Text(lang.text("No VPS configured"))
                                .font(.callout.weight(.medium)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Text(verbatim: vpsRTT != nil ? (latestVPS?.name ?? "—") : (latestVPS?.host ?? "—"))
                            .font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    .frame(maxHeight: .infinity, alignment: .top)
                }
                .frame(maxHeight: .infinity, alignment: .top)
                .contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

// MARK: - Circular Quota Ring Gauge

private struct QuotaRingTile: View {
    @Environment(\.appLanguage) private var lang
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let label: String
    let quota: Quota?
    let tint: Color
    let now: Date
    let cached: Bool

    var body: some View {
        let expired = quota?.hasEnded(at: now) ?? false
        let fraction = quota.map { max(0, min(1, $0.remainingPercent / 100.0)) } ?? 0
        let ringColor: Color = (quota == nil || expired || cached) ? .secondary : tint
        let tooltip: String = {
            guard let quota else { return lang.text("Unavailable") }
            var parts = [quota.remainingLabel(in: lang, at: now, cached: cached), quota.observationLabel(in: lang)]
            if let reset = quota.resets {
                parts.append(lang.text(expired ? "Window ended %@" : "Resets %@", lang.timestamp(reset)))
            }
            return parts.joined(separator: "\n")
        }()

        VStack(spacing: 6) {
            ZStack {
                Circle()
                    .stroke(Color.primary.opacity(0.08), lineWidth: 6)
                if quota != nil {
                    Circle()
                        .trim(from: 0, to: fraction)
                        .stroke(
                            AngularGradient(
                                colors: [ringColor.opacity(0.75), ringColor],
                                center: .center,
                                startAngle: .degrees(0),
                                endAngle: .degrees(360 * max(0.05, fraction))
                            ),
                            style: StrokeStyle(lineWidth: 6, lineCap: .round)
                        )
                        .rotationEffect(.degrees(-90))
                        .animation(reduceMotion ? nil : .smooth(duration: 0.35), value: fraction)
                }
                Text(verbatim: quota.map { lang.percent($0.remainingPercent) } ?? "–")
                    .font(.system(size: 13, weight: .semibold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(quota == nil ? Color.secondary : .primary)
                    .lineLimit(1).minimumScaleFactor(0.75)
            }
            .frame(width: 52, height: 52)

            VStack(spacing: 1) {
                Text(verbatim: label)
                    .font(.caption2.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                if let reset = quota?.resets {
                    Text(lang.timestamp(reset))
                        .font(.system(size: 9.5)).foregroundStyle(.secondary)
                        .lineLimit(1).allowsTightening(true).minimumScaleFactor(0.75)
                } else {
                    Text(" ")
                        .font(.system(size: 9.5)).hidden()
                }
            }
        }
        .frame(minWidth: 68, maxWidth: .infinity)
        .help(tooltip)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(quota?.remainingLabel(in: lang, at: now, cached: cached) ?? lang.text("Unavailable"))
    }
}

// MARK: - 7-Day Visual Bar Chart

private struct SevenDayBarChart: View {
    let activity: TokenActivity
    let tint: Color

    var body: some View {
        let days = Array(activity.dates.filter { $0 <= activity.today }.suffix(7))
        let values = days.map { activity.tokens[$0, default: 0] }
        let peak = max(1, values.max() ?? 1)
        HStack(alignment: .bottom, spacing: 5) {
            ForEach(Array(values.enumerated()), id: \.offset) { index, count in
                let ratio = count == 0 ? 0.14 : max(0.22, CGFloat(count) / CGFloat(peak))
                let isToday = index == values.count - 1
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(
                        count == 0
                            ? LinearGradient(colors: [Color.primary.opacity(0.08), Color.primary.opacity(0.08)], startPoint: .top, endPoint: .bottom)
                            : LinearGradient(
                                colors: [tint.opacity(isToday ? 1.0 : 0.72), tint.opacity(isToday ? 0.72 : 0.42)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                    )
                    .frame(width: 11, height: max(4, 30 * ratio))
            }
        }
        .frame(height: 30, alignment: .bottom)
        .accessibilityHidden(true)
    }
}
