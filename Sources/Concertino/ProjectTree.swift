import ConcertinoCore
import SwiftUI

/// Section disclosure only changes the sidebar, never the current page.
struct RailSectionHeader: View {
    enum Section: String { case projects = "Projects", tools = "Tools" }
    let section: Section
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Binding var folded: Bool
    @ViewState private var hovering = false
    private enum Focus { case section, filter }
    @FocusState private var focused: Focus?

    var body: some View {
        let title = lang.text(section.rawValue)
        let reveal = hovering || focused != nil || voiceOver
        HStack(spacing: 0) {
            Button { folded.toggle() } label: {
                HStack(spacing: 0) {
                    Text(verbatim: title).font(.system(size: 11)).lineLimit(1)
                    RailSectionChevron(folded: folded, reveal: reveal)
                }
                .foregroundStyle(.secondary)
                .padding(.leading, 10)
                .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focused($focused, equals: .section)
            .accessibilityValue(lang.text(folded ? "Collapsed" : "Expanded"))
            .help(lang.text(folded ? "Expand %@" : "Collapse %@", title))
            if section == .projects {
                TreeFilterMenu(scope: .folders($store.expandedFolders))
                    .focused($focused, equals: .filter)
                    .fixedSize()
                    .opacity(reveal ? 1 : 0)
                    .allowsHitTesting(reveal)
            }
        }
        .padding(.trailing, 2)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}

struct RailSectionChevron: View {
    let folded: Bool
    let reveal: Bool

    var body: some View {
        Image(systemName: folded ? "chevron.right" : "chevron.down")
            .font(.system(size: RailActionStyle.chevronSize, weight: .medium))
            .frame(width: 20, height: 26)
            .contentShape(Rectangle())
            .opacity(folded || reveal ? 1 : 0)
            .accessibilityHidden(true)
    }
}

struct TreeFilterMenu: View {
    enum Scope {
        case folders(Binding<Set<String>>)
        case standalone(search: () -> Void)
    }
    let scope: Scope
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang

    private func choice<T: Equatable>(_ title: String, _ value: T, _ binding: Binding<T>) -> some View {
        Toggle(title, isOn: Binding(get: { binding.wrappedValue == value }, set: { _ in binding.wrappedValue = value }))
    }

    var body: some View {
        let filter = $store.treeFilter
        let tint: Color? = store.treeFilter == SessionFilter() ? nil : .accentColor
        HeaderIconMenu(style: RailActionStyle(hitHeight: 23, tint: tint, trailingSlot: 20)) {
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
            switch scope {
            case .folders(let folders):
                Button(lang.text("Collapse all")) { folders.wrappedValue.removeAll() }
            case .standalone(let search):
                Button(SessionCommand.messages.menuTitle(in: lang), action: search)
            }
            if store.previousOrganization != nil {
                Button(lang.text("Undo last change")) { store.undoOrganization() }
            }
        } label: {
            HStack(spacing: 6) {
                Text(store.treeFilter.agent?.name ?? lang.text(store.treeFilter == SessionFilter() ? "All" : "Filter"))
                    .font(.system(size: 11)).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: RailActionStyle.chevronSize, weight: .medium))
            }
            .padding(.horizontal, 6)
        }
        .help(lang.text("Filter")).accessibilityLabel(lang.text("Filter"))
    }
}

/// Lazy stacks estimate their offscreen content. Use the same row metrics for
/// fitting the popover so the first frame also fits a short, filtered tree.
enum ProjectTreeLayout {
    static let folder: CGFloat = 32
    static let session: CGFloat = 29
    static let empty: CGFloat = 26
    static let gap: CGFloat = 2
    static let popoverWidth: CGFloat = 324
    static let popoverLimit = 10 * (folder + gap) - gap

    static func sessionHeight(count: Int) -> CGFloat {
        guard count > 0 else { return empty }
        // Eleven conversations are 1 pt taller than ten folders. Keep the last row whole.
        return CGFloat(min(count, 11)) * (session + gap) - gap
    }

    static func popoverHeight(paths: [String], expanded: Set<String>, rowCount: (String) -> Int) -> CGFloat {
        var height = max(0, CGFloat(paths.count) * (folder + gap) - gap)
        for path in paths {
            if height >= popoverLimit || expanded.isEmpty { break }
            guard expanded.contains(path) else { continue }
            height += gap + sessionHeight(count: rowCount(path))
        }
        return min(height, popoverLimit)
    }
}

/// Always keep a single row per conversation. Rows are siblings in the
/// outer LazyVStack so opening a large folder does not instantiate every menu.
struct ProjectTree: View {
    @EnvironmentObject private var store: AppStore
    let paths: [String]
    var popoverFolders: Binding<Set<String>>?
    var didSelect: () -> Void = {}

