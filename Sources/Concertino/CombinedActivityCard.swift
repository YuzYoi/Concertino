import CryptoKit
import SwiftUI
import ConcertinoCore

struct CombinedUsage: Codable, Sendable {
    struct Interval: Codable, Sendable {
        let day: Date
        let usage: WindowUsage

        static func week(_ profile: Profile?, endingAt now: Date, calendar: Calendar = .current) -> [Self] {
            let days = TokenActivity.lastSevenDays(through: now, calendar: calendar)
            var counts = Array(repeating: 0, count: days.count)
            for event in profile?.events ?? [] where event.date <= now {
                if let index = days.lastIndex(where: { $0 <= event.date }) { counts[index] += event.tokens }
            }
            return days.indices.map { i in
                // Coverage is inclusive at both ends. Midnight belongs only to the next day.
                let end = i + 1 == days.count ? now
                    : Date(timeIntervalSinceReferenceDate: days[i + 1].timeIntervalSinceReferenceDate.nextDown)
                let incomplete = profile?.hasIncompleteUsage(since: days[i], through: end, includingStart: true) ?? true
                return Self(day: days[i], usage: WindowUsage(count: counts[i], incomplete: incomplete))
            }
        }
    }

    struct Entry: Identifiable, Codable, Sendable {
        let id: Agent
        let sessions: Int?
        let quotas: [Quota]
        let intervals: [Interval]
        var today: WindowUsage { intervals.last?.usage ?? WindowUsage(combining: []) }
        var week: WindowUsage { WindowUsage(combining: intervals.map(\.usage)) }
        let estimate: APIEstimate?
        let estimateIncomplete: Bool
        let historySaveFailed: Bool?
        var partial: Bool { estimateIncomplete || (estimate?.unpricedTokens ?? 0) > 0 }
        var dollars: Double? {
            if let priced = estimate?.dollars { return priced }
            return estimate != nil && !partial ? 0 : nil
        }

        func priceHint(in lang: AppLanguage) -> String {
            var parts = [String]()
            if let estimate, estimate.unpricedTokens > 0 {
                let unlabeled = estimate.unlabeledTokens ?? 0
                let missingRate = estimate.unknownModelTokens - unlabeled
                let incomplete = estimate.unpricedTokens - estimate.unknownModelTokens
                if unlabeled > 0 {
                    parts.append(lang.text("No model recorded for %@", lang.tokens(unlabeled, compact: true)))
                }
                if missingRate > 0 {
                    parts.append(lang.text("No model rate for %@", lang.tokens(missingRate, compact: true)))
                }
                if incomplete > 0 {
                    parts.append(lang.text("Incomplete breakdown for %@", lang.tokens(incomplete, compact: true)))
                }
            }
            if estimateIncomplete { parts.append(lang.text("Local records are incomplete.")) }
            return parts.isEmpty ? lang.text("API estimate by model") : parts.joined(separator: "\n")
        }
    }

    static func priceHint(for entries: [Entry], in lang: AppLanguage) -> String {
        let notes = entries.filter(\.partial).map { $0.id.name + " · " + $0.priceHint(in: lang) }
        return notes.isEmpty ? lang.text("API estimate by model") : notes.joined(separator: "\n")
    }

    let entries: [Entry]
    private let timeZone: String
    let period: ClosedRange<Date>
    let pricePeriod: ClosedRange<Date>
    let priceEdition: APIPriceCatalog.Edition?
    let today: WindowUsage
    let week: WindowUsage
    let dollars: Double?
    var partial: Bool { entries.contains(where: \.partial) }

