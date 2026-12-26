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

    static func approximateUSD(_ amount: Double?) -> String {
        (amount ?? 0) >= 0.01 ? "≈ " + usd(amount) : usd(amount)
    }
}

struct CombinedActivityCard: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.appLanguage) private var lang
    @Environment(\.pixelLength) private var pixel
    @EnvironmentObject private var store: AppStore
    @ViewState private var showEstimate = false
    let availableWidth: CGFloat

    var body: some View {
        let width = DetailLayout.cardContentWidth(in: availableWidth)
        let summary = store.combinedUsage
        // Put the totals beside the calendar only when all 52 weeks still fit.
        let totalsWidth: CGFloat = 224
        let gap: CGFloat = 20
        let remaining = width - totalsWidth - gap * 2 - pixel
        let wide = remaining >= ActivityGridLayout.minimumYearWidth
        let layout = wide ? AnyLayout(HStackLayout(spacing: gap))
                          : AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
        SectionCard {
            layout {
                if wide {
                    VStack(alignment: .leading, spacing: 16) {
                        metric("Today", summary.today)
                        metric("Last 7 Days", summary.week)
                        estimateButton(summary, stacked: true)
                    }
                    .frame(width: totalsWidth, alignment: .leading)
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 16) {
                            totals(summary)
                            Spacer(minLength: 0)
                            estimateButton(summary)
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            totals(summary)
                            estimateButton(summary)
                        }
                    }
                }
                if wide { Hairline(axis: .vertical) }
                TokenActivityGrid(activity: store.combinedActivity ?? TokenActivity(asOf: store.library.refreshed),
                                  tint: store.profileMark(for: .combinedActivity, in: scheme),
                                  style: store.activityChartStyle,
                                  initialWidth: max(200, wide ? remaining : width),
                                  title: summary.entries.count == 1 ? "Token activity" : "Combined activity")
            }
            .fixedSize(horizontal: false, vertical: true)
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
            Text(verbatim: usage.compact(in: lang, includeUnit: true)).font(.body).monospacedDigit()
        }
        .help(usage.description(in: lang))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(lang.text(title))
        .accessibilityValue(usage.description(in: lang))
    }

    private func estimateButton(_ usage: CombinedUsage, stacked: Bool = false) -> some View {
        let coverage = usage.partial && usage.dollars != nil ? " · " + lang.text("Partial coverage") : ""
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
                             : AnyLayout(HStackLayout(spacing: 5))
        let button = Button { showEstimate.toggle() } label: {
            layout {
                Text(lang.text("30 Days equivalent")).font(stacked ? .subheadline : .callout).foregroundStyle(.secondary)
                HStack(spacing: 4) {
                    Text(verbatim: CombinedUsage.approximateUSD(usage.dollars))
                        .font((stacked ? Font.body : .callout).weight(.medium)).monospacedDigit()
                    if stacked {
                        Image(systemName: "chevron.forward").font(.system(size: 9, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .fixedSize()
            .padding(.horizontal, stacked ? 6 : 0)
        }
        return Group {
            if stacked {
                button.buttonStyle(DetailRowStyle()).padding(.leading, -6)
            } else {
                button.buttonStyle(InlineActionStyle(inset: 11, minimumHeight: 30, presented: showEstimate))
            }
        }
        .help(lang.text("API estimate by model") + coverage)
        .accessibilityLabel(lang.text("30-day API equivalent"))
        .accessibilityValue(CombinedUsage.approximateUSD(usage.dollars) + coverage)
        .popover(isPresented: $showEstimate) {
            APIEstimateDetails(usage: usage)
        }
    }
}

struct APIEstimateDetails: View {
    @Environment(\.appLanguage) private var lang
    @EnvironmentObject private var store: AppStore
    @ViewState private var showDetails = false
    let edition: APIPriceCatalog.Edition?
    let entries: [CombinedUsage.Entry]
    let dollars: Double?
    let pricePeriod: ClosedRange<Date>

    init(usage: CombinedUsage, entry: CombinedUsage.Entry? = nil) {
        edition = usage.priceEdition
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
                    Text(verbatim: CombinedUsage.approximateUSD(dollars)).font(AppTypography.sectionTitle).monospacedDigit()
                }
                Text(verbatim: lang.usageDates(pricePeriod))
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            ViewThatFits(in: .vertical) {
                modelRows.fixedSize(horizontal: false, vertical: true)
                ScrollView { modelRows }.frame(height: 342)
            }
            .frame(maxHeight: 342)
            Hairline()
            Button { showDetails.toggle() } label: {
                HStack(spacing: 5) {
                    Image(systemName: showDetails ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.medium)).frame(width: 10)
                    Text(lang.text("Pricing details"))
                    Spacer()
                    if entries.contains(where: \.partial) { Text(lang.text("Partial coverage")) }
                }
                .font(.subheadline).foregroundStyle(.secondary).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if showDetails { priceControls }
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
                    }.font(.callout.weight(.medium))
                    ForEach(entry.estimate?.lines ?? []) { line in
                        HStack(spacing: 8) {
                            Text(verbatim: line.id).lineLimit(1).truncationMode(.middle)
                                .help(Text(verbatim: line.id))
                            Spacer(minLength: 0)
                            Text(lang.tokens(line.tokens, compact: true)).foregroundStyle(.secondary).layoutPriority(1)
                            Text(verbatim: CombinedUsage.usd(line.dollars))
                                .frame(minWidth: 68, alignment: .trailing).layoutPriority(1)
                        }
                        .font(.subheadline).monospacedDigit()
                    }
                    if showDetails, let estimate = entry.estimate, estimate.pricedRequests + estimate.unpricedRequests > 0 {
                        let total = estimate.pricedRequests + estimate.unpricedRequests
                        let coverage = "\(lang.number(estimate.pricedRequests))/\(lang.number(total))"
                        VStack(alignment: .leading, spacing: 3) {
                            Text(lang.text("%@ requests priced", coverage))
                            if let kept = estimate.retained {
                                let tokens = lang.tokens(kept.tokens, compact: true)
                                Text(lang.text("Saved usage · %@", tokens +
                                    (kept.dollars.map { " · " + CombinedUsage.usd($0) } ?? "")))
                                    .help(lang.text("Usage from moved or deleted conversations is kept on this Mac without message text. Restored requests count once."))
                            }
                            let unlabeled = estimate.unlabeledTokens ?? 0
                            if unlabeled > 0 {
                                Text(lang.text("No model recorded for %@", lang.tokens(unlabeled, compact: true)))
                            }
                            if estimate.unknownModelTokens > unlabeled {
                                Text(lang.text("No model rate for %@", lang.tokens(estimate.unknownModelTokens - unlabeled, compact: true)))
                            }
                            let missing = estimate.unpricedTokens - estimate.unknownModelTokens
                            if missing > 0 {
                                Text(lang.text("Incomplete breakdown for %@", lang.tokens(missing, compact: true)))
                            }
                        }
                        .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                    }
                    if showDetails && entry.estimateIncomplete {
                        Text(lang.text("Local records are incomplete.")).font(.subheadline).foregroundStyle(.secondary)
                    }
                    if entry.historySaveFailed == true {
                        Text(lang.text("Couldn’t save some usage locally. Keep the original conversations."))
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var priceControls: some View {
        let updates = store.priceUpdates
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                if let edition, edition.revision > 0 {
                    Text(lang.text("Price list · %@", edition.published)).monospacedDigit()
                } else {
                    Text(lang.text("Price list unavailable"))
                }
                Spacer(minLength: 0)
                Button { store.checkAPIPrices() } label: {
                    HStack(spacing: 6) {
                        RefreshGlyph(placement: .menu).foregroundStyle(.secondary)
                        Text(lang.text(updates.checking ? "Checking…" : "Check prices"))
                    }
                }
                .buttonStyle(InlineActionStyle(inset: 5))
                .disabled(updates.checking)
            }
            .font(.subheadline)
            .help(lang.text("Last 30 local days, including today. Input, caching and output use standard text API rates on the usage date, or base rates where history is unavailable. Your bill may differ."))
            if let notice {
                Text(notice).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var notice: String? {
        switch store.priceUpdates.result {
        case .current: return lang.text("Prices are up to date.")
        case .updated: return lang.text("Prices updated.")
        case .unavailable: return lang.text("Couldn’t check prices. Using local rates.")
        case .rejected: return lang.text("Price list not verified. Keeping local rates.")
        case .saveFailed: return lang.text("Couldn’t save the new price list. Keeping local rates.")
        case nil: return nil
        }
    }
}