    var body: some View {
        let selection = store.activeReaderID
        let filter = store.treeFilter
        ForEach(paths, id: \.self) { path in
            let route = Route.folder(path)
            let open = (popoverFolders?.wrappedValue ?? store.expandedFolders).contains(path)
            let selected = store.route == route
            let home = store.route?.ensemblePath.flatMap { store.tree.group[$0] }
            TreeFolderRow(path: path, expanded: open, selected: home == path || (selected && (!open || selection == nil)),
                          popoverFolders: popoverFolders, didSelect: didSelect)
            if open {
                TreeSessionRows(path: path, list: store.sessionList(for: route, treeFilter: filter),
                                inPopover: popoverFolders != nil, didSelect: didSelect)
            }
        }
    }
}

struct TreeSessionRows: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    let path: String
    let list: AppStore.SessionList
    let inPopover: Bool
    let didSelect: () -> Void

    var body: some View {
        let route = Route.folder(path)
        let selection = store.route == route ? store.activeReaderID : nil
        if list.rows.isEmpty {
            Button(lang.text(list.total == 0 ? "No sessions yet" : "Show all sessions")) {
                var all = SessionFilter(includesAntigravityCLI: true)
                all.status = .all
                all.includesSubagents = true
                store.treeFilter = all
            }
            .font(.callout).foregroundStyle(.secondary).buttonStyle(.plain)
            .lineLimit(1).padding(.leading, inPopover && path.isEmpty ? 10 : 38)
            .frame(height: ProjectTreeLayout.empty).disabled(list.total == 0)
        } else {
            ForEach(list.rows) { session in
                TreeSessionRow(session: session, route: route, selected: selection == session.id,
                               inPopover: inPopover, didSelect: didSelect)
                    .id(TreeRowID(path: path, session: session.id))
            }
        }
    }
}

struct TreeRowID: Hashable {
    var path: String
    var session: String
}

/// A text label can toggle its entire row while only its trailing icon gets a hover circle.
struct RailActionStyle: ButtonStyle {
    static let slotWidth: CGFloat = 28
    static let symbolSize: CGFloat = 11
    static let chevronSize: CGFloat = 8
    var hitHeight: CGFloat = 26
    var tint: Color?
    var trailingSlot: CGFloat?
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let active = enabled && (hovered || (trailingSlot == nil && configuration.isPressed))
        return configuration.label
            .foregroundStyle(tint ?? (active ? Color.primary : Color.secondary))
            .frame(minWidth: Self.slotWidth, minHeight: hitHeight)
            .contentShape(Rectangle())
            .overlay(alignment: trailingSlot == nil ? .center : .trailing) {
                Circle()
                    .fill(Color.primary.opacity(active ? (configuration.isPressed ? 0.14 : 0.065) : 0))
                    .frame(width: 20, height: 20)
                    .frame(width: trailingSlot ?? Self.slotWidth, height: hitHeight)
                    .contentShape(Rectangle())
                    .onHover { hovered = $0 }
            }
            .opacity(enabled ? 1 : 0.5)
            .animation(reduceMotion ? nil : AppMotion.hover, value: active)
    }
}