    init(_ library: Library, agents: [Agent] = Agent.allCases) {
        timeZone = TimeZone.current.identifier
        let now = library.refreshed
        period = TokenActivity.lastSevenDays(through: now)[0]...now
        let pricesFrom = APIEstimate.period(through: now)
        pricePeriod = pricesFrom
        priceEdition = library.priceEdition
        entries = agents.map { agent in
            let profile = library.profiles[agent]
            return Entry(id: agent,
                         sessions: profile?.sessions,
                         quotas: profile?.quotas ?? [],
                         intervals: Interval.week(profile, endingAt: now),
                         estimate: profile?.apiEstimate,
                         estimateIncomplete: profile?.hasIncompleteUsage(since: pricesFrom.lowerBound,
                                                                       through: now, includingStart: true) ?? true,
                         historySaveFailed: profile?.historySaveFailed)
        }
        today = WindowUsage(combining: entries.map(\.today))
        week = WindowUsage(combining: entries.map(\.week))
        let prices = entries.compactMap(\.estimate?.dollars)
        let verifiedZero = !entries.isEmpty && entries.allSatisfy { $0.dollars == 0 }
        dollars = prices.isEmpty ? (verifiedZero ? 0 : nil) : prices.reduce(0, +)
    }

    // Presentation only. Never restore session identities, project assignments or permissions.
    static func cacheURL(in directory: URL, codexHome: URL) -> URL {
        let key = SHA256.hash(data: Data(codexHome.standardizedFileURL.path.utf8)).prefix(12)
        return directory.appendingPathComponent("overview-v1-" + key.map { String(format: "%02x", $0) }.joined() + ".plist")
    }

    static func saved(at file: URL, now: Date = Date(), allowed: Set<Agent> = Set(Agent.allCases),
                      prices: APIPriceCatalog.Edition? = nil) -> Self? {
        let days = TokenActivity.lastSevenDays(through: now)
        guard let data = try? Data(contentsOf: file), data.count < 128 * 1024,
              let value = try? PropertyListDecoder().decode(Self.self, from: data),
              value.priceEdition == prices, value.timeZone == TimeZone.current.identifier,
              value.period.lowerBound == days[0], value.period.upperBound >= days[6], value.period.upperBound <= now,
              value.pricePeriod == APIEstimate.period(through: value.period.upperBound),
              !value.entries.isEmpty, value.entries.allSatisfy({ allowed.contains($0.id) }),
              value.entries.map(\.id) == Agent.allCases.filter({ id in value.entries.contains { $0.id == id } }),
              value.entries.allSatisfy({ $0.intervals.map(\.day) == days && ($0.sessions ?? -1) >= 0 }) else { return nil }
        // Do not let a corrupted preview crash the sums before a fresh scan.
        // Check each count against the number of addends, then verify the totals.
        let limit = Int.max / (days.count * value.entries.count)
        guard value.entries.allSatisfy({ $0.intervals.allSatisfy { (0...limit).contains($0.usage.count) } }),
              value.today.count == value.entries.reduce(0, { $0 + $1.today.count }),
              value.week.count == value.entries.reduce(0, { $0 + $1.week.count }) else { return nil }
        return value
    }

    func save(at file: URL) {
        guard let data = try? PropertyListEncoder().encode(self) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    static func usd(_ amount: Double?) -> String {
        guard let amount else { return "—" }
        if amount > 0, amount < 0.01 { return "<$0.01" }
        return amount.formatted(.currency(code: "USD").locale(Locale(identifier: "en_US")))
    }
}

struct CombinedActivityCard: View {
    @Environment(\.colorScheme) private var scheme
    @EnvironmentObject private var store: AppStore
    let availableWidth: CGFloat

