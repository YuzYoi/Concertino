import ConcertinoCore
import SwiftUI

/// A selection is always a complete, client-advertised combination.
struct GroupHostDraft {
    typealias Models = [Agent: [ReplyCatalog.Model]]

    struct Selection: Equatable {
        let agent: Agent
        let model: String
        let effort: String

        init(_ agent: Agent, _ model: String, _ effort: String) {
            self.agent = agent
            self.model = model
            self.effort = effort
        }
    }

    let original: GroupHost?
    private(set) var selection: Selection?
    private(set) var models: Models = [:]
    private var enabled: Set<Agent>?
    private var pending: Set<Agent> = []
    var loading: Bool { enabled == nil || !pending.isEmpty }

    init(original: GroupHost?) {
        self.original = original
        selection = original.map { Selection($0.agent, $0.model, $0.effort) }
    }

    mutating func beginLoading(_ agents: Set<Agent>) {
        enabled = agents
        pending = agents
        models.removeAll()
    }

    mutating func receive(_ options: [ReplyCatalog.Model], for client: Agent) {
        guard pending.remove(client) != nil else { return }
        let available = options.filter { !$0.efforts.isEmpty }
        if !available.isEmpty { models[client] = available }
    }

    var changed: Bool { selection != original.map { Selection($0.agent, $0.model, $0.effort) } }
    // Selecting the original combination again must retain its conversation history.
    func makeHost() -> GroupHost? {
        guard changed else { return original }
        guard let selection else { return nil }
        return GroupHost(agent: selection.agent, model: selection.model, effort: selection.effort)
    }

    private func supports(_ choice: Selection, in models: Models) -> Bool {
        models[choice.agent]?.contains { $0.id == choice.model && $0.efforts.contains(choice.effort) } == true
    }

    mutating func choose(_ choice: Selection) {
        guard supports(choice, in: models) else { return }
        selection = choice
    }

    func canSave(creating: Bool, enabled: Set<Agent>) -> Bool {
        if !creating && !changed { return true }
        guard self.enabled == enabled else { return false }
        if models.isEmpty && !changed { return !loading }
        guard let selection else { return false }
        return supports(selection, in: models)
    }

    mutating func revalidate(_ fresh: Models) -> Bool {
        guard let selection else { return false }
        if supports(selection, in: fresh) { return true }
        // A transient lookup failure must never switch providers or effort.
        if let choices = fresh[selection.agent], !choices.isEmpty {
            models[selection.agent] = choices
        }
        return false
    }

    static func read(_ agent: Agent) async -> [ReplyCatalog.Model] {
        let options = await GroupHost.models(for: agent)
        return options.filter { !$0.efforts.isEmpty }
    }

    @MainActor static func load(_ agents: Set<Agent>, receive: (Agent, [ReplyCatalog.Model]) -> Void) async {
        await withTaskGroup(of: (Agent, [ReplyCatalog.Model]).self) { tasks in
            for agent in agents {
                tasks.addTask { (agent, await read(agent)) }
            }
            for await (agent, options) in tasks {
                guard !Task.isCancelled else { return }
                receive(agent, options)
            }
        }
    }
}

struct GroupHostPicker: View {
    @Environment(\.appLanguage) private var lang
    @Binding var draft: GroupHostDraft
    @Binding var motif: Int
    let occupied: Set<Int>

    // These pairs affect ordering only, never the client IDs or the selection.
    private func preferredEffort(_ model: ReplyCatalog.Model, agent: Agent) -> String? {
        let names = [model.id, model.title].map { $0.lowercased().replacingOccurrences(of: "-", with: " ") }
        switch agent {
        case .codex where names.contains("gpt 6.3 astra") && model.efforts.contains("medium"): return "medium"
        case .antigravity where names.contains("gemini helium") || names.contains("gemini 4 helium"):
            return model.efforts.contains("high") ? "high" : nil
        default: return nil
        }
    }

    var body: some View {
        let agents = Agent.allCases.filter { draft.models[$0] != nil }
        HStack(spacing: 4) {
            HStack(spacing: 7) {
                MotifChoice(index: $motif, role: .member, occupied: occupied, actionTitle: "Change host icon", size: 20)
                Text(lang.text("Group host"))
            }
            .fixedSize()
            Spacer(minLength: 0)
            if draft.selection != nil || !agents.isEmpty {
                Menu {
                    ForEach(agents, id: \.self) { agent in
                        Section(agent.name) {
                            let models = draft.models[agent] ?? []
                            ForEach(models.sorted { preferredEffort($0, agent: agent) != nil && preferredEffort($1, agent: agent) == nil }) { model in
                                modelMenu(model, agent: agent)
                            }
                        }
                    }
                } label: {
                    ModelChoiceLabel(presented: false, compact: false) {
                        if let selected = draft.selection {
                            AgentIcon(agent: selected.agent, size: .inline)
                            Text(verbatim: title(selected)).truncationMode(.middle)
                                .padding(.trailing, 3)
                            Text(lang.replyEffort(selected.effort)).foregroundStyle(.secondary).fixedSize()
                        } else {
                            Text(lang.text("Choose a model"))
                        }
                    }
                }
                .menuStyle(.button).menuIndicator(.hidden)
                .buttonStyle(TextActionStyle(labelInset: 4))
                .disabled(agents.isEmpty)
                .accessibilityLabel(lang.text("Group host"))
                .accessibilityValue(summary)
                .help(summary)
            } else if draft.loading {
                ProgressView().controlSize(.mini)
            } else {
                Text(lang.text("Unavailable")).foregroundStyle(.secondary)
            }
        }
        .frame(minHeight: 26)
    }

    private func title(_ selected: GroupHostDraft.Selection) -> String {
        let current = draft.models[selected.agent]?.first { $0.id == selected.model }
        return ReplySummary.displayName(current?.title ?? selected.model)
    }

    private var summary: String {
        guard let selected = draft.selection else { return lang.text("Choose a model") }
        return [selected.agent.name, title(selected), lang.replyEffort(selected.effort)].joined(separator: " · ")
    }

    // Keep the menu short even when two clients publish dozens of combinations.
    // Opening a model submenu never changes the selection. Only the leaf commits it.
    @ViewBuilder private func modelMenu(_ model: ReplyCatalog.Model, agent: Agent) -> some View {
        let active = draft.selection?.agent == agent && draft.selection?.model == model.id
        let preferred = preferredEffort(model, agent: agent)
        let name = ReplySummary.displayName(model.title)
        if model.efforts.count == 1, let effort = model.efforts.first {
            let choice = GroupHostDraft.Selection(agent, model.id, effort)
            option(name + " · " + lang.replyEffort(effort), selected: draft.selection == choice) {
                draft.choose(choice)
            }
        } else {
            Menu {
                ForEach(model.efforts.sorted { $0 == preferred && $1 != preferred }, id: \.self) { effort in
                    let choice = GroupHostDraft.Selection(agent, model.id, effort)
                    option(lang.replyEffort(effort), selected: draft.selection == choice) { draft.choose(choice) }
                }
            } label: {
                if active { Label(name, systemImage: "checkmark") }
                else { Text(verbatim: name) }
            }
        }
    }

    private func option(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if selected { Label(title, systemImage: "checkmark") }
            else { Text(verbatim: title) }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
