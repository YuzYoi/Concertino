import SwiftUI
import ConcertinoCore

struct UsageOverview: View {
    static let symbol = "square.grid.2x2"
    @Environment(\.appLanguage) private var lang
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
            guard let a = byID[pair.first], let b = byID[pair.second] else { return nil }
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
                            agentCard(agent)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    HStack(alignment: .top, spacing: 14) {
                        VStack(spacing: 14) {
                            LiveLoopsCard()
                            pairedSessionsCard
                        }
                        .frame(maxWidth: .infinity, alignment: .top)
                        VStack(spacing: 14) {
                            projectsCard
                            networkGlanceCard
                        }
                        .frame(width: min(max(300, availableWidth * 0.40), 410), alignment: .top)
                    }
                } else {
                    VStack(spacing: 14) {
                        ForEach(Agent.allCases, id: \.self) { agent in
                            agentCard(agent)
                        }
                        LiveLoopsCard()
                        pairedSessionsCard
                        projectsCard
                        networkGlanceCard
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

    private func agentCard(_ agent: Agent) -> some View {
        let profile = store.library.profiles[agent]
        let now = store.library.refreshed
        let todayTokens = profile?.tokens(since: Calendar.current.startOfDay(for: now), through: now, includingStart: true)
        let weekTokens = profile?.tokens(since: now.addingTimeInterval(-7 * 86_400), through: now)
        let activeSessions = store.recentSessionsByAgent[agent]?.count ?? 0
        let tint = store.profileColor(for: agent)
        return SectionCard {
            VStack(alignment: .leading, spacing: 12) {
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
                        } else if activeSessions > 0 {
                            Text(lang.text("%@ sessions", lang.number(activeSessions)))
                                .font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                        }
                        Image(systemName: "chevron.forward").font(.caption2).foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                AgentQuotaRows(agent: agent)
                Spacer(minLength: 2)
                if let todayTokens, let weekTokens {
                    Divider().opacity(0.45)
                    HStack(spacing: 12) {
                        tokenStat(label: "Today", value: todayTokens)
                        tokenStat(label: "Last 7 Days", value: weekTokens)
                        Spacer(minLength: 6)
                        if let activity = store.activity[agent] {
                            SevenDaySparkbar(activity: activity, tint: tint)
                        }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func tokenStat(label: String, value: Int) -> some View {
        HStack(spacing: 4) {
            Text(lang.text(label)).lineLimit(1)
            Text(verbatim: value.formatted(.number.notation(.compactName).locale(lang.locale)))
                .fontWeight(.medium).foregroundStyle(.primary).monospacedDigit().lineLimit(1)
        }
    }

    private var pairedSessionsCard: some View {
        let pairs = Array(resolvedPairs.prefix(5))
        return SectionCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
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
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(pairs.enumerated()), id: \.element.id) { index, pair in
                            if index > 0 { Divider().opacity(0.45) }
                            VStack(alignment: .leading, spacing: 5) {
                                HStack(spacing: 6) {
                                    pairChip(pair.left)
                                    Image(systemName: "arrow.left.arrow.right")
                                        .font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
                                        .accessibilityHidden(true)
                                    pairChip(pair.right)
                                }
                                HStack(spacing: 6) {
                                    if let project = pair.project {
                                        Text(verbatim: project)
                                            .font(.caption2).foregroundStyle(.secondary)
                                            .padding(.horizontal, 6).padding(.vertical, 1.5)
                                            .background(Surface.selection.opacity(0.65), in: Capsule())
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Text(lang.timestamp(pair.updated))
                                        .font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func pairChip(_ session: Session) -> some View {
        Button { store.openInLibrary(session.id) } label: {
            HStack(spacing: 5) {
                AgentIcon(agent: session.agent, size: 13)
                Text(session.title == "Untitled session" ? lang.text("Untitled session") : session.title)
                    .font(.caption.weight(.medium)).foregroundStyle(.primary).lineLimit(1)
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 7).padding(.vertical, 4)
            .background(Surface.selection.opacity(0.5), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(session.title)
    }

    private var projectsCard: some View {
        let activeFilter = SessionFilter()
        let sortedProjects = store.library.projects.sorted { lhs, rhs in
            let lc = store.projectLinks[lhs.path] == .connected
            let rc = store.projectLinks[rhs.path] == .connected
            if lc != rc { return lc }
            return (lhs.sessions.first?.updated ?? .distantPast) > (rhs.sessions.first?.updated ?? .distantPast)
        }
        let shown = Array(sortedProjects.prefix(6))
        return SectionCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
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
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(shown.enumerated()), id: \.element.id) { index, project in
                            if index > 0 { Divider().opacity(0.4) }
                            let connected = store.projectLinks[project.path] == .connected
                            let activeCount = project.sessions.filter(activeFilter.matches).count
                            Button { store.select(.project(project.path)) } label: {
                                HStack(spacing: 8) {
                                    Circle()
                                        .fill(connected ? Color.green : Color.secondary.opacity(0.32))
                                        .frame(width: 6, height: 6)
                                    Text(verbatim: project.name)
                                        .font(.callout.weight(connected ? .medium : .regular))
                                        .foregroundStyle(.primary).lineLimit(1)
                                    Spacer(minLength: 6)
                                    HStack(spacing: 4) {
                                        ForEach(Agent.allCases.filter { project.agents.contains($0) }, id: \.self) { agent in
                                            AgentIcon(agent: agent, size: 13)
                                        }
                                    }
                                    Text(lang.number(activeCount))
                                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                                        .frame(minWidth: 16, alignment: .trailing)
                                    Image(systemName: "chevron.forward")
                                        .font(.system(size: 9)).foregroundStyle(.tertiary)
                                        .accessibilityHidden(true)
                                }
                                .padding(.vertical, 2)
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

    private var networkGlanceCard: some View {
        let currentIP = ipMeasurements?.addresses?.first
        let quality = currentIP.flatMap { ipMeasurements?.quality[$0.ip] }
        let location = currentIP?.location(in: lang, quality: quality)?.name
        let latencies = (ipMeasurements?.sites.values.compactMap { $0.reading?.successfulMilliseconds } ?? []).sorted()
        let medianMS = latencies.isEmpty ? nil : latencies[latencies.count / 2]
        let latestVPS = vps.servers.first
        let latestSample = latestVPS.flatMap { vps.samples[$0.id] }
        let vpsRTT = latestSample.flatMap { VPSSample.median($0.tcpMilliseconds) }
        return SectionCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "globe")
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                    Text(lang.text("Network")).font(.headline)
                    Spacer()
                }
                Button { store.select(.ip) } label: {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: "IPv4").font(.caption2).foregroundStyle(.secondary)
                            Text(verbatim: currentIP?.ip ?? lang.text("Open IP to check"))
                                .font(.system(.caption, design: currentIP == nil ? .default : .monospaced).weight(.medium))
                                .foregroundStyle(currentIP == nil ? Color.secondary : .primary)
                                .lineLimit(1).truncationMode(.middle)
                            if let location {
                                Text(verbatim: [location, quality?.networkType?.rawValue].compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        Spacer(minLength: 6)
                        if let medianMS {
                            Text(verbatim: "\(medianMS) ms")
                                .font(.caption.weight(.medium)).monospacedDigit()
                                .foregroundStyle(medianMS < 300 ? Color.green : (medianMS < 1000 ? Color.orange : Color.red))
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .background(Surface.selection.opacity(0.65), in: Capsule())
                        }
                        Image(systemName: "chevron.forward").font(.system(size: 9)).foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                }.buttonStyle(.plain)

                Divider().opacity(0.45)

                Button { store.select(.vps) } label: {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: "VPS").font(.caption2).foregroundStyle(.secondary)
                            if let latestVPS {
                                Text(verbatim: vps.servers.count == 1 ? latestVPS.name : lang.text("%@ servers · %@", lang.number(vps.servers.count), latestVPS.name))
                                    .font(.caption.weight(.medium)).foregroundStyle(.primary).lineLimit(1)
                            } else {
                                Text(lang.text("No VPS configured"))
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        Spacer(minLength: 6)
                        if let vpsRTT {
                            Text(verbatim: "\(Int(vpsRTT.rounded())) ms")
                                .font(.caption.weight(.medium)).monospacedDigit().foregroundStyle(.secondary)
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .background(Surface.selection.opacity(0.65), in: Capsule())
                        }
                        Image(systemName: "chevron.forward").font(.system(size: 9)).foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
    }
}

private struct SevenDaySparkbar: View {
    let activity: TokenActivity
    let tint: Color

    var body: some View {
        let days = Array(activity.dates.filter { $0 <= activity.today }.suffix(7))
        let values = days.map { activity.tokens[$0, default: 0] }
        let peak = max(1, values.max() ?? 1)
        HStack(alignment: .bottom, spacing: 2.5) {
            ForEach(Array(values.enumerated()), id: \.offset) { _, count in
                let ratio = count == 0 ? 0.14 : max(0.24, CGFloat(count) / CGFloat(peak))
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(count == 0 ? Color.primary.opacity(0.11) : tint.opacity(0.85))
                    .frame(width: 4, height: max(3, 15 * ratio))
            }
        }
        .frame(height: 15, alignment: .bottom)
        .accessibilityHidden(true)
    }
}
