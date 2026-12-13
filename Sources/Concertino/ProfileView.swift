import SwiftUI
import ConcertinoCore

struct ProfileView: View {
    @Environment(\.self) private var environment
    @Environment(\.appLanguage) private var lang
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let agent: Agent
    var availableWidth: CGFloat = 0
    @EnvironmentObject private var store: AppStore
    @ViewState private var showRecentSessions = false
    @ViewState private var hoveredHour: Int?
    @ViewState private var selectedHour: Int?
    @FocusState private var focusedHour: Int?

    private var twoColumns: Bool { availableWidth >= DesignTokens.profileTwoColumnBreakpoint }

    var body: some View {
        DetailScrollView {
            if let profile = store.library.profiles[agent] {
                let now = store.library.refreshed
                let tint = store.profileColor(for: agent).chartTint(in: environment)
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

                    // Row 1: Token rhythm and remaining quota
                    bentoRow {
                        tokenMetricsCard(now: now, tint: tint)
                    } right: {
                        usageWindowsCard(tint: tint)
                    }

                    // Row 2: 52-Week Activity Heatmap
                    SectionCard {
                        let initialGridWidth = availableWidth > 0
                            ? max(200, min(availableWidth, DesignTokens.profileMaxWidth) - DetailLayout.pageInset * 2 - DesignTokens.cardPadding * 2)
                            : nil
                        TokenActivityGrid(
                            activity: store.activity[agent] ?? TokenActivity(asOf: now),
                            tint: tint,
                            initialWidth: initialGridWidth
                        )
                    }

                    SectionCard {
                        if twoColumns {
                            HStack(alignment: .top, spacing: 20) {
                                sessionsUsage(profile, recent: recent, tint: tint)
                                Hairline(axis: .vertical)
                                projectUsage(profile)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                        } else {
                            VStack(spacing: 12) {
                                sessionsUsage(profile, recent: recent, tint: tint)
                                Hairline()
                                projectUsage(profile)
                            }
                        }
                    }

                    bentoRow {
                        tokenBreakdownCard(profile: profile, tint: tint)
                    } right: {
                        hourlyRhythmCard(profile: profile, tint: tint)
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

    @ViewBuilder
    private func bentoRow<Left: View, Right: View>(
        @ViewBuilder left: () -> Left,
        @ViewBuilder right: () -> Right
    ) -> some View {
        if twoColumns {
            HStack(alignment: .top, spacing: 14) {
                left()
                right()
            }
            .fixedSize(horizontal: false, vertical: true)
        } else {
            left()
            right()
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
        .frame(height: 34)
    }

    // MARK: - Row 1: Today/7d and remaining quota

    private func tokenMetricsCard(now: Date, tint: Color) -> some View {
        SectionCard(accentTint: tint) {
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
                    maxHeight: twoColumns ? 66 : 48, spacing: 8, showDayLabels: true, interactive: true
                )
                .padding(.top, 12)
                Spacer(minLength: 0)
                if let entry {
                    Hairline()
                    HStack(spacing: 6) {
                        Text(lang.text("7-day API equivalent"))
                        Spacer(minLength: 0)
                        if entry.dollars != nil, entry.partial {
                            Text(lang.text("Partial"))
                        }
                        Text(verbatim: CombinedUsage.approximateUSD(entry.dollars)).monospacedDigit().foregroundStyle(.primary)
                    }.font(.subheadline).foregroundStyle(.secondary)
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
        let cached = store.usesCachedQuota(for: agent)
        let refreshing = (agent == .antigravity && store.refreshingGeminiQuota) || (agent == .codex && store.refreshingCodexQuota)
        let displayed = windows.compactMap { minutes in quotas.first { $0.minutes == minutes } }

        return SectionCard(accentTint: tint) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    CardIcon(kind: .windows, color: tint)
                    Text(lang.text("Remaining quota")).font(.headline).lineLimit(1)
                    if refreshing { ProgressView().controlSize(.mini) }
                    Spacer(minLength: 6)
                }

                // Center the group between header and footer, keeping both rings on one baseline.
                HStack(alignment: .top, spacing: 10) {
                    ForEach(windows, id: \.self) { minutes in
                        let quota = displayed.first { $0.minutes == minutes }
                        VStack(spacing: 10) {
                            QuotaRingTile(
                                label: lang.quotaWindow(minutes), quota: quota, tint: tint, now: now,
                                cached: cached, diameter: 60, lineWidth: 6.5, labelSpacing: 9
                            )
                            if let quota {
                                QuotaOutlook(quota: quota, now: now, cached: cached)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .top)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.top, twoColumns ? 9 : 19)
                .padding(.bottom, twoColumns ? 6 : 16)

                if let latest = displayed.max(by: { $0.observed < $1.observed }) {
                    let recorded = displayed.allSatisfy { $0.hasEnded(at: now) || $0.isLastKnown(at: now, cached: cached) }
                    Hairline()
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

    // MARK: - Row 3: Top Sessions (7d) / Recent + Usage by Project (7d)

    private func sessionsUsage(_ profile: Profile, recent: [Session], tint: Color) -> some View {
        let top = profile.topSessions.compactMap { item -> (summary: SessionUsageSummary, session: Session)? in
            guard let session = store.sessionsByID[item.sessionID] else { return nil }
            return (item, session)
        }
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                CardIcon(kind: .recent, color: tint)
                Text(lang.text("Sessions")).font(.headline)
                Spacer(minLength: 6)
                modeChip(title: lang.text("Top"), selected: !showRecentSessions) { showRecentSessions = false }
                    .help(lang.text("Top sessions") + " · " + lang.text("Last 7 Days"))
                modeChip(title: lang.text("Recent"), selected: showRecentSessions) { showRecentSessions = true }
                    .help(lang.text("Recent sessions"))
            }
            .frame(height: 24).padding(.bottom, 6)

            if showRecentSessions {
                if recent.isEmpty { emptyHint("No matching sessions") }
                ForEach(recent) { session in
                    sessionUsageRow(session, summary: nil, total: profile.recordedWeekTokens)
                }
            } else if top.isEmpty {
                emptyWeeklyUsage(profile)
            } else {
                ForEach(top, id: \.summary.id) { item in
                    sessionUsageRow(item.session, summary: item.summary, total: profile.recordedWeekTokens)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sessionUsageRow(_ session: Session, summary: SessionUsageSummary?, total: Int) -> some View {
        let title = session.title == "Untitled session" ? lang.text("Untitled session") : session.title
        let project = session.roots.first.map(store.projectLabel(for:))
        let linked = summary == nil && !store.linked(to: session).isEmpty
        let turns = summary.map { lang.text($0.turns == 1 ? "%@ turn" : "%@ turns", lang.number($0.turns)) }
        let detail = [project, turns, linked ? lang.text("Linked") : nil].compactMap { $0 }.joined(separator: " · ")
        return Button { store.show(session, fromProfile: true) } label: {
            HStack(spacing: 7) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 7) {
                        Text(verbatim: title)
                        if let project { Text(verbatim: project).font(.subheadline).foregroundStyle(.secondary) }
                    }.fixedSize()
                    Text(verbatim: title)
                }
                if linked {
                    Image(systemName: "link").font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if let summary {
                    usageAmount(summary.tokens, total: total)
                } else {
                    Text(lang.timestamp(session.updated)).font(.subheadline).foregroundStyle(.secondary).fixedSize()
                }
            }
            .modifier(UsageRow())
        }
        .buttonStyle(DetailRowStyle())
        .accessibilityLabel([title, detail].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityValue(summary.map { lang.tokens($0.tokens) + ", " + lang.usageShare($0.tokens, total: total) }
                            ?? lang.timestamp(session.updated))
        .help([title, detail, summary.map { lang.tokens($0.tokens) }].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n"))
    }

    private func projectUsage(_ profile: Profile) -> some View {
        let shown = profile.projectTokens.filter { $0.value > 0 }.sorted { $0.value > $1.value }.prefix(5)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                CardIcon(kind: .projects, color: AppPalette.emerald)
                Text(lang.text("Usage by project")).font(.headline).lineLimit(1)
                Spacer()
                Text(lang.text("Last 7 Days")).font(.subheadline).foregroundStyle(.secondary)
            }
            .frame(height: 24).padding(.bottom, 6)

            if shown.isEmpty { emptyWeeklyUsage(profile) }
            ForEach(shown, id: \.key) { bucket, tokens in
                let project = bucket.path.flatMap { store.projectsByPath[$0] }
                let name = bucket.path.map(store.projectLabel(for:))
                    ?? lang.text(bucket == .chats ? "Chats" : "Unidentified")
                Button {
                    if bucket == .chats { store.select(.chats, recordHistory: true) }
                    else if let project { store.select(.project(project.path), recordHistory: true) }
                } label: {
                    HStack(spacing: 7) {
                        Text(verbatim: name).truncationMode(.middle)
                        if bucket.path.map(store.isProjectConnected) == true {
                            Circle().fill(AppPalette.emerald).frame(width: 5, height: 5)
                                .accessibilityLabel(lang.text("Connected"))
                        }
                        Spacer(minLength: 0)
                        usageAmount(tokens, total: profile.recordedWeekTokens)
                    }
                    .modifier(UsageRow())
                }
                .buttonStyle(DetailRowStyle())
                .disabled(bucket != .chats && project == nil)
                .help((bucket.path.map(displayPath) ?? name) + "\n" + lang.tokens(tokens))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private struct UsageRow: ViewModifier {
        func body(content: Content) -> some View {
            content.font(.callout).lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                .padding(.horizontal, 5)
        }
    }

    private func usageAmount(_ tokens: Int, total: Int) -> some View {
        HStack(spacing: 6) {
            Text(verbatim: compactNumber(tokens)).fontWeight(.medium)
            Text(verbatim: lang.usageShare(tokens, total: total))
                .font(.subheadline).foregroundStyle(.secondary)
                .frame(minWidth: 35, alignment: .trailing)
        }
        .monospacedDigit().fixedSize()
    }

    // MARK: - Row 4: Token Breakdown & Models + 24-Hour Activity Rhythm

    private func tokenBreakdownCard(profile: Profile, tint: Color) -> some View {
        let breakdown = profile.breakdown
        let models = profile.modelTokens.filter { $0.value > 0 }.sorted { $0.value > $1.value }

        return SectionCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    CardIcon(kind: .breakdown, color: AppPalette.iris)
                    Text(lang.text("Token breakdown")).font(.headline).lineLimit(1)
                    Spacer(minLength: 6)
                    if let hitRate = breakdown.cacheHitRate {
                        SummaryLabel(
                            text: lang.text("Cache hit %@", lang.percent(hitRate * 100)),
                            dot: AppPalette.emerald
                        )
                    }
                }

                if breakdown.total > 0 {
                    let t = Double(breakdown.total)
                    GeometryReader { geo in
                        let w = max(0, geo.size.width - 4)
                        HStack(spacing: 2) {
                            if breakdown.cached > 0 {
                                Capsule().fill(AppPalette.emerald)
                                    .frame(width: max(4, w * CGFloat(Double(breakdown.cached) / t)))
                            }
                            if breakdown.input > 0 {
                                Capsule().fill(AppPalette.cobalt)
                                    .frame(width: max(4, w * CGFloat(Double(breakdown.input) / t)))
                            }
                            if breakdown.output > 0 {
                                Capsule().fill(AppPalette.iris)
                                    .frame(width: max(4, w * CGFloat(Double(breakdown.output) / t)))
                            }
                        }
                    }
                    .frame(height: 8)

                    HStack(spacing: 14) {
                        breakdownLegend("Cached", count: breakdown.cached, color: AppPalette.emerald)
                        breakdownLegend("Input", count: breakdown.input, color: AppPalette.cobalt)
                        breakdownLegend("Output", count: breakdown.output, color: AppPalette.iris)
                    }
                } else {
                    emptyWeeklyUsage(profile, breakdown: true)
                }

                if !models.isEmpty {
                    Hairline()
                    VStack(alignment: .leading, spacing: 6) {
                        Text(lang.text("Models")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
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
        let hours = profile.hourlyTokens.count == 24 ? profile.hourlyTokens : Array(repeating: 0, count: 24)
        let total = max(1, hours.reduce(0, +))
        let peakVal = hours.max() ?? 0
        let peakHour = peakVal > 0 ? hours.firstIndex(of: peakVal) : nil
        let activeHour = hoveredHour ?? focusedHour ?? selectedHour

        return SectionCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    CardIcon(kind: .rhythm, color: AppPalette.ocean)
                    Text(lang.text("Hourly rhythm")).font(.headline).lineLimit(1)
                    Spacer(minLength: 6)
                    if let hour = activeHour, hours.indices.contains(hour) {
                        let count = hours[hour]
                        HStack(spacing: 4) {
                            Text(verbatim: hourRange(hour))
                                .foregroundStyle(.secondary)
                            Text(verbatim: compactNumber(count))
                                .fontWeight(.semibold).foregroundStyle(.primary)
                            if count > 0 {
                                Text(verbatim: "(\(lang.usageShare(count, total: total)))")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .font(.caption2).monospacedDigit().lineLimit(1)
                    } else if let peakHour {
                        Text(lang.text("Peak %@", String(format: "%02d:00", peakHour)))
                            .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                    }
                }

                if peakVal == 0 {
                    emptyWeeklyUsage(profile)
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
                                .accessibilityValue(lang.tokens(count))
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

    private func modeChip(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : AppMotion.interactive) { action() }
        } label: {
            Text(verbatim: title)
                .font(.callout.weight(selected ? .medium : .regular))
                .foregroundStyle(selected ? .primary : .secondary)
                .padding(.horizontal, 3).frame(minHeight: 24)
        }
        .buttonStyle(DetailRowStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func breakdownLegend(_ label: String, count: Int, color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            VStack(alignment: .leading, spacing: 1) {
                Text(lang.text(label)).font(.subheadline).foregroundStyle(.secondary)
                Text(verbatim: compactNumber(count)).font(.caption.weight(.semibold)).foregroundStyle(.primary).monospacedDigit()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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

    private func hourRange(_ hour: Int) -> String {
        String(format: "%02d:00–%02d:59", hour, hour)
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
                    .font(.system(size: reading.lowerBound ? 20 : 26, weight: .semibold, design: .rounded))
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
