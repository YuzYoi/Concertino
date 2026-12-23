import ConcertinoCore
import SwiftUI

struct TreeFilterMenu: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang

    private func choice<T: Equatable>(_ title: String, _ value: T, _ binding: Binding<T>) -> some View {
        Toggle(title, isOn: Binding(get: { binding.wrappedValue == value }, set: { _ in binding.wrappedValue = value }))
    }

    var body: some View {
        let filter = $store.treeFilter
        HeaderIconMenu(style: InlineActionStyle(inset: 6, minimumHeight: 23)) {
            Section(lang.text("Agent")) {
                choice(lang.text("All agents"), nil, filter.agent)
                ForEach(store.detectedAgents, id: \.self) { agent in
                    choice(agent.name, Optional(agent), filter.agent)
                }
            }
            Section(lang.text("Status")) {
                ForEach(SessionFilter.Status.allCases, id: \.self) { status in
                    choice(lang.text(status.rawValue), status, filter.status)
                }
            }
            Toggle(lang.text("Include subagents"), isOn: filter.includesSubagents)
            if store.detectedAgents.contains(.antigravity) {
                Toggle(lang.text("Include Antigravity CLI"), isOn: filter.includesAntigravityCLI)
            }
            if store.treeFilter != SessionFilter() {
                Button(lang.text("Reset filters")) { filter.wrappedValue = SessionFilter() }
            }
            Divider()
            Button(lang.text("Collapse all")) { store.expandedFolders = [] }
            if store.previousOrganization != nil {
                Button(lang.text("Undo last change")) { store.undoOrganization() }
            }
        } label: {
            HStack(spacing: 6) {
                Text(store.treeFilter.agent?.name ?? lang.text(store.treeFilter == SessionFilter() ? "All" : "Filter"))
                    .font(.system(size: 11)).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .medium))
            }
            .foregroundStyle(store.treeFilter == SessionFilter() ? Color.secondary : .accentColor)
        }
        .help(lang.text("Filter")).accessibilityLabel(lang.text("Filter"))
    }
}

/// Always keep a single row per conversation. Rows are siblings in the
/// outer LazyVStack so opening a large folder does not instantiate every menu.
struct ProjectTree: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    let paths: [String]
    var searching = false
    var didSelect: () -> Void = {}

    var body: some View {
        let selection = store.activeReaderID
        let filter = store.treeFilter
        ForEach(paths, id: \.self) { path in
            let route = Route.folder(path)
            let open = store.expandedFolders.contains(path) || searching
            let selected = store.route == route
            let home = store.route?.ensemblePath.flatMap { store.tree.group[$0] }
            TreeFolderRow(path: path, expanded: open, selected: home == path || (selected && (!open || selection == nil)),
                          didSelect: didSelect)
            if open {
                let list = store.sessionList(for: route, treeFilter: filter)
                if list.rows.isEmpty {
                    Button(lang.text(list.total == 0 ? "No sessions yet" : "Show all sessions")) {
                        if list.total != 0 {
                            var all = SessionFilter(includesAntigravityCLI: true)
                            all.status = .all
                            all.includesSubagents = true
                            store.treeFilter = all
                        }
                    }
                    .font(.callout).foregroundStyle(.secondary).buttonStyle(.plain)
                    .padding(.leading, 36).frame(height: 26).disabled(list.total == 0)
                } else {
                    ForEach(list.rows) { session in
                        TreeSessionRow(session: session, route: route,
                                       selected: selected && selection == session.id, didSelect: didSelect)
                            .id(TreeRowID(path: path, session: session.id))
                    }
                }
            }
        }
    }
}

struct TreeRowID: Hashable {
    var path: String
    var session: String
}

private struct TreeFolderRow: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let path: String
    let expanded: Bool
    let selected: Bool
    let didSelect: () -> Void
    @ViewState private var hovering = false

    private var title: String { store.treeLabel(path) }
    private func toggle() {
        if expanded { store.expandedFolders.remove(path) }
        else { store.revealFolder(path) }
    }
    @ViewBuilder private var options: some View {
        if !path.isEmpty {
            Button(lang.text("Open Ensemble")) { store.openProject(path); didSelect() }
            Button(lang.text("Manage project…")) { didSelect(); store.libraryEditor = .project(path) }
        }
        Button(SessionCommand.messages.menuTitle(in: lang)) { didSelect(); store.openListSearch(for: .folder(path)) }
        if store.previousOrganization != nil {
            Divider()
            Button(lang.text("Undo last change")) { store.undoOrganization() }
        }
    }

    var body: some View {
        HStack(spacing: 2) {
            Button(action: toggle) {
                RailGlyph(icon: .symbol(path.isEmpty ? "bubble.left.and.bubble.right" : "folder"),
                          open: expanded || hovering).foregroundStyle(.secondary)
                    .frame(width: 32, height: 32).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.leading, 3)
            .accessibilityLabel(title)
            .accessibilityValue(lang.text(expanded ? "Expanded" : "Collapsed"))
            Button {
                if path.isEmpty { toggle() }
                else { store.openProject(path); didSelect() }
            } label: {
                Text(verbatim: title).lineLimit(1).truncationMode(.middle)
                    .font(.system(size: 13, weight: expanded || selected ? .medium : .regular))
                    .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(path.isEmpty ? title : lang.text("Open Ensemble") + "\n" +
                    (store.tree.sources[path] ?? [path]).map(displayPath).joined(separator: "\n"))
            HeaderIconMenu(style: InlineActionStyle(inset: 4, minimumHeight: 24)) {
                options
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 12, weight: .medium)).frame(width: 16)
            }
            .padding(.trailing, 4)
            .opacity(hovering ? 1 : 0)
            .accessibilityLabel(lang.text("More options"))
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(selected ? Surface.selection : Color.primary.opacity(hovering ? 0.045 : 0)))
        .onHover { hovering = $0 }
        .contextMenu { options }
    }
}

