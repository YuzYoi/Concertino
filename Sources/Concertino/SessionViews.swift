import SwiftUI
import ConcertinoCore

extension SessionQuery {
    init(_ text: String, in lang: AppLanguage) {
        self.init(text, localizedUntitled: text.isEmpty ? nil : lang.text(Session.untitledTitle))
    }
}

extension Session {
    func childRole(in lang: AppLanguage) -> String {
        guard agent == .antigravity, isChild else { return agentNickname ?? clientName }
        switch agentNickname {
        case "browser": return lang.text("Browser")
        case "image-generator": return lang.text("Image generation")
        case "research": return lang.text("Research")
        case "monitor": return lang.text("Monitoring")
        case "verifier": return lang.text("Verification")
        case "self": return lang.text("Subagent")
        default: return agentNickname ?? clientName
        }
    }

    func displayTitle(in lang: AppLanguage) -> String {
        if isChild && agent == .antigravity && title == Self.untitledTitle {
            return childRole(in: lang) + " · " + uuid.prefix(6)
        }
        return title == Self.untitledTitle ? lang.text(Self.untitledTitle) : title
    }

    fileprivate func statusLabels(in lang: AppLanguage) -> [String] {
        [isChild ? lang.text("Subagent") : nil, archived ? lang.text("Archived") : nil].compactMap { $0 }
    }

    func desktopDestination(in lang: AppLanguage) -> (url: URL, title: String)? {
        guard !isCodexCLI, !isHeadlessExec, agent == .codex || isAntigravityDesktop,
              let url = originalLink else { return nil }
        let title = agent == .codex ? lang.text("Open in %@", agent.name) : lang.text("Open project in Antigravity")
        return (url, title)
    }
}

struct SessionRow: View {
    @Environment(\.appLanguage) private var lang
    let session: Session
    var showAgent = true
    var compact = false
    var selected = false
    var body: some View {
        HStack(spacing: 10) {
            if showAgent { AgentIcon(agent: session.agent) }
            VStack(alignment: .leading, spacing: 3) {
                Text(session.displayTitle(in: lang))
                    .font(compact ? .callout.weight(selected ? .medium : .regular) : .body)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    if showAgent {
                        Text(([session.clientName] + session.statusLabels(in: lang)).joined(separator: " · "))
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
    let panes: SessionPaneLayout?
    @EnvironmentObject private var store: AppStore
    @FocusState private var searchFocused: Bool
    private var route: Route { project.map { .project($0.path) } ?? .chats }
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
        if let panes {
            splitBody(list, panes: panes)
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
                            symbolSize: 15.5, weight: .medium, boxSize: 20
                        ).foregroundStyle(.secondary)
                        Text(verbatim: project?.name ?? lang.text("Standalone"))
                            .font(.system(size: 18, weight: .medium)).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                } else {
                    DetailPageTitle(
                        title: project?.name ?? lang.text("Standalone"),
                        symbol: project == nil ? "bubble.left.and.bubble.right" : "folder"
                    ).frame(maxWidth: .infinity, alignment: .leading)
                }
                if let project, !project.path.isEmpty {
                    Text(displayPath(project.path))
                        .font(compact ? .caption : .callout).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                        .help(displayPath(project.path))
                } else if project == nil {
                    Text(verbatim: lang.sessionCount(list.rows.count))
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
                    label: project == nil ? "Search standalone sessions by title or ID" : "Search this project by session title or ID",
                    prompt: "Search this list", text: search, focused: $searchFocused,
                    searchConversations: searchMessages
                )
                .onSubmit(searchMessages)
                filterMenu(list)
            }
        }
    }

    private func searchMessages() {
        store.openListSearch(for: route)
    }

