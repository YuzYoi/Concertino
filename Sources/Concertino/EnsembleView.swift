import ConcertinoCore
import SwiftUI

struct EnsembleShortcut: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    let coordinator: EnsembleStore

    var body: some View {
        Button {
            if case .project(let path) = store.route, coordinator.run == nil, coordinator.draft.isEmpty {
                coordinator.chooseProject(path)
            }
            store.select(.ensemble, recordHistory: true)
        } label: {
            HStack(spacing: 5) {
                EnsembleMark(coordinator: coordinator, size: 19)
                Text(lang.text("Ensemble")).lineLimit(1)
            }
            .padding(.horizontal, 5)
        }
        .buttonStyle(InlineActionStyle(inset: 4, minimumHeight: 27))
        .accessibilityLabel(lang.text("Ensemble"))
        .help(lang.text("Ensemble"))
    }
}

private struct EnsembleMark: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var coordinator: EnsembleStore
    let size: CGFloat

    var body: some View {
        if coordinator.phase.running && !reduceMotion && store.contentVisible {
            TimelineView(.animation(minimumInterval: 1.0 / 24)) { tick in
                let fraction = tick.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: ScoreMark.period)
                mark.rotationEffect(.degrees(360 * fraction / ScoreMark.period))
            }
        } else { mark }
    }

    private var mark: some View {
        Image(nsImage: ScoreMark.ensembleImage).renderingMode(.template).resizable()
            .frame(width: size, height: size).foregroundStyle(.primary).accessibilityHidden(true)
    }
}