struct TreeSessionRow: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    let session: Session
    let route: Route?
    let selected: Bool
    let didSelect: () -> Void
    @ViewState private var hovering = false

    @ViewBuilder private var options: some View {
        Button(lang.text("Move session…")) { didSelect(); store.libraryEditor = .move(session.id) }
        if session.canPairForReading && store.canCollaborate {
            Button(lang.text("Link sessions")) { didSelect(); store.libraryEditor = .link(session.id) }
        }
        if store.canCollaborate, session.canLink, let path = store.sessionProject(for: session, route: route) {
            Button(lang.text("Use as Designer in Ensemble")) {
                didSelect()
                store.openProject(path, designer: session)
            }
            .disabled(store.ensemble.phase.locked || session.replyDirectory(in: path) != path)
        }
        Button(lang.text("Copy session link")) { store.copy(session.link.absoluteString, feedback: "Session link copied") }
        if let destination = session.desktopDestination(in: lang) {
            Button(destination.title) { NSWorkspace.shared.open(destination.url) }
        }
        if store.organization.placement[session.id] != nil {
            Divider()
            Button(lang.text("Restore original location")) { store.moveSession(session.id, to: nil) }
        }
    }

    var body: some View {
        let title = session.displayTitle(in: lang)
        HStack(spacing: 0) {
            Button {
                if let route { store.readFromTree(session, in: route) }
                else { store.openSearchResult(session) }
                didSelect()
            } label: {
                HStack(spacing: 8) {
                    AgentIcon(agent: session.agent, size: session.agent == .antigravity ? .standard : .inline)
                        .frame(width: 16).accessibilityHidden(true)
                    Text(verbatim: title).font(.system(size: 12.5, weight: selected ? .medium : .regular)).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.leading, route == nil ? 10 : 30)
                .frame(height: 29).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(session.clientName + " · " + title)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .help([title, session.clientName, store.searchResultContext(for: session, in: lang), lang.timestamp(session.updated)].joined(separator: "\n"))
            ZStack {
                if !store.linked(to: session).isEmpty && !hovering {
                    Image(systemName: "link").font(.system(size: 10)).foregroundStyle(.secondary)
                        .accessibilityLabel(lang.text("Linked sessions"))
                }
                if hovering {
                    HeaderIconMenu(style: InlineActionStyle(inset: 4, minimumHeight: 24)) {
                        options
                    } label: {
                        Image(systemName: "ellipsis").font(.system(size: 12, weight: .medium)).frame(width: 16)
                    }
                    .accessibilityLabel(lang.text("More options"))
                }
            }.frame(width: 28).padding(.trailing, 2)
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(selected ? Surface.selection : Color.primary.opacity(hovering ? 0.045 : 0)))
        .onHover { hovering = $0 }
        .contextMenu { options }
    }
}

/// A folder in the title bar and a conversation in the composer have separate
/// scopes. Opening either list never changes the selection or starts a turn.
struct ProjectTitleMenu: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @ViewState private var showing = false
    let path: String

    var body: some View {
        let title = store.treeLabel(path)
        Button { showing.toggle() } label: {
            EnsembleMenuLabel(title: title).font(.body).foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(lang.text("Project")).accessibilityValue(title)
        .help(lang.text("Projects"))
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            ProjectChoices(path: path, dismiss: { showing = false })
        }
        .onChange(of: path) { showing = false }
    }
}

struct ProjectChoices: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    let path: String
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(lang.text("Projects")).font(.caption).foregroundStyle(.secondary)
                .padding(.horizontal, 9).padding(.top, 4)
            let projects = store.tree.projects
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(projects) { item in
                        let selected = item.path == path
                        Button {
                            dismiss()
                            if !selected { store.openProject(item.path) }
                        } label: {
                            HStack(spacing: 8) {
                                RailGlyph(icon: .symbol("folder"), open: selected).foregroundStyle(.secondary)
                                Text(verbatim: store.treeLabel(item.path)).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 2)
                                if selected { Image(systemName: "checkmark").font(.callout) }
                            }
                            .padding(.horizontal, 9).frame(height: 30)
                        }
                        .buttonStyle(DetailRowStyle())
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .help(displayPath(item.path))
                    }
                }
            }
            .frame(height: CGFloat(min(8, projects.count)) * 30)
            .scrollBounceBehavior(.basedOnSize)
            Divider()
            Button {
                dismiss()
                store.libraryEditor = .project(path)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "slider.horizontal.3").frame(width: 17).foregroundStyle(.secondary)
                    Text(lang.text("Manage project…"))
                    Spacer()
                }.padding(.horizontal, 9).frame(height: 30)
            }
            .buttonStyle(DetailRowStyle())
        }
        .frame(width: 226).padding(6)
    }
}
