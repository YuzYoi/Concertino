import ConcertinoCore
import SwiftUI

struct EnsembleMark: View {
    let size: CGFloat

    var body: some View {
        Image(nsImage: ScoreMark.ensembleImage).renderingMode(.template).resizable()
            .frame(width: size, height: size).foregroundStyle(.primary).accessibilityHidden(true)
    }
}

/// Only the preferences split into columns. The title and editor share their outer edges.
struct EnsembleLayout {
    let width: CGFloat
    let gap: CGFloat
    var contentWidth: CGFloat { DetailLayout.contentWidth(in: width) }
    // Leave both columns visible even with a 340 pt sidebar in the minimum window.
    var columnWidth: CGFloat { contentWidth / 2 - gap }
    var pairedPreferences: Bool { columnWidth >= 260 }
    var stackedControls: Bool { width < 595 }
}

struct EnsembleView: View {
    @Environment(\.detailLayout) private var pageLayout
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @Environment(\.colorScheme) private var scheme
    @FocusState private var editingRequest: Bool
    @ObservedObject var coordinator: EnsembleStore
    let path: String
    let width: CGFloat

    private var project: EnsembleProject? { store.ensembleProject(at: path) }

    private var automaticConnection: String? {
        guard store.isShowing(.ensemble(path)), !coordinator.phase.locked,
              !coordinator.quitting, let project = store.ensembleDraftProject(at: path),
              let id = store.desktopConnections[path]?.automaticTarget,
              project.reference(for: .antigravity)?.projectID == id else { return nil }
        return id
    }

