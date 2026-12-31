import ConcertinoCore
import SwiftUI
import UniformTypeIdentifiers

/// Never put a conversation path, text or an externally usable link on
/// the system pasteboard when dragging between views in this process.
struct GroupInvite: Codable, Transferable {
    let sessionID: String

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: UTType(exportedAs: "io.github.idealstarry.concertino.group-invite"))
            .visibility(.ownProcess)
    }
}

struct SessionGroupDrag: ViewModifier {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    let session: Session

    @ViewBuilder func body(content: Content) -> some View {
        if store.groupCandidate(session.id) != nil, store.layout(hasServers: false).shows(.groups, on: .sidebar) {
            content.draggable(GroupInvite(sessionID: session.id)) {
                HStack(spacing: 7) {
                    AgentIcon(agent: session.agent)
                    Text(verbatim: session.displayTitle(in: lang)).lineLimit(1).frame(maxWidth: 230)
                }.padding(10).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        } else { content }
    }
}

struct GroupDrop: ViewModifier {
    @EnvironmentObject private var store: AppStore
    let group: UUID?
    var close: () -> Void = {}
    @ViewState private var targeted = false

    func body(content: Content) -> some View {
        content.contentShape(Rectangle())
            .overlay {
                if targeted && acceptsDrop {
                    RoundedRectangle(cornerRadius: 10).fill(Color.accentColor.opacity(0.09))
                        .strokeBorder(Color.accentColor.opacity(0.54), lineWidth: 1.5).allowsHitTesting(false)
                }
            }
            .dropDestination(for: GroupInvite.self) { values, _ in
                guard values.count == 1, let id = values.first?.sessionID,
                      store.groupCandidate(id) != nil,
                      store.groups.ready, store.groupEditor == nil, acceptsDrop else { return false }
                close()
                if let owner = store.groups.owner(of: id) {
                    store.select(.groups(owner.id))
                    if group != owner.id { store.alert = GroupIssue.occupied.rawValue }
                } else if let group {
                    store.groupEditor = .join(group, id)
                } else { store.groupEditor = .create(id) }
                return true
            } isTargeted: { targeted = $0 }
    }

    private var acceptsDrop: Bool {
        guard let group else { return true }
        return store.groups.room(group)?.profile.isFull == false
    }
}

struct GroupJoinMenu: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @ObservedObject var shelf: GroupShelf
    let session: Session
    let close: () -> Void

    var body: some View {
        if let owner = shelf.owner(of: session.id) {
            Button(lang.text("Open group · %@", owner.profile.title)) {
                guard shelf.owner(of: session.id)?.id == owner.id else { return }
                close()
                store.select(.groups(owner.id))
            }
        } else {
            Menu(lang.text("Add to group")) {
                Button(lang.text("New group…")) {
                    guard store.groupCandidate(session.id) != nil, shelf.owner(of: session.id) == nil else { return }
                    close()
                    store.groupEditor = .create(session.id)
                }
                if !shelf.rooms.isEmpty { Divider() }
                ForEach(shelf.rooms) { room in
                    Button(room.profile.title) {
                        guard store.groupCandidate(session.id) != nil, shelf.owner(of: session.id) == nil,
                              shelf.room(room.id)?.profile.isFull == false, !shelf.running.contains(room.id) else { return }
                        close()
                        store.groupEditor = .join(room.id, session.id)
                    }.disabled(room.profile.isFull || shelf.running.contains(room.id))
                }
            }.disabled(!shelf.ready)
        }
    }
}

struct GroupRail: View {
    @ObservedObject var shelf: GroupShelf
    var scroll: ScrollViewProxy? = nil
    var compact = false
    var close: () -> Void = {}
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @ViewState private var folded = false
    @ViewState private var expanded = Set<UUID>()
    @ViewState private var reveal: GroupDraftKey?
    @ViewState private var removal: Removal?

    private struct Removal {
        let key: GroupDraftKey
        let title: String
        let revision: Int
        let clearing: Bool
    }

    private var selection: GroupDraftKey? {
        guard store.trail.isEmpty, case .groups(let id) = store.route, let room = shelf.room(id) else { return nil }
        return GroupDraftKey(group: id, topic: shelf.selectedTopic(in: room))
    }

    @ViewState private var hoveringHeader = false
    private enum HeaderAction { case disclosure, create }
    @FocusState private var focusedHeader: HeaderAction?

    private var canCreate: Bool { shelf.ready && shelf.issue == nil && store.groupEditor == nil }

    private func createGroup() {
        guard canCreate else { return }
        close()
        folded = false
        store.groupEditor = .create(nil)
    }

