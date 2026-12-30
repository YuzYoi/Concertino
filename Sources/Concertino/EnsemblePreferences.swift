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
    private let rowHeight: CGFloat = 34
    private var gap: CGFloat { 12 + pageLayout.extra / 2 }

    var body: some View {
        if layout.pairedPreferences {
            Grid(alignment: .topLeading, horizontalSpacing: 2 * pageLayout.gap, verticalSpacing: 6) {
                GridRow {
                    roleHeader
                    modelHeader
                }
                GridRow {
                    roles
                    VStack(alignment: .leading, spacing: 4) {
                        models
                        capacity
                    }
                    .padding(.bottom, 4)
                    .frame(minWidth: 0, maxWidth: .infinity)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        } else {
            VStack(alignment: .leading, spacing: gap) {
                VStack(alignment: .leading, spacing: 4) {
                    roleHeader
                    roles
                }
                VStack(alignment: .leading, spacing: 4) {
                    modelHeader
                    models
                }
                capacity
            }
        }
    }

    private var capacity: some View {
        EnsembleCapacity(budgets: budgets, usesClaude: rules.usesClaude)
    }

    private var roleHeader: some View {
        let hint = allocationHint
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 14) {
                Text(lang.text("Role preferences")).font(AppTypography.sectionTitle)
                Spacer(minLength: 0)
                ChartModePicker(selection: $coordinator.rules.useCapacity, modes: [false, true],
                                label: lang.text("Assignment")) { capacity in
                    lang.text(capacity ? "By capacity" : "By role")
                }
                .help(hint).accessibilityHint(hint)
                .disabled(coordinator.phase.locked)
            }
            .frame(minHeight: 26)
            if budgets.values.contains(where: \.depleted) {
                Text(hint).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }

    private var roles: some View {
        VStack(spacing: 0) {
            preference(.designer)
            preference(.planner)
            preference(.worker)
            preference(.qc)
            preference(.composer)
        }
        .disabled(coordinator.phase.locked)
    }

    private var modelHeader: some View {
        Text(lang.text("Models & effort")).font(AppTypography.sectionTitle)
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 26, alignment: .leading)
            .help(lang.text("Roles on the same client share one conversation and its model settings."))
    }

    private var models: some View {
        let roles = assignments
        func context(_ agent: Agent) -> EnsembleModelContext {
            let designer = roles[.designer] == agent
            let session = designer ? project?.conversations(for: agent).first { $0.id == coordinator.selectedSession } : nil
            return .init(agent: agent, session: session, designWork: designer || roles[.planner] == agent)
        }
        let codex = context(.codex)
        let antigravity = context(.antigravity)
        return VStack(spacing: 0) {
            client(codex, peer: antigravity)
            client(antigravity, peer: codex)
        }
        .disabled(coordinator.phase.locked)
    }

    private func manuallyAssigned(_ role: EnsembleRole) -> Bool {
        role != .composer && (rules[role] != .automatic || (role == .designer && coordinator.chosenDesigner != nil))
    }

    private var allocationHint: String {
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
        case .awaitingEstimates: return lang.text("Not enough data to compare. Using roles.")
        case .equal: return lang.text("Similar estimates. Using roles.")
        case .moreTokens(let agent): return lang.text("%@ has more tokens. Fixed roles stay assigned.", agent.name)
        }
    }

    private func preference(_ role: EnsembleRole) -> some View {
        let title = lang.text(role.rawValue)
        let agent = assignments[role] ?? role.fallback
        return HStack(spacing: 6) {
            HStack(spacing: 7) {
                EnsembleGlyph(role: role)
                Text(title)
            }
            .accessibilityElement(children: .combine)
            .accessibilityHint(lang.text(role.studioHint))
            .help(lang.text(role.studioHint))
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
        .lineLimit(1).frame(height: rowHeight)
    }

    private func client(_ client: EnsembleModelContext, peer: EnsembleModelContext) -> some View {
        let agent = client.agent
        return HStack(spacing: 6) {
            AgentIcon(agent: agent, size: .inline).frame(width: 18)
            Text(verbatim: agent.name).fixedSize()
            Spacer(minLength: 0)
            EnsembleModelButton(coordinator: coordinator, project: project, client: client, peer: peer)
        }
        .frame(maxWidth: .infinity, minHeight: rowHeight)
    }
}

private extension EnsembleRole {
    var studioHint: String {
        switch self {
        case .designer: "The Designer receives your request and coordinates the work."
        case .planner: "Breaks the request into steps and identifies dependencies."
        case .worker: "Carries out the assigned work."
        case .qc: "Checks the work for mistakes and missing requirements."
        case .composer: "Refines the wording and presentation of the result."
        }
    }
}

struct EnsembleCapacity: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.appLanguage) private var lang
    @EnvironmentObject private var store: AppStore
    @ViewState private var showEstimates = false
    let budgets: EnsembleStore.Budgets
    let usesClaude: Bool

    var body: some View {
        VStack(spacing: 6) {
            ForEach(Agent.allCases, id: \.self) { agent in
                budget(agent).frame(maxHeight: .infinity)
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
        let showEstimate = value.displayTokens != nil || value.percent == nil || value.depleted ||
            value.reason != nil || value.minutesToEstimate != nil || !window.isEmpty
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
                    Text(verbatim: percent).font(.system(size: 10)).monospacedDigit()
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
                    if showEstimate {
                        ViewThatFits(in: .horizontal) {
                            Text(label).fixedSize()
                            if let tokens = value.displayTokens, tokens > 0 {
                                Text(verbatim: "≈ " + lang.tokens(tokens, compact: true)).fixedSize()
                            }
                            Text(label).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        }
                        .font(.callout).foregroundStyle(.secondary)
                        .accessibilityLabel(label)
                    }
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
                        Text(verbatim: agent.name).font(.callout)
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
                            Text(lang.estimateLabel(value)).multilineTextAlignment(.trailing)
                        }
                        .help(source(for: value))
                    }
                }
                .font(.subheadline).monospacedDigit()
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 348, alignment: .leading).padding(16)
    }

    private func source(for value: EnsembleBudget) -> String {
        if value.basedOnWorkload { return lang.text("Based on the recent request mix.") }
        if value.basedOnRatio { return lang.text("Based on matched five-hour and weekly usage.") }
        if value.basedOnPeriod { return lang.text("Based on local usage in this window.") }
        if value.displayTokens != nil && value.samples > 0 {
            return lang.text("Measured quota changes · %@", lang.number(value.samples))
        }
        return lang.estimateLabel(value)
    }
}

extension AppLanguage {
    func estimateLabel(_ value: EnsembleBudget) -> String {
        if let tokens = value.displayTokens {
            return tokens == 0 ? text("Quota exhausted") : text("About %@", self.tokens(tokens, compact: true))
        }
        if value.percent == 100, value.reason == nil || value.reason == .indexing {
            return text("No usage yet")
        }
        switch value.reason {
        case .unavailable: return text("No quota reported")
        case .stale: return text("Refresh for current quota")
        case .expired: return text("Quota reset · Refresh")
        case .noReset: return text("Reset time unavailable")
        case .indexing: return text("Checking local usage")
        case .missingUsage: return text("No matching local usage")
        case .variable: return text("Usage varies too much to estimate")
        case .recovering: return text("Quota recovering")
        case nil: break
        }
        guard value.percent != nil else { return text("No quota reported") }
        if let minutes = value.minutesToEstimate {
            return text("Estimate in about %@ min", number(minutes))
        }
        return text("Not enough usage this period")
    }
}
