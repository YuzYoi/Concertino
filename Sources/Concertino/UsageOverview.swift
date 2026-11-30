import SwiftUI
import ConcertinoCore

struct UsageOverview: View {
    static let symbol = "square.grid.2x2"
    @Environment(\.appLanguage) private var lang
    @EnvironmentObject private var store: AppStore

    var body: some View {
        DetailScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack(spacing: 10) {
                    Image(systemName: Self.symbol).frame(width: DetailLayout.titleIconWidth)
                        .foregroundStyle(.secondary).accessibilityHidden(true)
                    Text(lang.text("Overview")).font(.system(size: 29, weight: .semibold))
                }
                ForEach(Agent.allCases, id: \.self) { agent in
                    if agent != Agent.allCases.first { Divider() }
                    VStack(alignment: .leading, spacing: 12) {
                        Button { store.select(.profile(agent)) } label: {
                            HStack(spacing: 8) {
                                AgentIcon(agent: agent, size: 20)
                                Text(verbatim: agent.name).font(.headline)
                                Spacer()
                                Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.secondary)
                                    .accessibilityHidden(true)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        AgentQuotaRows(agent: agent)
                    }
                }
            }
            .frame(maxWidth: 650, alignment: .leading)
            .padding(.horizontal, DetailLayout.pageInset).padding(.top, 20).padding(.bottom, 32)
            .frame(maxWidth: .infinity)
        }
    }
}
