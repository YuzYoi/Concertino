import SwiftUI
import ConcertinoCore

struct SessionRow: View {
    @Environment(\.appLanguage) private var lang
    let session: Session
    var showAgent = true
    var compact = false
    var selected = false
    var body: some View {
        HStack(spacing: 10) {
            if showAgent { AgentIcon(agent: session.agent, size: compact ? 20 : 25) }
            VStack(alignment: .leading, spacing: 3) {
                Text(session.title == "Untitled session" ? lang.text("Untitled session") : session.title)
                    .font(compact ? .callout.weight(selected ? .medium : .regular) : .body)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    if showAgent {
                        Text([session.clientName, session.isChild ? lang.text("Subagent") : nil, session.archived ? lang.text("Archived") : nil]
                            .compactMap { $0 }.joined(separator: " · "))
                    }
                    if compact {
                        Spacer(minLength: 0)
                        Text(lang.compactDateOrTime(session.updated, relativeTo: .now)).fixedSize()
                            .help(lang.timestamp(session.updated))
                    }
                }.font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            if !compact {
                Spacer(minLength: 6)
                Text(lang.timestamp(session.updated))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Image(systemName: "chevron.forward").font(.caption2).foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, compact ? 7 : 5)
        .padding(.horizontal, compact ? 10 : 0)
        .background {
            if compact && selected {
                RoundedRectangle(cornerRadius: DesignTokens.controlRadius, style: .continuous)
                    .fill(Surface.selection)
            }
        }
        .contentShape(Rectangle())
    }
}

struct SessionListView: View {
    @Environment(\.appLanguage) private var lang
    private static let headerSpacing: CGFloat = 10
    let project: Project?
    var availableWidth: CGFloat = 0
    @EnvironmentObject private var store: AppStore
    @FocusState private var searchFocused: Bool
    private var route: Route { project.map { .project($0.path) } ?? .chats }
    private var isSplit: Bool { availableWidth >= DesignTokens.splitDetailBreakpoint }
    private var listWidth: CGFloat { min(340, max(DesignTokens.masterListWidth, availableWidth * 0.27)) }
    private var agents: [Agent] { store.detectedAgents.filter { project?.agents.contains($0) ?? true } }
    private var search: Binding<String> {
        Binding(get: { store.sessionSearches[route] ?? "" }, set: { store.sessionSearches[route] = $0 })
    }
    private var filter: Binding<SessionFilter> {
        Binding(get: { store.sessionFilter(for: route) }, set: { store.sessionFilters[route] = $0 })
    }
    private func choice<Value: Equatable>(_ title: String, _ value: Value, in selection: Binding<Value>) -> some View {
        Toggle(title, isOn: Binding(get: { selection.wrappedValue == value },
                                    set: { _ in selection.wrappedValue = value }))
    }

    private func filterMenu(_ list: AppStore.SessionList) -> some View {
        HeaderIconMenu {
            Section(lang.text("Agent")) {
                choice(lang.text("All agents"), nil, in: filter.agent)
                ForEach(agents, id: \.self) { agent in
                    choice(agent.name, Optional(agent), in: filter.agent)
                }
            }
            Section(lang.text("Status")) {
                ForEach(SessionFilter.Status.allCases, id: \.self) { status in
                    choice(lang.text(status.rawValue), status, in: filter.status)
                }
            }
            Toggle(lang.text("Include subagents"), isOn: filter.includesSubagents)
            if agents.contains(.antigravity) {
                Toggle(lang.text("Include Antigravity CLI"), isOn: filter.includesAntigravityCLI)
            }
            if filter.wrappedValue != SessionFilter() {
                Divider()
                Button(lang.text("Reset filters")) { store.resetSessionFilter(for: route) }
            }
        } label: {
            Image(systemName: "line.3.horizontal.decrease")
                .font(.system(size: DesignTokens.headerIconSize, weight: .medium))
                .foregroundStyle(filter.wrappedValue == SessionFilter() ? Color.secondary : Color.accentColor)
        }
        .frame(width: DesignTokens.iconButtonSize, height: DesignTokens.iconButtonSize)
        .background { FieldSurface() }
        .help(list.filterHint(in: lang))
        .accessibilityLabel(lang.text("Filter"))
        .accessibilityValue([filter.wrappedValue.agent?.name ?? lang.text("All agents"), lang.text(filter.wrappedValue.status.rawValue),
                             lang.text(filter.wrappedValue.includesSubagents ? "Including subagents" : "Main sessions"),
                             filter.wrappedValue.includesAntigravityCLI ? lang.text("Include Antigravity CLI") : nil,
                             list.total > list.rows.count ? list.filterHint(in: lang) : nil]
            .compactMap { $0 }.joined(separator: ", "))
    }