struct EnsembleView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @ObservedObject var coordinator: EnsembleStore
    let width: CGFloat

    private var project: EnsembleProject? {
        if let path = coordinator.path { return store.ensembleProject(at: path) }
        guard let candidate = store.library.projects.first(where: { store.isProjectConnected($0.path) }) ??
                store.library.projects.first else { return nil }
        return store.ensembleProject(at: candidate.path)
    }

    var body: some View {
        DetailScrollView {
            let selected = project
            VStack(alignment: .leading, spacing: DetailLayout.pageSpacing) {
                DetailTitleLabel(title: lang.text("Ensemble")) {
                    EnsembleMark(coordinator: coordinator, size: 30)
                }
                .frame(height: DetailLayout.pageTitleHeight)
                TimelineView(.everyMinute) { _ in
                    let budgets = store.ensembleBudgets()
                    VStack(alignment: .leading, spacing: DetailLayout.pageSpacing) {
                        if let selected, store.canCollaborate, selected.ready, store.isProjectConnected(selected.path) {
                            composer(selected, budgets: budgets)
                        } else if !coordinator.phase.locked {
                            connection(selected)
                        }
                        if let run = coordinator.run {
                            EnsembleProgress(coordinator: coordinator, run: run)
                        }
                        EnsemblePreferences(coordinator: coordinator, budgets: budgets, width: width)
                    }
                }
            }
            .frame(maxWidth: DesignTokens.contentMaxWidth, alignment: .leading)
            .padding(.horizontal, DetailLayout.pageInset)
            .padding(.top, DetailLayout.pageTopInset)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity)
        }
        .frame(width: width)
        .onAppear {
            if coordinator.path == nil, let first = project { coordinator.chooseProject(first.path) }
            if store.contentVisible { store.refreshMenuIfNeeded() }
        }
    }

    private func projectMenu(_ selected: EnsembleProject?) -> some View {
        let title = selected.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? lang.text("Choose project")
        let name = selected.map { ($0.path as NSString).lastPathComponent } ?? title
        return Menu {
            ForEach(store.library.projects) { project in
                Button { coordinator.chooseProject(project.path) } label: {
                    Text(verbatim: (project.path as NSString).abbreviatingWithTildeInPath)
                }
            }
        } label: {
            ViewThatFits(in: .horizontal) {
                EnsembleMenuLabel(title: title, symbol: "folder").fixedSize()
                EnsembleMenuLabel(title: name, symbol: "folder")
            }
        }
        .ensembleMenu(lang.text("Projects"), value: title)
        .disabled(coordinator.phase.locked || store.library.projects.isEmpty)
        .help(title)
    }

    private func connection(_ project: EnsembleProject?) -> some View {
        let key = !store.canCollaborate ? "Enable Codex and Antigravity in Settings."
            : project?.ready != true ? "Open a desktop conversation in this folder in each client."
            : "Connect both desktop clients before handing off."
        return SectionCard {
            projectMenu(project).padding(.bottom, 8)
            HStack(spacing: 12) {
                Text(lang.text(key)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if let project {
                    Button(lang.text("Open project")) { store.select(.project(project.path), recordHistory: true) }
                        .buttonStyle(InlineActionStyle(appearance: .tinted))
                }
            }
        }
    }

    private func composer(_ project: EnsembleProject, budgets: EnsembleStore.Budgets) -> some View {
        let preferred = coordinator.chosenDesigner ??
            coordinator.rules.assignments(budgets, transferIfEmpty: false)[.designer] ?? .antigravity
        let agent = EnsembleRules.available(preferred, in: budgets)
        let sessions = project.conversations(for: agent)
        let selected = sessions.first(where: { $0.id == coordinator.selectedSession })
        let mismatch = agent == preferred && coordinator.selectedSession != nil && selected == nil
        let unavailable = budgets[agent]?.depleted == true
        let overLimit = coordinator.draft.utf8.count > 48_000
        let title = selected?.displayTitle(in: lang) ?? lang.text(mismatch ? "Choose a conversation" : "New conversation")
        return SectionCard {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    projectMenu(project)
                    Spacer(minLength: 6)
                    HStack(spacing: 8) {
                        Text(lang.text("Confirm tasks before sending")).font(.callout).foregroundStyle(.secondary)
                        Toggle(lang.text("Confirm tasks before sending"), isOn: $coordinator.confirm)
                            .toggleStyle(AppSwitchStyle()).controlSize(.mini)
                    }
                    .fixedSize()
                    .disabled(coordinator.phase.locked)
                }
                VStack(alignment: .leading, spacing: 8) {
                    TextField("", text: $coordinator.draft,
                              prompt: Text(lang.text("What should the Designer coordinate?")), axis: .vertical)
                        .textFieldStyle(.plain).lineLimit(2...6)
                        .accessibilityLabel(lang.text("Request for Designer"))
                        .padding(.horizontal, 4).padding(.top, 3)
                    HStack(spacing: 6) {
                        if width >= 530 {
                            Text(verbatim: "Designer").foregroundStyle(.secondary).padding(.leading, 4)
                        }
                        Menu {
                            Button(lang.text("Automatic")) { coordinator.chooseDesigner(nil) }
                            ForEach(Agent.allCases, id: \.self) { agent in
                                Button(agent.name) { coordinator.chooseDesigner(agent) }
                            }
                        } label: {
                            EnsembleMenuLabel(title: agent.name, agent: agent)
                        }
                        .ensembleMenu("Designer", value: agent.name)
                        .fixedSize()
                        Divider().frame(height: 13)
                        Menu {
                            Button(lang.text("New conversation")) { coordinator.chooseDesigner(agent) }
                            Divider()
                            ForEach(sessions) { session in
                                Button { coordinator.chooseDesigner(agent, session: session) } label: {
                                    Text(verbatim: session.displayTitle(in: lang))
                                }
                            }
                        } label: {
                            EnsembleMenuLabel(title: title, symbol: selected == nil ? "plus" : nil)
                        }
                        .ensembleMenu(lang.text("Sessions"), value: title)
                        .help(title)
                        Spacer(minLength: 2)
                        Button { submit(project, preferred: preferred, agent: agent, selected: selected) } label: { SendGlyph(agent: agent) }
                            .buttonStyle(.plain).keyboardShortcut(.return, modifiers: .command)
                            .help(lang.text("Send to Designer")).accessibilityLabel(lang.text("Send to Designer"))
                            .disabled(coordinator.quitting || unavailable || overLimit || mismatch ||
                                      coordinator.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .padding(8).background(Surface.rule, in: RoundedRectangle(cornerRadius: 13))
                .disabled(coordinator.phase.locked)
                if unavailable || mismatch || overLimit {
                    Text(lang.text(overLimit ? "Enter a request of up to 48 KB."
                                   : mismatch ? "The calling project or session link has changed."
                                   : "No confirmed quota is available. Check both clients before continuing."))
                        .font(.callout).foregroundStyle(.secondary)
                } else if preferred != agent {
                    Text(lang.text("%@ is out of quota. %@ will take over in a new conversation.", preferred.name, agent.name))
                        .font(.callout).foregroundStyle(.secondary)
                } else if !coordinator.confirm {
                    Text(lang.text("This request can send tasks and results to both clients automatically."))
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func submit(_ project: EnsembleProject, preferred: Agent, agent: Agent, selected: Session?) {
        do {
            let budgets = store.ensembleBudgets()
            guard EnsembleRules.available(preferred, in: budgets) == agent else {
                throw EnsembleIssue("Quota changed. Check both clients before continuing.")
            }
            var rules = coordinator.rules
            rules[.designer] = preferred == .codex ? .codex : .antigravity
            let request = try EnsembleRequest(project: project, designer: selected, rules: rules,
                                              budgets: budgets, goal: coordinator.draft, confirm: coordinator.confirm)
            coordinator.start(request, access: store.ensembleAccess())
        } catch { store.alert = lang.text(error.localizedDescription) }
    }
}
