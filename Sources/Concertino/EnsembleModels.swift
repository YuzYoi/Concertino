import ConcertinoCore
import SwiftUI

/// The composer edits the active Designer's client setting, the same value as
/// the corresponding preferences row. There are at most two threads per run.
struct EnsembleModelButton: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @ObservedObject var coordinator: EnsembleStore
    let project: EnsembleProject?
    let agent: Agent
    let session: Session?
    var designWork = true
    var composer = false
    @ViewState private var showing = false

    var body: some View {
        let selected = coordinator.rules.models?[agent]
        let level = coordinator.rules.defaultEffort(for: agent)
        let inherit = session?.isAntigravityDesktop == true && selected == nil
        let recorded = selected == nil ? session.map {
            ReplySummary(session: $0, recorded: nil, catalog: nil, selection: ReplySelection())
        } : nil
        let label = selected.map { ReplySummary.displayName($0.title) } ?? recorded?.model
            ?? lang.text(inherit ? "Use session settings" : "Automatic")
        let effort: String? = if let selected {
            selected.effort.map(lang.replyEffort)
        } else if inherit || !designWork || level == .inherited {
            recorded?.effort.map(lang.replyEffort)
        } else {
            lang.text(level == .high ? "High" : "Max")
        }
        let title = agent.name + " · " + lang.text("Models & effort")
        let details = [label, effort].compactMap { $0 }.joined(separator: " · ")
        Button { showing.toggle() } label: {
            ModelChoiceLabel(presented: showing, compact: composer) {
                Text(verbatim: label).truncationMode(.middle)
                if let effort {
                    Text(verbatim: effort)
                        .foregroundStyle(EffortTint(color: store.profileColor(for: agent)))
                        .fixedSize()
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title).accessibilityValue(details)
        .help(title + "\n" + details)
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            EnsembleModels(coordinator: coordinator, project: project, agent: agent, session: session, designWork: designWork)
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
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                AgentIcon(agent: agent, size: .inline)
                Text(verbatim: agent.name).fontWeight(.medium)
                Spacer(minLength: 4)
                if failed {
                    Button(lang.text("Retry")) { retry += 1 }.buttonStyle(.plain)
                } else if catalog == nil {
                    ProgressView().controlSize(.small)
                }
            }.frame(height: 22)
            Grid(horizontalSpacing: 12, verticalSpacing: 3) {
                GridRow {
                    Text(lang.text("Model"))
                    modelPicker.frame(maxWidth: .infinity, alignment: .trailing)
                }
                GridRow {
                    Text(lang.text("Reasoning effort"))
                    effortPicker.frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            .lineLimit(1)
            Divider()
            Text(lang.text(issue ?? (inherit ? "Existing Antigravity conversations keep their desktop model and effort."
                : selected == nil && designWork ? "Automatic effort applies to Designer and Planner. Choose a model to set effort for all roles on this client."
                : "Roles on the same client share one conversation and its model settings.")))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: 312)
        .padding(14)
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
        let label = agent.name + " · " + lang.text("Model")
        return Menu {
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
        } label: { EnsembleMenuLabel(title: name) }
        .ensembleMenu(label, value: name)
        .help(label + " · " + name)
        .disabled(options.isEmpty && selected == nil)
    }

    @ViewBuilder private var effortPicker: some View {
        let current = catalog?.models.first { $0.id == selected?.id }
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
                Text(current == nil ? selected.effort.map(lang.replyEffort) ?? lang.text("Default") : lang.text("Unavailable"))
                    .foregroundStyle(.secondary).padding(.trailing, 19)
                    .accessibilityLabel(label).frame(height: 26)
            }
        } else if inherit || !designWork {
            Text(lang.text(inherit ? "Use session settings" : "Client default"))
                .foregroundStyle(.secondary).padding(.trailing, 19)
                .accessibilityLabel(label).frame(height: 26)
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
