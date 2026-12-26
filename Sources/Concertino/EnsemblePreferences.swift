import ConcertinoCore
import SwiftUI

struct EnsembleMenuLabel: View {
    let title: String
    var agent: Agent?

    var body: some View {
        HStack(spacing: 5) {
            if let agent { AgentIcon(agent: agent, size: .inline) }
            Text(verbatim: title).lineLimit(1).truncationMode(.middle)
            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary).frame(width: 10)
        }
        .contentShape(Rectangle())
    }
}

extension View {
    func ensembleMenu(_ label: String, value: String) -> some View {
        menuStyle(.button).menuIndicator(.hidden)
            .buttonStyle(InlineActionStyle(inset: 4, minimumHeight: 26))
            .accessibilityLabel(label).accessibilityValue(value)
    }
}

struct EnsemblePreferences: View {
    @Environment(\.detailLayout) private var pageLayout
    @Environment(\.appLanguage) private var lang
    @ObservedObject var coordinator: EnsembleStore
    let budgets: EnsembleStore.Budgets
    let project: EnsembleProject?
    let layout: EnsembleLayout

    private var rules: EnsembleRules { coordinator.rules }
    private var assignments: [EnsembleRole: Agent] { rules.assignments(budgets, designer: coordinator.chosenDesigner) }
    private var paired: Bool { !layout.sideBySide && layout.width >= 686 }
    private var rowHeight: CGFloat { layout.sideBySide ? 31 : 34 }
    private var gap: CGFloat { 12 + pageLayout.extra / 2 }

