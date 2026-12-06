import SwiftUI
import ConcertinoCore

struct ProfileTokenAmount: View {
    let amount: String
    let unit: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(verbatim: amount).font(.system(size: 28, weight: .medium)).monospacedDigit()
                .lineLimit(1).allowsTightening(true).minimumScaleFactor(0.65)
            if let unit {
                Text(verbatim: unit).font(.callout).foregroundStyle(.secondary)
                    .lineLimit(1).fixedSize(horizontal: true, vertical: false)
            }
        }
    }
}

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
                let projects = store.projectsByAgent[agent] ?? []
                let recent = store.recentSessionsByAgent[agent] ?? []
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        DetailPageTitle(title: agent.name, icon: AgentIcon.image(for: agent), iconStyle: .primary)
                        Spacer(minLength: 8)
                        Text(lang.text("%@ sessions  ·  %@ current projects", lang.number(profile.sessions), lang.number(projects.count)))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if !profile.available {
                        SectionCard {
                            Label(lang.text("No local session index is available for this agent."), systemImage: "tray")
                                .foregroundStyle(.secondary)
                        }
                    }
                    if twoColumns {
                        HStack(alignment: .top, spacing: 14) {
                            VStack(spacing: 14) {
                                tokenMetricsCard(profile, now: now)
                                usageWindowsCard
                                if !projects.isEmpty {
                                    projectsCard(projects)
                                }
                            }
                            .frame(width: min(max(340, availableWidth * 0.44), 450), alignment: .top)
                            VStack(spacing: 14) {
                                activityCard(now: now)
                                if !recent.isEmpty {
                                    recentSessionsCard(recent)
                                }
                                incompleteCard(profile)
                            }
                            .frame(maxWidth: .infinity, alignment: .top)
                        }
                    } else {
                        VStack(spacing: 14) {
                            tokenMetricsCard(profile, now: now)
                            usageWindowsCard
                            activityCard(now: now)
                            if !projects.isEmpty { projectsCard(projects) }
                            if !recent.isEmpty { recentSessionsCard(recent) }
                            incompleteCard(profile)
                        }
                    }
                }
                .frame(maxWidth: DesignTokens.contentMaxWidth, alignment: .leading)
                .padding(.horizontal, DetailLayout.pageInset).padding(.top, DetailLayout.pageTopInset).padding(.bottom, 28)
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func tokenMetricsCard(_ profile: Profile, now: Date) -> some View {
        let activity = store.activity[agent]
        let last7Days = activity.map { act in act.dates.filter { $0 <= act.today }.suffix(7) } ?? []
        let activeDays7 = activity.map { act in last7Days.filter { act.tokens[$0, default: 0] > 0 }.count }
        let peakEntry = activity?.tokens.max(by: { $0.value < $1.value })
        return SectionCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 18) {
                    metric(profile, label: "Today", since: Calendar.current.startOfDay(for: now),
                           through: now, includingStart: true)
                    Rectangle().fill(Surface.rule).frame(width: 1, height: 42)
                    metric(profile, label: "Last 7 Days", since: now.addingTimeInterval(-7 * 86_400), through: now)
                }
                if let activeDays7, let peakEntry, peakEntry.value > 0 {
                    Divider().opacity(0.45)
                    HStack(spacing: 12) {
                        HStack(spacing: 4) {
                            Text(lang.text("Active days (7d)")).lineLimit(1)
                            Text(verbatim: "\(activeDays7)/7").fontWeight(.medium).foregroundStyle(.primary).monospacedDigit()
                        }
                        Spacer(minLength: 6)
                        HStack(spacing: 4) {
                            Text(lang.text("Peak day")).lineLimit(1)
                            Text(verbatim: peakEntry.value.formatted(.number.notation(.compactName).locale(lang.locale)))
                                .fontWeight(.medium).foregroundStyle(.primary).monospacedDigit()
                        }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var usageWindowsCard: some View {
        SectionCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Text(lang.text("Usage windows")).font(.headline)
                    if (agent == .antigravity && store.refreshingGeminiQuota) || (agent == .codex && store.refreshingCodexQuota) {
                        ProgressView().controlSize(.mini)
                    }
                }
                AgentQuotaRows(agent: agent)
            }
        }
    }

    private func activityCard(now: Date) -> some View {
        SectionCard {
            TokenActivityGrid(activity: store.activity[agent] ?? TokenActivity(asOf: now), tint: store.profileColor(for: agent))
                .task(id: now) { store.loadActivity(for: agent) }
        }
    }

    private func projectsCard(_ projects: [Project]) -> some View {
        let activeFilter = SessionFilter()
        let shown = Array(projects.prefix(5))
        return SectionCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(lang.text("Projects")).font(.headline)
                    Spacer()
                    Text(lang.number(projects.count))
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                ForEach(Array(shown.enumerated()), id: \.element.id) { index, project in
                    if index > 0 { Divider().opacity(0.4) }
                    let connected = store.projectLinks[project.path] == .connected
                    let count = project.sessions.filter { $0.agent == agent && activeFilter.matches($0) }.count
                    Button { store.select(.project(project.path)) } label: {
                        HStack(spacing: 8) {
                            Circle()
                                .fill(connected ? Color.green : Color.secondary.opacity(0.32))
                                .frame(width: 6, height: 6)
                            Text(verbatim: project.name).font(.callout).foregroundStyle(.primary).lineLimit(1)
                            Spacer(minLength: 6)
                            Text(lang.text("%@ active", lang.number(count)))
                                .font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                            Image(systemName: "chevron.forward").font(.system(size: 9)).foregroundStyle(.tertiary)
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

    private func recentSessionsCard(_ recent: [Session]) -> some View {
        SectionCard {
            VStack(alignment: .leading, spacing: 8) {
                Text(lang.text("Recent sessions")).font(.headline)
                ForEach(Array(recent.enumerated()), id: \.element.id) { index, session in
                    if index > 0 { Divider().opacity(0.45) }
                    let hasLink = !store.linked(to: session).isEmpty
                    let projectLabel = session.roots.first.map { URL(fileURLWithPath: $0).lastPathComponent }
                    Button { store.show(session, fromProfile: true) } label: {
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(session.title == "Untitled session" ? lang.text("Untitled session") : session.title)
                                    .font(.callout).foregroundStyle(.primary).lineLimit(1)
                                if projectLabel != nil || hasLink {
                                    HStack(spacing: 6) {
                                        if let projectLabel {
                                            Text(verbatim: projectLabel).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                        }
                                        if hasLink {
                                            Label(lang.text("Linked"), systemImage: "link")
                                                .font(.caption2).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                            Spacer(minLength: 6)
                            Text(lang.timestamp(session.updated))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            Image(systemName: "chevron.forward").font(.caption2).foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                        }
                        .padding(.vertical, 3)
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder private func incompleteCard(_ profile: Profile) -> some View {
        if !profile.issues.isEmpty || profile.unattributed > 0 {
            SectionCard {
                DisclosureGroup(lang.text("Some usage records are incomplete")) {
                    VStack(alignment: .leading) {
                        ForEach(profile.issues, id: \.self) { Text(lang.diagnostic($0)) }
                        if profile.unattributed > 0 { Text(lang.text("%@ tokens have no timestamp.", lang.number(profile.unattributed))) }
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
        return VStack(alignment: .leading, spacing: 6) {
            Text(lang.text(label)).font(.caption).foregroundStyle(.secondary)
            if isLowerBound {
                let compactLabel = lang.text(tokens == 1 ? "%@ token" : "%@ tokens", amount)
                ProfileTokenAmount(amount: lang.text("At least %@", compactLabel), unit: nil)
            } else {
                ProfileTokenAmount(amount: unknown ? "—" : amount, unit: lang.text("tokens"))
            }
            if unknown { Text(lang.text("Unavailable")).font(.caption).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(unknown ? lang.text("No local records for this window") : "\(usage) · \(lang.timestamp(start)) – \(lang.timestamp(now))")
        .accessibilityElement(children: .ignore).accessibilityLabel(lang.text("%@ usage", lang.text(label)))
        .accessibilityValue(usage)
    }
}

struct AgentQuotaRows: View {
    @Environment(\.appLanguage) private var lang
    @EnvironmentObject private var store: AppStore
    let agent: Agent

    var body: some View {
        let now = Date()
        let quotas = store.readings(for: agent, at: now)
        let tint = store.profileColor(for: agent)
        VStack(alignment: .leading, spacing: 10) {
            if agent == .antigravity || quotas.isEmpty {
                ForEach(agent.usageWindowMinutes(for: quotas), id: \.self) { minutes in
                    if let quota = quotas.first(where: { $0.minutes == minutes }) {
                        QuotaRow(quota: quota, tint: tint, now: now, cached: !store.geminiReportIsLive)
                    } else {
                        HStack {
                            Text(agent == .antigravity ? "Gemini · \(lang.quotaWindow(minutes))" : lang.quotaWindow(minutes))
                            Spacer()
                            Text("–").foregroundStyle(.secondary).accessibilityLabel(lang.text("Unavailable"))
                        }.font(.callout)
                    }
                }
            } else {
                ForEach(quotas, id: \.self) { quota in
                    QuotaRow(quota: quota, tint: tint, now: now, cached: store.codexQuotaRefreshFailed)
                }
            }
        }
        .task(id: agent) {
            if agent == .antigravity { store.refreshGeminiQuotaIfStale(maxAge: 90) }
        }
    }
}

private struct QuotaRow: View {
    @Environment(\.appLanguage) private var lang
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let quota: Quota
    let tint: Color
    let now: Date
    let cached: Bool
    var body: some View {
        let expired = quota.hasEnded(at: now)
        let window = lang.quotaWindow(quota.minutes)
        let heading = quota.displayGroup.isEmpty ? window : "\(quota.displayGroup) · \(window)"
        let remaining = quota.remainingLabel(in: lang, at: now, cached: cached)
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text(heading).font(.callout.weight(.medium)).lineLimit(1)
                Spacer(minLength: 8)
                Text(remaining).font(.callout).monospacedDigit().lineLimit(1).minimumScaleFactor(0.85)
            }
            ProgressView(value: quota.remainingPercent, total: 100)
                .progressViewStyle(.linear).tint(expired || cached ? .secondary : tint)
                .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: quota.remainingPercent)
                .accessibilityLabel(heading).accessibilityValue(remaining)
            HStack(spacing: 8) {
                Text(verbatim: quota.observationLabel(in: lang))
                    .lineLimit(1).allowsTightening(true).minimumScaleFactor(0.82)
                Spacer(minLength: 8)
                if let reset = quota.resets {
                    Text(lang.text(expired ? "Window ended %@" : "Resets %@", lang.timestamp(reset)))
                        .lineLimit(1).allowsTightening(true).minimumScaleFactor(0.82)
                }
            }.font(.caption).foregroundStyle(.secondary)
        }
    }
}