    private var header: some View {
        let title = lang.text("Groups")
        let showActions = hoveringHeader || focusedHeader != nil || voiceOver
        return HStack(spacing: 0) {
            if compact {
                Text(verbatim: title).font(.system(size: 13)).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                let label = lang.text(folded ? "Expand %@" : "Collapse %@", title)
                Button { folded.toggle() } label: {
                    HStack(spacing: 0) {
                        Text(verbatim: title).font(.system(size: 11)).lineLimit(1)
                        RailSectionChevron(folded: folded, reveal: showActions)
                    }
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focused($focusedHeader, equals: .disclosure)
                .accessibilityLabel(label).help(label)
                .accessibilityValue(lang.text(folded ? "Collapsed" : "Expanded"))
            }
            Button(action: createGroup) {
                Image(systemName: "plus").font(.system(size: RailActionStyle.symbolSize, weight: .medium))
            }
            .buttonStyle(RailActionStyle())
            .focused($focusedHeader, equals: .create)
            .help(lang.text("New group")).accessibilityLabel(lang.text("New group"))
            .disabled(!canCreate)
            .opacity(showActions ? 1 : 0)
            .allowsHitTesting(showActions)
        }
        .padding(.leading, 10).padding(.trailing, 4)
        .contentShape(Rectangle())
        .modifier(GroupDrop(group: nil, close: close))
        .onHover { hoveringHeader = $0 }
    }

    private func entries(selected: GroupDraftKey?) -> some View {
        LazyVStack(alignment: .leading, spacing: ProjectTreeLayout.gap) {
            if shelf.rooms.isEmpty && shelf.issue == nil {
                Button(action: createGroup) {
                    HStack(spacing: 8) {
                        RailGlyph(icon: .groups).frame(width: 18)
                        Text(lang.text("Start a group"))
                            .font(.system(size: 12.5)).lineLimit(1)
                        Spacer(minLength: 0)
                    }.padding(.horizontal, 10).frame(height: 31).contentShape(Rectangle())
                }
                .buttonStyle(DetailRowStyle()).disabled(!canCreate)
                .modifier(GroupDrop(group: nil, close: close))
            }
            ForEach(shelf.rooms) { room in
                let profile = room.profile
                let open = expanded.contains(room.id)
                let running = shelf.running.contains(room.id)
                let editable = shelf.ready && shelf.issue == nil && !running && !shelf.locked.contains(room.id)
                GroupRailRow(selected: !open && selected?.group == room.id,
                             title: profile.title, expanded: open, running: running) {
                    expanded.formSymmetricDifference([room.id])
                } label: {
                    RailEntryLabel(title: profile.title) {
                        RoomMark(index: profile.motif, size: RailGlyph.side).accessibilityHidden(true)
                    }
                } options: {
                    Button(lang.text("New conversation")) {
                        guard shelf.room(room.id) != nil else { return }
                        close()
                        store.groupEditor = .topic(room.id)
                    }.disabled(!editable)
                    if !profile.isFull {
                        Button(lang.text("Add member…")) {
                            guard shelf.room(room.id)?.profile.isFull == false else { return }
                            close()
                            store.groupEditor = .join(room.id, nil)
                        }.disabled(!editable)
                    }
                    Button(lang.text("Edit group…")) {
                        guard shelf.room(room.id) != nil else { return }
                        close()
                        store.select(.groups(room.id))
                        if store.route == .groups(room.id) { store.groupEditor = .settings(room.id) }
                    }
                }
                .modifier(GroupDrop(group: room.id, close: close))
                if open {
                    if profile.hasMainConversation {
                        conversation(room, topic: nil, selected: selected, editable: editable)
                    }
                    ForEach(profile.topics) { topic in
                        conversation(room, topic: topic, selected: selected, editable: editable)
                    }
                }
            }
        }
    }

    @ViewBuilder private func conversation(_ room: GroupRoom, topic: GroupTopic?, selected: GroupDraftKey?, editable: Bool) -> some View {
        let key = GroupDraftKey(group: room.id, topic: topic?.id)
        let title = topic?.title ?? room.profile.mainConversationTitle(in: lang)
        GroupRailRow(selected: selected == key, title: title) {
            guard shelf.room(key.group)?.profile.contains(topic: key.topic) == true else { return }
            shelf.lastTopic[key.group] = key.topic
            store.select(.groups(key.group))
            close()
        } label: {
            // Match RailEntryLabel's inset, artwork width and gap.
            Text(verbatim: title).font(.system(size: 12.5)).lineLimit(1)
                .padding(.leading, 10 + RailGlyph.side + 10)
        } options: {
            let clearing = topic == nil && room.profile.topics.isEmpty
            let empty = clearing && shelf.draft(key).isVacant && !room.messages.contains { $0.departure == nil }
            Button(lang.text(clearing ? "Clear conversation…" : "Delete conversation…"), role: .destructive) {
                removal = Removal(key: key, title: title, revision: room.revision, clearing: clearing)
            }.disabled(!editable || empty)
        }
        .id(key)
    }

    private func list(scroll: ScrollViewProxy?) -> some View {
        let selected = selection
        return VStack(alignment: .leading, spacing: ProjectTreeLayout.gap) {
            header.padding(.top, compact ? 0 : 9)
            if shelf.issue != nil && selected == nil && (compact || !folded) {
                GroupLoadIssue(shelf: shelf).padding(.horizontal, 10)
            }
            if compact {
                DetailScrollView { entries(selected: selected) }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(height: compactHeight)
            } else if !folded {
                entries(selected: selected)
            }
        }
        .onChange(of: selected, initial: true) { previous, current in
            guard let current else { return }
            folded = false
            expanded.insert(current.group)
            if compact || current != previous { reveal = current }
        }
        // The destination row must exist before a newly opened group can scroll to it.
        .onChange(of: reveal) { _, target in
            guard let target else { return }
            if selected == target { scroll?.scrollTo(target) }
            reveal = nil
        }
        .alert(Text(verbatim: lang.text(removal?.clearing == true ? "Clear “%@”?" : "Delete “%@”?", removal?.title ?? "")), isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }
        ), presenting: removal) { target in
            Button(lang.text(target.clearing ? "Clear" : "Delete"), role: .destructive) {
                Task {
                    do {
                        try await shelf.deleteConversation(in: target.key.group, topic: target.key.topic,
                                                           revision: target.revision)
                    } catch { store.alert = error.localizedDescription }
                }
            }
            Button(lang.text("Cancel"), role: .cancel) {}
        }
    }

    private var compactHeight: CGFloat {
        let gap = ProjectTreeLayout.gap
        var height: CGFloat = shelf.rooms.isEmpty && shelf.issue == nil ? 31 + gap : 0
        for room in shelf.rooms {
            height += ProjectTreeLayout.folder + gap
            if expanded.contains(room.id) {
                let count = room.profile.topics.count + (room.profile.hasMainConversation ? 1 : 0)
                height += CGFloat(count) * (ProjectTreeLayout.session + gap)
            }
        }
        return min(ProjectTreeLayout.popoverLimit, max(0, height - gap))
    }

    var body: some View {
        if compact { ScrollViewReader { list(scroll: $0) } }
        else { list(scroll: scroll) }
    }
}