    @ViewBuilder
    private func sessionMenu(_ session: Session) -> some View {
        Button(lang.text("Copy session link")) {
            store.copy(session.link.absoluteString, feedback: "Session link copied")
        }
        if let destination = session.desktopDestination(in: lang) {
            Button(destination.title) { NSWorkspace.shared.open(destination.url) }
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
                Button(lang.text(SessionCommand.messages.rawValue), action: searchMessages)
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

    private func splitBody(_ list: AppStore.SessionList, panes: SessionPaneLayout) -> some View {
        let rows = list.rows
        let selected = store.splitSelection(for: route, in: rows)
        return ResizableSessionPanes(layout: panes, preferred: $store.sessionListWidth) {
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
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .clipped()
        } conversation: {
            Group {
                if let selected {
                    SessionDetail(session: selected, splitRoute: route).id(selected.id)
                } else {
                    emptyList(list.emptyReason)
                }
            }
            .frame(maxHeight: .infinity)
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
                                // A separate, much shorter lazy row skews scroll
                                // estimates when the available width changes.
                                .overlay(alignment: .bottom) {
                                    if session.id != rows.last?.id { Hairline() }
                                }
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
    // A split/compact transition remounts the reader. Preserve the search
    // marker with its bookmark, and never transfer it to a rewritten row.
    fileprivate(set) var highlight: (message: Message, terms: [String])?

    func reconcile(_ messages: [Message]) {
        if let original = highlight?.message, !messages.contains(where: {
            $0.id == original.id && $0.isUser == original.isUser && $0.text == original.text
        }) {
            highlight = nil
        }
        guard let anchor else { return }
        guard let index = messages.firstIndex(where: { $0.id == anchor.messageID }) else {
            self.anchor = nil
            return
        }
        // New replies can push the message we were reading out of the default suffix.
        if index < SessionTranscriptState.previewStart(messages) { expanded = true }
    }
}

@MainActor
struct SessionTranscriptState {
    nonisolated static let previewCount = 20

    // Keep the newest exchange together, even if the reply alone exceeds
    // the budget. Long Markdown transcripts should not all be typeset at open.
    nonisolated static func previewStart(_ messages: [Message]) -> Int {
        var remaining = 8 * 1024
        var start = messages.endIndex
        for message in messages.suffix(previewCount).reversed() {
            let bytes = message.text.utf8.count
            if bytes > remaining, messages.endIndex - start >= 2 { break }
            remaining -= bytes
            start -= 1
        }
        return start
    }
    let reading: SessionReading

    // These belong to the mounted reader, never to the cached transcript.
    @MainActor final class Position {
        weak var clip: NSClipView?
        var pin: SessionReading.Anchor?
        var clipY: CGFloat = 0
        var rowY: CGFloat = 0

        // SwiftUI can also move the clip when a lazy row's estimated height
        // changes. Keep the bookmark until the reader actually scrolls.
        var holding: Bool { pin != nil && clip != nil }

        func userScrolled(in view: NSClipView) {
            guard view === clip else { return }
            pin = nil
            clipY = view.bounds.minY
        }

        func origin(for row: CGRect, in bounds: CGRect, documentHeight: CGFloat) -> CGFloat? {
            if let pin { return row.minY + row.height * pin.fraction }
            // If a shorter estimate forced the viewport against the bottom,
            // preserve the user's offset from the bookmark before that clamp.
            let clamped = clipY + bounds.height > documentHeight && abs(bounds.maxY - documentHeight) <= 1
            guard rowY < clipY + bounds.height, clipY == bounds.minY || clamped else { return nil }
            return clipY + row.minY - rowY
        }
    }
    private(set) var alignment = Position()
    private(set) var pinnedID: Int?
    var restoring: SessionReading.Anchor?

    struct Entry {
        let readAt: Date
        let messages: [Message]
        let reading: SessionReading
        let snapshot: TranscriptSnapshot?
        let byteCost: Int
    }
    private static var order: [String] = []
    private static var entries: [String: Entry] = [:]
    private static let capacity = 12
    private static let byteLimit = 24 * 1024 * 1024

    static func retain(sessions: [String: Session]) {
        entries = entries.filter { id, entry in
            guard let session = sessions[id] else { return false }
            return entry.snapshot == nil || entry.snapshot?.sourceFile == session.sourceFile
        }
        order.removeAll { entries[$0] == nil }
    }

    private let sessionID: String
    private(set) var entry: Entry?
    private(set) var readError: String?

    init(sessionID: String) {
        self.sessionID = sessionID
        let cached = Self.entries[sessionID]
        entry = cached
        reading = cached?.reading ?? SessionReading()
        restoring = reading.anchor
        pinnedID = reading.anchor?.messageID
    }

    // Keep the first rendered row stable while this view is open. On reopening,
    // the cached bookmark can still expand the latest preview if necessary.
    private var firstRow: Int?
    var earlierCount: Int {
        firstRow ?? (reading.expanded ? 0 : entry.map { Self.previewStart($0.messages) } ?? 0)
    }

    // Keep the same real rows mounted when resizing near the latest reply.
    // Only a bookmark outside that suffix needs a different group of rows.
    func measuredRange(in messages: ArraySlice<Message>) -> Range<Int> {
        let start = max(messages.startIndex, entry.map { Self.previewStart($0.messages) } ?? messages.startIndex)
        let tail = start..<messages.endIndex
        guard let pinnedID, !messages[tail].contains(where: { $0.id == pinnedID }),
              let index = messages[..<start].firstIndex(where: { $0.id == pinnedID }) else { return tail }
        return max(messages.startIndex, index - 3)..<min(messages.endIndex, index + 4)
    }

    mutating func showEarlier() {
        if earlierCount > 0, let messages = entry?.messages {
            // Retain the first visible reply when inserting older history.
            reading.anchor = .init(messageID: messages[earlierCount].id, fraction: 0)
            restoreReadingPosition()
        }
        reading.expanded = true
        firstRow = 0
    }

    mutating func restoreReadingPosition() {
        guard let anchor = reading.anchor else { return }
        pinnedID = anchor.messageID
        restoring = anchor
    }

    mutating func followLatest() {
        reading.anchor = nil
        reading.highlight = nil
        restoring = nil
        pinnedID = nil
        alignment = Position()
    }

    nonisolated static func appends(_ messages: [Message], to previous: [Message]?) -> Bool {
        guard let previous, !previous.isEmpty, messages.count > previous.count else { return false }
        return messages.starts(with: previous) { $0.id == $1.id && $0.isUser == $1.isUser && $0.text == $1.text }
    }

    mutating func didRead(_ messages: [Message], snapshot: TranscriptSnapshot? = nil,
                          appended: Bool = false, jumpTo: Int? = nil, highlightTerms: [String]? = nil) {
        let realign = jumpTo != nil || readError != nil ||
            (entry?.messages.count != messages.count && (!appended || firstRow == nil))
        if let jumpTo { reading.anchor = .init(messageID: jumpTo, fraction: 0) }
        if jumpTo != nil || highlightTerms != nil {
            reading.highlight = highlightTerms.flatMap { terms in
                messages.first(where: { $0.id == jumpTo }).map { ($0, terms) }
            }
        }
        reading.reconcile(messages)
        if realign || firstRow == nil {
            firstRow = reading.expanded ? 0 : Self.previewStart(messages)
        }
        // Only restore an explicit destination or recover a lost position.
        // An ordinary refresh must preserve selection and scroll momentum.
        if realign, let anchor = reading.anchor {
            pinnedID = anchor.messageID
            restoring = anchor
        } else if reading.anchor == nil {
            restoring = nil
            if let pinnedID, !appended, !messages.contains(where: { $0.id == pinnedID }) {
                // A removed marker can no longer release its pin on the next scroll.
                self.pinnedID = nil
                alignment = Position()
            }
        }
        let bytes = snapshot?.byteCost ?? messages.reduce(0) { $0 + $1.text.utf8.count + MemoryLayout<Message>.stride }
        entry = Entry(readAt: Date(), messages: messages, reading: reading, snapshot: snapshot, byteCost: bytes)
        readError = nil
        Self.order.removeAll { $0 == sessionID }
        // Oversized conversations are held only by the active view.
        guard bytes <= Self.byteLimit else {
            Self.entries[sessionID] = nil
            return
        }
        Self.entries[sessionID] = entry
        Self.order.append(sessionID)
        while Self.order.count > Self.capacity || Self.entries.values.reduce(0, { $0 + $1.byteCost }) > Self.byteLimit {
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

struct SessionMetadata: View {
    @Environment(\.appLanguage) private var lang
    let session: Session

    var body: some View {
        let status = session.statusLabels(in: lang)
        let date = lang.timestamp(session.updated)
        HStack(alignment: .top, spacing: 7) {
            AgentIcon(agent: session.agent)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 7) {
                    Text(verbatim: ([session.clientName] + status).joined(separator: " · ")).fixedSize()
                    Spacer(minLength: 0)
                    Text(verbatim: date).fixedSize()
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 7) {
                        Text(verbatim: session.clientName).lineLimit(1)
                        Spacer(minLength: 0)
                        Text(verbatim: date).fixedSize()
                    }
                    if !status.isEmpty { Text(verbatim: status.joined(separator: " · ")) }
                }
            }
        }
        .font(.callout).foregroundStyle(.secondary)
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
        let visit: Int
    }
    @ViewState private var choosing = false
    @ViewState private var planningHandoff = false
    @ViewState private var followingLatest: Bool
    @ViewState private var documents = MessageDocuments()

    init(session: Session, splitRoute: Route? = nil) {
        self.session = session
        self.splitRoute = splitRoute
        let reader = SessionTranscriptState(sessionID: session.id)
        _transcript = ViewState(initialValue: reader)
        _followingLatest = ViewState(initialValue: reader.reading.anchor == nil)
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 10) {
            SessionToolbar(session: session, project: projectPath,
                           link: { choosing = true }, handoff: { planningHandoff = true })
            Hairline()
            if let readError = transcript.readError {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        let reason = lang.diagnostic(readError)
                        Text(verbatim: reason).lineLimit(2).help(reason)
                        if let cached = transcript.entry {
                            Text(lang.text("Showing messages last read %@.", lang.timestamp(cached.readAt))).font(.caption)
                        }
                    }.foregroundStyle(.secondary)
                    Spacer()
                    Button(lang.text("Retry")) { retryCount += 1 }
                        .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 12))
                }
            }
        }
    }

    private var projectPath: String? {
        store.sessionProject(for: session, route: splitRoute ?? store.route)
    }

    private func bubble(_ message: Message) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if message.isDelegatedTask {
                Text(lang.text("From the parent session")).font(.caption).foregroundStyle(.secondary)
            } else if !message.isUser {
                HStack(spacing: 6) {
                    Text(session.agent.name).font(.caption).foregroundStyle(.secondary)
                    if let references = message.annotations?.references, !references.isEmpty {
                        AnnotationReferences(references: references)
                    }
                }
            }
            let highlight = transcript.reading.highlight
            let marked = highlight?.message.id == message.id && highlight?.message.isUser == message.isUser &&
                highlight?.message.text == message.text
            let terms = marked ? highlight?.terms ?? [] : []
            VStack(alignment: .leading, spacing: 9) {
                if let selections = message.annotations?.selections, !selections.isEmpty {
                    AnnotationQuotes(selections: selections, terms: terms)
                }
                if let attachments = message.annotations?.attachments, !attachments.isEmpty {
                    MessageAttachments(files: attachments, terms: terms)
                }
                if !message.bodyText.isEmpty {
                    MessageBody(text: message.bodyText, terms: terms, documents: documents,
                                assistantSession: message.isUser ? nil : session.id)
                        .equatable()
                }
            }
            .padding(.leading, marked ? 8 : 0)
            .overlay(alignment: .leading) { if marked { Capsule().fill(.blue).frame(width: 2) } }
        }
        .padding(.horizontal, message.isUser ? 14 : 0)
        .padding(.vertical, message.isUser ? 10 : 3)
        .background(message.isUser ? Surface.selection : .clear, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contextMenu {
            if !message.displayText.isEmpty {
                Button(lang.text("Copy message")) { store.copy(message.displayText, feedback: "Copied") }
            }
        }
        .frame(maxWidth: message.isUser ? 680 : .infinity, alignment: message.isUser ? .trailing : .leading)
        .frame(maxWidth: .infinity, alignment: message.isUser ? .trailing : .leading)
    }

    // The outgoing page still receives geometry events as it animates out.
    // Those coordinates must not replace the user's last reading position.
    private var tracksReading: Bool {
        guard !followingLatest, transcript.restoring == nil, !transcript.alignment.holding else { return false }
        if let splitRoute { return store.trail.isEmpty && store.route == splitRoute }
        return store.trail.last == session.id
    }

    private struct ReadingOffset: Equatable {
        let fraction: CGFloat
        let visit: Int
    }

    private func trackedBubble(_ message: Message) -> some View {
        let visit = followingLatest ? 0 : 1
        return bubble(message)
            .onGeometryChange(for: ReadingOffset?.self, of: { proxy in
                let rect = proxy.frame(in: .scrollView)
                guard rect.minY <= 14, rect.maxY > 0, rect.height > 0 else { return nil }
                return ReadingOffset(fraction: max(0, -rect.minY / rect.height), visit: visit)
            }) { offset in
                if let offset, tracksReading {
                    transcript.reading.anchor = .init(messageID: message.id, fraction: offset.fraction)
                }
            }
    }

    @ViewBuilder private func lazyRows(_ messages: ArraySlice<Message>) -> some View {
        if !messages.isEmpty {
            LazyVStack(alignment: .leading, spacing: 14) {
                // Estimate a few messages together. A short prompt followed by
                // a long answer otherwise makes the lazy stack alternate between
                // very different height estimates as we jump through history.
                let groupSize = 4
                ForEach(0..<((messages.count + groupSize - 1) / groupSize), id: \.self) { group in
                    let start = messages.startIndex + group * groupSize
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(messages[start..<min(messages.endIndex, start + groupSize)]) { message in
                            trackedBubble(message)
                        }
                    }
                }
            }
        }
    }

    // A bookmark can start near the end of a paragraph. Lay out its neighbors
    // too so the first screen doesn't fall inside an estimated (empty) part
    // of either lazy stack while rich content changes height.
    @ViewBuilder private func rows(_ messages: ArraySlice<Message>) -> some View {
        let range = transcript.measuredRange(in: messages)
        lazyRows(messages[..<range.lowerBound])
        ForEach(messages[range]) { message in
            trackedBubble(message)
                .background {
                    if message.id == transcript.pinnedID {
                        ReadingAlignment(messageID: message.id, position: transcript.alignment,
                                         pending: $transcript.restoring)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
        }
        lazyRows(messages[range.upperBound...])
    }

    private func latest() {
        transcript.followLatest()
        followingLatest = true
    }

    private var conversation: some View {
        TranscriptViewport(following: Binding(get: { followingLatest }, set: { value in
            if value { latest() }
            else { followingLatest = false }
        }), revision: transcript.entry?.messages.count ?? 0, position: transcript.alignment, willReflow: {
            if tracksReading { transcript.restoreReadingPosition() }
        }) {
            VStack(alignment: .leading, spacing: 14) {
                if let messages = transcript.entry?.messages {
                    let earlier = transcript.earlierCount
                    if messages.isEmpty { Text(lang.text("No local messages to display.")).foregroundStyle(.secondary) }
                    if earlier > 0 {
                        Button(lang.text(earlier == 1 ? "Show %@ earlier message" : "Show %@ earlier messages", lang.number(earlier))) {
                            followingLatest = false
                            transcript.showEarlier()
                        }.buttonStyle(InlineActionStyle(appearance: .tinted, inset: 12)).font(.callout)
                    }
                    rows(messages.dropFirst(earlier))
                } else if transcript.readError == nil { DetailLoadingIndicator() }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .overlay(alignment: .bottomTrailing) {
            if !followingLatest && transcript.entry?.messages.isEmpty == false {
                Button(action: latest) {
                    Image(systemName: "arrow.down").frame(width: 28, height: 28)
                        .background(Surface.paper, in: Circle())
                        .overlay(Circle().strokeBorder(Surface.rule))
                }
                .buttonStyle(.plain).help(lang.text("Jump to latest")).accessibilityLabel(lang.text("Jump to latest"))
                .padding(.trailing, 16).padding(.bottom, 8)
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            heading
                .frame(maxWidth: 840, alignment: .leading)
                .padding(.horizontal, DetailLayout.pageInset).padding(.top, 15).padding(.bottom, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
            // A loading indicator must not consume the initial scroll anchor.
            // A new reading marker must not destroy the scroll view and its
            // live WebKit content while the window is changing width.
            conversation.id(transcript.entry != nil)
            if session.replyDirectory(in: projectPath) != nil {
                SessionComposer(outbox: store.conversationOutbox, session: session,
                                recorded: transcript.entry?.snapshot?.replySettings, project: projectPath,
                                readable: transcript.entry != nil && transcript.readError == nil,
                                followLatest: latest)
                    .frame(maxWidth: 840).padding(.horizontal, DetailLayout.pageInset)
                    .padding(.top, 7).padding(.bottom, 14)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .sheet(isPresented: $choosing) { PairPicker(session: session) }
        .sheet(isPresented: $planningHandoff) {
            if let path = projectPath {
                HandoffAdvisor(path: path, session: session).environmentObject(store).environment(\.appLanguage, lang)
            }
        }
        // Validate on navigation and each scan. A retry after a failed read always goes to disk.
        .task(id: ReadRequest(refreshed: store.library.refreshed, retryCount: retryCount, visit: store.messageVisitID)) {
            let generation = store.sourceGeneration
            let visitID = store.messageVisitID
            do {
                let target = store.pendingInsightReply
                let visit = store.pendingMessage.flatMap { $0.address.sessionID == session.id ? $0 : nil }
                let cached = transcript.readError == nil ? transcript.entry?.snapshot : nil
                let renderer = documents
                let load = Task.detached(priority: .userInitiated) {
                    try Task.checkCancellation()
                    let result = try TranscriptSnapshot.load(session, cached: cached)
                    try Task.checkCancellation()
                    let jump = visit?.address.messageID(in: result.messages, sessionID: session.id)
                        ?? (target?.sessionID == session.id ? target?.messageID(in: result.messages) : nil)
                    let appended = result.sourceFile == cached?.sourceFile &&
                        SessionTranscriptState.appends(result.messages, to: cached?.messages)
                    // Prepare the visible end outside the main actor. Earlier
                    // lazy rows pay no cost until the reader requests them.
                    if let jump, let target = result.messages.first(where: { $0.id == jump }) {
                        _ = renderer.document(target.bodyText, assistant: !target.isUser)
                    }
                    if jump == nil && (cached == nil || appended || cached?.messages.count != result.messages.count) {
                        let start = SessionTranscriptState.previewStart(result.messages)
                        for message in result.messages[start...].reversed() {
                            try Task.checkCancellation()
                            _ = renderer.document(message.bodyText, assistant: !message.isUser)
                        }
                    }
                    return (result, jump, appended)
                }
                let (result, messageID, appended) = try await withTaskCancellationHandler {
                    try await load.value
                } onCancel: { load.cancel() }
                guard !Task.isCancelled, store.sourceGeneration == generation, store.messageVisitID == visitID,
                      store.sessionsByID[session.id]?.sourceFile == session.sourceFile else { return }
                if target?.sessionID == session.id, store.pendingInsightReply?.id == target?.id {
                    store.pendingInsightReply = nil
                }
                if let visit, store.pendingMessage?.address == visit.address {
                    store.pendingMessage = nil
                    if messageID == nil {
                        store.alert = "The original message changed or is no longer available."
                    }
                }
                // During a column change both readers can finish the same visit.
                // Acknowledge the request once, but mark the match in each reader.
                transcript.didRead(result.messages, snapshot: result, appended: appended,
                                   jumpTo: messageID, highlightTerms: visit?.terms)
                if messageID != nil { followingLatest = false }
                else if transcript.reading.anchor == nil && !appended { followingLatest = true }
            } catch {
                guard !Task.isCancelled, store.sourceGeneration == generation else { return }
                transcript.didFail(error)
            }
        }
    }

}

/// Anchor the selected message until the user moves the viewport. A lazy
/// stack can refine the heights of earlier messages well after the first layout.
private struct ReadingAlignment: NSViewRepresentable {
    let messageID: Int
    let position: SessionTranscriptState.Position
    @Binding var pending: SessionReading.Anchor?

    func makeNSView(context: Context) -> Marker { Marker() }

    func updateNSView(_ view: Marker, context: Context) {
        view.alignment = self
        view.schedule()
    }

    static func dismantleNSView(_ view: Marker, coordinator: ()) { view.alignment = nil }

    // Track the row and the containing document. A lazy stack may revise its
    // estimated height even when the row itself hasn't been laid out again.
    final class Marker: NSView {
        var alignment: ReadingAlignment?
        private var scheduled = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self, name: NSView.frameDidChangeNotification, object: nil)
            guard window != nil, let document = enclosingScrollView?.documentView else { return }
            for source in [self, document] {
                source.postsFrameChangedNotifications = true
                center.addObserver(self, selector: #selector(schedule),
                                   name: NSView.frameDidChangeNotification, object: source)
            }
            schedule()
        }

        @objc func schedule() {
            guard !scheduled else { return }
            scheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                scheduled = false
                alignment?.align(self)
            }
        }
    }

    private func align(_ view: Marker) {
        guard let scroll = view.enclosingScrollView, let document = scroll.documentView else { return }
        let clip = scroll.contentView
        let frame = view.convert(view.bounds, to: document)
        guard frame.minY.isFinite, frame.height.isFinite, frame.height > 0 else { return }
        if let pending {
            // A previous marker may still have a queued callback during a jump.
            guard pending.messageID == messageID else { return }
            position.clip = clip
            position.pin = pending
        } else {
            guard position.clip === clip else { return }
        }
        defer {
            position.clipY = clip.bounds.minY
            position.rowY = frame.minY
        }
        var bounds = clip.bounds
        guard let y = position.origin(for: frame, in: bounds, documentHeight: document.frame.height) else { return }
        bounds.origin.y = y
        let origin = clip.constrainBoundsRect(bounds).origin
        if abs(origin.y - clip.bounds.minY) > 0.25 {
            clip.scroll(to: origin)
            scroll.reflectScrolledClipView(clip)
        }
        if pending != nil { pending = nil }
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
        let query = SessionQuery(search.trimmingCharacters(in: .whitespacesAndNewlines), in: lang)
        let options = store.library.linkCandidates(for: session.id).filter(query.matches)
        VStack(alignment: .leading, spacing: 12) {
            Text(lang.text("Link sessions in this project")).font(AppTypography.dialogTitle)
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
                            AgentIcon(agent: other.agent)
                            Text(other.displayTitle(in: lang)).lineLimit(2)
                            if other.isAntigravityCLI { Text("CLI").font(.caption).foregroundStyle(.secondary) }
                            Spacer()
                            Image(systemName: linked ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(store.profileColor(for: other.agent))
                                .accessibilityHidden(true)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .accessibilityAddTraits(linked ? .isSelected : [])
                }.listStyle(.inset).compactScroller()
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
        } icon: { AgentIcon(agent: agent, size: .inline) }
        .font(.caption).foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading).help(id)
        .accessibilityLabel(agent.name + " · " + lang.text("Session unavailable · %@", shortID))
    }
}
