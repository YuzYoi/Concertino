import SwiftUI
import ConcertinoCore

struct UsageOverview: View {
    static let symbol = "square.grid.2x2"
    @Environment(\.appLanguage) private var lang
    @EnvironmentObject private var store: AppStore
    var availableWidth: CGFloat = 0

    private var columns: [GridItem] {
        availableWidth >= DesignTokens.twoColumnBreakpoint
            ? [GridItem(.flexible(), spacing: 14, alignment: .top), GridItem(.flexible(), spacing: 14, alignment: .top)]
            : [GridItem(.flexible(), alignment: .top)]
    }

    var body: some View {
        DetailScrollView {
            VStack(alignment: .leading, spacing: 20) {
                DetailPageTitle(title: lang.text("Overview"), icon: Image(systemName: Self.symbol))
                LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
                    ForEach(Agent.allCases, id: \.self) { agent in
                        SectionCard {
                            VStack(alignment: .leading, spacing: 14) {
                                Button { store.select(.profile(agent)) } label: {
                                    HStack(spacing: 8) {
                                        AgentIcon(agent: agent, size: 20)
                                        Text(verbatim: agent.name).font(.headline)
                                        if (agent == .antigravity && store.refreshingGeminiQuota) || (agent == .codex && store.refreshingCodexQuota) {
                                            ProgressView().controlSize(.mini)
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.secondary)
                                            .accessibilityHidden(true)
                                    }.contentShape(Rectangle())
                                }.buttonStyle(.plain)
                                AgentQuotaRows(agent: agent)
                            }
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
}