    var body: some View {
        SectionCard {
            TokenActivityGrid(activity: store.combinedActivity ?? TokenActivity(asOf: store.library.refreshed),
                              tint: store.profileMark(for: .combinedActivity, in: scheme),
                              style: store.activityChartStyle,
                              initialWidth: DetailLayout.cardContentWidth(in: availableWidth),
                              estimate: store.combinedUsage)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct ActivityEstimateButton: View {
    @Environment(\.appLanguage) private var lang
    @ViewState private var showEstimate = false
    let usage: CombinedUsage

    var body: some View {
        let hint = CombinedUsage.priceHint(for: usage.entries, in: lang)
        let amount = CombinedUsage.usd(usage.dollars)
        let title = lang.text("30-day API equivalent")
        Button { showEstimate.toggle() } label: {
            HStack(spacing: 5) {
                Text(title).foregroundStyle(.secondary)
                Text(verbatim: amount).monospacedDigit()
            }
            .font(.subheadline).fixedSize()
        }
        .buttonStyle(InlineActionStyle(inset: 6, minimumHeight: 24, presented: showEstimate))
        .help(hint)
        .accessibilityLabel(title)
        .accessibilityValue(amount)
        .accessibilityHint(hint)
        .popover(isPresented: $showEstimate) { APIEstimateDetails(usage: usage) }
    }
}

/// Pin the outer edges. Counts share a center line across model rows, while
/// a legend can shift its middle item just enough to fit longer translations.
struct UsageColumns: Layout {
    var countPosition: CGFloat = 0.5
    var isLegend = false
    private let gap: CGFloat = 10

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 3 else { return .zero }
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let ideal = sizes.reduce(2 * gap) { $0 + $1.width }
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? ideal
        return CGSize(width: width, height: sizes.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let half = subviews[1].sizeThatFits(.unspecified).width / 2
        let end = bounds.maxX - subviews[2].sizeThatFits(.unspecified).width - gap
        let target = bounds.minX + bounds.width * countPosition
        let start = isLegend ? bounds.minX + subviews[0].sizeThatFits(.unspecified).width + gap + half : bounds.minX
        let center = min(max(start, target), end - half)
        let label = ProposedViewSize(width: max(0, center - half - gap - bounds.minX), height: bounds.height)
        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: label)
        subviews[1].place(at: CGPoint(x: center, y: bounds.midY), anchor: .center, proposal: .unspecified)
        subviews[2].place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing, proposal: .unspecified)
    }
}

struct APIEstimateDetails: View {
    @Environment(\.appLanguage) private var lang
    let entries: [CombinedUsage.Entry]
    let dollars: Double?
    let pricePeriod: ClosedRange<Date>

    init(usage: CombinedUsage, entry: CombinedUsage.Entry? = nil) {
        pricePeriod = usage.pricePeriod
        if let entry {
            entries = [entry]
            dollars = entry.dollars
        } else {
            entries = usage.entries
            dollars = usage.dollars
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(lang.text("30-day API equivalent")).font(AppTypography.sectionTitle)
                    Spacer()
                    Text(verbatim: CombinedUsage.usd(dollars)).font(AppTypography.sectionTitle).monospacedDigit()
                        .help(CombinedUsage.priceHint(for: entries, in: lang))
                }
                Text(verbatim: lang.usageDates(pricePeriod))
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            ViewThatFits(in: .vertical) {
                modelRows.fixedSize(horizontal: false, vertical: true)
                DetailScrollView { modelRows }.frame(height: 342)
            }
            .frame(maxHeight: 342)
        }
        .lineSpacing(2)
        .frame(width: 348, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(16)
    }

    private var modelRows: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(entries) { entry in
                if entry.id != entries.first?.id { Hairline() }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        AgentIcon(agent: entry.id)
                        Text(verbatim: entry.id.name)
                        Spacer()
                        Text(verbatim: CombinedUsage.usd(entry.dollars)).monospacedDigit()
                            .help(entry.priceHint(in: lang))
                    }.font(.callout)
                    ForEach(entry.estimate?.lines ?? []) { line in
                        UsageColumns() {
                            Text(verbatim: line.id).lineLimit(1).truncationMode(.middle)
                                .help(Text(verbatim: line.id))
                            Text(lang.tokens(line.tokens, compact: true)).foregroundStyle(.secondary)
                            Text(verbatim: CombinedUsage.usd(line.dollars))
                        }
                        .font(.subheadline).monospacedDigit()
                    }
                    if entry.historySaveFailed == true {
                        Text(lang.text("Couldn’t save some usage locally. Keep the original conversations."))
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}
