import SwiftUI
import ConcertinoCore

struct CombinedUsage {
    struct Entry: Identifiable {
        let id: Agent
        let today: WindowUsage
        let week: WindowUsage
        let estimate: APIEstimate?
        var partial: Bool { week.lowerBound || (estimate?.unpricedTokens ?? 0) > 0 }
        var dollars: Double? {
            if let priced = estimate?.dollars { return priced }
            return week.count == 0 && !week.unavailable ? 0 : nil
        }
    }

    let entries: [Entry]
    let period: ClosedRange<Date>
    let today: WindowUsage
    let week: WindowUsage
    let dollars: Double?
    var partial: Bool { week.lowerBound || entries.contains(where: \.partial) }

    init(_ library: Library) {
        let now = library.refreshed
        let start = Calendar.current.startOfDay(for: now)
        let since = now.addingTimeInterval(-7 * 86_400)
        period = since...now
        entries = Agent.allCases.map { agent in
            let profile = library.profiles[agent]
            return Entry(id: agent,
                         today: WindowUsage(profile, since: start, through: now, includingStart: true),
                         week: WindowUsage(profile, since: since, through: now),
                         estimate: profile?.apiEstimate)
        }
        today = WindowUsage(combining: entries.map(\.today))
        week = WindowUsage(combining: entries.map(\.week))
        let prices = entries.compactMap(\.estimate?.dollars)
        dollars = prices.isEmpty ? (week.count == 0 && !week.unavailable ? 0 : nil) : prices.reduce(0, +)
    }

    static func usd(_ amount: Double?) -> String {
        guard let amount else { return "—" }
        if amount > 0, amount < 0.01 { return "<$0.01" }
        return amount.formatted(.currency(code: "USD").locale(Locale(identifier: "en_US")))
    }

    static func approximateUSD(_ amount: Double?) -> String {
        (amount ?? 0) >= 0.01 ? "≈ " + usd(amount) : usd(amount)
    }
}

struct CombinedActivityCard: View {
    @Environment(\.appLanguage) private var lang
    @EnvironmentObject private var store: AppStore
    @ViewState private var showEstimate = false
    let availableWidth: CGFloat

    var body: some View {
        let width = min(availableWidth, DesignTokens.contentMaxWidth) - 2 * (DetailLayout.pageInset + DesignTokens.cardPadding)
        let summary = store.combinedUsage
        SectionCard {
            VStack(alignment: .leading, spacing: 12) {
                TokenActivityGrid(activity: store.combinedActivity ?? TokenActivity(asOf: store.library.refreshed),
                                  tint: store.combinedActivityColor, initialWidth: max(200, width), title: "Combined activity")
                Hairline()
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 16) {
                        totals(summary)
                        Spacer(minLength: 0)
                        estimateButton(summary)
                    }.fixedSize(horizontal: false, vertical: true)
                    VStack(alignment: .leading, spacing: 10) {
                        totals(summary)
                        estimateButton(summary)
                    }
                }
            }
        }
    }

    private func totals(_ summary: CombinedUsage) -> some View {
        HStack(spacing: 18) {
            metric("Today", summary.today)
            metric("Last 7 Days", summary.week)
        }.fixedSize()
    }

    private func metric(_ title: String, _ usage: WindowUsage) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(lang.text(title)).font(.subheadline).foregroundStyle(.secondary)
            Text(verbatim: usage.compact(in: lang, includeUnit: true)).font(.callout.weight(.medium)).monospacedDigit()
        }
        .help(usage.description(in: lang))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(lang.text(title))
        .accessibilityValue(usage.description(in: lang))
    }

    private func estimateButton(_ usage: CombinedUsage) -> some View {
        let coverage = usage.partial && usage.dollars != nil ? " · " + lang.text("Partial coverage") : ""
        return Button { showEstimate.toggle() } label: {
            HStack(spacing: 5) {
                Text(lang.text("7 Days equivalent")).font(.callout).foregroundStyle(.secondary)
                Text(verbatim: CombinedUsage.usd(usage.dollars)).font(.callout.weight(.semibold)).monospacedDigit()
            }
            .fixedSize()
        }
        .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 11))
        .help(lang.text("API estimate by model") + coverage)
        .accessibilityLabel(lang.text("7-day API equivalent"))
        .accessibilityValue(CombinedUsage.approximateUSD(usage.dollars) + coverage)
        .popover(isPresented: $showEstimate) {
            APIEstimateDetails(usage: usage)
        }
    }
}

struct APIEstimateDetails: View {
    @Environment(\.appLanguage) private var lang
    let usage: CombinedUsage

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(lang.text("7-day API equivalent")).font(.headline)
                    Spacer()
                    Text(verbatim: CombinedUsage.approximateUSD(usage.dollars)).font(.headline).monospacedDigit()
                }
                Text(verbatim: lang.timestamp(usage.period.lowerBound) + " – " + lang.timestamp(usage.period.upperBound))
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            ForEach(usage.entries) { entry in
                Hairline()
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        AgentIcon(agent: entry.id, size: 14)
                        Text(verbatim: entry.id.name)
                        Spacer()
                        Text(verbatim: CombinedUsage.usd(entry.dollars)).monospacedDigit()
                    }.font(.callout.weight(.semibold))
                    ForEach(entry.estimate?.lines ?? []) { line in
                        HStack(spacing: 8) {
                            Text(verbatim: line.id)
                            Spacer(minLength: 0)
                            Text(lang.tokens(line.tokens, compact: true)).foregroundStyle(.secondary)
                            Text(verbatim: CombinedUsage.usd(line.dollars)).frame(minWidth: 68, alignment: .trailing)
                        }
                        .font(.subheadline).monospacedDigit()
                    }
                    if let estimate = entry.estimate, estimate.unpricedTokens > 0 {
                        let coverage = "\(lang.number(estimate.pricedRequests))/\(lang.number(estimate.pricedRequests + estimate.unpricedRequests))"
                        Text(lang.text("Priced %@ records. %@ excluded due to missing model, price or token details.",
                                       coverage, lang.tokens(estimate.unpricedTokens)))
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    if entry.week.unavailable || entry.week.lowerBound {
                        Text(lang.text("Local records are incomplete.")).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
            Hairline()
            Text(lang.text("Estimated at standard text API rates on Dec 12, 2026. Input, cache reads and output are priced separately. Excludes tools and storage. This is not a charge."))
                .font(.subheadline).foregroundStyle(.secondary)
        }
        .lineSpacing(2)
        .frame(width: 348, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(16)
    }
}
