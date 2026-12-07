import SwiftUI
import ConcertinoCore

struct ProfileView: View {
    @Environment(\.appLanguage) private var lang
    let agent: Agent
    var availableWidth: CGFloat = 0
    @EnvironmentObject private var store: AppStore

    private var twoColumns: Bool { availableWidth >= DesignTokens.profileTwoColumnBreakpoint }

    var body: some View {
        DetailScrollView {
            if let profile = store.library.profiles[agent] {
                let now = store.library.refreshed
                let tint = store.profileColor(for: agent)
                let projects = store.projectsByAgent[agent] ?? []
                let recent = store.recentSessionsByAgent[agent] ?? []

                VStack(alignment: .leading, spacing: 14) {
                    headerBar(profile: profile, projectCount: projects.count, tint: tint)

                    if !profile.available {
                        SectionCard {
                            Label(lang.text("No local session index is available for this agent."), systemImage: "tray")
                                .foregroundStyle(.secondary)
                        }
                    }

                    // Row 1: Balanced 50/50 Hero Bento Pair (Token Rhythm + Quota Rings)
                    if twoColumns {
                        HStack(alignment: .top, spacing: 14) {
                            tokenMetricsCard(profile, now: now, tint: tint)
                            usageWindowsCard(tint: tint)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    } else {
                        tokenMetricsCard(profile, now: now, tint: tint)
                        usageWindowsCard(tint: tint)
                    }

                    // Row 2: Full-width Activity Heatmap (natural 52-week proportion inside 1020pt)
                    SectionCard {
                        TokenActivityGrid(activity: store.activity[agent] ?? TokenActivity(asOf: now), tint: tint)
                    }

                    // Row 3: Balanced Bento Pair (Projects Tile Grid + Recent Sessions)
                    if !projects.isEmpty || !recent.isEmpty {
                        if twoColumns && !projects.isEmpty && !recent.isEmpty {
                            HStack(alignment: .top, spacing: 14) {
                                projectsCard(projects)
                                recentSessionsCard(recent, tint: tint)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                        } else {
                            if !projects.isEmpty { projectsCard(projects) }
                            if !recent.isEmpty { recentSessionsCard(recent, tint: tint) }
                        }
                    }

                    incompleteCard(profile)
                }
                .frame(maxWidth: DesignTokens.profileMaxWidth, alignment: .leading)
                .padding(.horizontal, DetailLayout.pageInset)
                .padding(.top, DetailLayout.pageTopInset)
                .padding(.bottom, 28)
                .frame(maxWidth: .infinity)
            }
        }
        .task(id: store.library.refreshed) {
            store.loadActivity(for: agent)
        }
        .task(id: agent) {
            if agent == .antigravity { store.refreshGeminiQuotaIfStale(maxAge: 90) }
        }
    }

    private func headerBar(profile: Profile, projectCount: Int, tint: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            DetailPageTitle(title: agent.name, agent: agent)
            Spacer(minLength: 8)
            if availableWidth >= 520 {
                SummaryPill(
                    text: lang.text("%@ sessions  ·  %@ current projects", lang.number(profile.sessions), lang.number(projectCount)),
                    dot: tint,
                    tint: tint
                )
            }
        }
    }

    private func tokenMetricsCard(_ profile: Profile, now: Date, tint: Color) -> some View {
        let activity = store.activity[agent]

        return SectionCard(accentTint: tint) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 18) {
                    metric(profile, label: "Today", since: Calendar.current.startOfDay(for: now),
                           through: now, includingStart: true)
                    Rectangle().fill(Surface.rule).frame(width: 1, height: 42)
                    metric(profile, label: "Last 7 Days", since: now.addingTimeInterval(-7 * 86_400), through: now)
                }

                Spacer(minLength: 4)

                if let activity {
                    SevenDayBarChart(
                        activity: activity,
                        tint: tint,
                        barWidth: nil,
                        maxHeight: 46,
                        spacing: 8,
                        showDayLabels: true
                    )
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func usageWindowsCard(tint: Color) -> some View {
        let now = Date()
        let quotas = store.readings(for: agent, at: now)
        let windows = agent.usageWindowMinutes(for: quotas)
        let cached = agent == .antigravity ? !store.geminiReportIsLive : store.codexQuotaRefreshFailed
        let refreshing = (agent == .antigravity && store.refreshingGeminiQuota) || (agent == .codex && store.refreshingCodexQuota)
        let latest = quotas.max(by: { $0.observed < $1.observed })

        return SectionCard(accentTint: tint) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    BentoIconBadge(tint: tint) {
                        Image(systemName: "gauge.with.dots.needle.67percent")
                            .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(tint)
                    }
                    Text(lang.text("Usage windows")).font(.headline).lineLimit(1)
                    if refreshing { ProgressView().controlSize(.mini) }
                    Spacer(minLength: 6)
                    if windows.count > 1, let latest {
                        Text(verbatim: latest.observationLabel(in: lang))
                            .font(.caption2).foregroundStyle(.tertiary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                }

                if windows.count == 1, let minutes = windows.first {
                    let quota = quotas.first(where: { $0.minutes == minutes })
                    let expired = quota?.hasEnded(at: now) ?? false
                    let windowLabel = quota.flatMap { $0.displayGroup.isEmpty ? nil : "\($0.displayGroup) · \(lang.quotaWindow(minutes))" }
                        ?? lang.quotaWindow(minutes)
                    HStack(alignment: .center, spacing: 18) {
                        QuotaRingTile(
                            label: "",
                            quota: quota,
                            tint: tint,
                            now: now,
                            cached: cached,
                            diameter: 68,
                            lineWidth: 7
                        )
                        .fixedSize()

                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: windowLabel)
                                .font(.callout.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                            Text(verbatim: quota?.remainingLabel(in: lang, at: now, cached: cached) ?? lang.text("Unavailable"))
                                .font(.subheadline.weight(.medium)).foregroundStyle(tint)
                                .monospacedDigit().lineLimit(1)
                            if let reset = quota?.resets {
                                Text(lang.text(expired ? "Window ended %@" : "Resets %@", lang.timestamp(reset)))
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            if let quota {
                                Text(verbatim: quota.observationLabel(in: lang))
                                    .font(.caption2).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 4)
                } else {
                    HStack(spacing: 16) {
                        ForEach(windows, id: \.self) { minutes in
                            let quota = quotas.first(where: { $0.minutes == minutes })
                            QuotaRingTile(
                                label: quota.flatMap { $0.displayGroup.isEmpty ? nil : "\($0.displayGroup) · \(lang.quotaWindow(minutes))" }
                                    ?? lang.quotaWindow(minutes),
                                quota: quota,
                                tint: tint,
                                now: now,
                                cached: cached,
                                diameter: 58,
                                lineWidth: 6.5
                            )
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 2)
                }

                Spacer(minLength: 0)
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func projectsCard(_ projects: [Project]) -> some View {
        let sorted = projects.sorted { lhs, rhs in
            let lc = store.projectLinks[lhs.path] == .connected
            let rc = store.projectLinks[rhs.path] == .connected
            if lc != rc { return lc }
            return (lhs.sessions.first?.updated ?? .distantPast) > (rhs.sessions.first?.updated ?? .distantPast)
        }
        let shown = Array(sorted.prefix(6))

        return SectionCard(accentTint: AppPalette.sky) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    BentoIconBadge(tint: AppPalette.sky) {
                        Image(systemName: "folder.fill")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(AppPalette.sky)
                    }
                    Text(lang.text("Projects")).font(.headline).lineLimit(1)
                    Spacer()
                    Text(lang.number(projects.count))
                        .font(.caption.weight(.medium)).foregroundStyle(.secondary).monospacedDigit()
                }
                LazyVGrid(
                    columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
                    spacing: 8
                ) {
                    ForEach(shown) { project in
                        ProjectBentoTile(
                            project: project,
                            connected: store.projectLinks[project.path] == .connected,
                            activeCount: store.activeSessionCount(in: project, agent: agent),
                            showAgents: false
                        ) {
                            store.select(.project(project.path), recordHistory: true)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func recentSessionsCard(_ recent: [Session], tint: Color) -> some View {
        SectionCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    BentoIconBadge(tint: tint) {
                        Image(systemName: "bubble.left.and.bubble.right.fill")
                            .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(tint)
                    }
                    Text(lang.text("Recent sessions")).font(.headline).lineLimit(1)
                    Spacer()
                }
                VStack(spacing: 7) {
                    ForEach(recent) { session in
                        let hasLink = !store.linked(to: session).isEmpty
                        let projectLabel = session.roots.first.map { URL(fileURLWithPath: $0).lastPathComponent }
                        Button { store.show(session, fromProfile: true) } label: {
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(session.title == "Untitled session" ? lang.text("Untitled session") : session.title)
                                        .font(.callout.weight(.medium)).foregroundStyle(.primary).lineLimit(1)
                                    if projectLabel != nil || hasLink {
                                        HStack(spacing: 6) {
                                            if let projectLabel {
                                                Text(verbatim: projectLabel).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                            }
                                            if hasLink {
                                                Label(lang.text("Linked"), systemImage: "link")
                                                    .font(.caption2.weight(.medium)).foregroundStyle(AppPalette.cobalt)
                                            }
                                        }
                                    }
                                }
                                Spacer(minLength: 6)
                                Text(lang.timestamp(session.updated))
                                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                Image(systemName: "chevron.forward").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
                                    .accessibilityHidden(true)
                            }
                            .padding(.horizontal, 10).padding(.vertical, 8)
                            .background(Surface.innerTile, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.045), lineWidth: 0.7)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder private func incompleteCard(_ profile: Profile) -> some View {
        if !profile.issues.isEmpty || profile.unattributed > 0 {
            SectionCard {
                DisclosureGroup(lang.text("Some usage records are incomplete")) {
                    VStack(alignment: .leading) {
                        ForEach(profile.issues, id: \.self) { Text(lang.diagnostic($0)) }
                        if profile.unattributed > 0 {
                            Text(lang.text("%@ tokens have no timestamp.", lang.number(profile.unattributed)))
                        }
                    }.font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func metric(_ profile: Profile, label: String, since start: Date, through now: Date,
                        includingStart: Bool = false) -> some View {
        let tokens = profile.tokens(since: start, through: now, includingStart: includingStart)
        let incomplete = profile.hasIncompleteUsage(since: start, through: now, includingStart: includingStart)
        let unknown = incomplete && tokens == 0
        let isLowerBound = incomplete && tokens > 0
        let amount = tokens.formatted(.number.notation(.compactName).locale(lang.locale))
        let tokenLabel = lang.tokens(tokens)
        let usage = unknown ? lang.text("Unavailable") : (isLowerBound ? lang.text("At least %@", tokenLabel) : tokenLabel)

        return VStack(alignment: .leading, spacing: 5) {
            Text(lang.text(label)).font(.caption).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if isLowerBound {
                    let compactLabel = lang.text(tokens == 1 ? "%@ token" : "%@ tokens", amount)
                    Text(verbatim: lang.text("At least %@", compactLabel))
                        .font(.system(size: 24, weight: .semibold, design: .rounded)).monospacedDigit()
                        .lineLimit(1).allowsTightening(true).minimumScaleFactor(0.65)
                } else {
                    Text(verbatim: unknown ? "—" : amount)
                        .font(.system(size: 26, weight: .semibold, design: .rounded)).monospacedDigit()
                        .lineLimit(1).allowsTightening(true).minimumScaleFactor(0.65)
                    Text(lang.text("tokens")).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                }
            }
            if unknown { Text(lang.text("Unavailable")).font(.caption2).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(unknown ? lang.text("No local records for this window") : "\(usage) · \(lang.timestamp(start)) – \(lang.timestamp(now))")
        .accessibilityElement(children: .ignore).accessibilityLabel(lang.text("%@ usage", lang.text(label)))
        .accessibilityValue(usage)
    }
}