    var body: some View {
        DetailScrollView {
            let selected = project
            let layout = EnsembleLayout(width: width, gap: pageLayout.gap)
            VStack(alignment: .leading, spacing: pageLayout.gap) {
                TimelineView(.everyMinute) { _ in
                    let budgets = store.ensembleBudgets()
                    if let active = coordinator.path, active != path,
                       store.ensembleDraftProject(at: active) != nil {
                        Button(lang.text("Return to Ensemble in %@", store.treeLabel(active))) {
                            store.select(.ensemble(active))
                        }
                        .buttonStyle(InlineActionStyle(appearance: .tinted))
                    } else {
                        VStack(alignment: .leading, spacing: pageLayout.gap) {
                            EnsemblePreferences(coordinator: coordinator, budgets: budgets,
                                                project: selected, layout: layout)
                            if coordinator.path == path, !coordinator.phase.locked,
                               let ready = store.ensembleDraftProject(at: path) {
                                composer(ready, budgets: budgets, layout: layout)
                            }
                            if coordinator.path == path, let run = coordinator.run {
                                EnsembleProgress(coordinator: coordinator, run: run)
                            }
                        }
                    }
                }
                if store.workspace.disabledAgents.isEmpty, let root = coordinator.historyRoot,
                   let archive = EnsembleHistory(path: path, connection: store.desktopConnections[path], root: root) {
                    EnsembleHistoryList(coordinator: coordinator, archive: archive, width: width).id(archive.folder)
                }
            }
            .frame(maxWidth: layout.contentWidth, alignment: .leading)
            .padding(.horizontal, DetailLayout.pageInset)
            .padding(.top, pageLayout.topInset)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity)
        }
        .task(id: store.ensembleMetadataSource) {
            await store.refreshEnsembleModel()
        }
        .task(id: automaticConnection) {
            guard !Task.isCancelled, let id = automaticConnection else { return }
            await store.setDesktopConnection(true, path: path, id: id, automatic: true)
        }
        .onChange(of: coordinator.phase.locked) { _, locked in
            if !locked, store.route == .ensemble(path) { coordinator.chooseProject(path) }
        }
        .onAppear {
            coordinator.chooseProject(path)
            if store.contentVisible { store.refreshMenuIfNeeded() }
        }
    }

    @ViewBuilder private func connectionIssue(_ project: EnsembleProject) -> some View {
        if store.pendingConnections[path] == nil, store.desktopConnections[path]?.isConnected == true {
            if !project.matchesConnection(store.desktopConnections[path]) {
                Text(lang.text("The calling project or session link has changed."))
            } else if let link = store.projectLinks[path] {
                if link != .connected {
                    HStack(spacing: 8) {
                        Text(link.guidance(in: lang)).fixedSize(horizontal: false, vertical: true)
                        Button(lang.text("Settings")) { store.openSettings(.general) }
                            .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 9, minimumHeight: 26))
                    }
                }
            } else {
                Text(lang.text("Checking MCP configuration"))
            }
        } else if let reason = store.connectionErrors[path] ?? store.desktopConnections[path]?.unavailableReason {
            Text(lang.text(reason))
        } else if case .recoverable = store.desktopConnections[path] {
            Text(lang.text("Add this folder to Projects in Antigravity Desktop."))
        }
    }

    private func composer(_ project: EnsembleProject, budgets: EnsembleStore.Budgets, layout: EnsembleLayout) -> some View {
        let connected = store.isEnsembleConnected(project)
        let preferred = coordinator.chosenDesigner ??
            coordinator.rules.assignments(budgets, transferIfEmpty: false)[.designer] ?? .antigravity
        let agent = EnsembleRules.available(preferred, in: budgets)
        let sessions = project.conversations(for: agent)
        let selected = sessions.first(where: { $0.id == coordinator.selectedSession })
        let mismatch = agent == preferred && coordinator.selectedSession != nil && selected.map(project.acceptsDesigner) != true
        let unavailable = budgets[agent]?.depleted == true
        let overLimit = coordinator.draft.utf8.count > 48_000 || coordinator.draft.utf8.contains(0)
        let canSend = connected && !store.resolvingEnsembleModel && coordinator.path == path && !coordinator.phase.locked &&
            !coordinator.quitting && !unavailable && !mismatch && StudioDraft.isValid(coordinator.draft)
        func send() {
            guard canSend, !store.resolvingEnsembleModel, coordinator.path == path, !coordinator.phase.locked, !coordinator.quitting,
                  let project = store.ensembleDraftProject(at: path, designer: selected),
                  store.isEnsembleConnected(project) else { return }
            submit(project, preferred: preferred, agent: agent, selected: selected)
        }
        let title = selected?.displayTitle(in: lang) ?? lang.text(mismatch ? "Choose a conversation" : "New conversation")
        return VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 8) {
                TextField("", text: $coordinator.draft, axis: .vertical)
                    .font(pageLayout.readerTypography.body.weight(.regular))
                    .textFieldStyle(.plain).lineLimit(3...8)
                    .frame(minHeight: 52 + pageLayout.extra * 7, alignment: .topLeading)
                    .focused($editingRequest)
                    .composerReturn(enabled: canSend, action: send)
                    .accessibilityLabel(lang.text("Request for Designer"))
                    .padding(.horizontal, 4).padding(.top, 2)
                if connected {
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
                connectionIssue(project).font(.callout).foregroundStyle(.secondary)
            } else if unavailable || mismatch || overLimit {
                Text(lang.text(overLimit ? "Enter a request of up to 48 KB."
                               : mismatch ? "The calling project or session link has changed."
                               : "No confirmed quota is available. Check both clients before continuing."))
                    .font(.callout).foregroundStyle(.secondary)
            } else if preferred != agent {
                Text(lang.text("%@ is out of quota. %@ will take over in a new conversation.", preferred.name, agent.name))
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func submit(_ project: EnsembleProject, preferred: Agent, agent: Agent, selected: Session?) {
        do {
            let request = try coordinator.request(project: project, preferred: preferred, agent: agent, selected: selected,
                                                  budgets: store.ensembleBudgets())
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
                EnsembleModelButton(coordinator: coordinator, project: project,
                                    client: .init(agent: agent, session: selected, designWork: true), composer: true)
                Button(action: send) { SendGlyph(agent: agent) }
                    .buttonStyle(.plain).fixedSize().keyboardShortcut(.return, modifiers: .command)
                    .help(lang.text("Send to Designer")).accessibilityLabel(lang.text("Send to Designer"))
                    .disabled(!canSend)
            }
            .layoutPriority(1)
        }
    }
}
