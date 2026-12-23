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
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Agent.allCases, id: \.self) { agent in
                if agent != Agent.allCases.first { Divider() }
                HStack(spacing: 6) {
                    AgentIcon(agent: agent, size: .inline)
                    Text(verbatim: agent.name).font(AppTypography.sectionTitle)
                    Spacer()
                    if failed.contains(agent) {
                        Button(lang.text("Retry")) { retry += 1 }.buttonStyle(.plain)
                    } else if catalogs[agent] == nil, project?.reference(for: agent) != nil {
                        ProgressView().controlSize(.small)
                    }
                }
                modelSettings(agent)
                    .task(id: retry) { await load(agent) }
            }
        }
        .frame(width: 310, alignment: .leading).padding(14)
        .disabled(coordinator.phase.locked)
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

    @ViewBuilder private func modelSettings(_ agent: Agent) -> some View {
        let options = catalogs[agent]?.models ?? []
        let selected = coordinator.rules.models?[agent]
        let current = options.first { $0.id == selected?.id }
        let title = selected.map { ReplySummary.displayName($0.title) } ?? lang.text("Client default")
        VStack(alignment: .leading, spacing: 2) {
            row(label: lang.text("Model"), title: title) {
                Button(lang.text("Client default")) { coordinator.rules.select(nil, for: agent) }
                if !options.isEmpty { Divider() }
                ForEach(options) { model in
                    Button {
                        coordinator.rules.select(.init(model, preferred: selected?.effort), for: agent)
                    } label: {
                        let name = ReplySummary.displayName(model.title)
                        if selected?.id == model.id { Label(name, systemImage: "checkmark") }
                        else { Text(verbatim: name) }
                    }
                }
            }
            .disabled(options.isEmpty && selected == nil)
            if let current, let selected, !current.efforts.isEmpty {
                row(label: lang.text("Reasoning effort"),
                    title: selected.effort.map(lang.replyEffort) ?? lang.text("Client default")) {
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
                }
            } else if selected == nil {
                let effort = coordinator.rules.defaultEffort(for: agent)
                row(label: lang.text("Design and planning"), title: level(effort)) {
                    ForEach(EnsembleRules.Effort.allCases, id: \.self) { value in
                        Button(level(value)) { coordinator.rules.setEffort(value, for: agent) }
                    }
                }
                .help(lang.text("Existing Antigravity conversations keep their desktop model and effort."))
            }
            if failed.contains(agent) || project?.reference(for: agent) == nil {
                Text(lang.text("Couldn’t load models from the original client."))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if let selected, let catalog = catalogs[agent], (try? selected.options(in: catalog)) == nil {
                Text(lang.text("The selected model or effort is no longer available. Check Models & effort."))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func level(_ value: EnsembleRules.Effort) -> String {
        switch value {
        case .inherited: lang.text("Client default")
        case .high: lang.text("High")
        case .maximum: lang.text("Max")
        }
    }

    private func row<Options: View>(label: String, title: String, @ViewBuilder options: () -> Options) -> some View {
        HStack(spacing: 6) {
            Text(label).foregroundStyle(.secondary).fixedSize()
            Spacer(minLength: 0)
            Menu(content: options) {
                EnsembleMenuLabel(title: title)
            }
            .ensembleMenu(label, value: title).help(title)
        }
        .frame(height: 26)
    }
}
