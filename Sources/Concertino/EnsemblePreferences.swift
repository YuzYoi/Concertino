import ConcertinoCore
import SwiftUI

struct EnsembleMenuLabel: View {
    let title: String
    var agent: Agent?
    var symbol: String?

    var body: some View {
        HStack(spacing: 5) {
            if let agent { AgentIcon(agent: agent, size: .inline) }
            if let symbol { Image(systemName: symbol).font(.callout) }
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
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @ObservedObject var coordinator: EnsembleStore
    let budgets: EnsembleStore.Budgets
    let project: EnsembleProject?
    @ViewState private var showingModels = false
    let width: CGFloat
    @ViewState private var showEstimates = false

    private var rules: EnsembleRules { coordinator.rules }
    private var assignments: [EnsembleRole: Agent] { rules.assignments(budgets, designer: coordinator.chosenDesigner) }
    private var paired: Bool { width >= (lang == .english ? 673 : 622) }

    var body: some View {
        SectionCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Text(lang.text("Role preferences")).font(AppTypography.sectionTitle)
                    Spacer(minLength: 0)
                    SettingsModePicker(selection: $coordinator.rules.useCapacity,
                                       modes: [false, true], label: lang.text("Assignment"),
                                       symbol: nil, title: { lang.text($0 ? "By capacity" : "By role") })
                        .controlSize(.small)
                        .frame(width: lang == .english ? 202 : 184)
                        .disabled(coordinator.phase.locked)
                }
                let accounts = width >= 515 ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(spacing: 2))
                accounts {
                    ForEach(Agent.allCases, id: \.self) { agent in budget(agent) }
                }
                .popover(isPresented: $showEstimates) { explanation }
                Divider()
                let columns = paired
                    ? AnyLayout(HStackLayout(alignment: .top, spacing: 14))
                    : AnyLayout(VStackLayout(spacing: 0))
                columns {
                    VStack(spacing: 0) {
                        preference(.worker)
                        preference(.qc)
                        preference(.composer)
                    }
                    if paired { Divider().frame(height: 94) }
                    VStack(spacing: 0) {
                        preference(.designer)
                        preference(.planner)
                        effort
                    }
                }
                .disabled(coordinator.phase.locked)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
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
                        if agent == .antigravity && rules.usesClaude {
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
                    coordinator.rules[role] = $0
                    if role == .designer && coordinator.selectedSession == nil { coordinator.chooseDesigner(nil) }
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
        .lineLimit(1).frame(height: 33)
    }

    private var effort: some View {
        let label = lang.text("Models & effort")
        let level = rules.defaultEffort(for: .codex)
        let value = rules.models != nil || level != rules.defaultEffort(for: .antigravity)
            ? lang.text("Custom")
            : lang.text(level == .inherited ? "Client default" : level == .high ? "High" : "Max")
        return Button { showingModels.toggle() } label: {
            HStack(spacing: 6) {
                EnsembleGlyph(role: nil)
                Text(label)
                Spacer(minLength: 0)
                EnsembleMenuLabel(title: value).padding(.horizontal, 4)
            }
            .lineLimit(1).frame(height: 33).contentShape(Rectangle())
        }
        .buttonStyle(DetailRowStyle())
        .popover(isPresented: $showingModels, arrowEdge: .bottom) {
            EnsembleModels(coordinator: coordinator, project: project)
        }
        .onChange(of: project?.path) { showingModels = false }
    }
}