private struct GroupRailRow<Label: View, Options: View>: View {
    @Environment(\.appLanguage) private var lang
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    let selected: Bool
    let title: String
    var expanded: Bool? = nil
    var running = false
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    @ViewBuilder let options: () -> Options
    @ViewState private var hovering = false
    private enum Action { case row, more }
    @FocusState private var focus: Action?

    var body: some View {
        let reveal = hovering || focus != nil || voiceOver
        let state = expanded.map { lang.text($0 ? "Expanded" : "Collapsed") } ?? ""
        HStack(spacing: 0) {
            Button(action: action) {
                label().frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: expanded == nil ? ProjectTreeLayout.session : ProjectTreeLayout.folder)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focused($focus, equals: .row)
            .accessibilityLabel(title)
            .accessibilityValue(running ? state + " · " + lang.text("Running") : state)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .help(expanded.map { lang.text($0 ? "Collapse %@" : "Expand %@", title) } ?? title)
            if reveal {
                HeaderIconMenu(style: RailActionStyle(hitHeight: expanded == nil ? 24 : 26), content: options) {
                    Image(systemName: "ellipsis").font(.system(size: RailActionStyle.symbolSize, weight: .medium))
                }
                .focused($focus, equals: .more)
                .accessibilityLabel(lang.text("More options"))
                .help(lang.text("More options"))
                .padding(.trailing, 4)
            } else {
                Color.clear.frame(width: RailActionStyle.slotWidth + 4, height: 1)
            }
        }
        .contentShape(Rectangle())
        .background(RoundedRectangle(cornerRadius: 8).fill(Surface.row(selected, hovering, opacity: 0.045)))
        .onHover { hovering = $0 }
        .contextMenu(menuItems: options)
    }
}
