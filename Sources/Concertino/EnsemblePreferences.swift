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
                HStack(alignment: .top, spacing: pageLayout.gap) {
                    roles.frame(minWidth: 0, maxWidth: .infinity)
                    Divider()
                    VStack(alignment: .leading, spacing: gap) {
                        models
                        Divider()
                        EnsembleCapacity(budgets: budgets, usesClaude: rules.usesClaude, width: layout.workWidth / 2)
                    }
                    .frame(minWidth: 0, maxWidth: .infinity)
                }
                .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: gap) {
                    roles
                    Divider()
                    models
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

    private var roles: some View {
        VStack(alignment: .leading, spacing: paired ? 6 : gap) {
            header.disabled(coordinator.phase.locked)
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
            HStack(spacing: 4) {
                ForEach([false, true], id: \.self) { capacity in
                    ChartModeButton(title: lang.text(capacity ? "By capacity" : "By role"),
                                    selected: rules.useCapacity == capacity) {
                        if rules.useCapacity != capacity { coordinator.rules.useCapacity = capacity }
                    }
                    .fixedSize()
                    .padding(.horizontal, 3)
                    .background(rules.useCapacity == capacity ? Surface.rule : Color.clear, in: Capsule())
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(lang.text("Assignment"))
        }
        .frame(minHeight: 26)
    }

    private var models: some View {
        VStack(alignment: .leading, spacing: paired ? 6 : 4) {
            HStack(spacing: 6) {
                Text(lang.text("Models & effort")).font(AppTypography.sectionTitle)
                Spacer(minLength: 0)
                Text(lang.text("One conversation per client")).font(.caption).foregroundStyle(.secondary)
                    .help(lang.text("Roles on the same client share one conversation and its model settings."))
            }
            .lineLimit(1)
            .frame(minHeight: paired ? 26 : nil)
            VStack(spacing: 0) {
                client(.codex)
                client(.antigravity)
            }
        }
        .disabled(coordinator.phase.locked)
    }

    private func option(_ choice: EnsembleRules.Choice, role: EnsembleRole) -> String {
        switch choice {
        case .automatic: rules.useCapacity ? lang.text("Automatic") : lang.text("Default") + " · " + role.fallback.name
        case .codex: lang.text("Assign to %@", Agent.codex.name)
        case .antigravity: lang.text("Assign to %@", Agent.antigravity.name)
        case .crossCheck: lang.text("Other client")
        case .followDesigner: lang.text("Same as Designer")
        }
    }

    private func preference(_ role: EnsembleRole) -> some View {
        let choice = coordinator.rules[role]
        let title = lang.text(role.rawValue)
        let name = assignments[role] ?? role.fallback
        let label = choice == .crossCheck || choice == .followDesigner ? option(choice, role: role) : name.name
        return HStack(spacing: 6) {
            EnsembleGlyph(role: role)
            Text(title)
            if title != role.rawValue {
                Text(verbatim: role.rawValue).font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Menu {
                Picker(title, selection: Binding(get: { coordinator.rules[role] }, set: {
                    coordinator.prefer($0, for: role)
                })) {
                    ForEach(role.choices, id: \.self) { choice in
                        Text(option(choice, role: role)).tag(choice)
                    }
                }.labelsHidden().pickerStyle(.inline)
            } label: {
                EnsembleMenuLabel(title: label, agent: label == name.name ? name : nil)
            }
            .ensembleMenu(title, value: option(choice, role: role))
            .help(option(choice, role: role))
        }
        .lineLimit(1).frame(minHeight: rowHeight, maxHeight: paired || layout.sideBySide ? 46 : rowHeight)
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
            let accounts = width >= 515
                ? AnyLayout(HStackLayout(spacing: 2 * pageLayout.gap + Hairline.thickness))
                : AnyLayout(VStackLayout(spacing: 2))
            accounts {
                ForEach(Agent.allCases, id: \.self) { agent in budget(agent) }
            }
        }
        .popover(isPresented: $showEstimates) { explanation }
    }

    private func estimateLabel(_ value: EnsembleBudget) -> String {
        if let tokens = value.tokens {
            return tokens == 0 ? lang.text("Quota exhausted") : lang.text("About %@", lang.tokens(tokens, compact: true))
        }
        guard value.percent != nil else { return lang.text("Waiting for a quota update") }
        if let minutes = value.minutesToEstimate {
            return lang.text("Estimate in about %@ min", lang.number(minutes))
        }
        if value.stillNeeded == 0 { return lang.text("Checking the next usage change") }
        if value.stillNeeded == 1 { return lang.text("1 more reading to estimate") }
        return lang.text("%@ more readings to estimate", lang.number(value.stillNeeded))
    }

    private func budget(_ agent: Agent) -> some View {
        let value = budgets[agent] ?? .init()
        let label = estimateLabel(value)
        let percent = value.percent.map(lang.quotaPercent) ?? "–"
        return Button { showEstimates = true } label: {
            HStack(spacing: 9) {
                ZStack {
                    Circle().stroke(Color.primary.opacity(0.08), lineWidth: 3)
                    if let remaining = value.percent, remaining > 0 {
                        Circle().trim(from: 0, to: remaining / 100)
                            .stroke(store.profileColor(for: agent), style: StrokeStyle(lineWidth: 3, lineCap: .round))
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

    private var explanation: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(lang.text("How capacity is estimated")).font(AppTypography.sectionTitle)
            Text(lang.text("Concertino estimates tokens per percentage point from recent local usage. The tightest limit applies."))
            Text(lang.text("Each reading needs a drop of at least 2 percentage points and matching local token usage. Three consistent readings within 7 days give the first estimate."))
            Text(lang.text("Times assume your recent pace continues. Until both estimates are ready, roles decide. If quota runs out, the other client can take over unsent steps."))
            Text(lang.text("Worker and QC favor more capacity. Designer and Planner use the selected reasoning effort."))
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 295, alignment: .leading).padding(15)
    }
}