    var body: some View {
        let list = store.sessionList(for: route)
        if isSplit {
            splitBody(list)
        } else {
            singleColumnBody(list)
        }
    }

    private func listHeader(_ list: AppStore.SessionList, compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: Self.headerSpacing) {
            VStack(alignment: .leading, spacing: 4) {
                if compact {
                    HStack(spacing: 8) {
                        OpticalIcon(
                            source: .symbol(project == nil ? "bubble.left.and.bubble.right" : "folder"),
                            symbolSize: 15.5, agentSize: 16, weight: .medium, boxSize: 20
                        ).foregroundStyle(.secondary)
                        Text(verbatim: project?.name ?? lang.text("Chats"))
                            .font(.system(size: 18, weight: .semibold)).lineLimit(1)
                    }
                } else {
                    DetailPageTitle(
                        title: project?.name ?? lang.text("Chats"),
                        symbol: project == nil ? "bubble.left.and.bubble.right" : "folder"
                    ).frame(maxWidth: .infinity, alignment: .leading)
                }
                if let project, !project.path.isEmpty {
                    Text(displayPath(project.path))
                        .font(compact ? .caption : .callout).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                        .help(displayPath(project.path))
                } else if project == nil {
                    Text(lang.text("Conversations outside projects"))
                        .font(compact ? .caption : .callout).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            if store.canCollaborate, let project, !project.path.isEmpty {
                DesktopConnectionRow(path: project.path, agents: agents)
            } else {
                SessionAgentBadges(agents: agents)
            }
            HStack(spacing: 8) {
                LibrarySearchField(
                    label: project == nil ? "Search Chats by title or ID" : "Search this project by session title or ID",
                    symbol: "magnifyingglass", prompt: "Search this list", text: search, focused: $searchFocused
                )
                filterMenu(list)
            }
            Hairline()
        }
    }

    @ViewBuilder
    private func sessionMenu(_ session: Session) -> some View {
        Button(lang.text("Copy session link")) {
            store.copy(session.link.absoluteString, feedback: "Session link copied")
        }
        if let url = session.originalLink, !session.isCodexCLI, !session.isHeadlessExec,
           session.agent == .codex || session.isAntigravityDesktop {
            let title = session.agent == .codex
                ? lang.text("Open in %@", session.agent.name)
                : lang.text("Open project in Antigravity")
            Button(title) { NSWorkspace.shared.open(url) }
        }
    }

    private func emptyList(_ reason: AppStore.SessionList.EmptyReason) -> some View {
        VStack(spacing: 10) {
            switch reason {
            case .filtered:
                Text(lang.text("Sessions hidden by filters"))
                Button(lang.text("Show all sessions")) { store.showAllSessions(for: route) }
            case .noMatches:
                Text(lang.text("No matching sessions"))
                Button(lang.text("Clear search")) { search.wrappedValue = "" }
            case .empty:
                Text(lang.text("No sessions yet"))
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 12))
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func splitBody(_ list: AppStore.SessionList) -> some View {
        let rows = list.rows
        let selected = store.splitSelection(for: route, in: rows)
        return HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: Self.headerSpacing) {
                listHeader(list, compact: true)
                if !rows.isEmpty {
                    DetailScrollView {
                        LazyVStack(alignment: .leading, spacing: 3) {
                            ForEach(rows) { session in
                                let isSelected = selected?.id == session.id
                                Button { store.selectedSessions[route] = session.id } label: {
                                    SessionRow(session: session, compact: true, selected: isSelected)
                                }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(isSelected ? .isSelected : [])
                                .contextMenu { sessionMenu(session) }
                            }
                        }.padding(.bottom, 12)
                    }
                }
            }
            .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 8)
            .frame(width: listWidth)
            .frame(maxHeight: .infinity, alignment: .top)
            Hairline(axis: .vertical)
            Group {
                if let selected {
                    SessionDetail(session: selected, splitRoute: route).id(selected.id)
                } else {
                    emptyList(list.emptyReason)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func singleColumnBody(_ list: AppStore.SessionList) -> some View {
        let rows = list.rows
        return VStack(alignment: .leading, spacing: Self.headerSpacing) {
            listHeader(list, compact: false)
            if rows.isEmpty {
                emptyList(list.emptyReason)
            } else {
                DetailScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(rows) { session in
                            Button {
                                store.selectedSessions[route] = session.id
                                store.show(session)
                            } label: { SessionRow(session: session) }
                                .buttonStyle(.plain)
                                .contextMenu { sessionMenu(session) }
                            Hairline()
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, DetailLayout.pageInset)
        .padding(.top, DetailLayout.pageTopInset).padding(.bottom, 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

// Owned by the same bounded, in-memory cache as the transcript. Scrolling
// updates this object without publishing every trackpad event to the library.
@MainActor
final class SessionReading {
    struct Anchor: Equatable {
        let messageID: Int
        let fraction: CGFloat
    }

    var expanded = false
    var anchor: Anchor?

    func reconcile(_ messages: [Message]) {
        guard let anchor else { return }
        guard let index = messages.firstIndex(where: { $0.id == anchor.messageID }) else {
            self.anchor = nil
            return
        }
        // New replies can push the message we were reading out of the default suffix.
        if index < messages.count - SessionTranscriptState.previewCount { expanded = true }
    }
}

@MainActor
struct SessionTranscriptState {
    static let previewCount = 20
    let reading: SessionReading
    struct Entry {
        let readAt: Date
        let messages: [Message]
        let reading: SessionReading
    }
    private static var order: [String] = []
    private static var entries: [String: Entry] = [:]
    private static let capacity = 12
    private let sessionID: String
    private(set) var entry: Entry?
    private(set) var readError: String?

    init(sessionID: String) {
        self.sessionID = sessionID
        let cached = Self.entries[sessionID]
        entry = cached
        reading = cached?.reading ?? SessionReading()
    }

    mutating func didRead(_ messages: [Message]) {
        reading.reconcile(messages)
        entry = Entry(readAt: Date(), messages: messages, reading: reading)
        readError = nil
        Self.entries[sessionID] = entry
        Self.order.removeAll { $0 == sessionID }
        Self.order.append(sessionID)
        while Self.order.count > Self.capacity {
            let evicted = Self.order.removeFirst()
            Self.entries.removeValue(forKey: evicted)
        }
    }

    mutating func didFail(_ error: Error) {
        readError = error.localizedDescription
    }
}

struct UnlinkSessionButton: View {
    @Environment(\.appLanguage) private var lang
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .semibold))
                .frame(width: DesignTokens.iconButtonSize, height: DesignTokens.iconButtonSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(DetailIconStyle())
        .help(lang.text("Unlink session"))
        .accessibilityLabel(lang.text("Unlink session"))
    }
}

struct SessionDetail: View {
    @Environment(\.appLanguage) private var lang
    let session: Session
    private let splitRoute: Route?
    @EnvironmentObject private var store: AppStore
    @ViewState private var transcript: SessionTranscriptState
    @ViewState private var retryCount = 0
    private struct ReadRequest: Equatable {
        let refreshed: Date
        let retryCount: Int
    }
    @ViewState private var choosing = false
    @ViewState private var showingAll: Bool
    @ViewState private var restoring: SessionReading.Anchor?
    @ViewState private var pinnedID: Int?

    init(session: Session, splitRoute: Route? = nil) {
        self.session = session
        self.splitRoute = splitRoute
        let state = SessionTranscriptState(sessionID: session.id)
        _transcript = ViewState(initialValue: state)
        _showingAll = ViewState(initialValue: state.reading.expanded)
        _restoring = ViewState(initialValue: state.reading.anchor)
        _pinnedID = ViewState(initialValue: state.reading.anchor?.messageID)
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 7) {
                AgentIcon(agent: session.agent, size: 20)
                Text(session.clientName)
                if session.isChild { Text("· " + lang.text("Subagent")) }
                if session.archived { Text("· " + lang.text("Archived")) }
                Spacer()
                Text(lang.timestamp(session.updated))
            }.font(.callout).foregroundStyle(.secondary)
            Text(session.title == "Untitled session" ? lang.text("Untitled session") : session.title)
                .font(.system(size: 22, weight: .semibold)).textSelection(.enabled)
            HStack(alignment: .center, spacing: 10) {
                if !session.roots.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(session.roots, id: \.self) { path in
                            if let proj = store.projectsByPath[path], proj.agents.contains(session.agent) {
                                Button { store.select(.project(path)) } label: { Label(displayPath(path), systemImage: "folder") }
                                    .buttonStyle(.plain).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            } else {
                                Text(displayPath(path)).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            }
                        }
                    }
                }
                Spacer(minLength: 8)
                Button { store.copy(session.link.absoluteString, feedback: "Session link copied") } label: {
                    Label(lang.text("Copy session link"), systemImage: "link").font(.callout)
                }
                .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 12))
                .fixedSize()
            }
            let linked = store.linked(to: session)
            if store.canCollaborate && (session.canLink || !linked.isEmpty) {
                let hasCandidates = !store.library.linkCandidates(for: session.id).isEmpty
                SectionCard(padding: 12) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Label(lang.text("Linked sessions"), systemImage: "link").font(.headline)
                            Spacer()
                            if hasCandidates {
                                Button(lang.text("Link")) { choosing = true }
                                    .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 12)).font(.callout)
                            }
                        }
                        if linked.isEmpty {
                            Text(lang.text(hasCandidates ? "Link a conversation to share its title and link with the other agent." :
                                           "No active main sessions from the other agent in this project."))
                                .font(.caption).foregroundStyle(.secondary)
                        } else {
                            ForEach(Array(linked.enumerated()), id: \.element.id) { index, pair in
                                if index > 0 { Hairline() }
                                HStack(spacing: 8) {
                                    if let other = session.agent == .codex ? pair.antigravity : pair.codex {
                                        Button { store.showLinked(other, from: session) } label: { SessionRow(session: other) }.buttonStyle(.plain)
                                    } else {
                                        let codex = session.agent == .antigravity
                                        UnavailableLinkedSession(id: codex ? pair.codexID : pair.antigravityID,
                                                                 agent: codex ? .codex : .antigravity)
                                    }
                                    UnlinkSessionButton { store.unlink(pair.id) }
                                }
                                .contextMenu {
                                    Button(lang.text("Unlink session")) { store.unlink(pair.id) }
                                }
                                if pair.codex != nil && pair.antigravity != nil {
                                    SessionContinuationLabel(pair: pair).padding(.leading, 35)
                                }
                            }
                        }
                    }
                }
            } else if session.isCodexCLI || session.isAntigravityCLI || session.archived ||
                        session.isHeadlessExec || session.isChild || session.isSideChat {
                Text(lang.text("No linked continuation for this session.")).font(.callout).foregroundStyle(.secondary)
            }
            Hairline()
            Text(lang.text("Conversation")).font(.headline)
            if let readError = transcript.readError {
                Label(lang.diagnostic(readError), systemImage: "exclamationmark.circle").foregroundStyle(.secondary)
                if let cached = transcript.entry {
                    Text(lang.text("Showing messages last read %@.", lang.timestamp(cached.readAt)))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Button(lang.text("Retry")) { retryCount += 1 }.buttonStyle(InlineActionStyle(appearance: .tinted, inset: 12))
            }
        }
    }

    private func bubble(_ message: Message) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if !message.isUser {
                Text(session.agent.name).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            Text(verbatim: message.text).textSelection(.enabled).lineSpacing(2.5)
        }
        .padding(.horizontal, message.isUser ? 14 : 0)
        .padding(.vertical, message.isUser ? 10 : 3)
        .background(message.isUser ? Surface.selection : .clear, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .frame(maxWidth: message.isUser ? 680 : .infinity, alignment: message.isUser ? .trailing : .leading)
        .frame(maxWidth: .infinity, alignment: message.isUser ? .trailing : .leading)
    }

    // The outgoing page still receives geometry events as it animates out.
    // Those coordinates must not replace the user's last reading position.
    private var tracksReading: Bool {
        guard restoring == nil else { return false }
        if let splitRoute { return store.trail.isEmpty && store.route == splitRoute }
        return store.trail.last == session.id
    }

    private func trackedBubble(_ message: Message) -> some View {
        bubble(message)
            .onGeometryChange(for: CGFloat?.self, of: { proxy in
                let rect = proxy.frame(in: .scrollView)
                guard rect.minY <= 14, rect.maxY > 0, rect.height > 0 else { return nil }
                return max(0, -rect.minY / rect.height)
            }) { fraction in
                if let fraction, tracksReading {
                    transcript.reading.anchor = .init(messageID: message.id, fraction: fraction)
                }
            }
    }

    @ViewBuilder private func lazyRows(_ messages: ArraySlice<Message>) -> some View {
        if !messages.isEmpty {
            LazyVStack(alignment: .leading, spacing: 14) {
                ForEach(messages) { message in trackedBubble(message) }
            }
        }
    }

    // Let only the bookmarked row participate in eager layout. A lazy stack
    // estimates unmeasured row heights and can otherwise mount the wrong reply.
    @ViewBuilder private func rows(_ messages: ArraySlice<Message>) -> some View {
        if let pinnedID, let index = messages.firstIndex(where: { $0.id == pinnedID }) {
            lazyRows(messages[..<index])
            trackedBubble(messages[index])
                .background {
                    // Keep the marker mounted. Removing it after the scroll
                    // would invalidate the neighboring stacks' height estimates.
                    GeometryReader { proxy in
                        ReadingAlignment(top: proxy.frame(in: .scrollView).minY, pending: $restoring)
                    }
                    .allowsHitTesting(false).accessibilityHidden(true)
                }
            lazyRows(messages[(index + 1)...])
        } else {
            lazyRows(messages)
        }
    }

    private var conversation: some View {
        DetailScrollView {
            VStack(alignment: .leading, spacing: 14) {
                heading
                    .onGeometryChange(for: Bool.self, of: { $0.frame(in: .scrollView).maxY >= 0 }) { visible in
                        if visible && tracksReading { transcript.reading.anchor = nil }
                    }
                if let messages = transcript.entry?.messages {
                    let count = SessionTranscriptState.previewCount
                    if messages.isEmpty { Text(lang.text("No local messages to display.")).foregroundStyle(.secondary) }
                    if !showingAll && messages.count > count {
                        let earlier = messages.count - count
                        Button(lang.text(earlier == 1 ? "Show %@ earlier message" : "Show %@ earlier messages", lang.number(earlier))) {
                            transcript.reading.expanded = true
                            showingAll = true
                        }.buttonStyle(InlineActionStyle(appearance: .tinted, inset: 12)).font(.callout)
                    }
                    rows(showingAll ? messages[...] : messages.suffix(count))
                } else if transcript.readError == nil { ProgressView().controlSize(.small) }
            }
            .frame(maxWidth: 960, alignment: .leading)
            .padding(.horizontal, DetailLayout.pageInset).padding(.vertical, 18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    var body: some View {
        conversation
        // A newly pinned row changes the two lazy stacks' boundaries. Avoid
        // reusing the old preview's estimates when more history is revealed.
        .id(pinnedID)
        .sheet(isPresented: $choosing) { PairPicker(session: session) }
        // Navigation gives each session its own view. A completed scan also reloads
        // the visible transcript, including edits that keep the index timestamp.
        .task(id: ReadRequest(refreshed: store.library.refreshed, retryCount: retryCount)) {
            do {
                let result = try await Task.detached(priority: .userInitiated) { try LocalIndex.messages(for: session) }.value
                guard !Task.isCancelled else { return }
                let changed = transcript.entry?.messages.count != result.count || transcript.readError != nil
                transcript.didRead(result)
                showingAll = transcript.reading.expanded
                if changed, let anchor = transcript.reading.anchor {
                    pinnedID = anchor.messageID
                    restoring = anchor
                } else if transcript.reading.anchor == nil {
                    restoring = nil
                }
            } catch {
                guard !Task.isCancelled else { return }
                transcript.didFail(error)
            }
        }
    }

}

/// Anchor the selected message until the user moves the viewport. A lazy
/// stack can refine the heights of earlier messages well after the first layout.
private struct ReadingAlignment: NSViewRepresentable {
    final class Marker: NSView {
        var pin: (anchor: SessionReading.Anchor, y: CGFloat)?
    }

    // Reading the row position here invalidates the marker on a later reflow.
    let top: CGFloat
    @Binding var pending: SessionReading.Anchor?

    func makeNSView(context: Context) -> Marker { Marker() }

    func updateNSView(_ view: Marker, context: Context) {
        guard top.isFinite, pending != nil || view.pin != nil else { return }
        DispatchQueue.main.async { [weak view] in
            guard let view, let scroll = view.enclosingScrollView, let document = scroll.documentView else { return }
            let clip = scroll.contentView
            let anchor: SessionReading.Anchor
            if let pending {
                anchor = pending
            } else if let pin = view.pin, clip.bounds.minY == pin.y {
                anchor = pin.anchor
            } else {
                // A new scroll position belongs to the reader.
                view.pin = nil
                return
            }
            let frame = view.convert(view.bounds, to: document)
            guard frame.height > 0 else { return }
            var bounds = clip.bounds
            bounds.origin.y = frame.minY + frame.height * anchor.fraction
            let origin = clip.constrainBoundsRect(bounds).origin
            if abs(origin.y - clip.bounds.minY) > 0.25 {
                clip.scroll(to: origin)
                scroll.reflectScrolledClipView(clip)
            }
            view.pin = (anchor, clip.bounds.minY)
            if pending != nil { pending = nil }
        }
    }
}

private struct PairPicker: View {
    @Environment(\.appLanguage) private var lang
    let session: Session
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @ViewState private var search = ""
    @FocusState private var searchFocused: Bool
    var body: some View {
        let searchLabel = "Search the other agent’s sessions"
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let options = store.library.linkCandidates(for: session.id).filter {
            query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) || $0.uuid.localizedCaseInsensitiveContains(query)
        }
        VStack(alignment: .leading, spacing: 12) {
            Text(lang.text("Link sessions in this project")).font(.title2.weight(.semibold))
            LibrarySearchField(label: searchLabel, prompt: searchLabel,
                               text: $search, focused: $searchFocused)
            if options.isEmpty {
                ContentUnavailableView(lang.text("No matching sessions"), systemImage: "link")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(options) { other in
                    let linked = store.pairs.contains(SessionPair(session.id, other.id))
                    Button { store.setLinked(!linked, between: session, and: other) } label: {
                        HStack {
                            AgentIcon(agent: other.agent, size: 22)
                            Text(other.title == "Untitled session" ? lang.text("Untitled session") : other.title).lineLimit(2)
                            if other.isAntigravityCLI { Text("CLI").font(.caption).foregroundStyle(.secondary) }
                            Spacer()
                            Image(systemName: linked ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(store.profileColor(for: other.agent))
                                .accessibilityHidden(true)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .accessibilityAddTraits(linked ? .isSelected : [])
                }.listStyle(.inset)
            }
            HStack {
                Spacer()
                Button(lang.text("Done")) { dismiss() }
                    .buttonStyle(InlineActionStyle(appearance: .primary, inset: 16))
                    .keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width: 460, height: 356)
    }
}


struct UnavailableLinkedSession: View {
    @Environment(\.appLanguage) private var lang
    let id: String
    let agent: Agent

    var body: some View {
        let shortID = id.split(separator: "/").last.map { String($0.prefix(8)) } ?? id
        return Label {
            Text(lang.text("Session unavailable · %@", shortID))
        } icon: { AgentIcon(agent: agent, size: 12) }
        .font(.caption).foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading).help(id)
        .accessibilityLabel(agent.name + " · " + lang.text("Session unavailable · %@", shortID))
    }
}
