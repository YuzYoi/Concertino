import ConcertinoCore
import SwiftUI

private extension GroupRoom {
    // Read one extra row to determine whether the previous page exists.
    // Departure notices are shared by every conversation in the group.
    func recentTimeline(topic: UUID?, limit: Int) -> ArraySlice<GroupMessage> {
        guard profile.contains(topic: topic) else { return [] }
        if profile.topics.isEmpty { return messages.suffix(limit + 1) }
        var rows: [GroupMessage] = []
        rows.reserveCapacity(min(limit + 1, messages.count, 256))
        for message in messages.reversed() where message.topic == topic || message.departure != nil {
            rows.append(message)
            if rows.count > limit { break }
        }
        rows.reverse()
        return rows[...]
    }

    func rowsThrough(_ id: UUID, topic: UUID?) -> Int? {
        guard profile.contains(topic: topic), let index = position(id) else { return nil }
        if profile.topics.isEmpty { return messages.count - index }
        guard messages[index].topic == topic || messages[index].departure != nil else { return nil }
        return messages[index...].lazy.filter { $0.topic == topic || $0.departure != nil }.count
    }
}

extension AppStore {
    // Recheck the destination even when a context menu outlives its row.
    // Receipts can advance without changing the identity of the post.
    func currentGroupMessage(_ id: UUID, at key: GroupDraftKey) -> GroupMessage? {
        guard !isQuitting, productPage == nil, groupEditor == nil,
              route == .groups(key.group), trail.isEmpty, groups.lastTopic[key.group] == key.topic,
              let current = groups.room(key.group), current.profile.contains(topic: key.topic),
              let message = current.message(id), message.topic == key.topic, message.departure == nil else { return nil }
        return message
    }
}

