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

/// The sidebar owns every session row at every window width.
struct LibraryReader: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    let route: Route

    var body: some View {
        let list = store.sessionList(for: route)
        if let selected = store.splitSelection(for: route, in: list.rows) {
            SessionDetail(session: selected, splitRoute: route).id(selected.id)
        } else {
            VStack(spacing: 10) {
                switch list.emptyReason {
                case .filtered:
                    Text(lang.text("Sessions hidden by filters"))
                    Button(lang.text("Show all sessions")) { store.showAllSessions(for: route) }
                case .noMatches:
                    Text(lang.text("No matching sessions"))
                    Button(lang.text("Clear search")) { store.sessionSearches[route] = nil }
                case .empty: Text(lang.text("No sessions yet"))
                }
            }
            .font(.callout).foregroundStyle(.secondary)
            .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 12))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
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
            let bytes = message.displayText.utf8.count + (message.annotations?.attachments.count ?? 0) * 256
            if bytes > remaining, messages.endIndex - start >= 2 { break }
            remaining -= bytes
            start -= 1
        }
        return start
    }
    let reading: SessionReading

    // Only the bookmark lives in the cached transcript. Geometry belongs
    // to the mounted reader and is discarded with its scroll view.
    typealias Position = TranscriptPosition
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
        if let cached {
            firstRow = reading.expanded ? 0 : Self.previewStart(cached.messages)
        }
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
        if earlierCount > 0, let messages = entry?.messages, messages.indices.contains(earlierCount) {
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
        HStack(alignment: .top, spacing: RailGlyph.labelSpacing) {
            RailGlyph(icon: .agent(session.agent))
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 7) {
                    Text(verbatim: ([session.clientName] + status).joined(separator: " · ")).fixedSize()
                    Spacer(minLength: 0)
                    Text(verbatim: date).fixedSize()
                }.frame(minHeight: RailGlyph.side)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 7) {
                        Text(verbatim: session.clientName).lineLimit(1)
                        Spacer(minLength: 0)
                        Text(verbatim: date).fixedSize()
                    }.frame(minHeight: RailGlyph.side)
                    if !status.isEmpty { Text(verbatim: status.joined(separator: " · ")) }
                }
            }
        }
        .font(.callout).foregroundStyle(.secondary)
    }
}

struct MessageBubbleTint: ShapeStyle {
    let color: Color

    func resolve(in environment: EnvironmentValues) -> Color {
        let light = environment.colorScheme == .light
        let level = color.resolve(in: environment).chartLuminance
        // White on paper and black on dark surfaces still need a visible bubble.
        if light ? level > 0.93 : level < 0.012 { return Color.primary.opacity(light ? 0.06 : 0.09) }
        return color.opacity(light ? 0.095 : 0.16)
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
            SessionToolbar(session: session, project: projectPath, link: { choosing = true })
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

    private func bubble(_ message: Message, typography: TranscriptTypography) -> some View {
        let browserStatus = message.annotations?.isBrowserStatus == true
        return VStack(alignment: .leading, spacing: 5) {
            if message.isDelegatedTask {
                Text(lang.text("From the parent session")).font(.caption).foregroundStyle(.secondary)
            } else if !message.isUser && !browserStatus {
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
                if browserStatus {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "globe").accessibilityLabel(lang.text("Browser"))
                        Text(MessageHighlight.string(message.bodyText, terms: terms))
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                    .font(.callout).foregroundStyle(.secondary)
                } else if !message.bodyText.isEmpty {
                    MessageBody(text: message.bodyText, terms: terms, documents: documents, typography: typography,
                                assistantSession: message.isUser ? nil : session.id)
                        .equatable()
                }
            }
            .padding(.leading, marked ? 8 : 0)
            .overlay(alignment: .leading) { if marked { Capsule().fill(.blue).frame(width: 2) } }
        }
        .padding(.horizontal, message.isUser ? 14 : 0)
        .padding(.vertical, message.isUser ? 10 : 3)
        .background {
            if message.isUser {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(MessageBubbleTint(color: store.profileColor(for: session.agent)))
            }
        }
        .contextMenu {
            if !message.displayText.isEmpty {
                Button(lang.text("Copy message")) { store.copy(message.displayText, feedback: "Copied") }
            }
        }
        .frame(maxWidth: message.isUser ? typography.bubbleWidth : .infinity, alignment: message.isUser ? .trailing : .leading)
        .frame(maxWidth: .infinity, alignment: message.isUser ? .trailing : .leading)
    }

    // The outgoing page still receives geometry events as it animates out.
    // Those coordinates must not replace the user's last reading position.
    private var tracksReading: Bool {
        guard !followingLatest, transcript.restoring == nil, !transcript.alignment.holding else { return false }
        if let splitRoute { return store.trail.isEmpty && store.route == splitRoute }
        return store.trail.last == session.id
    }

