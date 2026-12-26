import SwiftUI
import ConcertinoCore

/// Key for the three categories. The bar below shows the actual proportions.
struct TokenBreakdownGlyph: View {
    let cached: Color
    let input: Color
    let output: Color

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let stroke = StrokeStyle(lineWidth: 1.3, lineCap: .round, lineJoin: .round)
            let radius = min(center.x, center.y) - stroke.lineWidth / 2
            // Each sector owns one spoke so the dividers stay a single stroke wide.
            for (start, end, color) in [(90, 270, cached), (-90, 0, input), (0, 90, output)] {
                var path = Path()
                path.addArc(center: center, radius: radius, startAngle: .degrees(Double(start)),
                            endAngle: .degrees(Double(end)), clockwise: false)
                path.addLine(to: center)
                context.stroke(path, with: .color(color), style: stroke)
            }
        }
        .frame(width: 14, height: 14)
        .frame(width: RailGlyph.side, height: RailGlyph.side)
        .accessibilityHidden(true)
    }
}

struct ProfileView: View {
    @Environment(\.detailLayout) private var pageLayout
    @Environment(\.colorScheme) private var scheme
    @Environment(\.appLanguage) private var lang
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let agent: Agent
    var availableWidth: CGFloat = 0
    @EnvironmentObject private var store: AppStore
    private enum Ranking: String, CaseIterable {
        case sessions = "Top sessions", projects = "Top projects", recent = "Recent sessions"

        static let headerHeight: CGFloat = 33
        static let rowHeight: CGFloat = 27
    }
    @ViewState private var ranking = Ranking.sessions
    @ViewState private var hoveredHour: Int?
    @ViewState private var selectedHour: Int?
    @FocusState private var focusedHour: Int?

    private var twoColumns: Bool { availableWidth >= DesignTokens.profileTwoColumnBreakpoint }
    private var threeColumns: Bool { availableWidth >= DesignTokens.profileThreeColumnBreakpoint }
    private var rankingWidth: CGFloat {
        let width = DetailLayout.contentWidth(in: availableWidth)
        return threeColumns ? ((width - pageLayout.gap) * 0.57).rounded() : width
    }

