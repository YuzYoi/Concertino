import ConcertinoCore
import SwiftUI

struct EnsembleModelContext {
    let agent: Agent
    let session: Session?
    let designWork: Bool

    func summary(_ rules: EnsembleRules, in lang: AppLanguage) -> (model: String, effort: String) {
        if let selected = rules.models?[agent] {
            return (ReplySummary.displayName(selected.title), selected.effort.map(lang.replyEffort) ?? lang.text("Default"))
        }
        let inherit = session?.isAntigravityDesktop == true
        let recorded = session.map {
            ReplySummary(session: $0, recorded: nil, catalog: nil, selection: ReplySelection())
        }
        let model = recorded?.model ?? lang.text(inherit ? "Use session settings" : "Automatic")
        let level = rules.defaultEffort(for: agent)
        // Only design and planning request a level. Other roles and resumed
        // Desktop sessions leave it to the client unless explicitly selected.
        if inherit || !designWork || level == .inherited {
            return (model, recorded?.effort.map(lang.replyEffort) ?? lang.text("Default"))
        }
        return (model, lang.text(level == .high ? "High" : "Max"))
    }
}

/// The composer edits the active Designer's client setting, the same value as
/// the corresponding preferences row. There are at most two threads per run.
struct EnsembleModelButton: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @ObservedObject var coordinator: EnsembleStore
    let project: EnsembleProject?
    let client: EnsembleModelContext
    var peer: EnsembleModelContext?
    var composer = false
    @ViewState private var showing = false

    var body: some View {
        let agent = client.agent
        let session = client.session
        let (label, effort) = client.summary(coordinator.rules, in: lang)
        let title = agent.name + " · " + lang.text("Models & effort")
        let details = label + " · " + effort
        Button { showing.toggle() } label: {
            ModelChoiceLabel(presented: showing, compact: composer) {
                Text(verbatim: label).truncationMode(.middle)
                ZStack(alignment: .trailing) {
                    if let peer {
                        Text(verbatim: peer.summary(coordinator.rules, in: lang).effort)
                            .hidden().accessibilityHidden(true)
                    }
                    Text(verbatim: effort)
                        .foregroundStyle(EffortTint(color: store.profileColor(for: agent)))
                }
                .fixedSize()
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title).accessibilityValue(details)
        .help(title + "\n" + details)
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            EnsembleModels(coordinator: coordinator, project: project, agent: agent, session: session, designWork: client.designWork)
        }
        .onChange(of: agent) { showing = false }
        .onChange(of: session?.id) { showing = false }
        .onChange(of: project?.path) { showing = false }
        .onChange(of: coordinator.phase.locked) { showing = false }
    }
}

/// Read just the requested client's catalog. The reference for a new
/// conversation identifies the project but must not supply the last model.
private struct EnsembleModels: View {
    @Environment(\.appLanguage) private var lang
    @ObservedObject var coordinator: EnsembleStore
    let project: EnsembleProject?
    let agent: Agent
    let session: Session?
    let designWork: Bool
    @ViewState private var catalog: ReplyCatalog?
    @ViewState private var failed = false
    @ViewState private var retry = 0

    private var selected: EnsembleRules.ModelSetting? { coordinator.rules.models?[agent] }
    private var inherit: Bool { session?.isAntigravityDesktop == true && selected == nil }

    var body: some View {
        ModelSettingsPanel {
            HStack(spacing: 6) {
                AgentIcon(agent: agent, size: .inline)
                Text(verbatim: agent.name).font(.body)
                Spacer(minLength: 4)
                if failed {
                    Button(lang.text("Retry")) { retry += 1 }.buttonStyle(.plain)
                } else if catalog == nil {
                    ProgressView().controlSize(.mini).frame(width: 24, height: 24)
                }
            }
        } rows: {
            modelPicker
            effortPicker
            if let issue {
                Text(lang.text(issue)).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
        }
        .disabled(coordinator.phase.locked)
        .task(id: retry) {
            guard let project, let source = session ?? project.reference(for: agent) else { failed = true; return }
            failed = false
            do {
                let value = try await EnsembleDelivery().catalog(source, project.path)
                if !Task.isCancelled { catalog = value }
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }

    private var issue: String? {
        if failed { return "Couldn’t load models from the original client." }
        if let selected, let catalog, (try? selected.options(in: catalog)) == nil {
            return "The selected model or effort is no longer available. Check Models & effort."
        }
        return nil
    }

    private var modelPicker: some View {
        let options = catalog?.models ?? []
        let automatic = lang.text(inherit ? "Use session settings" : "Automatic")
        let name = selected.map { ReplySummary.displayName($0.title) } ?? automatic
        let field = lang.text("Model")
        let label = agent.name + " · " + field
        return ModelSettingRow(title: field, value: name, menuTitle: label,
                               locked: options.isEmpty && selected == nil) {
            Button { coordinator.rules.select(nil, for: agent) } label: {
                let title = lang.text(session?.isAntigravityDesktop == true ? "Use session settings" : "Automatic")
                if selected == nil { Label(title, systemImage: "checkmark") }
                else { Text(title) }
            }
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
        }
        .help(label + " · " + name)
    }

    @ViewBuilder private var effortPicker: some View {
        let current = catalog?.models.first { $0.id == selected?.id }
        let field = lang.text("Reasoning effort")
        let label = agent.name + " · " + field
        if let selected {
            if let current, !current.efforts.isEmpty {
                let title = selected.effort.map(lang.replyEffort) ?? lang.text("Default")
                ModelSettingRow(title: field, value: title, menuTitle: label) {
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
                .help(label + " · " + title)
            } else {
                let title = current == nil ? selected.effort.map(lang.replyEffort) ?? lang.text("Default") : lang.text("Unavailable")
                ModelSettingRow(title: field, value: title, menuTitle: label, locked: true) { EmptyView() }
            }
        } else if inherit || !designWork {
            ModelSettingRow(title: field, value: lang.text(inherit ? "Use session settings" : "Client default"),
                            menuTitle: label, locked: true) { EmptyView() }
        } else {
            let effort = coordinator.rules.defaultEffort(for: agent)
            let title = effort == .inherited ? lang.text("Default") : level(effort)
            let scope = lang.text("Design and planning")
            ModelSettingRow(title: field, value: title, menuTitle: label + " · " + scope) {
                ForEach(EnsembleRules.Effort.allCases, id: \.self) { value in
                    Button { coordinator.rules.setEffort(value, for: agent) } label: {
                        if value == effort { Label(level(value), systemImage: "checkmark") }
                        else { Text(level(value)) }
                    }
                }
            }
            .help(label + " · " + scope)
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