struct GroupStream: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    let room: GroupRoom
    let topic: UUID?
    @Binding var jump: UUID?
    @Binding var quote: UUID?
    let quoteBlocked: Bool
    @ViewState private var documents = MessageDocuments()
    @ViewState private var limit = 100
    @ViewState private var atEnd = true
    @ViewState private var bottomHeight: CGFloat?
    @ViewState private var unread = false
    @ViewState private var highlight: UUID?
    @ViewState private var starting = false
    @ViewState private var plan: GroupPlan?

    private struct PlanKey: Equatable {
        let proposal: UUID
        let revision: Int
        let library: Int
        let generation: Int
        let language: AppLanguage
    }

    var body: some View {
        let page = room.recentTimeline(topic: topic, limit: limit)
        let messages = page.suffix(limit)
        let proposed = room.latestProposal(in: topic)
        let key = proposed.map {
            PlanKey(proposal: $0.id, revision: room.workRevision, library: store.libraryRevision,
                    generation: store.sourceGeneration, language: lang)
        }
        if messages.isEmpty {
            rest.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                DetailScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        if page.count > limit, let first = messages.first?.id {
                            Button(lang.text("Show earlier messages")) {
                                bottomHeight = nil
                                limit += 120
                                Task { @MainActor in
                                    await Task.yield()
                                    proxy.scrollTo(first, anchor: .top)
                                }
                            }.buttonStyle(InlineActionStyle(inset: 8))
                        }
                        ForEach(messages) { message in
                            GroupLine(message: message, room: room,
                                      parent: message.replyTo.flatMap(room.message), documents: documents,
                                      quoteBlocked: quoteBlocked, quote: { quote = message.id }, jump: { jump = $0 },
                                      plan: proposed?.id == message.id && plan?.message.replyTo == message.id ? plan : nil,
                                      starting: starting, start: start)
                                .id(message.id)
                                .background {
                                    if highlight == message.id {
                                        RoundedRectangle(cornerRadius: 12).fill(Color.accentColor.opacity(0.07))
                                            .padding(-5)
                                    }
                                }
                        }
                        Color.clear.frame(height: 1).padding(.bottom, 8).id("group-end")
                            .onAppear { atEnd = true; unread = false }
                            .onDisappear { atEnd = false }
                    }
                    .padding(.top, 8).padding(.horizontal, 6)
                    // A lazy row can stay mounted offscreen. Reinforce the bottom
                    // anchor only while both layouts are following the last line.
                    .onGeometryChange(for: CGFloat?.self) { frame in
                        guard let clip = frame.bounds(of: .scrollView(axis: .vertical)),
                              clip.height > 0, clip.maxY >= frame.size.height - 1 else { return nil }
                        return clip.height
                    } action: { height in
                        let previous = bottomHeight
                        bottomHeight = height
                        if let previous, let height, height < previous, jump == nil {
                            proxy.scrollTo("group-end", anchor: .bottom)
                        }
                    }
                }
                .defaultScrollAnchor(.bottom)
                .overlay(alignment: .bottom) {
                    if unread && !atEnd {
                        Button { proxy.scrollTo("group-end", anchor: .bottom) } label: {
                            Label(lang.text("New messages"), systemImage: "arrow.down")
                        }.buttonStyle(InlineActionStyle(appearance: .tinted, inset: 12))
                            .background(Surface.page, in: Capsule())
                            .padding(.bottom, 10)
                    }
                }
                // A plan allocates delivery IDs. Keep them stable while scrolling
                // or hovering, and rebuild only when the inputs change.
                .onChange(of: key, initial: true) { _, _ in
                    plan = proposed.flatMap {
                        try? GroupPlan.execution(for: $0, in: room, language: lang.rawValue, store: store)
                    }
                }
                .onChange(of: messages.last?.id) { _, _ in
                    if atEnd || (messages.last?.isAnswer == false && messages.last?.departure == nil) {
                        proxy.scrollTo("group-end", anchor: .bottom)
                    } else { unread = true }
                }
                .task(id: jump) {
                    guard let target = jump else { return }
                    if target != messages.last?.id {
                        guard let needed = room.rowsThrough(target, topic: topic) else { return }
                        if needed > limit { limit = needed }
                    }
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    if target == messages.last?.id, messages.last?.isAnswer == false {
                        proxy.scrollTo("group-end", anchor: .bottom)
                    } else {
                        proxy.scrollTo(target, anchor: .center)
                        highlight = target
                        try? await Task.sleep(for: .milliseconds(1100))
                        if highlight == target { highlight = nil }
                    }
                    if jump == target { jump = nil }
                }
            }
        }
    }

    private func start(_ plan: GroupPlan) {
        guard !starting else { return }
        let shelf = store.groups
        guard plan.groupID == room.id, plan.message.topic == topic,
              store.route == .groups(room.id), store.trail.isEmpty,
              shelf.lastTopic[room.id] == topic, plan.canStart(in: shelf, store: store) else { return }
        starting = true
        Task {
            defer { starting = false }
            do {
                try await shelf.submit(plan, store: store)
                if shelf.lastTopic[room.id] == topic { jump = plan.id }
            } catch { store.alert = error.localizedDescription }
        }
    }

    private var rest: some View {
        let hasRoster = !room.profile.members.isEmpty
        let needsMember = !hasRoster && room.profile.host(in: topic) == nil
        return ViewThatFits(in: .vertical) {
            VStack(spacing: 16) {
                if hasRoster {
                    GroupOverture(icons: room.profile.members.prefix(3).map(\.motif), role: .member)
                } else if needsMember {
                    GroupOverture(icons: [room.profile.motif])
                } else {
                    GroupOverture(icons: [room.profile.hostMotif ?? 0], role: .member)
                }
                Text(lang.text(needsMember ? "Who’s joining you?" : "What shall we work on?"))
                    .font(.system(size: 21))
                if needsMember { addMember }
            }.padding(.vertical, 18)
            if needsMember { addMember }
            Color.clear.frame(height: 1)
        }
    }

    private var addMember: some View {
        HeaderAddButton(title: lang.text("Add member")) { store.groupEditor = .join(room.id, nil) }
    }
}

// Measure both columns at their final wrapping widths. Grid can otherwise
// reserve a single line for a wrapped task and push approval under the editor.
private struct AssignmentRows: Layout {
    private let gap: CGFloat = 10
    struct Widths {
        var name: CGFloat = 0
        var task: CGFloat = 0
    }

    func makeCache(subviews: Subviews) -> Widths {
        var widths = Widths()
        for (index, cell) in subviews.enumerated() {
            let width = ceil(cell.sizeThatFits(.unspecified).width)
            if index.isMultiple(of: 2) { widths.name = max(widths.name, width) }
            else { widths.task = max(widths.task, width) }
        }
        return widths
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Widths) -> CGSize {
        arrange(subviews, natural: cache, width: proposal.width, origin: nil)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Widths) {
        _ = arrange(subviews, natural: cache, width: bounds.width, origin: bounds.origin)
    }

    private func arrange(_ cells: Subviews, natural: Widths, width: CGFloat?, origin: CGPoint?) -> CGSize {
        let available = min(natural.name + natural.task, max(0, (width ?? .infinity) - gap))
        let name = min(natural.name, available - min(natural.task, available * 0.6))
        let left = ProposedViewSize(width: name, height: nil)
        let right = ProposedViewSize(width: available - name, height: nil)
        var y: CGFloat = 0
        for row in 0..<(cells.count / 2) {
            let alias = cells[row * 2], task = cells[row * 2 + 1]
            if row > 0 { y += 8 }
            if let origin {
                alias.place(at: CGPoint(x: origin.x, y: origin.y + y), anchor: .topLeading, proposal: left)
                task.place(at: CGPoint(x: origin.x + name + gap, y: origin.y + y), anchor: .topLeading, proposal: right)
            }
            y += ceil(max(alias.sizeThatFits(left).height, task.sizeThatFits(right).height))
        }
        return CGSize(width: available + gap, height: y)
    }
}