    var body: some View {
        DetailScrollView {
            if let profile = store.library.profiles[agent] {
                let now = store.library.refreshed
                let tint = store.profileMark(for: .agent(agent), in: scheme)
                let projects = store.projectsByAgent[agent] ?? []
                let recent = store.recentSessionsByAgent[agent] ?? []

                VStack(alignment: .leading, spacing: pageLayout.gap) {
                    headerBar(profile: profile, projectCount: projects.count, tint: tint)

                    if !profile.available {
                        SectionCard {
                            Label(lang.text("No local session index is available for this agent."), systemImage: "tray")
                                .foregroundStyle(.secondary)
                        }
                    }

                    let metrics = twoColumns ? AnyLayout(HStackLayout(alignment: .top, spacing: pageLayout.gap))
                                             : AnyLayout(VStackLayout(spacing: pageLayout.gap))
                    metrics {
                        tokenMetricsCard(now: now, tint: tint)
                        TimelineView(.everyMinute) { _ in
                            usageWindowsCard(tint: tint, now: Date())
                        }
                        if threeColumns { hourlyRhythmCard(profile: profile, tint: tint) }
                    }
                    .fixedSize(horizontal: false, vertical: true)

                    SectionCard {
                        let initialGridWidth = availableWidth > 0
                            ? max(200, DetailLayout.cardContentWidth(in: availableWidth))
                            : nil
                        TokenActivityGrid(
                            activity: store.activity[agent] ?? TokenActivity(asOf: now),
                            tint: tint,
                            style: store.activityChartStyle,
                            initialWidth: initialGridWidth
                        )
                    }

                    // A wide table otherwise leaves a long gap between a
                    // conversation title and its numbers. Keep related data in view.
                    if !threeColumns { rankings(profile, recent: recent) }
                    metrics {
                        if threeColumns {
                            rankings(profile, recent: recent).frame(width: rankingWidth)
                        }
                        tokenBreakdownCard(profile: profile)
                        if !threeColumns { hourlyRhythmCard(profile: profile, tint: tint) }
                    }
                    .fixedSize(horizontal: false, vertical: true)

                    incompleteCard(profile)
                }
                .frame(maxWidth: pageLayout.dashboardWidth, alignment: .leading)
                .padding(.horizontal, DetailLayout.pageInset)
                .padding(.top, pageLayout.topInset)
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
        HStack(alignment: .center, spacing: 10) {
            DetailPageTitle(title: agent.name, agent: agent)
            Spacer(minLength: 8)
            if availableWidth >= 520 {
                SummaryLabel(
                    text: "\(lang.sessionCount(profile.sessions))  ·  \(lang.currentProjectCount(projectCount))",
                    dot: tint
                )
            }
        }
        .frame(height: DetailLayout.pageTitleHeight)
    }

    // MARK: - Row 1: Today/7d and remaining quota

    @ViewState private var showEstimate = false

    private func tokenMetricsCard(now: Date, tint: Color) -> some View {
        SectionCard {
            let entry = store.combinedUsage.entries.first { $0.id == agent }
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 18) {
                    metric(entry?.today, label: "Today", since: Calendar.current.startOfDay(for: now), through: now)
                    Hairline(axis: .vertical).frame(height: 42)
                    metric(entry?.week, label: "Last 7 Days", since: store.combinedUsage.period.lowerBound, through: now)
                }

                // Anchor the chart to the totals even when the adjacent forecast wraps.
                SevenDayBarChart(
                    intervals: entry?.intervals ?? [], tint: tint, barWidth: nil,
                    maxHeight: twoColumns ? 78 : 60, spacing: 8, showDayLabels: true, interactive: true
                )
                // Leave room for a wrapped forecast in the adjacent card without moving the chart footer.
                Spacer(minLength: twoColumns ? 12 : 0)
                if let entry {
                    Button { showEstimate.toggle() } label: {
                        HStack(spacing: 6) {
                            Text(lang.text("30-day API equivalent"))
                            Spacer(minLength: 0)
                            if entry.dollars != nil, entry.partial {
                                Text(lang.text("Partial"))
                            }
                            Text(verbatim: CombinedUsage.approximateUSD(entry.dollars)).monospacedDigit().foregroundStyle(.primary)
                        }
                        .font(.subheadline).foregroundStyle(.secondary)
                        .padding(.horizontal, 6).padding(.vertical, 4)
                    }
                    .buttonStyle(DetailRowStyle()).padding(.horizontal, -6).padding(.vertical, -4)
                    .help(lang.text("API estimate by model"))
                    .popover(isPresented: $showEstimate) {
                        APIEstimateDetails(usage: store.combinedUsage, entry: entry)
                    }
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func usageWindowsCard(tint: Color, now: Date) -> some View {
        let quotas = store.readings(for: agent, at: now)
        let windows = agent.usageWindowMinutes(for: quotas)
        let cached = store.usesCachedQuota(for: agent)
        let refreshing = (agent == .antigravity && store.refreshingGeminiQuota) || (agent == .codex && store.refreshingCodexQuota)
        let displayed = windows.compactMap { minutes in quotas.first { $0.minutes == minutes } }

        return SectionCard {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    CardIcon(kind: .windows, color: tint)
                    Text(lang.text("Remaining quota")).font(AppTypography.sectionTitle).lineLimit(1)
                    if refreshing { ProgressView().controlSize(.mini) }
                    Spacer(minLength: 6)
                }

                // Center the group between header and footer, keeping both rings on one baseline.
                HStack(alignment: .top, spacing: 16) {
                    ForEach(windows, id: \.self) { minutes in
                        let quota = displayed.first { $0.minutes == minutes }
                        let outlook = quota.map { store.forecast($0, for: agent, at: now) }
                        VStack(spacing: 6) {
                            QuotaRingTile(
                                label: lang.quotaWindow(minutes), quota: quota, tint: tint, now: now,
                                cached: cached, outlook: outlook, diameter: 60, lineWidth: 6.5, labelSpacing: 11
                            )
                            if let quota, let outlook {
                                QuotaOutlook(quota: quota, now: now, outlook: outlook)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .top)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.vertical, twoColumns ? 8 : 18)

                if let latest = displayed.max(by: { $0.observed < $1.observed }) {
                    let recorded = displayed.allSatisfy { $0.hasEnded(at: now) || $0.isLastKnown(at: now, cached: cached) }
                    HStack(spacing: 8) {
                        Text(verbatim: latest.displayGroup.isEmpty ? agent.name : latest.displayGroup)
                            .lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 6)
                        Text(lang.text(recorded ? "Last recorded %@" : "Updated %@", lang.timestamp(latest.observed)))
                            .monospacedDigit().lineLimit(1).fixedSize(horizontal: true, vertical: false)
                    }
                    .font(.subheadline).foregroundStyle(.secondary)
                    .padding(.top, 12)
                    .help(latest.observationLabel(in: lang))
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    // MARK: - Usage rankings

    private func rankings(_ profile: Profile, recent: [Session]) -> some View {
        let top = profile.topSessions.compactMap { item -> (summary: SessionUsageSummary, session: Session)? in
            guard let session = store.sessionsByID[item.sessionID] else { return nil }
            return (item, session)
        }
        let projects = profile.projectTokens.filter { $0.value > 0 }.sorted { $0.value > $1.value }.prefix(5)
        let total = profile.recordedWeekTokens
        let rowCount = max(top.count, projects.count, recent.count)
        let hasRows = switch ranking {
        case .sessions: !top.isEmpty
        case .projects: !projects.isEmpty
        case .recent: !recent.isEmpty
        }

        return SectionCard(padding: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 1) {
                    ForEach(Ranking.allCases, id: \.self) { mode in
                        ChartModeButton(title: lang.text(mode.rawValue), selected: ranking == mode) {
                            withAnimation(reduceMotion ? nil : AppMotion.interactive) { ranking = mode }
                        }
                    }
                    Spacer(minLength: 0)
                    if ranking != .recent, rankingWidth >= 462 {
                        Text(lang.text("Last 7 Days")).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
                .padding(.vertical, 5)
                if rowCount > 0 { Hairline() }
                VStack(alignment: .leading, spacing: 0) {
                    if hasRows {
                        rankingColumns(title: lang.text(ranking == .projects ? "Project" : "Session"),
                                       project: lang.text("Project"), amount: lang.text("Tokens"),
                                       share: lang.text("Share"), timestamp: lang.text("Updated"), header: true)
                    }
                    switch ranking {
                    case .sessions:
                        if top.isEmpty { emptyWeeklyUsage(profile) }
                        ForEach(top, id: \.summary.id) { item in
                            sessionUsageRow(item.session, summary: item.summary, total: total)
                        }
                    case .recent:
                        if recent.isEmpty { emptyHint("No matching sessions") }
                        ForEach(recent) { session in
                            sessionUsageRow(session, summary: nil, total: total)
                        }
                    case .projects:
                        if projects.isEmpty { emptyWeeklyUsage(profile) }
                        ForEach(projects, id: \.key) { bucket, tokens in
                            let project = bucket.path.flatMap { store.projectsByPath[$0] }
                            let name = bucket.path.map(store.projectLabel(for:))
                                ?? lang.text(bucket == .chats ? "Standalone" : "Unidentified")
                            Button {
                                if bucket == .chats { store.select(.chats, recordHistory: true) }
                                else if let project { store.select(.project(project.path), recordHistory: true) }
                            } label: {
                                rankingColumns(title: name, amount: compactNumber(tokens),
                                               share: lang.usageShare(tokens, total: total),
                                               connected: bucket.path.map(store.isProjectConnected) == true)
                            }
                            .buttonStyle(DetailRowStyle())
                            .disabled(bucket != .chats && project == nil)
                            .help((bucket.path.map(displayPath) ?? name) + "\n" + lang.tokens(tokens))
                        }
                    }
                }
                // Reserve only the longest populated tab. Empty libraries stay compact.
                .frame(minHeight: rowCount > 0 ? Ranking.headerHeight + CGFloat(rowCount) * Ranking.rowHeight : nil,
                       alignment: hasRows ? .topLeading : .leading)
            }
            .padding(.horizontal, DesignTokens.cardPadding)
            .padding(.bottom, DesignTokens.cardPadding)
            .frame(maxHeight: threeColumns ? .infinity : nil, alignment: .top)
        }
    }

    private func sessionUsageRow(_ session: Session, summary: SessionUsageSummary?, total: Int) -> some View {
        let title = session.title == "Untitled session" ? lang.text("Untitled session") : session.title
        let project = session.roots.first.map(store.projectLabel(for:)) ?? lang.text(session.isProjectless ? "Standalone" : "Unidentified")
        let linked = summary == nil && !store.linked(to: session).isEmpty
        let turns = summary.map { lang.text($0.turns == 1 ? "%@ turn" : "%@ turns", lang.number($0.turns)) }
        let detail = [project, turns, linked ? lang.text("Linked") : nil].compactMap { $0 }.joined(separator: " · ")
        return Button { store.show(session, fromProfile: true) } label: {
            rankingColumns(title: title, project: project, amount: summary.map { compactNumber($0.tokens) } ?? "",
                           share: summary.map { lang.usageShare($0.tokens, total: total) } ?? "",
                           timestamp: lang.timestamp(session.updated), linked: linked)
        }
        .buttonStyle(DetailRowStyle())
        .accessibilityLabel(title + ", " + detail)
        .accessibilityValue(summary.map { lang.tokens($0.tokens) + ", " + lang.usageShare($0.tokens, total: total) }
                            ?? lang.timestamp(session.updated))
        .help([title, detail, summary.map { lang.tokens($0.tokens) }].compactMap { $0 }.joined(separator: "\n"))
    }

    private func rankingColumns(title: String, project: String = "", amount: String, share: String,
                                timestamp: String = "", header: Bool = false, linked: Bool = false,
                                connected: Bool = false) -> some View {
        let compact = rankingWidth < 620
        let amountWidth: CGFloat = compact ? 70 : 88
        let shareWidth: CGFloat = compact ? 45 : 60
        let gap: CGFloat = compact ? 8 : 16
        return HStack(spacing: gap) {
            HStack(spacing: 6) {
                Text(verbatim: title)
                if linked { Image(systemName: "link").font(.caption).foregroundStyle(.secondary) }
                if connected {
                    Circle().fill(AppPalette.emerald).frame(width: 5, height: 5)
                        .accessibilityLabel(lang.text("Connected"))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if ranking != .projects {
                Text(verbatim: project).truncationMode(project.contains("/") ? .middle : .tail).foregroundStyle(.secondary)
                    .frame(width: min(220, max(82, rankingWidth * 0.21)), alignment: .leading)
            }
            if ranking == .recent {
                Text(verbatim: timestamp).foregroundStyle(.secondary).minimumScaleFactor(0.86)
                    .frame(width: amountWidth + gap + shareWidth, alignment: .trailing)
            } else {
                Text(verbatim: amount).monospacedDigit()
                    .frame(width: amountWidth, alignment: .trailing)
                Text(verbatim: share).foregroundStyle(.secondary).monospacedDigit()
                    .frame(width: shareWidth, alignment: .trailing)
            }
        }
        .lineLimit(1)
        .font(header ? .subheadline : .callout)
        .foregroundStyle(header ? .secondary : .primary)
        .padding(.top, header ? 4 : 0)
        .frame(height: header ? Ranking.headerHeight : Ranking.rowHeight)
        .padding(.horizontal, 3)
    }

    private func usageAmount(_ tokens: Int, total: Int) -> some View {
        HStack(spacing: 6) {
            Text(verbatim: compactNumber(tokens))
            Text(verbatim: lang.usageShare(tokens, total: total))
                .font(.subheadline).foregroundStyle(.secondary)
                .frame(minWidth: 35, alignment: .trailing)
        }
        .monospacedDigit().fixedSize()
    }

    // MARK: - Token breakdown, models and hourly activity

    private func tokenBreakdownCard(profile: Profile) -> some View {
        let breakdown = profile.breakdown
        let models = profile.modelTokens.filter { $0.value > 0 }.sorted { $0.value > $1.value }
        let items = [
            ("Cached", breakdown.cached, AppPalette.emerald),
            ("Input", breakdown.input, AppPalette.cobalt),
            ("Output", breakdown.output, AppPalette.amber)
        ]

        return SectionCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    TokenBreakdownGlyph(cached: items[0].2, input: items[1].2, output: items[2].2)
                    Text(lang.text("Token breakdown")).font(AppTypography.sectionTitle).lineLimit(1)
                    Spacer(minLength: 6)
                    if let hitRate = breakdown.cacheHitRate {
                        SummaryLabel(
                            text: lang.text("Cache hit %@", lang.percent(hitRate * 100)),
                            dot: AppPalette.emerald
                        )
                    }
                }

                if breakdown.total > 0 {
                    Canvas { context, size in
                        let widths = Self.segmentWidths(counts: items.map(\.1), width: size.width)
                        var origin = CGFloat.zero
                        for (index, length) in widths.enumerated() where length > 0 {
                            let rect = CGRect(x: origin, y: 0, width: length, height: size.height)
                            context.fill(Path(roundedRect: rect, cornerRadius: min(length, size.height) / 2),
                                         with: .color(items[index].2))
                            origin += length + 2
                        }
                    }
                    .frame(height: 8).accessibilityHidden(true)

                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 14) {
                            ForEach(items.indices, id: \.self) { index in
                                let item = items[index]
                                if index > 0 { Divider().frame(height: 13) }
                                breakdownLegend(item.0, count: item.1, color: item.2).fixedSize()
                            }
                        }
                        .fixedSize()
                        HStack(alignment: .top, spacing: 8) {
                            ForEach(items.indices, id: \.self) { index in
                                let item = items[index]
                                breakdownLegend(item.0, count: item.1, color: item.2, stacked: true)
                                    .frame(maxWidth: .infinity, alignment: .center)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                } else {
                    emptyWeeklyUsage(profile, breakdown: true)
                }

                if !models.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(lang.text("Models"))
                            Spacer()
                            Text(lang.text("Last 7 Days"))
                        }.font(.caption).foregroundStyle(.secondary)
                        ForEach(Array(models.prefix(4)), id: \.key) { model, tokens in
                            HStack(spacing: 8) {
                                Text(verbatim: model).font(.callout).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 6)
                                usageAmount(tokens, total: profile.recordedWeekTokens)
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    private func hourlyRhythmCard(profile: Profile, tint: Color) -> some View {
        let hours = profile.todayHourlyTokens.count == 24 ? profile.todayHourlyTokens : Array(repeating: 0, count: 24)
        let total = max(1, hours.reduce(0, +))
        let peakVal = hours.max() ?? 0
        let peakHour = peakVal > 0 ? hours.firstIndex(of: peakVal) : nil
        let activeHour = hoveredHour ?? focusedHour ?? selectedHour

        return SectionCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    CardIcon(kind: .rhythm, color: tint)
                    ViewThatFits(in: .horizontal) {
                        Text(lang.text("Today’s hourly usage")).fixedSize()
                        Text(lang.text("Today")).fixedSize()
                    }
                    .font(AppTypography.sectionTitle)
                    .help(TimeZone.current.identifier)
                    .accessibilityLabel(lang.text("Today’s hourly usage"))
                    Spacer(minLength: 6)
                    if let hour = activeHour, hours.indices.contains(hour) {
                        let count = hours[hour]
                        HStack(spacing: 4) {
                            Text(verbatim: hourRange(hour))
                                .foregroundStyle(.secondary)
                            Text(verbatim: compactNumber(count))
                                .fontWeight(.medium).foregroundStyle(.primary)
                            if count > 0 {
                                Text(verbatim: "(\(lang.usageShare(count, total: total)))")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .font(.caption2).monospacedDigit().lineLimit(1)
                        .layoutPriority(1)
                    } else if let peakHour {
                        Text(lang.text("Peak %@", String(format: "%02d:00", peakHour)))
                            .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                    }
                }

                if peakVal == 0 {
                    let end = store.library.refreshed
                    let incomplete = profile.hasIncompleteUsage(since: Calendar.current.startOfDay(for: end),
                                                                through: end, includingStart: true)
                    emptyHint(incomplete ? "Usage unavailable" : "No tokens recorded today")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    GeometryReader { geometry in
                        HStack(alignment: .bottom, spacing: 3) {
                            ForEach(0..<24, id: \.self) { hour in
                                let count = hours[hour]
                                let ratio = count == 0 ? 0.08 : max(0.16, CGFloat(count) / CGFloat(peakVal))
                                let isPeak = hour == peakHour
                                let isActive = activeHour == hour
                                let dimmed = activeHour != nil && !isActive

                                Button {
                                    selectedHour = (selectedHour == hour) ? nil : hour
                                } label: {
                                    VStack {
                                        Spacer(minLength: 0)
                                        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                            .fill(
                                                count == 0
                                                    ? Color.primary.opacity(isActive ? 0.16 : 0.07)
                                                    : (isActive
                                                        ? tint
                                                        : (dimmed
                                                            ? tint.opacity(0.22)
                                                            : (isPeak ? tint : tint.opacity(0.45 + 0.4 * Double(ratio)))))
                                            )
                                            .frame(maxWidth: .infinity)
                                            .frame(height: max(4, (geometry.size.height - 4) * ratio))
                                    }
                                    .frame(maxHeight: .infinity)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .focused($focusedHour, equals: hour)
                                .accessibilityLabel(hourRange(hour))
                                .accessibilityValue(hourlyValue(count, total: total))
                                .help(hourlyValue(count, total: total))
                                .accessibilityAddTraits(selectedHour == hour ? .isSelected : [])
                                .onHover { hovering in
                                    if hovering { hoveredHour = hour }
                                    else if hoveredHour == hour { hoveredHour = nil }
                                }
                            }
                        }
                    }
                    .frame(minHeight: 76, maxHeight: .infinity)
                    .onKeyPress(.leftArrow) {
                        guard let hour = focusedHour, hour > 0 else { return .ignored }
                        focusedHour = hour - 1
                        return .handled
                    }
                    .onKeyPress(.rightArrow) {
                        guard let hour = focusedHour, hour < hours.count - 1 else { return .ignored }
                        focusedHour = hour + 1
                        return .handled
                    }
                    .animation(reduceMotion ? nil : AppMotion.hover, value: activeHour)

                    HStack {
                        ForEach(["00", "06", "12", "18", "23"], id: \.self) { mark in
                            if mark != "00" { Spacer() }
                            Text(verbatim: mark).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    // MARK: - Helpers

    /// Give small non-zero segments enough ink without exceeding the track.
    nonisolated static func segmentWidths(counts: [Int], width: CGFloat) -> [CGFloat] {
        let visible = counts.filter { $0 > 0 }.count
        var lengths = Array(repeating: CGFloat.zero, count: counts.count)
        guard visible > 0 else { return lengths }
        var remaining = max(0, width - 2 * CGFloat(visible - 1))
        let minimum = min(4, remaining / CGFloat(visible))
        var total = counts.reduce(CGFloat.zero) { $0 + CGFloat(max(0, $1)) }
        for i in counts.indices.sorted(by: { counts[$0] < counts[$1] }) where counts[i] > 0 {
            lengths[i] = max(minimum, remaining * CGFloat(counts[i]) / total)
            remaining -= lengths[i]
            total -= CGFloat(counts[i])
        }
        return lengths
    }

    private func breakdownLegend(_ label: String, count: Int, color: Color, stacked: Bool = false) -> some View {
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .center, spacing: 3))
                             : AnyLayout(HStackLayout(spacing: 5))
        return layout {
            HStack(spacing: 5) {
                Circle().fill(color).frame(width: 6, height: 6)
                Text(lang.text(label)).foregroundStyle(.secondary)
            }
            Text(verbatim: compactNumber(count)).fontWeight(.medium).monospacedDigit()
        }
        .font(.callout).lineLimit(1)
        .accessibilityElement(children: .combine)
        .help(lang.tokens(count))
    }

    private func emptyHint(_ key: String) -> some View {
        Text(lang.text(key)).font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 8)
    }

    private func emptyWeeklyUsage(_ profile: Profile, breakdown: Bool = false) -> some View {
        emptyHint(Self.emptyWeeklyUsageKey(profile, through: store.library.refreshed, breakdown: breakdown))
    }

    static func emptyWeeklyUsageKey(_ profile: Profile, through now: Date, breakdown: Bool) -> String {
        let since = TokenActivity.lastSevenDays(through: now)[0]
        if breakdown && profile.tokens(since: since, through: now, includingStart: true) > 0 {
            return "Token breakdown unavailable"
        }
        if profile.hasIncompleteUsage(since: since, through: now, includingStart: true) {
            return "Usage unavailable"
        }
        return "No usage in the last 7 days"
    }

    private func hourlyValue(_ count: Int, total: Int) -> String {
        let tokens = lang.tokens(count)
        guard count > 0 else { return tokens }
        return tokens + " · " + lang.text("%@ of today’s tokens", lang.usageShare(count, total: total))
    }

    private func hourRange(_ hour: Int) -> String {
        String(format: "%02d:00-%02d:59", hour, hour)
    }

    private func compactNumber(_ value: Int) -> String {
        value.formatted(.number.notation(.compactName).locale(lang.locale))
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
                    }.font(.subheadline).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func metric(_ value: WindowUsage?, label: String, since start: Date, through now: Date) -> some View {
        let reading = value ?? WindowUsage(combining: [])
        let usage = reading.description(in: lang)

        return VStack(alignment: .leading, spacing: 5) {
            Text(lang.text(label)).font(.subheadline).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(verbatim: reading.compact(in: lang, includeUnit: reading.lowerBound))
                    .font(AppTypography.total(reading.lowerBound ? 20 : 26))
                    .monospacedDigit().lineLimit(1).allowsTightening(true)
                    .minimumScaleFactor(reading.lowerBound ? 0.55 : 0.65)
                if !reading.lowerBound {
                    Text(lang.text(reading.unavailable ? "Unavailable" : "tokens"))
                        .font(.subheadline).foregroundStyle(.secondary)
                        .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                }
            }
            .frame(minHeight: 30, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(reading.unavailable ? lang.text("No local records for this window") : "\(usage) · \(lang.usageDates(start...now))")
        .accessibilityElement(children: .ignore).accessibilityLabel(lang.text("%@ usage", lang.text(label)))
        .accessibilityValue(usage)
    }
}
