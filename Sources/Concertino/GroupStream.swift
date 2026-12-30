import ConcertinoCore
import SwiftUI

struct GroupStream: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    let room: GroupRoom
    let topic: UUID?
    @Binding var jump: UUID?
    @Binding var quote: UUID?
    @Binding var mention: UUID?
    @ViewState private var documents = MessageDocuments()
    @ViewState private var limit = 100
    @ViewState private var atEnd = true
    @ViewState private var bottomHeight: CGFloat?
    @ViewState private var unread = false
    @ViewState private var highlight: UUID?
    @ViewState private var writing: GroupMessage?
    @ViewState private var starting = false
    @ViewState private var plan: GroupPlan?

    private struct PlanKey: Equatable {
        let proposal: UUID
        let revision: Int
        let library: Int
        let language: AppLanguage
    }

    private var timeline: [GroupMessage] {
        room.timeline(topic: topic)
    }

    var body: some View {
        let messages = timeline
        let proposed = room.latestProposal(in: topic)
        let key = proposed.map {
            PlanKey(proposal: $0.id, revision: room.workRevision, library: store.libraryRevision, language: lang)
        }
        if messages.isEmpty {
            rest.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        if messages.count > limit {
                            Button(lang.text("Show earlier messages")) {
                                let first = messages[messages.count - limit].id
                                bottomHeight = nil
                                limit += 120
                                Task { @MainActor in
                                    await Task.yield()
                                    proxy.scrollTo(first, anchor: .top)
                                }
                            }.buttonStyle(InlineActionStyle(inset: 8))
                        }
                        ForEach(messages.suffix(limit)) { message in
                            GroupLine(message: message, room: room,
                                      parent: message.replyTo.flatMap(room.message), documents: documents,
                                      quote: { quote = message.id }, forward: { quote = message.id; mention = $0 },
                                      jump: { jump = $0 }, edit: { writing = message },
                                      plan: plan?.message.replyTo == message.id ? plan : nil,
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
                    if atEnd || (messages.last?.author == nil && messages.last?.departure == nil) {
                        proxy.scrollTo("group-end", anchor: .bottom)
                    } else { unread = true }
                }
                .sheet(item: $writing) { entry in
                    WritingDraft(text: entry.text) { text in
                        let key = GroupDraftKey(group: room.id, topic: entry.topic)
                        guard store.route == .groups(room.id), store.trail.isEmpty,
                              store.groups.room(room.id)?.message(entry.id) == entry else { return false }
                        return store.groups.insert(text, into: key, onlyIfEmpty: false)
                    }
                }
                .task(id: jump) {
                    guard let target = jump, let index = messages.firstIndex(where: { $0.id == target }) else { return }
                    if index < messages.count - limit { limit = messages.count - index }
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    if target == messages.last?.id, messages.last?.author == nil {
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
        guard plan.sequence != nil, plan.groupID == room.id, plan.message.topic == topic,
              store.route == .groups(room.id), store.trail.isEmpty,
              shelf.lastTopic[room.id] == topic, let parent = plan.message.replyTo,
              shelf.room(room.id)?.latestProposal(in: topic)?.id == parent else {
            store.alert = GroupIssue.stale.rawValue
            return
        }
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
        return ViewThatFits(in: .vertical) {
            VStack(spacing: 16) {
                if hasRoster {
                    GroupOverture(icons: room.profile.members.prefix(3).map(\.motif), role: .member)
                } else {
                    GroupOverture(icons: [room.profile.motif])
                }
                Text(lang.text(hasRoster ? "What shall we work on?" : "Who’s joining you?"))
                    .font(.system(size: 21))
                if !hasRoster { addMember }
            }.padding(.vertical, 18)
            if !hasRoster { addMember }
            Color.clear.frame(height: 1)
        }
    }

    private var addMember: some View {
        HeaderAddButton(title: lang.text("Add member")) { store.groupEditor = .join(room.id, nil) }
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
    let quote: () -> Void
    let forward: (UUID) -> Void
    let jump: (UUID) -> Void
    let edit: () -> Void
    let plan: GroupPlan?
    let starting: Bool
    let start: (GroupPlan) -> Void
    @ViewState private var hovering = false
    @ViewState private var details = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private enum Action { case quote, edit, more, receipts }
    @FocusState private var focused: Action?
    private var showTools: Bool { hovering || voiceOver || focused != nil }
    private var isMine: Bool { message.author == nil }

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
            if let author = message.author { response(author) }
            else { question }
            if details && !message.receipts.isEmpty { receipts }
            if canStop && (details || parent?.proposal != nil) { stopButton }
        }
        .frame(maxWidth: .infinity, alignment: isMine ? .trailing : .leading)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu { actions }
    }

    private func response(_ member: GroupMember) -> some View {
        let tint = MessageBubbleTint(color: store.profileColor(for: member.agent))
        return HStack(alignment: .top, spacing: 9) {
            PlayerFace(room.motif(for: member), size: 36).help(member.agent.name)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(verbatim: member.alias).font(.system(size: 13)).lineLimit(1)
                        .accessibilityLabel(Text(verbatim: member.alias + " · " + member.agent.name))
                    AgentIcon(agent: member.agent, size: .inline)
                        .opacity(0.62)
                    tools
                }
                if let proposal = message.proposal {
                    VStack(alignment: .leading, spacing: 12) {
                        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                            ForEach(proposal.parts, id: \.memberID) { part in
                                GridRow(alignment: .firstTextBaseline) {
                                    Text(verbatim: "@" + part.alias).lineLimit(1).truncationMode(.middle)
                                    Text(verbatim: part.task).lineSpacing(3)
                                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                                }
                            }
                        }
                        if let plan {
                            Button(lang.text("Start work")) { start(plan) }
                                .font(.system(size: 13))
                                .buttonStyle(InlineActionStyle(appearance: .primary, inset: 14, minimumHeight: 30))
                                .disabled(starting || store.groups.running.contains(plan.groupID))
                        }
                    }.chatBubble(fill: tint)
                } else {
                    MessageBody(text: message.text, terms: [], documents: documents,
                                typography: layout.readerTypography, assistantSession: member.sessionID,
                                canPreviewHTML: false)
                        .bubbleContent()
                        .chatBubble(fill: tint)
                }
            }
        }
    }

    private var time: some View {
        Text(message.date, format: .dateTime.hour().minute().locale(lang.locale))
            .font(.system(size: 11)).foregroundStyle(.secondary)
            .help(lang.timestamp(message.date))
    }

    private var question: some View {
        HStack(alignment: .top, spacing: 4) {
            tools.padding(.top, 6)
            if !message.receipts.isEmpty { deliveryControl.padding(.top, 6) }
            VStack(alignment: .leading, spacing: 6) {
                if let parent, parent.proposal == nil {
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

    // Keep the feedback attached to the post in its own conversation.
    // A busy member is not a failure of the other members' replies.
    private var deliveryControl: some View {
        let pending = message.receipts.contains { $0.phase.inProgress }
        let replied = message.receipts.contains { $0.phase == .replied && $0.quiet != true }
        let warning = message.receipts.contains {
            guard !$0.phase.inProgress, $0.phase != .replied else { return false }
            if $0.phase == .busy && message.isGroupCheckIn { return !pending && !replied }
            return true
        }
        let visible = pending || warning || details || showTools
        return Button { details.toggle() } label: {
            if details {
                Image(systemName: "chevron.up")
            } else if warning {
                Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
            } else if pending {
                ProgressView().controlSize(.mini).allowsHitTesting(false)
            } else {
                Image(systemName: "chevron.down")
            }
        }
        .buttonStyle(actionStyle).font(.system(size: 11)).foregroundStyle(.secondary)
        .accessibilityLabel(lang.text("Delivery details"))
        .accessibilityValue(message.receipts.map { $0.alias + " " + lang.text($0.title) }.joined(separator: ", "))
        .help(lang.text("Delivery details"))
        .focused($focused, equals: .receipts)
        .opacity(visible ? 1 : 0)
        .allowsHitTesting(visible)
    }

    private var canStop: Bool {
        store.groups.activePlans[room.id] == message.id && !store.groups.stopping.contains(room.id)
            && message.receipts.contains { $0.phase == .queued }
    }

    private var stopButton: some View {
        Button(lang.text("Stop next steps")) {
            guard store.groups.activePlans[room.id] == message.id else { return }
            store.groups.stopAfterCurrent(room.id)
        }
    }

    private var receipts: some View {
        VStack(alignment: .trailing, spacing: 4) {
            ForEach(message.receipts) { receipt in
                HStack {
                    Text(verbatim: receipt.alias + " · " + lang.text(receipt.title))
                    if !receipt.context.isEmpty { Text(lang.text("%@ included", String(receipt.context.count))) }
                    if let member = profile.member(receipt.memberID), let actual = store.groups.session(member, store: store) {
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
            time.padding(.horizontal, 4)
            if !isMine && message.proposal == nil {
                Button(action: edit) { Image(systemName: WorkspaceSymbol.compose) }
                    .buttonStyle(actionStyle).focused($focused, equals: .edit)
                    .help(lang.text("Open in editor…")).accessibilityLabel(lang.text("Open in editor…"))
            }
            Button(action: quote) { Image(systemName: "arrowshape.turn.up.left") }
                .buttonStyle(actionStyle)
                .focused($focused, equals: .quote)
                .help(lang.text("Quote")).accessibilityLabel(lang.text("Quote"))
            Menu { actions } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.button).menuIndicator(.hidden).buttonStyle(actionStyle)
            .focused($focused, equals: .more)
            .help(lang.text("More options")).accessibilityLabel(lang.text("More options"))
        }
        .font(.system(size: 12, weight: .medium))
        .fixedSize()
        .opacity(showTools ? 1 : 0)
        .allowsHitTesting(showTools)
        .animation(reduceMotion ? nil : AppMotion.hover, value: showTools)
    }

    @ViewBuilder private var actions: some View {
        if canStop { stopButton }
        Button(lang.text("Quote"), action: quote)
        Button(lang.text("Open in editor…"), action: edit)
        if !profile.members.isEmpty {
            Menu(lang.text("Quote for…")) {
                ForEach(profile.members) { member in
                    Button { forward(member.id) } label: {
                        Text(verbatim: member.alias + " · " + member.agent.name)
                    }.disabled(member.participation == .paused || store.groups.session(member, store: store) == nil)
                }
            }
        }
        Button(lang.text("Copy")) { store.copy(message.text, feedback: "Copied") }
    }
}