private struct GroupLine: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @Environment(\.detailLayout) private var layout
    let message: GroupMessage
    let room: GroupRoom
    private var profile: GroupProfile { room.profile }
    let parent: GroupMessage?
    let documents: MessageDocuments
    let quoteBlocked: Bool
    let quote: () -> Void
    let jump: (UUID) -> Void
    let plan: GroupPlan?
    let starting: Bool
    let start: (GroupPlan) -> Void
    @ViewState private var hovering = false
    @ViewState private var details = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private enum Action { case quote, copy, receipts }
    @FocusState private var focused: Action?
    private var showTools: Bool { hovering || voiceOver || focused != nil }
    private var isMine: Bool { !message.isAnswer }

    var body: some View {
        if let departure = message.departure {
            Text(verbatim: lang.text("%@ (archived) left the group", departure.alias))
                .font(.callout).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        } else {
            conversation
        }
    }

    private var conversation: some View {
        VStack(alignment: isMine ? .trailing : .leading, spacing: 4) {
            if let agent = message.author?.agent ?? message.host?.agent { response(agent) }
            else { question }
            if details && !message.receipts.isEmpty { receipts }
            if canStop && (details || parent?.proposal != nil) { stopButton }
        }
        .frame(maxWidth: .infinity, alignment: isMine ? .trailing : .leading)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu { actions }
    }

    private func response(_ agent: Agent) -> some View {
        let tint = MessageBubbleTint(color: store.profileColor(for: agent))
        let name = message.author?.alias ?? lang.text("Group host")
        let motif = message.author.map(room.motif(for:)) ?? profile.hostMotif ?? 0
        return HStack(alignment: .top, spacing: 9) {
            PlayerFace(motif, size: 36).help(agent.name)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(verbatim: name).font(.system(size: 13)).lineLimit(1)
                        .accessibilityLabel(Text(verbatim: name + " · " + agent.name))
                    AgentIcon(agent: agent, size: .inline)
                        .opacity(0.62)
                    tools
                }
                if let proposal = message.proposal {
                    VStack(alignment: .leading, spacing: 12) {
                        if message.host != nil && !message.text.isEmpty {
                            answerText
                        }
                        AssignmentRows {
                            ForEach(proposal.parts, id: \.memberID) { part in
                                Text(verbatim: "@" + part.alias).lineSpacing(3)
                                    .fixedSize(horizontal: false, vertical: true)
                                Text(verbatim: proposal.taskText(part, in: lang)).lineSpacing(3)
                                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                            }
                        }
                        if let plan {
                            Button(lang.text(proposal.startsTogether ? "Start in parallel" : "Start work")) { start(plan) }
                                .font(.system(size: 13))
                                .buttonStyle(InlineActionStyle(appearance: .primary, inset: 14, minimumHeight: 30))
                                .disabled(starting || !plan.canStart(in: store.groups, store: store))
                        }
                    }.chatBubble(fill: tint)
                } else {
                    answerText.chatBubble(fill: tint)
                }
            }
        }
    }

    private var answerText: some View {
        MessageBody(text: message.text, terms: [], documents: documents,
                    typography: layout.readerTypography, assistantSession: message.author?.sessionID,
                    canPreviewHTML: false)
            .bubbleContent()
    }

    private var time: some View {
        Text(message.date, format: .dateTime.hour().minute().locale(lang.locale))
            .font(.system(size: 11)).foregroundStyle(.secondary)
            .help(lang.timestamp(message.date))
    }

    private var question: some View {
        HStack(alignment: .top, spacing: 4) {
            tools.padding(.top, 6)
            VStack(alignment: .leading, spacing: 6) {
                // An approved plan references its proposal but is not a quote.
                if let parent, parent.proposal == nil || message.isNote ||
                    message.receipts.contains(where: { $0.context.contains(parent.id) }) {
                    Button { jump(parent.id) } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrowshape.turn.up.left")
                            Text(verbatim: parent.preview).lineLimit(1)
                        }.font(.callout).foregroundStyle(.secondary)
                    }.buttonStyle(.plain)
                }
                if message.isNote {
                    Label(lang.text("Local note"), systemImage: "note.text")
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
                Text(verbatim: message.text).font(layout.readerTypography.body)
                    .lineSpacing(3).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            .chatBubble(fill: message.isNote ? nil : MessageBubbleTint(color: store.combinedActivityColor))
        }
        .frame(maxWidth: 780, alignment: .trailing)
    }

    private func recipient(_ receipt: GroupReceipt) -> String {
        message.addressedHost == nil ? receipt.alias : lang.text("Group host")
    }

    // Keep the feedback attached to the post in its own conversation.
    // A busy member is not a failure of the other members' replies.
    private var deliveryControl: some View {
        let pending = message.receipts.contains { $0.phase.inProgress }
        let replied = message.receipts.contains { $0.phase == .replied && $0.quiet != true }
        let warning = message.receipts.contains {
            guard !$0.phase.inProgress, $0.phase != .replied else { return false }
            if message.addressedHost != nil && ($0.phase == .skipped || $0.phase == .ended) { return false }
            if $0.phase == .busy && message.isGroupCheckIn { return !pending && !replied }
            return true
        }
        // Reuse the timestamp for delivery details. Queued, sending and
        // completed posts keep exactly the same width and show no spinner.
        let visible = warning || details || showTools
        return Button { details.toggle() } label: {
            HStack(spacing: 4) {
                if warning {
                    Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
                }
                time
            }
        }
        .buttonStyle(actionStyle)
        .accessibilityLabel(lang.timestamp(message.date) + " · " + lang.text("Delivery details"))
        .accessibilityValue(message.receipts.map { recipient($0) + " " + lang.text($0.title) }.joined(separator: ", "))
        .help(lang.text("Delivery details"))
        .focused($focused, equals: .receipts)
        .opacity(visible ? 1 : 0)
        .allowsHitTesting(visible)
    }

    private var canStop: Bool {
        store.groups.activePlans[room.id]?.contains(message.id) == true && !store.groups.stopping.contains(message.id)
            && message.receipts.contains { $0.phase == .queued || (message.addressedHost != nil && $0.phase == .sending) }
    }

    private var stopButton: some View {
        let shared = store.groups.sharesHostReply(message.id)
        let label = message.addressedHost == nil ? "Stop next steps" : (shared ? "Stop combined reply" : "Stop")
        return Button(lang.text(label)) {
            guard store.groups.activePlans[room.id]?.contains(message.id) == true,
                  shared == store.groups.sharesHostReply(message.id) else { return }
            store.groups.stopAfterCurrent(room.id, plan: message.id)
        }
    }

    private var receipts: some View {
        VStack(alignment: .trailing, spacing: 4) {
            ForEach(message.receipts) { receipt in
                HStack {
                    Text(verbatim: recipient(receipt) + " · " + lang.text(receipt.title))
                    if !receipt.context.isEmpty { Text(lang.text("%@ included", String(receipt.context.count))) }
                    if message.addressedHost == nil, let member = profile.member(receipt.memberID),
                       let actual = store.groups.session(member, store: store) {
                        Button { store.openInLibrary(actual.id, rememberRoute: true) } label: {
                            Image(systemName: "arrow.up.right")
                        }.buttonStyle(.plain).accessibilityLabel(lang.text("Open original session"))
                    }
                }
            }
        }
        .font(.system(size: 11.5)).foregroundStyle(.secondary)
        .padding(.trailing, 8)
    }

    private var actionStyle: InlineActionStyle {
        InlineActionStyle(inset: 4, minimumHeight: 24, minimumWidth: 24)
    }

    // Keep the controls mounted for keyboard navigation and reserve their
    // space so revealing them never changes the message width.
    private var tools: some View {
        HStack(spacing: 0) {
            if isMine && !message.receipts.isEmpty {
                deliveryControl
            } else {
                time.padding(.horizontal, 4).opacity(showTools ? 1 : 0)
            }
            HStack(spacing: 0) {
                Button(action: requestQuote) { Image(systemName: "arrowshape.turn.up.left") }
                    .buttonStyle(actionStyle).focused($focused, equals: .quote)
                    .disabled(quoteBlocked)
                    .help(lang.text("Quote")).accessibilityLabel(lang.text("Quote"))
                Button(action: copy) { Image(systemName: "doc.on.doc") }
                    .buttonStyle(actionStyle).focused($focused, equals: .copy)
                    .help(lang.text("Copy")).accessibilityLabel(lang.text("Copy"))
            }
            .opacity(showTools ? 1 : 0)
            .allowsHitTesting(showTools)
        }
        .font(.system(size: 12, weight: .medium))
        .fixedSize()
        .animation(reduceMotion ? nil : AppMotion.hover, value: showTools)
    }

    private var current: GroupMessage? {
        store.currentGroupMessage(message.id, at: GroupDraftKey(group: room.id, topic: message.topic))
    }

    private func requestQuote() {
        guard !quoteBlocked, current != nil else { return }
        quote()
    }

    private func copy() {
        guard let current else { return }
        store.copy(current.visibleText, feedback: "Copied")
    }

    @ViewBuilder private var actions: some View {
        Button(lang.text("Quote"), action: requestQuote).disabled(quoteBlocked)
        Button(lang.text("Copy"), action: copy)
    }
}
