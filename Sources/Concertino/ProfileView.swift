import SwiftUI
import ConcertinoCore

struct ProfileTokenAmount: View {
    let amount: String
    let unit: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: amount).font(.system(size: 32, weight: .medium)).monospacedDigit()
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
    @EnvironmentObject private var store: AppStore

    var body: some View {
        DetailScrollView {
            if let profile = store.library.profiles[agent] {
                let now = store.library.refreshed
                let projects = store.projectsByAgent[agent] ?? []
                let recent = store.recentSessionsByAgent[agent] ?? []
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 6) {
                        DetailPageTitle(title: agent.name, icon: AgentIcon.image(for: agent), iconStyle: .primary)
                        Text(lang.text("%@ sessions  ·  %@ current projects", lang.number(profile.sessions), lang.number(projects.count)))
                            .font(.system(size: 13)).foregroundStyle(.secondary)
                    }
                    if !profile.available {
                        SectionCard {
                            Label(lang.text("No local session index is available for this agent."), systemImage: "tray")
                                .foregroundStyle(.secondary)
                        }
                    }
                    SectionCard {
                        HStack(spacing: 24) {
                            metric(profile, label: "Today", since: Calendar.current.startOfDay(for: now),
                                   through: now, includingStart: true)
                            Rectangle().fill(Surface.rule).frame(width: 1, height: 48)
                            metric(profile, label: "Last 7 Days", since: now.addingTimeInterval(-7 * 86_400), through: now)
                        }
                    }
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
                    SectionCard {
                        TokenActivityGrid(activity: store.activity[agent] ?? TokenActivity(asOf: now), tint: store.profileColor(for: agent))
                            .task(id: now) { store.loadActivity(for: agent) }
                    }
                    if !recent.isEmpty {
                        SectionCard {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(lang.text("Recent sessions")).font(.headline)
                                ForEach(Array(recent.enumerated()), id: \.element.id) { index, session in
                                    if index > 0 { Divider().opacity(0.45) }
                                    Button { store.show(session, fromProfile: true) } label: {
                                        SessionRow(session: session, showAgent: false)
                                    }.buttonStyle(.plain)
                                }
                            }
                        }
                    }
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
                .frame(maxWidth: DesignTokens.contentMaxWidth, alignment: .leading)
                .padding(.horizontal, DetailLayout.pageInset).padding(.top, DetailLayout.pageTopInset).padding(.bottom, 32).frame(maxWidth: .infinity)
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
        return VStack(alignment: .leading, spacing: 9) {
            Text(lang.text(label)).font(.callout).foregroundStyle(.secondary)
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
