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
    let width: CGFloat
    @ViewState private var showEstimates = false

    private var rules: EnsembleRules { coordinator.rules }
    private var assignments: [EnsembleRole: Agent] { rules.assignments(budgets) }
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
                if rules.useCapacity {
                    HStack(spacing: 12) {
                        ForEach(Agent.allCases, id: \.self) { agent in budget(agent) }
                    }
                    .popover(isPresented: $showEstimates) { explanation }
                }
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

    private func budget(_ agent: Agent) -> some View {
        let value = budgets[agent] ?? .init()
        let label = value.tokens.map {
            $0 == 0 ? lang.text("Quota exhausted") : lang.text("About %@", lang.tokens($0, compact: true))
        } ?? lang.text(value.percent == nil ? "No current reading" : "Not enough samples")
        let percent = value.percent.map(lang.percent) ?? "–"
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
                        Text(verbatim: agent.name)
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
            Text(lang.text("With too few samples, roles decide. If a client runs out, the other can take over unsent steps."))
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

    private func level(_ value: EnsembleRules.Effort) -> String {
        switch value {
        case .inherited: lang.text("Client default")
        case .high: lang.text("High")
        case .maximum: lang.text("Max")
        }
    }

    private var effort: some View {
        let label = lang.text("Design and planning")
        return HStack(spacing: 6) {
            EnsembleGlyph(role: nil)
            Text(label)
            if lang != .english { Text(lang.text("Reasoning effort")).font(.callout).foregroundStyle(.secondary) }
            Spacer(minLength: 0)
            Menu {
                Picker(label, selection: $coordinator.rules.effort) {
                    ForEach(EnsembleRules.Effort.allCases, id: \.self) { item in Text(level(item)).tag(item) }
                }.labelsHidden().pickerStyle(.inline)
            } label: {
                EnsembleMenuLabel(title: level(rules.effort))
            }
            .ensembleMenu(lang.text("Reasoning effort"), value: level(rules.effort))
            .help(lang.text("Existing Antigravity conversations keep their desktop model and effort."))
        }
        .lineLimit(1).frame(height: 33)
    }
}