    private func trackedBubble(_ message: Message, typography: TranscriptTypography) -> some View {
        bubble(message, typography: typography)
            .background {
                TranscriptLandmark(position: transcript.alignment, messageID: message.id)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
    }

    @ViewBuilder private func rows(_ messages: ArraySlice<Message>, typography: TranscriptTypography) -> some View {
        let range = transcript.measuredRange(in: messages)
        let groupSize = 8
        ForEach(Array(stride(from: messages.startIndex, to: messages.endIndex, by: groupSize)), id: \.self) { start in
            let block = messages[start..<min(messages.endIndex, start + groupSize)]
            TranscriptBand(count: block.count, required: range.overlaps(block.indices)) {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(block) { message in
                        trackedBubble(message, typography: typography)
                            .background {
                                if message.id == transcript.pinnedID {
                                    ReadingAlignment(messageID: message.id, position: transcript.alignment,
                                                     pending: $transcript.restoring)
                                        .allowsHitTesting(false).accessibilityHidden(true)
                                }
                            }
                    }
                }
            }
        }
    }

    private func latest() {
        transcript.followLatest()
        followingLatest = true
    }

    private func conversation(inset: CGFloat) -> some View {
        TranscriptViewport(inset: inset, following: Binding(get: { followingLatest }, set: { value in
            if value { latest() }
            else { followingLatest = false }
        }), revision: transcript.entry?.messages.count ?? 0, position: transcript.alignment, didScroll: { anchor in
            if tracksReading { transcript.reading.anchor = anchor }
        }, willReflow: {
            if tracksReading { transcript.restoreReadingPosition() }
        }) { typography in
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
                    rows(messages.dropFirst(earlier), typography: typography)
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
                .padding(.trailing, inset - 8).padding(.bottom, 8)
            }
        }
    }

    var body: some View {
        GeometryReader { frame in
            let inset = DetailLayout.readerInset(in: frame.size.width)
            VStack(spacing: 0) {
                heading
                    .padding(.horizontal, inset).padding(.top, 15).padding(.bottom, 4)
                // A loading indicator must not consume the initial scroll anchor.
                // A new reading marker must not destroy the scroll view and its
                // live WebKit content while the window is changing width.
                conversation(inset: inset).id(transcript.entry != nil)
                if session.replyDirectory(in: projectPath) != nil {
                    SessionComposer(outbox: store.conversationOutbox, ensemble: store.ensemble, session: session,
                                    recorded: transcript.entry?.snapshot?.replySettings, project: projectPath,
                                    readable: transcript.entry != nil && transcript.readError == nil,
                                    followLatest: latest)
                        .padding(.horizontal, inset)
                        .padding(.top, 7).padding(.bottom, 14)
                }
            }
        }
        .sheet(isPresented: $choosing) { PairPicker(session: session) }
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
                    // Prepare the visible end without blocking window events.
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
                // A periodic library scan must not rebuild an unchanged
                // conversation or move the reader back to its end.
                if visit == nil, target?.sessionID != session.id, let cached,
                   result.isSameRevision(as: cached) { return }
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

/// Anchor the selection until the user moves the viewport.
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

    // Both the target and the document can change size as a search result
    // or a saved reading position acquires its surrounding messages.
    final class Marker: NSView {
        var alignment: ReadingAlignment?
        private var scheduled = false
        private var aligning = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self, name: NSView.frameDidChangeNotification, object: nil)
            guard window != nil, let document = enclosingScrollView?.documentView else { return }
            for source in [self, document] {
                source.postsFrameChangedNotifications = true
                center.addObserver(self, selector: #selector(frameChanged),
                                   name: NSView.frameDidChangeNotification, object: source)
            }
            schedule()
        }

        @objc private func frameChanged() {
            // Reposition an already pinned row in this layout pass. A new
            // bookmark still needs the next turn to clear its SwiftUI binding.
            guard !aligning else { return }
            if let alignment, alignment.pending == nil, alignment.position.holding { align() }
            schedule()
        }

        private func align() {
            guard !aligning else { return }
            aligning = true
            defer { aligning = false }
            alignment?.align(self)
        }

        func schedule() {
            guard !scheduled else { return }
            scheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                scheduled = false
                align()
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
            position.forget()
            position.pin = pending
        } else {
            guard position.clip === clip, position.pin?.messageID == messageID else { return }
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

struct PairPicker: View {
    @Environment(\.appLanguage) private var lang
    let session: Session
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @ViewState private var search = ""
    @FocusState private var searchFocused: Bool
    var body: some View {
        let searchLabel = "Search the other agent’s sessions"
        let query = SessionQuery(search.trimmingCharacters(in: .whitespacesAndNewlines), in: lang)
        let options = store.readingCandidates(for: session).filter(query.matches)
        VStack(alignment: .leading, spacing: 12) {
            Text(lang.text("Link sessions")).font(AppTypography.dialogTitle)
            Text(lang.text("Linking keeps both conversations in place. Links across folders are for navigation only."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            LibrarySearchField(label: searchLabel, prompt: searchLabel,
                               text: $search, focused: $searchFocused)
            if options.isEmpty {
                ContentUnavailableView(lang.text("No matching sessions"), systemImage: "link")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(options) { other in
                    let linked = store.isLinked(session, other)
                    Button { store.setLinked(!linked, between: session, and: other) } label: {
                        HStack {
                            AgentIcon(agent: other.agent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(other.displayTitle(in: lang)).lineLimit(1)
                                Text(store.searchResultContext(for: other, in: lang)).lineLimit(1).font(.caption).foregroundStyle(.secondary)
                            }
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
