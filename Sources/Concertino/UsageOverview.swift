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
                            pairedSessionsBento
                        }
                        .frame(maxWidth: .infinity, alignment: .top)

                        VStack(spacing: 14) {
                            projectsTileGrid
                            networkMetricPair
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
    }

    private var headerBar: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            DetailPageTitle(title: lang.text("Overview"), icon: Image(systemName: Self.symbol))
            Spacer(minLength: 8)
            if store.ready {
                HStack(spacing: 8) {
                    if connectedProjectCount > 0 {
                        summaryPill(
                            text: lang.text("%@ connected", lang.number(connectedProjectCount)),
                            dot: .green
                        )
                    }
                    if !resolvedPairs.isEmpty {
                        summaryPill(
                            text: lang.text("%@ linked pairs", lang.number(resolvedPairs.count)),
                            symbol: "link"
                        )
                    }
                }
            }
        }
    }

    private func summaryPill(text: String, dot: Color? = nil, symbol: String? = nil) -> some View {
        HStack(spacing: 5) {
            if let dot {
                Circle().fill(dot).frame(width: 6, height: 6)
            } else if let symbol {
                Image(systemName: symbol).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
            }
            Text(verbatim: text).font(.caption.weight(.medium)).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(.horizontal, 9).padding(.vertical, 4)
        .background(Surface.selection.opacity(0.75), in: Capsule())
    }

    // MARK: - Row 1: Visual Agent Telemetry Cards (Circular Rings + Hero KPI + 7-Day Bar Chart)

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

        return SectionCard {
            VStack(alignment: .leading, spacing: 14) {
                Button { store.select(.profile(agent)) } label: {
                    HStack(spacing: 8) {
                        AgentIcon(agent: agent, size: 19)
                        Text(verbatim: agent.name).font(.headline).lineLimit(1)
                        if (agent == .antigravity && store.refreshingGeminiQuota) || (agent == .codex && store.refreshingCodexQuota) {
                            ProgressView().controlSize(.mini)
                        }
                        Spacer(minLength: 8)
                        if let profile {
                            Text(lang.text("%@ sessions", lang.number(profile.sessions)))
                                .font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                        }
                        Image(systemName: "chevron.forward").font(.caption2).foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }.buttonStyle(.plain)

                HStack(alignment: .center, spacing: 14) {
                    // Left: Circular Quota Ring Gauges
                    HStack(spacing: 12) {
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

                    Rectangle()
                        .fill(Surface.rule)
                        .frame(width: 1, height: 76)
                        .opacity(0.65)

                    // Right: Hero Today Token KPI + 7-Day Mini Bar Chart
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Text(verbatim: todayTokens.map { $0.formatted(.number.notation(.compactName).locale(lang.locale)) } ?? "—")
                                .font(.system(size: 22, weight: .semibold)).monospacedDigit().lineLimit(1)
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
                    .frame(width: 118, alignment: .leading)
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .task(id: agent) {
            if agent == .antigravity { store.refreshGeminiQuotaIfStale(maxAge: 90) }
        }
    }

    // MARK: - Row 2 Left: Linked Sessions as Visual Pair Tiles (No Divided List)

    private var pairedSessionsBento: some View {
        let pairs = Array(resolvedPairs.prefix(4))
        return SectionCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 7) {
                    Image(systemName: "link")
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                    Text(lang.text("Linked sessions")).font(.headline)
                    Spacer()
                    if !resolvedPairs.isEmpty {
                        Text(lang.number(resolvedPairs.count))
                            .font(.caption.weight(.medium)).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                if pairs.isEmpty {
                    Text(lang.text("Link a conversation to share its title and link with the other agent."))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 8)], spacing: 8) {
                        ForEach(pairs, id: \.id) { pair in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 5) {
                                    if let project = pair.project {
                                        Text(verbatim: project)
                                            .font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 4)
                                    Text(lang.timestamp(pair.updated))
                                        .font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                                    Button { store.setLinked(false, between: pair.left, and: pair.right) } label: {
                                        Image(systemName: "xmark")
                                            .font(.system(size: 9, weight: .semibold))
                                            .foregroundStyle(.secondary)
                                            .frame(width: 18, height: 18)
                                            .background(Surface.paper.opacity(0.75), in: Circle())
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
                            .background(Surface.selection.opacity(0.45), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .contextMenu {
                                Button(lang.text("Unlink session")) { store.setLinked(false, between: pair.left, and: pair.right) }
                            }
                        }
                    }
                }
            }
        }
    }

    private func pairChip(_ session: Session) -> some View {
        Button { store.openInLibrary(session.id) } label: {
            HStack(spacing: 4) {
                AgentIcon(agent: session.agent, size: 12)
                Text(session.title == "Untitled session" ? lang.text("Untitled session") : session.title)
                    .font(.caption2.weight(.medium)).foregroundStyle(.primary).lineLimit(1)
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 6).padding(.vertical, 4)
            .background(Surface.paper.opacity(0.75), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(session.title)
    }

    // MARK: - Row 2 Right Top: Projects Tile Grid (2xN Visual Grid, Not a List)

    private var projectsTileGrid: some View {
        let activeFilter = SessionFilter()
        let sortedProjects = store.library.projects.sorted { lhs, rhs in
            let lc = store.projectLinks[lhs.path] == .connected
            let rc = store.projectLinks[rhs.path] == .connected
            if lc != rc { return lc }
            return (lhs.sessions.first?.updated ?? .distantPast) > (rhs.sessions.first?.updated ?? .distantPast)
        }
        let shown = Array(sortedProjects.prefix(4))
        return SectionCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 7) {
                    Image(systemName: "folder")
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                    Text(lang.text("Projects")).font(.headline)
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
                            Button { store.select(.project(project.path)) } label: {
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack(spacing: 5) {
                                        Circle()
                                            .fill(connected ? Color.green : Color.secondary.opacity(0.32))
                                            .frame(width: 6, height: 6)
                                        Spacer()
                                        HStack(spacing: 4) {
                                            ForEach(Agent.allCases.filter { project.agents.contains($0) }, id: \.self) { agent in
                                                AgentIcon(agent: agent, size: 12)
                                            }
                                        }
                                    }
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(verbatim: project.name)
                                            .font(.callout.weight(.medium)).foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text(lang.text("%@ active", lang.number(activeCount)))
                                            .font(.caption2).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                                    }
                                }
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .fill(connected ? Color.green.opacity(0.06) : Surface.selection.opacity(0.45))
                                )
                                .overlay {
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .strokeBorder(connected ? Color.green.opacity(0.22) : Color.primary.opacity(0.05), lineWidth: 1)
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
        let latestVPS = vps.servers.first
        let latestSample = latestVPS.flatMap { vps.samples[$0.id] }
        let vpsRTT = latestSample.flatMap { VPSSample.median($0.tcpMilliseconds) }

        return HStack(spacing: 12) {
            // IPv4 KPI Tile
            Button { store.select(.ip) } label: {
                SectionCard(padding: 12) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 5) {
                            Image(systemName: "globe").font(.caption).foregroundStyle(.secondary)
                            Text(verbatim: "IPv4").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            Spacer()
                            Image(systemName: "chevron.forward").font(.system(size: 9)).foregroundStyle(.tertiary)
                        }
                        if let medianMS {
                            HStack(alignment: .firstTextBaseline, spacing: 3) {
                                Text(verbatim: String(medianMS))
                                    .font(.system(size: 22, weight: .semibold)).monospacedDigit()
                                    .foregroundStyle(medianMS < 300 ? Color.green : (medianMS < 1000 ? Color.orange : Color.red))
                                Text(verbatim: "ms").font(.caption2).foregroundStyle(.secondary)
                            }
                        } else if let currentIP {
                            Text(verbatim: currentIP.ip)
                                .font(.system(.callout, design: .monospaced).weight(.semibold))
                                .lineLimit(1).truncationMode(.middle)
                        } else {
                            Text(lang.text("Open IP to check"))
                                .font(.callout.weight(.medium)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Text(verbatim: location ?? currentIP?.ip ?? "—")
                            .font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    .frame(maxHeight: .infinity, alignment: .top)
                }
                .frame(maxHeight: .infinity, alignment: .top)
                .contentShape(Rectangle())
            }.buttonStyle(.plain)

            // VPS KPI Tile
            Button { store.select(.vps) } label: {
                SectionCard(padding: 12) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 5) {
                            Image(systemName: "server.rack").font(.caption).foregroundStyle(.secondary)
                            Text(verbatim: "VPS").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            Spacer()
                            Image(systemName: "chevron.forward").font(.system(size: 9)).foregroundStyle(.tertiary)
                        }
                        if let vpsRTT {
                            HStack(alignment: .firstTextBaseline, spacing: 3) {
                                Text(verbatim: String(Int(vpsRTT.rounded())))
                                    .font(.system(size: 22, weight: .semibold)).monospacedDigit()
                                    .foregroundStyle(.primary)
                                Text(verbatim: "ms").font(.caption2).foregroundStyle(.secondary)
                            }
                        } else if !vps.servers.isEmpty {
                            Text(lang.number(vps.servers.count))
                                .font(.system(size: 22, weight: .semibold)).monospacedDigit()
                        } else {
                            Text(lang.text("No VPS configured"))
                                .font(.callout.weight(.medium)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Text(verbatim: latestVPS?.name ?? "—")
                            .font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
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

        VStack(spacing: 5) {
            ZStack {
                Circle()
                    .stroke(Color.primary.opacity(0.08), lineWidth: 5.5)
                if quota != nil {
                    Circle()
                        .trim(from: 0, to: fraction)
                        .stroke(ringColor, style: StrokeStyle(lineWidth: 5.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(reduceMotion ? nil : .smooth(duration: 0.35), value: fraction)
                }
                Text(verbatim: quota.map { lang.percent($0.remainingPercent) } ?? "–")
                    .font(.system(size: 12, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(quota == nil ? Color.secondary : .primary)
                    .lineLimit(1).minimumScaleFactor(0.75)
            }
            .frame(width: 50, height: 50)

            VStack(spacing: 1) {
                Text(verbatim: label)
                    .font(.caption2.weight(.medium)).foregroundStyle(.primary).lineLimit(1)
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
                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                    .fill(count == 0 ? Color.primary.opacity(0.08) : tint.opacity(isToday ? 1.0 : 0.62))
                    .frame(width: 10, height: max(4, 28 * ratio))
            }
        }
        .frame(height: 28, alignment: .bottom)
        .accessibilityHidden(true)
    }
}
