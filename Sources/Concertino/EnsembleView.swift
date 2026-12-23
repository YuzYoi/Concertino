import ConcertinoCore
import SwiftUI

struct EnsembleMark: View {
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
    let path: String
    let width: CGFloat

    private var project: EnsembleProject? { store.ensembleProject(at: path) }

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
                        if coordinator.path != path, let active = coordinator.path {
                            SectionCard {
                                Button(lang.text("Return to Ensemble in %@", store.treeLabel(active))) {
                                    store.select(.ensemble(active))
                                }
                                .buttonStyle(InlineActionStyle(appearance: .tinted))
                            }
                        } else if !coordinator.phase.locked {
                            if let selected, store.canCollaborate, selected.ready, store.isProjectConnected(selected.path) {
                                composer(selected, budgets: budgets)
                            } else {
                                connection(selected)
                            }
                        }
                        if coordinator.path == path, let run = coordinator.run {
                            EnsembleProgress(coordinator: coordinator, run: run)
                        }
                        EnsemblePreferences(coordinator: coordinator, budgets: budgets, project: selected, width: width)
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
        .onChange(of: coordinator.phase.locked) { _, locked in
            if !locked, store.route == .ensemble(path) { coordinator.chooseProject(path) }
        }
        .onAppear {
            coordinator.chooseProject(path)
            if store.contentVisible { store.refreshMenuIfNeeded() }
        }
    }

    @ViewBuilder private func projectMenu(_ selected: EnsembleProject?) -> some View {
        let title = displayPath(path)
        let group = store.tree.group[path] ?? path
        let paths = store.tree.sources[group] ?? [path]
        if paths.count > 1 {
            Menu {
                ForEach(paths, id: \.self) { folder in
                    Button(displayPath(folder)) { store.select(.ensemble(folder)) }
                }
            } label: { EnsembleMenuLabel(title: title, symbol: "folder") }
            .ensembleMenu(lang.text("Projects"), value: title)
            .disabled(coordinator.phase.locked)
            .help(title)
        } else {
            Label(title, systemImage: "folder").lineLimit(1).truncationMode(.middle)
                .font(.callout).foregroundStyle(.secondary).help(title)
        }
    }

    private func connection(_ project: EnsembleProject?) -> some View {
        let agent = Agent.allCases.first { project?.reference(for: $0) == nil }
        let message = !store.canCollaborate ? lang.text("Enable Codex and Antigravity in Settings.")
            : agent.map { lang.text("Open a conversation in this folder in %@ first.", $0.name) }
            ?? lang.text("Allow both apps to work in this folder before sending.")
        return SectionCard {
            projectMenu(project).padding(.bottom, 6)
            HStack(spacing: 8) {
                Text(message).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if !store.canCollaborate || agent == nil {
                    Button {
                        if !store.canCollaborate { store.openSettings(.sources) }
                        else { store.libraryEditor = .access(store.tree.group[path] ?? path) }
                    } label: {
                        HStack(spacing: 4) {
                            Text(lang.text(store.canCollaborate ? "Review access" : "Settings"))
                            Image(systemName: "chevron.forward").font(.system(size: 9, weight: .medium))
                        }.font(.callout).fixedSize()
                    }
                    .buttonStyle(InlineActionStyle(inset: 4, minimumHeight: 26))
                }
            }.frame(minHeight: 26)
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
                              prompt: Text(lang.text("What would you like %@ to coordinate?", agent.name)), axis: .vertical)
                        .textFieldStyle(.plain).lineLimit(2...6)
                        .accessibilityLabel(lang.text("Request for Designer"))
                        .padding(.horizontal, 4).padding(.top, 3)
                    HStack(spacing: 6) {
                        if width >= 535 {
                            Text(lang.text("Lead")).foregroundStyle(.secondary).padding(.leading, 4)
                        }
                        DesignerPicker(coordinator: coordinator, agent: agent, automatic: coordinator.rules.assignments(budgets)[.designer] ?? .antigravity)
                            .fixedSize()
                        if width >= 535 {
                            Text(lang.text("Session")).foregroundStyle(.secondary).padding(.leading, 8)
                        }
                        DesignerConversationPicker(coordinator: coordinator, agent: agent, title: title,
                                                   sessions: sessions)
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
