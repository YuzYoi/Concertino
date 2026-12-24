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

/// Keep a full-size request editor beside the role settings only when
/// both fit. Switching arrangements must preserve the draft and focus.
struct EnsembleLayout {
    let width: CGFloat
    let gap: CGFloat
    var sideBySide: Bool { width >= 1024 }
    var settingsWidth: CGFloat? {
        sideBySide ? max(360, ((width - 2 * DetailLayout.pageInset) / 3).rounded()) : nil
    }
    var workWidth: CGFloat { width - (settingsWidth.map { $0 + gap } ?? 0) }
}

struct EnsembleView: View {
    @Environment(\.detailLayout) private var pageLayout
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @ObservedObject var coordinator: EnsembleStore
    let path: String
    let width: CGFloat

    private var project: EnsembleProject? { store.ensembleProject(at: path) }

    var body: some View {
        DetailScrollView {
            let selected = project
            let layout = EnsembleLayout(width: width, gap: pageLayout.gap)
            VStack(alignment: .leading, spacing: pageLayout.gap) {
                DetailTitleLabel(title: lang.text("Ensemble")) {
                    EnsembleMark(coordinator: coordinator, size: 30)
                }
                .frame(height: DetailLayout.pageTitleHeight)
                TimelineView(.everyMinute) { _ in
                    let budgets = store.ensembleBudgets()
                    let columns = layout.sideBySide
                        ? AnyLayout(HStackLayout(alignment: .top, spacing: pageLayout.gap))
                        : AnyLayout(VStackLayout(alignment: .leading, spacing: pageLayout.gap))
                    columns {
                        VStack(alignment: .leading, spacing: pageLayout.gap) {
                            if coordinator.path != path, let active = coordinator.path {
                                SectionCard {
                                    Button(lang.text("Return to Ensemble in %@", store.treeLabel(active))) {
                                        store.select(.ensemble(active))
                                    }
                                    .buttonStyle(InlineActionStyle(appearance: .tinted))
                                }
                            } else if !coordinator.phase.locked {
                                if let selected, store.canCollaborate, selected.ready, store.isProjectConnected(selected.path) {
                                    composer(selected, budgets: budgets, layout: layout)
                                } else {
                                    connection(selected)
                                }
                            }
                            if coordinator.path == path, let run = coordinator.run {
                                EnsembleProgress(coordinator: coordinator, run: run)
                            }
                            if layout.sideBySide {
                                SectionCard {
                                    EnsembleCapacity(budgets: budgets, usesClaude: coordinator.rules.usesClaude,
                                                     width: layout.workWidth, standalone: true)
                                }
                            }
                        }
                        EnsemblePreferences(coordinator: coordinator, budgets: budgets, project: selected, layout: layout)
                            .frame(width: layout.settingsWidth)
                    }
                    .fixedSize(horizontal: false, vertical: layout.sideBySide)
                }
                if store.workspace.disabledAgents.isEmpty, let root = coordinator.historyRoot,
                   let archive = EnsembleHistory(path: path, connection: store.desktopConnections[path], root: root) {
                    EnsembleHistoryList(coordinator: coordinator, archive: archive).id(archive.folder)
                }
            }
            .frame(maxWidth: pageLayout.dashboardWidth, alignment: .leading)
            .padding(.horizontal, DetailLayout.pageInset)
            .padding(.top, pageLayout.topInset)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity)
        }
        .onChange(of: coordinator.phase.locked) { _, locked in
            if !locked, store.route == .ensemble(path) { coordinator.chooseProject(path) }
        }
        .onAppear {
            coordinator.chooseProject(path)
            if store.contentVisible { store.refreshMenuIfNeeded() }
        }
    }

    @ViewBuilder private var workingFolder: some View {
        let title = displayPath(path)
        let group = store.tree.group[path] ?? path
        let paths = store.tree.sources[group] ?? [path]
        if paths.count > 1 {
            Menu {
                ForEach(paths, id: \.self) { folder in
                    Button(displayPath(folder)) { store.select(.ensemble(folder)) }
                }
            } label: {
                ProjectItemLabel(title: title, hasMenu: true).font(.callout).foregroundStyle(.secondary)
            }
            .ensembleMenu(lang.text("Working folder"), value: title)
            .disabled(coordinator.phase.locked)
            .help(lang.text("Working folder") + " · " + title)
        } else {
            ProjectItemLabel(title: title)
                .font(.callout).foregroundStyle(.secondary).help(title)
        }
    }

    private func connection(_ project: EnsembleProject?) -> some View {
        let agent = Agent.allCases.first { project?.reference(for: $0) == nil }
        let enabled = store.desktopConnections[path]?.isConnected == true
        let link = store.projectLinks[path]
        let clientIssue = enabled && link != nil && link != .connected
        let checking = store.pendingConnections[path] != nil || (enabled && link == nil)
        let message = !store.canCollaborate ? lang.text("Enable Codex and Antigravity in Settings.")
            : agent.map { lang.text("Open a conversation in this folder in %@ first.", $0.name) }
            ?? (checking ? lang.text("Checking MCP configuration")
                : clientIssue ? link?.guidance(in: lang) : nil)
            ?? lang.text(store.desktopConnections[path]?.unavailableReason ?? "Allow both apps to work in this folder before sending.")
        return SectionCard {
            workingFolder.padding(.bottom, 6)
            HStack(spacing: 8) {
                Text(message).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if !store.canCollaborate || (agent == nil && !checking) {
                    Button {
                        if !store.canCollaborate { store.openSettings(.sources) }
                        else if clientIssue { store.openSettings(.general) }
                        else { store.libraryEditor = .access(path) }
                    } label: {
                        HStack(spacing: 4) {
                            Text(lang.text(store.canCollaborate && !clientIssue ? "Review access" : "Settings"))
                            Image(systemName: "chevron.forward").font(.system(size: 9, weight: .medium))
                        }.font(.callout).fixedSize()
                    }
                    .buttonStyle(InlineActionStyle(inset: 4, minimumHeight: 26))
                }
            }.frame(minHeight: 26)
        }
    }

    private func composer(_ project: EnsembleProject, budgets: EnsembleStore.Budgets, layout: EnsembleLayout) -> some View {
        let preferred = coordinator.chosenDesigner ??
            coordinator.rules.assignments(budgets, transferIfEmpty: false)[.designer] ?? .antigravity
        let agent = EnsembleRules.available(preferred, in: budgets)
        let sessions = project.conversations(for: agent)
        let selected = sessions.first(where: { $0.id == coordinator.selectedSession })
        let mismatch = agent == preferred && coordinator.selectedSession != nil && selected == nil
        let unavailable = budgets[agent]?.depleted == true
        let overLimit = coordinator.draft.utf8.count > 48_000
        let canSend = !coordinator.phase.locked && !coordinator.quitting && !unavailable && !overLimit && !mismatch &&
            !coordinator.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        func send() {
            guard canSend else { return }
            submit(project, preferred: preferred, agent: agent, selected: selected)
        }
        let title = selected?.displayTitle(in: lang) ?? lang.text(mismatch ? "Choose a conversation" : "New conversation")
        return SectionCard {
            VStack(alignment: .leading, spacing: 10 + pageLayout.extra / 2) {
                HStack {
                    workingFolder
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
                        .textFieldStyle(.plain).lineLimit((layout.sideBySide ? 5 : 3)...8)
                        .composerReturn(enabled: canSend, action: send)
                        .help(lang.text("Return to send, Shift-Return for a new line"))
                        .accessibilityLabel(lang.text("Request for Designer"))
                        .padding(.horizontal, 4).padding(.top, 3)
                        .frame(maxHeight: layout.sideBySide ? .infinity : nil, alignment: .topLeading)
                    HStack(spacing: 6) {
                        Text(verbatim: EnsembleRole.designer.rawValue)
                            .font(.callout).foregroundStyle(.secondary).padding(.leading, 4).fixedSize()
                        DesignerPicker(coordinator: coordinator, agent: agent, automatic: coordinator.rules.assignments(budgets)[.designer] ?? .antigravity)
                            .fixedSize()
                        Hairline(axis: .vertical).frame(height: 12)
                        DesignerConversationPicker(coordinator: coordinator, agent: agent, title: title,
                                                   sessions: sessions)
                            .frame(minWidth: 104, alignment: .leading)
                        Spacer(minLength: 2)
                        EnsembleModelButton(coordinator: coordinator, project: project, agent: agent,
                                            session: selected, composer: true)
                            .layoutPriority(1)
                        Button(action: send) { SendGlyph(agent: agent) }
                            .buttonStyle(.plain).fixedSize().keyboardShortcut(.return, modifiers: .command)
                            .help(lang.text("Send to Designer")).accessibilityLabel(lang.text("Send to Designer"))
                            .disabled(!canSend)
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
                } else {
                    Text(coordinator.confirm
                         ? lang.text("Review %@’s plan before tasks are sent.", agent.name)
                         : lang.text("This request can send tasks and results to both clients automatically."))
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func submit(_ project: EnsembleProject, preferred: Agent, agent: Agent, selected: Session?) {
        do {
            let request = try coordinator.request(project: project, preferred: preferred, agent: agent, selected: selected,
                                                  budgets: store.ensembleBudgets(), goal: coordinator.draft,
                                                  confirm: coordinator.confirm)
            coordinator.start(request, access: store.ensembleAccess())
        } catch { store.alert = lang.text(error.localizedDescription) }
    }
}
