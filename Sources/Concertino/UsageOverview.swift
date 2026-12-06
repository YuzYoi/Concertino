import SwiftUI
import ConcertinoCore

struct UsageOverview: View {
    static let symbol = "square.grid.2x2"
    @Environment(\.appLanguage) private var lang
    @EnvironmentObject private var store: AppStore
    var availableWidth: CGFloat = 0

    private var twoColumns: Bool { availableWidth >= DesignTokens.twoColumnBreakpoint }

    var body: some View {
        DetailScrollView {
            VStack(alignment: .leading, spacing: 20) {
                DetailPageTitle(title: lang.text("Overview"), icon: Image(systemName: Self.symbol))
                if twoColumns {
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(Agent.allCases, id: \.self) { agent in
                            agentCard(agent)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                } else {
                    VStack(spacing: 14) {
                        ForEach(Agent.allCases, id: \.self) { agent in
                            agentCard(agent)
                        }
                    }
                }
                LiveLoopsCard()
            }
            .frame(maxWidth: DesignTokens.contentMaxWidth, alignment: .leading)
            .padding(.horizontal, DetailLayout.pageInset).padding(.top, DetailLayout.pageTopInset).padding(.bottom, 32)
            .frame(maxWidth: .infinity)
        }
    }

    private func agentCard(_ agent: Agent) -> some View {
        let profile = store.library.profiles[agent]
        let now = store.library.refreshed
        let todayTokens = profile?.tokens(since: Calendar.current.startOfDay(for: now), through: now, includingStart: true)
        let weekTokens = profile?.tokens(since: now.addingTimeInterval(-7 * 86_400), through: now)
        return SectionCard {
            VStack(alignment: .leading, spacing: 14) {
                Button { store.select(.profile(agent)) } label: {
                    HStack(spacing: 8) {
                        AgentIcon(agent: agent, size: 20)
                        Text(verbatim: agent.name).font(.headline).lineLimit(1)
                        if (agent == .antigravity && store.refreshingGeminiQuota) || (agent == .codex && store.refreshingCodexQuota) {
                            ProgressView().controlSize(.mini)
                        }
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                AgentQuotaRows(agent: agent)
                Spacer(minLength: 4)
                if let todayTokens, let weekTokens {
                    Divider().opacity(0.45)
                    HStack(spacing: 12) {
                        tokenStat(label: "Today", value: todayTokens)
                        Spacer(minLength: 8)
                        tokenStat(label: "Last 7 Days", value: weekTokens)
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func tokenStat(label: String, value: Int) -> some View {
        HStack(spacing: 5) {
            Text(lang.text(label)).lineLimit(1)
            Text(verbatim: value.formatted(.number.notation(.compactName).locale(lang.locale)))
                .fontWeight(.medium).foregroundStyle(.primary).monospacedDigit().lineLimit(1)
        }
    }
}