    var body: some View {
        SectionCard {
            if paired {
                // Share the header height even when the assignment note wraps.
                Grid(alignment: .topLeading, horizontalSpacing: 2 * pageLayout.gap + Hairline.thickness, verticalSpacing: 6) {
                    GridRow {
                        roleHeader
                        modelHeader
                    }
                    GridRow {
                        roles
                        VStack(alignment: .leading, spacing: 8) {
                            models
                            Divider()
                            EnsembleCapacity(budgets: budgets, usesClaude: rules.usesClaude, width: layout.workWidth / 2)
                        }
                        .frame(minWidth: 0, maxWidth: .infinity)
                    }
                }
                .overlay { HStack { Divider() }.allowsHitTesting(false) }
                .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: gap) {
                    roleHeader
                    roles
                    Divider()
                    VStack(alignment: .leading, spacing: 4) {
                        modelHeader
                        models
                    }
                    .frame(maxHeight: layout.sideBySide && coordinator.run == nil ? .infinity : nil,
                           alignment: .topLeading)
                    if !layout.sideBySide {
                        Divider()
                        EnsembleCapacity(budgets: budgets, usesClaude: rules.usesClaude, width: layout.workWidth)
                    }
                }
            }
        }
    }

    private var roleHeader: some View {
        VStack(alignment: .leading, spacing: 4) {
            header.disabled(coordinator.phase.locked)
            Text(allocationNote)
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }

    private var roles: some View {
        VStack(alignment: .leading, spacing: paired ? 6 : gap) {
            VStack(spacing: 0) {
                preference(.designer)
                preference(.planner)
                preference(.worker)
                preference(.qc)
                preference(.composer)
            }
            .disabled(coordinator.phase.locked)
            if let project { ProjectReviewPreference(path: project.path) }
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Text(lang.text("Role preferences")).font(AppTypography.sectionTitle)
            Spacer(minLength: 0)
            ChartModePicker(selection: $coordinator.rules.useCapacity, modes: [false, true],
                            label: lang.text("Assignment")) { capacity in
                lang.text(capacity ? "By capacity" : "By role")
            }
        }
        .frame(minHeight: 26)
    }

    private var modelHeader: some View {
        let arrangement = paired ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                                 : AnyLayout(HStackLayout(spacing: 6))
        return arrangement {
            Text(lang.text("Models & effort")).font(AppTypography.sectionTitle)
                .frame(minHeight: paired ? 26 : nil)
            if !paired { Spacer(minLength: 0) }
            Text(lang.text("One conversation per client")).font(.caption).foregroundStyle(.secondary)
                .help(lang.text("Roles on the same client share one conversation and its model settings."))
        }
        .lineLimit(1)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }

    private var models: some View {
        VStack(spacing: 0) {
            client(.codex)
            client(.antigravity)
        }
        .disabled(coordinator.phase.locked)
    }

    private func manuallyAssigned(_ role: EnsembleRole) -> Bool {
        role != .composer && (rules[role] != .automatic || (role == .designer && coordinator.chosenDesigner != nil))
    }

    private var allocationNote: String {
        if let empty = Agent.allCases.first(where: { budgets[$0]?.depleted == true }) {
            let next = EnsembleRules.available(empty, in: budgets)
            return next == empty ? lang.text("No confirmed quota is available. Check both clients before continuing.")
                : lang.text("%@ is out of quota. %@ takes over.", empty.name, next.name)
        }
        if rules.useCapacity && EnsembleRole.allCases.allSatisfy({ $0 == .composer || manuallyAssigned($0) }) {
            return lang.text("All roles are assigned manually.")
        }
        switch rules.allocation(in: budgets) {
        case .roles: return lang.text("Roles stay assigned unless quota runs out.")
        case .awaitingEstimates: return lang.text("Using roles until both estimates are ready.")
        case .equal: return lang.text("Equal token estimates. Using roles.")
        case .moreTokens(let agent): return lang.text("%@ has more tokens. Fixed roles stay assigned.", agent.name)
        }
    }

    private func preference(_ role: EnsembleRole) -> some View {
        let title = lang.text(role.rawValue)
        let agent = assignments[role] ?? role.fallback
        return HStack(spacing: 6) {
            EnsembleGlyph(role: role)
            Text(title)
            if title != role.rawValue {
                Text(verbatim: role.rawValue).font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if rules.useCapacity && manuallyAssigned(role) {
                let help = role == .designer && coordinator.selectedSession != nil
                    ? lang.text("Use automatic assignment and start a new conversation")
                    : lang.text("Restore automatic assignment for %@", title)
                Button { coordinator.prefer(.automatic, for: role) } label: {
                    Image(systemName: "arrow.uturn.backward").font(.callout).foregroundStyle(.secondary)
                }
                .buttonStyle(InlineActionStyle(inset: 4, minimumHeight: 26))
                .help(help).accessibilityLabel(help)
            }
            EnsembleClientPicker(title: title, agent: agent, path: coordinator.path) { choice in
                coordinator.prefer(choice == .codex ? .codex : .antigravity, for: role)
            }
            .help(lang.text("Choose a client for %@", title))
            .fixedSize()
        }
        .lineLimit(1).frame(minHeight: rowHeight, maxHeight: layout.sideBySide ? 46 : rowHeight)
    }

    private func client(_ agent: Agent) -> some View {
        let roles = assignments
        let isDesigner = roles[.designer] == agent
        let picked = isDesigner ? project?.conversations(for: agent).first { $0.id == coordinator.selectedSession } : nil
        return HStack(spacing: 6) {
            AgentIcon(agent: agent, size: .inline).frame(width: 18)
            Text(verbatim: agent.name).fixedSize()
            Spacer(minLength: 0)
            EnsembleModelButton(coordinator: coordinator, project: project, agent: agent, session: picked,
                                designWork: isDesigner || roles[.planner] == agent)
        }
        .frame(maxWidth: .infinity, minHeight: rowHeight)
    }
}

struct EnsembleCapacity: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.detailLayout) private var pageLayout
    @Environment(\.appLanguage) private var lang
    @EnvironmentObject private var store: AppStore
    @ViewState private var showEstimates = false
    let budgets: EnsembleStore.Budgets
    let usesClaude: Bool
    let width: CGFloat
    var standalone = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if standalone {
                HStack(spacing: 6) {
                    Text(lang.text("Remaining quota")).font(AppTypography.sectionTitle)
                    Button { showEstimates = true } label: {
                        Image(systemName: "info.circle").font(.body).foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(lang.text("How capacity is estimated"))
                    .accessibilityLabel(lang.text("How capacity is estimated"))
                }
            }
            let stacked = width < 515
            let accounts = stacked
                ? AnyLayout(VStackLayout(spacing: 6))
                : AnyLayout(HStackLayout(spacing: 2 * pageLayout.gap + Hairline.thickness))
            accounts {
                ForEach(Agent.allCases, id: \.self) { agent in
                    // Share any space added by the optional review switch in the other column.
                    budget(agent).frame(maxHeight: stacked ? .infinity : nil)
                }
            }
        }
        .popover(isPresented: $showEstimates) {
            EnsembleEstimateDetails(budgets: budgets, usesClaude: usesClaude)
        }
    }

    private func budget(_ agent: Agent) -> some View {
        let value = budgets[agent] ?? .init()
        let checking = agent == .codex ? store.refreshingCodexQuota : store.refreshingGeminiQuota
        let window = value.pendingWindow.flatMap { $0 != value.windowMinutes ? lang.quotaWindow($0) + " · " : nil } ?? ""
        let label = checking && value.percent == nil ? lang.text("Checking quota…") : window + lang.estimateLabel(value)
        let percent = value.percent.map(lang.quotaPercent) ?? "–"
        return Button { showEstimates = true } label: {
            HStack(spacing: 9) {
                ZStack {
                    Circle().stroke(Color.primary.opacity(0.08), lineWidth: 3)
                    if let remaining = value.percent, remaining > 0 {
                        Circle().trim(from: 0, to: remaining / 100)
                            .stroke(store.profileMark(for: .agent(agent), in: scheme),
                                    style: StrokeStyle(lineWidth: 3, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
                    Text(verbatim: percent).font(.system(size: 10, weight: .medium)).monospacedDigit()
                }
                .frame(width: 38, height: 38)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        AgentIcon(agent: agent, size: .inline)
                        Text(verbatim: agent.name).fixedSize()
                        if agent == .antigravity && usesClaude {
                            Text(verbatim: "Claude").font(.caption).foregroundStyle(.secondary)
                        }
                        if let minutes = value.windowMinutes {
                            Text(lang.quotaWindow(minutes)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    ViewThatFits(in: .horizontal) {
                        Text(label).fixedSize()
                        if let tokens = value.tokens, tokens > 0 {
                            Text(verbatim: "≈ " + lang.tokens(tokens, compact: true)).fixedSize()
                        }
                        Text(label).lineLimit(2, reservesSpace: true).fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.callout).foregroundStyle(.secondary)
                    .accessibilityLabel(label)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(InlineActionStyle(inset: 3))
        .help(lang.text("How capacity is estimated"))
    }
}

struct EnsembleEstimateDetails: View {
    @Environment(\.appLanguage) private var lang
    @EnvironmentObject private var store: AppStore
    let budgets: EnsembleStore.Budgets
    let usesClaude: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(lang.text("How capacity is estimated")).font(AppTypography.sectionTitle)
                Spacer()
                Button { store.refreshFromUserAction(quotas: store.workspace.enabledAgents) } label: {
                    HStack(spacing: 6) {
                        RefreshGlyph(placement: .menu).foregroundStyle(.secondary)
                        Text(lang.text("Refresh"))
                    }
                }
                .buttonStyle(InlineActionStyle(inset: 6))
                .disabled(store.refreshingCodexQuota || store.refreshingGeminiQuota)
            }
            ForEach(Agent.allCases, id: \.self) { agent in
                let windows = store.ensembleWindows(for: agent)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        AgentIcon(agent: agent, size: .inline)
                        Text(verbatim: agent.name).font(.callout.weight(.medium))
                        if agent == .antigravity {
                            Text(verbatim: usesClaude ? "Claude" : "Gemini").foregroundStyle(.secondary)
                        }
                    }
                    if windows.isEmpty {
                        Text(lang.estimateLabel(budgets[agent] ?? .init())).foregroundStyle(.secondary)
                    }
                    ForEach(windows, id: \.windowMinutes) { value in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(lang.quotaWindow(value.windowMinutes ?? 0))
                            Text(verbatim: value.percent.map(lang.quotaPercent) ?? "–")
                            Spacer(minLength: 2)
                            Text(lang.estimateLabel(value, includeRange: false)).multilineTextAlignment(.trailing)
                        }
                        if let band = value.recentRange {
                            Text(lang.text("%@ readings · Recent range %@", lang.number(value.samples), lang.rangeLabel(band)))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .font(.subheadline).monospacedDigit()
            }
            Hairline()
            VStack(alignment: .leading, spacing: 6) {
                Text(lang.text("Clients report percentages. Token estimates use recent local usage per percentage point and the tightest limit."))
                Text(lang.text("Each reading needs matching usage and a drop of 1 point for fractional quotas or 2 for whole numbers. A rebound starts a new interval."))
                Text(lang.text("Two similar readings give a range. Assignments use the median only after three consistent readings in 7 days for every active window."))
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 348, alignment: .leading).padding(16)
    }
}

private extension AppLanguage {
    func estimateLabel(_ value: EnsembleBudget, includeRange: Bool = true) -> String {
        if let tokens = value.tokens {
            return tokens == 0 ? text("Quota exhausted") : text("About %@", self.tokens(tokens, compact: true))
        }
        switch value.reason {
        case .unavailable: return text("No quota reported")
        case .stale: return text("Refresh for current quota")
        case .expired: return text("Quota reset · Refresh")
        case .noReset: return text("Reset time unavailable")
        case .indexing: return text("Checking local usage")
        case .missingUsage: return text("No matching local usage")
        case .variable: return text("Usage varies too much to estimate")
        case .recovering: return text("Quota recovering · %@/3 readings", number(value.samples))
        case nil: break
        }
        guard value.percent != nil else { return text("No quota reported") }
        if let minutes = value.minutesToEstimate {
            return text("Estimate in about %@ min", number(minutes))
        }
        if includeRange, let band = value.recentRange {
            return text("Early estimate · %@", rangeLabel(band))
        }
        if value.stillNeeded == 0 { return text("Checking the next usage change") }
        if value.stillNeeded == 1 { return text("1 more reading to estimate") }
        return text("%@ more readings to estimate", number(value.stillNeeded))
    }

    func rangeLabel(_ band: ClosedRange<Int>) -> String {
        let first = compactNumber(band.lowerBound)
        let last = tokens(band.upperBound, compact: true)
        return first == compactNumber(band.upperBound) ? last : first + "–" + last
    }
}
