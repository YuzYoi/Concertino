import ConcertinoCore
import SwiftUI

struct EnsembleMark: View {
    let size: CGFloat

    var body: some View {
        Image(nsImage: ScoreMark.ensembleImage).renderingMode(.template).resizable()
            .frame(width: size, height: size).foregroundStyle(.primary).accessibilityHidden(true)
    }
}

/// Reserve enough room for both the editor and the conversation list
/// (or the role controls when requested). Resizing keeps the editor alive.
struct EnsembleLayout {
    let width: CGFloat
    let gap: CGFloat
    var sideBySide: Bool { width >= 1024 }
    var settingsWidth: CGFloat? {
        sideBySide ? max(360, ((width - 2 * DetailLayout.pageInset) / 3).rounded()) : nil
    }
    var workWidth: CGFloat { width - (settingsWidth.map { $0 + gap } ?? 0) }
    var stackedControls: Bool { workWidth < 595 }
}

struct EnsembleView: View {
    @Environment(\.detailLayout) private var pageLayout
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @Environment(\.colorScheme) private var scheme
    @FocusState private var editingRequest: Bool
    @ViewState private var showingPreferences = false
    @ObservedObject var coordinator: EnsembleStore
    let path: String
    let width: CGFloat

    private var project: EnsembleProject? { store.ensembleProject(at: path) }

    var body: some View {
        DetailScrollView {
            let selected = project
            let layout = EnsembleLayout(width: width, gap: pageLayout.gap)
            VStack(alignment: .leading, spacing: pageLayout.gap) {
                HStack(spacing: 8) {
                    DetailTitleLabel(title: lang.text("Ensemble")) { EnsembleMark(size: 30) }
                    Spacer(minLength: 0)
                    preferencesButton
                }
                .frame(height: DetailLayout.pageTitleHeight)
                TimelineView(.everyMinute) { _ in
                    let budgets = store.ensembleBudgets()
                    let sessions = store.sessionList(for: .project(path), treeFilter: store.treeFilter).rows
                    let columnWidth = layout.settingsWidth.map { $0 - pageLayout.gap }
                    let columns = layout.sideBySide
                        ? AnyLayout(HStackLayout(alignment: .top, spacing: 2 * pageLayout.gap))
                        : AnyLayout(VStackLayout(alignment: .leading, spacing: pageLayout.gap + 8))
                    columns {
                        VStack(alignment: .leading, spacing: pageLayout.gap) {
                            if coordinator.path != path, let active = coordinator.path {
                                Button(lang.text("Return to Ensemble in %@", store.treeLabel(active))) {
                                    store.select(.ensemble(active))
                                }
                                .buttonStyle(InlineActionStyle(appearance: .tinted))
                            } else if !coordinator.phase.locked {
                                composer(selected, budgets: budgets, layout: layout)
                            }
                            if coordinator.path == path, let run = coordinator.run {
                                EnsembleProgress(coordinator: coordinator, run: run)
                            }
                            if showingPreferences && layout.sideBySide {
                                EnsembleCapacity(budgets: budgets, usesClaude: coordinator.rules.usesClaude,
                                                 width: layout.workWidth, standalone: true)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        if showingPreferences {
                            EnsemblePreferences(coordinator: coordinator, budgets: budgets, project: selected, layout: layout)
                                .frame(width: columnWidth)
                        } else if !sessions.isEmpty {
                            StudioConversations(sessions: sessions, compact: layout.sideBySide || width < 515)
                                .id(path).frame(width: columnWidth)
                        }
                    }
                }
                if store.workspace.disabledAgents.isEmpty, let root = coordinator.historyRoot,
                   let archive = EnsembleHistory(path: path, connection: store.desktopConnections[path], root: root) {
                    EnsembleHistoryList(coordinator: coordinator, archive: archive, width: width).id(archive.folder)
                }
            }
            .frame(maxWidth: pageLayout.dashboardWidth, alignment: .leading)
            .padding(.horizontal, DetailLayout.pageInset)
            .padding(.top, pageLayout.topInset)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity)
        }
        .onChange(of: path) { showingPreferences = false }
        .onChange(of: coordinator.phase.locked) { _, locked in
            if locked { showingPreferences = false }
            if !locked, store.route == .ensemble(path) { coordinator.chooseProject(path) }
        }
        .onAppear {
            coordinator.chooseProject(path)
            if store.contentVisible { store.refreshMenuIfNeeded() }
        }
    }

    private var preferencesButton: some View {
        Button { showingPreferences.toggle() } label: {
            HStack(spacing: 7) {
                Image(systemName: WorkspaceSymbol.preferences)
                Text(lang.text("Roles & models"))
                Image(systemName: showingPreferences ? "chevron.up" : "chevron.down")
                    .font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary)
            }
            .font(.callout)
        }
        .buttonStyle(InlineActionStyle(inset: 7, minimumHeight: 30, presented: showingPreferences))
        .accessibilityAddTraits(showingPreferences ? .isSelected : [])
        .help([lang.text("Role preferences"), lang.text("Models & effort"), lang.text("Remaining quota")].joined(separator: " · "))
    }

