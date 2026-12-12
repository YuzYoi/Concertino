import SwiftUI
import ConcertinoCore

struct ProfileView: View {
    @Environment(\.appLanguage) private var lang
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    let agent: Agent
    var availableWidth: CGFloat = 0
    @EnvironmentObject private var store: AppStore
    @ViewState private var showRecentSessions = false
    @ViewState private var showForecastHelp = false
    @ViewState private var hoveredHour: Int?
    @ViewState private var selectedHour: Int?
    @FocusState private var focusedHour: Int?
    @Namespace private var sessionsModeNS

    private var twoColumns: Bool { availableWidth >= DesignTokens.profileTwoColumnBreakpoint }

    var body: some View {
        DetailScrollView {
            if let profile = store.library.profiles[agent] {
                let now = store.library.refreshed
                let tint = store.profileColor(for: agent)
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
                        tokenMetricsCard(profile, now: now, tint: tint)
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

                    // Row 3 & 4: Two independent vertical Bento columns (zero stretched empty voids)
                    if twoColumns {
                        HStack(alignment: .top, spacing: 14) {
                            VStack(spacing: 14) {
                                sessionsUsageCard(profile: profile, recent: recent, tint: tint)
                                tokenBreakdownCard(profile: profile, tint: tint)
                            }
                            .frame(maxWidth: .infinity, alignment: .top)

                            VStack(spacing: 14) {
                                projectUsageCard(profile: profile, projects: projects, tint: tint)
                                hourlyRhythmCard(profile: profile, tint: tint)
                            }
                            .frame(maxWidth: .infinity, alignment: .top)
                        }
                    } else {
                        sessionsUsageCard(profile: profile, recent: recent, tint: tint)
                        projectUsageCard(profile: profile, projects: projects, tint: tint)
                        tokenBreakdownCard(profile: profile, tint: tint)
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

    private func tokenMetricsCard(_ profile: Profile, now: Date, tint: Color) -> some View {
        let activity = store.activity[agent]

        return SectionCard(accentTint: tint) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 18) {
                    metric(profile, label: "Today", since: Calendar.current.startOfDay(for: now),
                           through: now, includingStart: true)
                    Hairline(axis: .vertical).frame(height: 42)
                    metric(profile, label: "Last 7 Days", since: now.addingTimeInterval(-7 * 86_400), through: now)
                }

                if let activity {
                    Spacer(minLength: 0)
                    SevenDayBarChart(
                        activity: activity, tint: tint, barWidth: nil,
                        maxHeight: twoColumns ? 66 : 48, spacing: 8, showDayLabels: true, interactive: true
                    )
                }
                Spacer(minLength: 0)
                if let entry = store.combinedUsage.entries.first(where: { $0.id == agent }) {
                    Hairline()
                    HStack(spacing: 6) {
                        Text(lang.text("7-day API equivalent"))
                        Spacer(minLength: 0)
                        if entry.dollars != nil, entry.partial {
                            Text(lang.text("Partial"))
                        }
                        Text(verbatim: CombinedUsage.approximateUSD(entry.dollars)).monospacedDigit().foregroundStyle(.primary)
                    }.font(.caption).foregroundStyle(.secondary)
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
        let cached = agent == .antigravity ? !store.geminiReportIsLive : store.codexQuotaRefreshFailed
        let refreshing = (agent == .antigravity && store.refreshingGeminiQuota) || (agent == .codex && store.refreshingCodexQuota)
        let displayed = windows.compactMap { minutes in quotas.first { $0.minutes == minutes } }

        return SectionCard(accentTint: tint) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    CardIcon(kind: .windows, color: tint)
                    Text(lang.text("Remaining quota")).font(.headline).lineLimit(1)
                    if refreshing { ProgressView().controlSize(.mini) }
                    Spacer(minLength: 6)
                    Button { showForecastHelp.toggle() } label: {
                        Image(systemName: "info.circle").foregroundStyle(.secondary)
                    }
                    .buttonStyle(InlineActionStyle())
                    .help(lang.text("How the forecast works"))
                    .accessibilityLabel(lang.text("How the forecast works"))
                    .popover(isPresented: $showForecastHelp) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(lang.text("How the forecast works")).font(.headline)
                            Text(lang.text("Each forecast uses the average share of the full quota used per hour or day since this window began. The suggested pace spreads the remaining quota until reset."))
                            Text(lang.text("Large tasks can change the estimate. If both limits apply, watch the one expected to run out first.")).foregroundStyle(.secondary)
                        }
                        .frame(width: 280, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(14)
                    }
                }

                Spacer(minLength: 0)

                HStack(alignment: .top, spacing: 10) {
                    ForEach(windows, id: \.self) { minutes in
                        let quota = displayed.first { $0.minutes == minutes }
                        VStack(spacing: 8) {
                            QuotaRingTile(
                                label: lang.quotaWindow(minutes), quota: quota, tint: tint, now: now,
                                cached: cached, diameter: 60, lineWidth: 6.5
                            )
                            if let quota {
                                QuotaOutlook(quota: quota, now: now, cached: cached)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .top)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .center)

                Spacer(minLength: 0)

                if let latest = displayed.max(by: { $0.observed < $1.observed }) {
                    let recorded = cached || displayed.allSatisfy { $0.hasEnded(at: now) }
                    Hairline()
                    HStack(spacing: 8) {
                        Text(verbatim: latest.displayGroup.isEmpty ? agent.name : latest.displayGroup)
                            .lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 6)
                        Text(lang.text(recorded ? "Last recorded %@" : "Updated %@", lang.timestamp(latest.observed)))
                            .monospacedDigit().lineLimit(1).fixedSize(horizontal: true, vertical: false)
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    .help(latest.observationLabel(in: lang))
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    // MARK: - Row 3: Top Sessions (7d) / Recent + Usage by Project (7d)

    private func sessionsUsageCard(profile: Profile, recent: [Session], tint: Color) -> some View {
        let top = profile.topSessions.compactMap { item -> (summary: SessionUsageSummary, session: Session)? in
            guard let session = store.sessionsByID[item.sessionID] else { return nil }
            return (item, session)
        }
        let peak = max(1, top.first?.summary.tokens ?? 1)

        return SectionCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    CardIcon(kind: showRecentSessions ? .recent : .topSessions, color: tint)
                    Text(lang.text(showRecentSessions ? "Recent sessions" : "Top sessions"))
                        .font(.headline).lineLimit(1)
                    Spacer(minLength: 6)
                    HStack(spacing: 2) {
                        modeChip(title: lang.text("Top"), selected: !showRecentSessions) { showRecentSessions = false }
                        modeChip(title: lang.text("Recent"), selected: showRecentSessions) { showRecentSessions = true }
                    }
                    .padding(2)
                    .background(Surface.innerTile, in: Capsule())
                }

                if showRecentSessions {
                    if recent.isEmpty {
                        emptyHint("No matching sessions")
                    } else {
                        VStack(spacing: 7) {
                            ForEach(recent) { session in recentSessionRow(session) }
                        }
                    }
                } else if top.isEmpty {
                    emptyWeeklyUsage(profile)
                } else {
                    let weekTotal = max(1, profile.recordedWeekTokens)
                    VStack(spacing: 6) {
                        ForEach(top, id: \.summary.id) { item in
                            let projectLabel = item.session.roots.first.map { URL(fileURLWithPath: $0).lastPathComponent }
                            let ratio = CGFloat(item.summary.tokens) / CGFloat(peak)
                            let share = Double(item.summary.tokens) / Double(weekTotal) * 100
                            Button { store.show(item.session, fromProfile: true) } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack(alignment: .center, spacing: 10) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(item.session.title == "Untitled session" ? lang.text("Untitled session") : item.session.title)
                                                .font(.callout.weight(.medium)).foregroundStyle(.primary).lineLimit(1)
                                            HStack(spacing: 5) {
                                                if let projectLabel {
                                                    Text(verbatim: projectLabel).lineLimit(1)
                                                    Text(verbatim: "·")
                                                }
                                                Text(lang.text("%@ turns", lang.number(item.summary.turns))).monospacedDigit()
                                            }
                                            .font(.caption2).foregroundStyle(.secondary)
                                        }
                                        Spacer(minLength: 8)
                                        VStack(alignment: .trailing, spacing: 2) {
                                            Text(verbatim: compactNumber(item.summary.tokens))
                                                .font(.callout.weight(.semibold)).foregroundStyle(.primary).monospacedDigit()
                                            Text(verbatim: lang.percent(share))
                                                .font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                                        }
                                    }
                                    proportionBar(ratio: ratio, tint: tint)
                                }
                                .padding(.horizontal, 10).padding(.vertical, 7.5)
                                .background(Surface.innerTile, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private func projectUsageCard(profile: Profile, projects: [Project], tint: Color) -> some View {
        let entries = profile.projectTokens
            .filter { $0.value > 0 }
            .sorted { $0.value > $1.value }
        let total = max(1, profile.recordedWeekTokens)
        let shown = Array(entries.prefix(5))

        return SectionCard(accentTint: AppPalette.emerald) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    CardIcon(kind: .projects, color: AppPalette.emerald)
                    Text(lang.text("Usage by project")).font(.headline).lineLimit(1)
                    Spacer()
                    Text(lang.text("Last 7 Days")).font(.caption2).foregroundStyle(.tertiary)
                }

                if shown.isEmpty {
                    emptyWeeklyUsage(profile)
                } else {
                    VStack(spacing: 6) {
                        ForEach(shown, id: \.key) { bucket, tokens in
                            let share = Double(tokens) / Double(total)
                            let project = bucket.path.flatMap { store.projectsByPath[$0] }
                            let name = bucket.path.map { project?.name ?? URL(fileURLWithPath: $0).lastPathComponent }
                                ?? lang.text(bucket == .chats ? "Chats" : "Unidentified")
                            let connected = bucket.path.flatMap { store.projectLinks[$0] } == .connected
                            Button {
                                if bucket == .chats { store.select(.chats, recordHistory: true) }
                                else if let project { store.select(.project(project.path), recordHistory: true) }
                            } label: {
                                HStack(alignment: .center, spacing: 12) {
                                    VStack(alignment: .leading, spacing: 6) {
                                        HStack(spacing: 6) {
                                            if connected {
                                                Circle().fill(AppPalette.emerald).frame(width: 6, height: 6)
                                            }
                                            Text(verbatim: name)
                                                .font(.callout.weight(.medium)).foregroundStyle(.primary).lineLimit(1)
                                        }
                                        proportionBar(ratio: CGFloat(share), tint: AppPalette.emerald)
                                    }
                                    VStack(alignment: .trailing, spacing: 2) {
                                        Text(verbatim: compactNumber(tokens))
                                            .font(.callout.weight(.semibold)).foregroundStyle(.primary).monospacedDigit()
                                        Text(verbatim: lang.percent(share * 100))
                                            .font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                                    }
                                    .fixedSize()
                                }
                                .padding(.horizontal, 10).padding(.vertical, 7.5)
                                .background(Surface.innerTile, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(bucket != .chats && project == nil)
                            .help(bucket.path.map(displayPath) ?? name)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Row 4: Token Breakdown & Models + 24-Hour Activity Rhythm

    private func tokenBreakdownCard(profile: Profile, tint: Color) -> some View {
        let breakdown = profile.breakdown
        let models = profile.modelTokens.filter { $0.value > 0 }.sorted { $0.value > $1.value }
        let modelTotal = max(1, profile.recordedWeekTokens)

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
                            let share = Double(tokens) / Double(modelTotal)
                            HStack(spacing: 8) {
                                Text(verbatim: model)
                                    .font(.caption.monospaced()).foregroundStyle(.primary).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 6)
                                Text(verbatim: compactNumber(tokens))
                                    .font(.caption.weight(.medium)).foregroundStyle(.secondary).monospacedDigit()
                                Text(verbatim: lang.percent(share * 100))
                                    .font(.caption2).foregroundStyle(.tertiary).monospacedDigit()
                                    .frame(width: 34, alignment: .trailing)
                            }
                        }
                    }
                }
            }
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
                        let share = Double(count) / Double(total) * 100
                        HStack(spacing: 4) {
                            Text(verbatim: hourRange(hour))
                                .foregroundStyle(.secondary)
                            Text(verbatim: compactNumber(count))
                                .fontWeight(.semibold).foregroundStyle(.primary)
                            if count > 0 {
                                Text(verbatim: "(\(lang.percent(share)))")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .font(.caption2).monospacedDigit().lineLimit(1)
                    } else if let peakHour {
                        Text(lang.text("Peak %@", String(format: "%02d:00", peakHour)))
                            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                }

                if peakVal == 0 {
                    emptyWeeklyUsage(profile)
                } else {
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
                                        .frame(height: max(4, 72 * ratio))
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
                    .frame(height: 76, alignment: .bottom)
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
                            Text(verbatim: mark).font(.system(size: 9.5)).foregroundStyle(.tertiary).monospacedDigit()
                        }
                    }
                }
            }
        }
    }

    // MARK: - Helpers

    private func recentSessionRow(_ session: Session) -> some View {
        let hasLink = !store.linked(to: session).isEmpty
        let projectLabel = session.roots.first.map { URL(fileURLWithPath: $0).lastPathComponent }
        return Button { store.show(session, fromProfile: true) } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.title == "Untitled session" ? lang.text("Untitled session") : session.title)
                        .font(.callout.weight(.medium)).foregroundStyle(.primary).lineLimit(1)
                    if projectLabel != nil || hasLink {
                        HStack(spacing: 6) {
                            if let projectLabel {
                                Text(verbatim: projectLabel).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                            }
                            if hasLink {
                                Label(lang.text("Linked"), systemImage: "link")
                                    .font(.caption2.weight(.medium)).foregroundStyle(AppPalette.cobalt)
                            }
                        }
                    }
                }
                Spacer(minLength: 6)
                Text(lang.timestamp(session.updated)).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                Image(systemName: "chevron.forward").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(Surface.innerTile, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func modeChip(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : AppMotion.interactive) { action() }
        } label: {
            Text(verbatim: title)
                .font(.caption2.weight(selected ? .semibold : .regular))
                .foregroundStyle(selected ? .primary : .secondary)
                .padding(.horizontal, 9).padding(.vertical, 3.5)
                .background {
                    if selected {
                        GlassSurface(
                            shape: Capsule(),
                            tint: Color.white.opacity(colorScheme == .dark ? 0.12 : 0.55)
                        )
                        .matchedGeometryEffect(id: "sessionsModeThumb", in: sessionsModeNS)
                        .allowsHitTesting(false)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func breakdownLegend(_ label: String, count: Int, color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            VStack(alignment: .leading, spacing: 1) {
                Text(lang.text(label)).font(.caption2).foregroundStyle(.secondary)
                Text(verbatim: compactNumber(count)).font(.caption.weight(.semibold)).foregroundStyle(.primary).monospacedDigit()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func proportionBar(ratio: CGFloat, tint: Color) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.06))
                Capsule()
                    .fill(LinearGradient(colors: [tint.opacity(0.65), tint], startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(4, geo.size.width * min(1, max(0, ratio))))
            }
        }
        .frame(height: 3.5)
    }

    private func emptyHint(_ key: String) -> some View {
        Text(lang.text(key)).font(.caption).foregroundStyle(.secondary).padding(.vertical, 8)
    }

    private func emptyWeeklyUsage(_ profile: Profile, breakdown: Bool = false) -> some View {
        emptyHint(Self.emptyWeeklyUsageKey(profile, through: store.library.refreshed, breakdown: breakdown))
    }

    static func emptyWeeklyUsageKey(_ profile: Profile, through now: Date, breakdown: Bool) -> String {
        let since = now.addingTimeInterval(-7 * 86_400)
        if breakdown && profile.tokens(since: since, through: now) > 0 {
            return "Token breakdown unavailable"
        }
        if profile.hasIncompleteUsage(since: since, through: now) {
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
                    }.font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func metric(_ profile: Profile, label: String, since start: Date, through now: Date,
                        includingStart: Bool = false) -> some View {
        let reading = WindowUsage(profile, since: start, through: now, includingStart: includingStart)
        let usage = reading.description(in: lang)

        return VStack(alignment: .leading, spacing: 5) {
            Text(lang.text(label)).font(.caption).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if reading.lowerBound {
                    Text(verbatim: reading.compact(in: lang, includeUnit: true))
                        .font(.system(size: 24, weight: .semibold, design: .rounded)).monospacedDigit()
                        .lineLimit(1).allowsTightening(true).minimumScaleFactor(0.65)
                } else {
                    Text(verbatim: reading.compact(in: lang))
                        .font(.system(size: 26, weight: .semibold, design: .rounded)).monospacedDigit()
                        .lineLimit(1).allowsTightening(true).minimumScaleFactor(0.65)
                    Text(lang.text("tokens")).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                }
            }
            if reading.unavailable { Text(lang.text("Unavailable")).font(.caption2).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(reading.unavailable ? lang.text("No local records for this window") : "\(usage) · \(lang.timestamp(start)) – \(lang.timestamp(now))")
        .accessibilityElement(children: .ignore).accessibilityLabel(lang.text("%@ usage", lang.text(label)))
        .accessibilityValue(usage)
    }
}
