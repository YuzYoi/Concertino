import ConcertinoCore
import SwiftUI

/// Catalogs are loaded only while this popover is open. A missing model
/// remains visible until the user chooses a replacement or clears it.
struct EnsembleModels: View {
    @Environment(\.appLanguage) private var lang
    @ObservedObject var coordinator: EnsembleStore
    let project: EnsembleProject?
    @ViewState private var catalogs: [Agent: ReplyCatalog] = [:]
    @ViewState private var failed = Set<Agent>()
    @ViewState private var retry = 0

    var body: some View {
        // Give both menus stable trailing edges while catalogs load or change.
        VStack(spacing: 3) {
            ForEach(Agent.allCases, id: \.self) { agent in
                if agent != Agent.allCases.first { Divider() }
                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        AgentIcon(agent: agent, size: .inline)
                        Text(verbatim: agent.name).fontWeight(.medium)
                    }
                    .frame(width: 110, alignment: .leading)
                    modelPicker(agent)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                    effortPicker(agent)
                        .frame(width: 88, alignment: .trailing)
                }
                .frame(height: 32)
                .lineLimit(1)
                .task(id: retry) { await load(agent) }
                if let message = issue(for: agent) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(lang.text(message)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if failed.contains(agent) {
                            Button(lang.text("Retry")) { retry += 1 }.buttonStyle(.plain)
                        }
                    }
                    .font(.callout)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 5)
                }
            }
        }
        .frame(width: 368)
        .padding(.horizontal, 13).padding(.vertical, 7)
        .disabled(coordinator.phase.locked)
    }

    private func issue(for agent: Agent) -> String? {
        if failed.contains(agent) || project?.reference(for: agent) == nil {
            return "Couldn’t load models from the original client."
        }
        if let selected = coordinator.rules.models?[agent], let catalog = catalogs[agent],
           (try? selected.options(in: catalog)) == nil {
            return "The selected model or effort is no longer available. Check Models & effort."
        }
        return nil
    }

    private func load(_ agent: Agent) async {
        guard let project, let reference = project.reference(for: agent), catalogs[agent] == nil else { return }
        failed.remove(agent)
        do {
            let source = project.conversations(for: agent).first { $0.id == coordinator.selectedSession } ?? reference
            let catalog = try await EnsembleDelivery().catalog(source, project.path)
            if !Task.isCancelled { catalogs[agent] = catalog }
        } catch {
            if !Task.isCancelled { failed.insert(agent) }
        }
    }

    @ViewBuilder private func modelPicker(_ agent: Agent) -> some View {
        let options = catalogs[agent]?.models ?? []
        let selected = coordinator.rules.models?[agent]
        let name = selected.map { ReplySummary.displayName($0.title) } ?? lang.text("Client default")
        if catalogs[agent] == nil, issue(for: agent) == nil, selected == nil {
            ProgressView().controlSize(.small).padding(.trailing, 5)
        } else {
            let label = agent.name + " · " + lang.text("Model")
            Menu {
                Button(lang.text("Client default")) { coordinator.rules.select(nil, for: agent) }
                if !options.isEmpty { Divider() }
                ForEach(options) { model in
                    Button {
                        coordinator.rules.select(.init(model, preferred: selected?.effort), for: agent)
                    } label: {
                        let title = ReplySummary.displayName(model.title)
                        if selected?.id == model.id { Label(title, systemImage: "checkmark") }
                        else { Text(verbatim: title) }
                    }
                }
            } label: { EnsembleMenuLabel(title: name) }
            .ensembleMenu(label, value: name)
            .help(label + " · " + name)
            .disabled(options.isEmpty && selected == nil)
        }
    }

    @ViewBuilder private func effortPicker(_ agent: Agent) -> some View {
        let selected = coordinator.rules.models?[agent]
        let current = catalogs[agent]?.models.first { $0.id == selected?.id }
        let label = agent.name + " · " + lang.text("Reasoning effort")
        if let selected {
            if let current, !current.efforts.isEmpty {
                let title = selected.effort.map(lang.replyEffort) ?? lang.text("Default")
                Menu {
                    if current.requiredEffort == nil {
                        Button(lang.text("Client default")) { coordinator.rules.select(.init(current), for: agent) }
                    }
                    ForEach(current.efforts, id: \.self) { level in
                        Button {
                            coordinator.rules.select(.init(current, preferred: level), for: agent)
                        } label: {
                            if selected.effort == level { Label(lang.replyEffort(level), systemImage: "checkmark") }
                            else { Text(lang.replyEffort(level)) }
                        }
                    }
                } label: { EnsembleMenuLabel(title: title) }
                .ensembleMenu(label, value: title)
                .help(label + " · " + title)
            } else {
                Text(verbatim: current == nil ? selected.effort.map(lang.replyEffort) ?? "–" : "–")
                    .foregroundStyle(.secondary).padding(.trailing, 19)
                    .accessibilityLabel(label).accessibilityValue(lang.text("Unavailable"))
            }
        } else {
            let effort = coordinator.rules.defaultEffort(for: agent)
            let title = effort == .inherited ? lang.text("Default") : level(effort)
            let scope = lang.text("Design and planning")
            Menu {
                ForEach(EnsembleRules.Effort.allCases, id: \.self) { value in
                    Button { coordinator.rules.setEffort(value, for: agent) } label: {
                        if value == effort { Label(level(value), systemImage: "checkmark") }
                        else { Text(level(value)) }
                    }
                }
            } label: { EnsembleMenuLabel(title: title) }
            .ensembleMenu(label + " · " + scope, value: title)
            .help(agent == .antigravity ? lang.text("Existing Antigravity conversations keep their desktop model and effort.")
                                        : label + " · " + scope)
        }
    }

    private func level(_ value: EnsembleRules.Effort) -> String {
        switch value {
        case .inherited: lang.text("Client default")
        case .high: lang.text("High")
        case .maximum: lang.text("Max")
        }
    }
}