    private var projectIdentity: some View {
        let tree = store.tree
        let name = tree.label(path)
        let group = tree.group[path] ?? path
        let paths = tree.sources[group] ?? [path]
        let showFolder = paths.count > 1 || tree.duplicateNames.contains(name) || name != (path as NSString).lastPathComponent
        let title = Text(verbatim: name)
            .font(.system(size: 16, weight: .medium))
            .lineLimit(1).truncationMode(.middle).help(showFolder ? name : displayPath(path))
        return HStack(spacing: 9) {
            ScoreMotif(ScoreTheme.index(for: group), size: 34)
            // Keep the destination visible for merged, renamed or same-name projects.
            if showFolder {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { title; workingFolder(paths) }.fixedSize()
                    VStack(alignment: .leading, spacing: 1) { title; workingFolder(paths) }
                }
            } else {
                title.accessibilityValue(lang.text("Working folder") + " · " + displayPath(path))
            }
        }
    }

    @ViewBuilder private func workingFolder(_ paths: [String]) -> some View {
        let title = displayPath(path)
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
            Text(verbatim: title)
                .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(title)
                .accessibilityLabel(lang.text("Working folder")).accessibilityValue(title)
        }
    }

    private func connection(_ project: EnsembleProject?) -> some View {
        let missing = Agent.allCases.filter { project?.reference(for: $0) == nil }
        let enabled = store.desktopConnections[path]?.isConnected == true
        let link = store.projectLinks[path]
        let clientIssue = enabled && link != nil && link != .connected
        let checking = store.pendingConnections[path] != nil || (enabled && link == nil)
        let message: String
        if !store.canCollaborate {
            message = lang.text("Enable Codex and Antigravity in Settings.")
        } else if !missing.isEmpty {
            let names = missing.map(\.name).formatted(.list(type: .and).locale(lang.locale))
            message = lang.text("Open a conversation in this folder in %@ first.", names)
        } else if checking {
            message = lang.text("Checking MCP configuration")
        } else if clientIssue, let guidance = link?.guidance(in: lang) {
            message = guidance
        } else {
            message = lang.text(store.desktopConnections[path]?.unavailableReason ?? "Allow both apps to work in this folder before sending.")
        }
        return HStack(spacing: 8) {
            Text(message).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if !store.canCollaborate || (missing.isEmpty && !checking) {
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
                .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 9, minimumHeight: 26))
            }
        }.frame(minHeight: 26)
    }

    private func composer(_ project: EnsembleProject?, budgets: EnsembleStore.Budgets, layout: EnsembleLayout) -> some View {
        let connected = project?.ready == true && store.canCollaborate && store.isProjectConnected(path)
        let preferred = coordinator.chosenDesigner ??
            coordinator.rules.assignments(budgets, transferIfEmpty: false)[.designer] ?? .antigravity
        let agent = EnsembleRules.available(preferred, in: budgets)
        let sessions = project?.conversations(for: agent) ?? []
        let selected = sessions.first(where: { $0.id == coordinator.selectedSession })
        let mismatch = agent == preferred && coordinator.selectedSession != nil && selected == nil
        let unavailable = budgets[agent]?.depleted == true
        let overLimit = coordinator.draft.utf8.count > 48_000 || coordinator.draft.utf8.contains(0)
        let canSend = connected && coordinator.path == path && !coordinator.phase.locked &&
            !coordinator.quitting && !unavailable && !mismatch && StudioDraft.isValid(coordinator.draft)
        func send() {
            guard canSend, let project, coordinator.path == path, !coordinator.phase.locked,
                  store.isProjectConnected(path) else { return }
            submit(project, preferred: preferred, agent: agent, selected: selected)
        }
        let title = selected?.displayTitle(in: lang) ?? lang.text(mismatch ? "Choose a conversation" : "New conversation")
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                projectIdentity
                Spacer(minLength: 4)
                if connected {
                    let hint = lang.text("Review %@’s plan before tasks are sent.", agent.name)
                    HStack(spacing: 8) {
                        Text(lang.text("Confirm tasks before sending")).font(.callout).foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Toggle(lang.text("Confirm tasks before sending"), isOn: $coordinator.confirm)
                            .toggleStyle(AppSwitchStyle()).controlSize(.mini)
                            .accessibilityHint(hint)
                    }
                    .fixedSize().help(hint)
                    .disabled(coordinator.phase.locked)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                TextField("", text: $coordinator.draft,
                          prompt: Text(connected ? lang.text("What would you like %@ to coordinate?", agent.name)
                                        : lang.text("Draft a request while you set up Ensemble.")), axis: .vertical)
                    .font(.system(size: 15 + pageLayout.readerTypography.increase))
                    .textFieldStyle(.plain).lineLimit(4...8)
                    .focused($editingRequest)
                    .composerReturn(enabled: canSend, action: send)
                    .help(lang.text(connected ? "Return to send, Shift-Return for a new line" : "Request for Designer"))
                    .accessibilityLabel(lang.text("Request for Designer"))
                    .padding(.horizontal, 5).padding(.top, 4)
                    .overlay(alignment: .bottomLeading) {
                        if coordinator.draft.isEmpty {
                            StudioSuggestions { prompt in
                                guard coordinator.path == path, coordinator.draft.isEmpty,
                                      !coordinator.phase.locked, !coordinator.quitting else { return }
                                coordinator.draft = prompt
                                editingRequest = true
                            }
                        }
                    }
                if connected, let project {
                    DesignerBar(coordinator: coordinator, project: project, agent: agent, selected: selected,
                                title: title, stacked: layout.stackedControls, canSend: canSend, send: send)
                }
            }
            .padding(10)
            .overlay {
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .strokeBorder(editingRequest ? store.profileMark(for: .agent(agent), in: scheme).opacity(0.48)
                                                 : Color.primary.opacity(0.14), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .disabled(coordinator.phase.locked)
            if !connected {
                connection(project)
            } else if unavailable || mismatch || overLimit {
                Text(lang.text(overLimit ? "Enter a request of up to 48 KB."
                               : mismatch ? "The calling project or session link has changed."
                               : "No confirmed quota is available. Check both clients before continuing."))
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                if preferred != agent {
                    Text(lang.text("%@ is out of quota. %@ will take over in a new conversation.", preferred.name, agent.name))
                        .font(.callout).foregroundStyle(.secondary)
                }
                if !coordinator.confirm {
                    Text(lang.text("This request can send tasks and results to both clients automatically."))
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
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

/// Compress the conversation title before the model. If both won't fit,
/// keep the model adjacent to the send button on a second line.
private struct DesignerBar: View {
    @Environment(\.appLanguage) private var lang
    @EnvironmentObject private var store: AppStore
    @ObservedObject var coordinator: EnsembleStore
    let project: EnsembleProject
    let agent: Agent
    let selected: Session?
    let title: String
    let stacked: Bool
    let canSend: Bool
    let send: () -> Void

    var body: some View {
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                             : AnyLayout(HStackLayout(spacing: 6))
        layout {
            HStack(spacing: 6) {
                EnsembleClientPicker(title: EnsembleRole.designer.rawValue, agent: agent, path: project.path) { choice in
                    if choice != agent { coordinator.chooseDesigner(choice) }
                }
                .help(lang.text("The Designer receives your request and coordinates the work."))
                .accessibilityHint(lang.text("The Designer receives your request and coordinates the work."))
                .fixedSize()
                DesignerConversationPicker(coordinator: coordinator, agent: agent, title: title,
                                           sessions: project.conversations(for: agent))
                    .frame(minWidth: 90, alignment: .leading)
                if let selected {
                    Button { store.openInLibrary(selected.id, rememberRoute: true) } label: {
                        Image(systemName: "arrow.up.right").font(.callout)
                    }
                    .buttonStyle(DetailIconStyle())
                    .help(lang.text("Open conversation"))
                    .accessibilityLabel(lang.text("Open conversation")).accessibilityValue(title)
                }
                Spacer(minLength: 2)
            }
            HStack(spacing: 6) {
                if stacked { Spacer(minLength: 0) }
                EnsembleModelButton(coordinator: coordinator, project: project, agent: agent,
                                    session: selected, composer: true)
                Button(action: send) { SendGlyph(agent: agent) }
                    .buttonStyle(.plain).fixedSize().keyboardShortcut(.return, modifiers: .command)
                    .help(lang.text("Send to Designer")).accessibilityLabel(lang.text("Send to Designer"))
                    .disabled(!canSend)
            }
            .layoutPriority(1)
        }
    }
}