private struct TreeFolderRow: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    let path: String
    let expanded: Bool
    let selected: Bool
    let popoverFolders: Binding<Set<String>>?
    let didSelect: () -> Void
    @ViewState private var hovering = false
    private enum Action { case disclosure, ensemble, more }
    @FocusState private var focusedAction: Action?

    private var title: String { store.treeLabel(path) }

    private func openEnsemble() {
        store.openProject(path)
        didSelect()
    }

    @ViewBuilder private func options(canOpenEnsemble: Bool) -> some View {
        if !path.isEmpty {
            if canOpenEnsemble {
                Button(lang.text("Open Ensemble"), action: openEnsemble)
            }
            Button(lang.text("Manage project…")) { didSelect(); store.libraryEditor = .project(path) }
        }
        Button(SessionCommand.messages.menuTitle(in: lang)) { didSelect(); store.openListSearch(for: .folder(path)) }
        if store.previousOrganization != nil {
            Divider()
            Button(lang.text("Undo last change")) { store.undoOrganization() }
        }
    }

    var body: some View {
        let showActions = hovering || focusedAction != nil || voiceOver
        // Desktop eligibility inspects the original directory's sessions.
        // Only resolve it for rows presenting actions, never for the whole tree.
        let canOpenEnsemble = showActions && !path.isEmpty && store.ensembleDraftProject(at: path) != nil
        // Size the title from the existing directory index so long names
        // don't jump on hover. Any unused space belongs to the disclosure.
        let reserveSlot = !canOpenEnsemble && store.projectsByPath[path]?.agents.count == Agent.allCases.count && store.canCollaborate
        HStack(spacing: 0) {
            Button {
                if let popoverFolders {
                    popoverFolders.wrappedValue.formSymmetricDifference([path])
                } else {
                    store.toggleFolder(path)
                }
            } label: {
                RailEntryLabel(title: title, truncation: .middle) {
                    RailGlyph(icon: .symbol(path.isEmpty ? "bubble.left.and.bubble.right" : "folder"), open: expanded)
                        .foregroundStyle(hovering ? .primary : .secondary)
                }
                .padding(.trailing, reserveSlot ? RailActionStyle.slotWidth : 0)
                .frame(height: ProjectTreeLayout.folder)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focused($focusedAction, equals: .disclosure)
            .accessibilityLabel(title)
            .accessibilityValue(lang.text(expanded ? "Expanded" : "Collapsed"))
            .help(([lang.text(expanded ? "Collapse %@" : "Expand %@", title)] +
                  (store.tree.sources[path] ?? []).map(displayPath)).joined(separator: "\n"))
            HStack(spacing: 0) {
                if canOpenEnsemble {
                    Button(action: openEnsemble) {
                        // The full mark has 12 pt of visible ink on this canvas.
                        Image(nsImage: ScoreMark.ensembleImage).renderingMode(.template).resizable()
                            .frame(width: 15, height: 15)
                    }
                    .buttonStyle(RailActionStyle())
                    .focused($focusedAction, equals: .ensemble)
                    .accessibilityLabel(lang.text("Open Ensemble"))
                    .help(lang.text("Open Ensemble"))
                }
                HeaderIconMenu(style: RailActionStyle()) {
                    options(canOpenEnsemble: canOpenEnsemble)
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: RailActionStyle.symbolSize, weight: .medium))
                }
                .focused($focusedAction, equals: .more)
                .accessibilityLabel(lang.text("More options"))
                .help(lang.text("More options"))
            }
            .padding(.trailing, 4)
            .opacity(showActions ? 1 : 0)
            .allowsHitTesting(showActions)
        }
        .contentShape(Rectangle())
        .background(RoundedRectangle(cornerRadius: 8).fill(Surface.row(selected, hovering, opacity: 0.045)))
        .onHover { hovering = $0 }
        .contextMenu { options(canOpenEnsemble: canOpenEnsemble) }
    }
}

struct TreeSessionRow: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    let session: Session
    let route: Route?
    let selected: Bool
    var inPopover = false
    let didSelect: () -> Void
    @ViewState private var hovering = false

    @ViewBuilder private var options: some View {
        if store.groupCandidate(session.id) != nil, store.layout(hasServers: false).shows(.groups, on: .sidebar) {
            GroupJoinMenu(shelf: store.groups, session: session, close: didSelect)
        }
        Button(lang.text("Move session…")) { didSelect(); store.libraryEditor = .move(session.id) }
        if session.canPairForReading && store.canCollaborate {
            Button(lang.text("Link sessions")) { didSelect(); store.libraryEditor = .link(session.id) }
        }
        if let path = store.sessionProject(for: session, route: route),
           store.ensembleDraftProject(at: path, designer: session) != nil {
            Button(lang.text("Use as Designer in Ensemble")) {
                didSelect()
                store.openProject(path, designer: session)
            }
            .disabled(store.ensemble.phase.locked || store.ensemble.quitting)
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
                if let route { store.readFromTree(session, in: route, revealInSidebar: !inPopover) }
                else { store.openSearchResult(session) }
                didSelect()
            } label: {
                HStack(spacing: 8) {
                    AgentIcon(agent: session.agent, size: session.agent == .antigravity ? .standard : .inline)
                        .frame(width: 16).accessibilityHidden(true)
                    Text(verbatim: title).font(.system(size: 12.5)).lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.leading, route == nil || (inPopover && route == .chats) ? 10 : 30)
                .frame(height: ProjectTreeLayout.session).contentShape(Rectangle())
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
                    HeaderIconMenu(style: RailActionStyle(hitHeight: 24)) {
                        options
                    } label: {
                        Image(systemName: "ellipsis").font(.system(size: RailActionStyle.symbolSize, weight: .medium))
                    }
                    .accessibilityLabel(lang.text("More options"))
                }
            }.frame(width: RailActionStyle.slotWidth).padding(.trailing, 4)
        }
        .modifier(SessionGroupDrag(session: session))
        .background(RoundedRectangle(cornerRadius: 8).fill(Surface.row(selected, hovering, opacity: 0.045)))
        .onHover { hovering = $0 }
        .contextMenu { options }
    }
}
