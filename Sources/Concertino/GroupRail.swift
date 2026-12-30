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
        if GroupTurnDriver.canSend(session), store.layout(hasServers: false).shows(.groups, on: .sidebar) {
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
                if targeted {
                    RoundedRectangle(cornerRadius: 10).fill(Color.accentColor.opacity(0.09))
                        .strokeBorder(Color.accentColor.opacity(0.54), lineWidth: 1.5).allowsHitTesting(false)
                }
            }
            .dropDestination(for: GroupInvite.self) { values, _ in
                guard values.count == 1, let id = values.first?.sessionID,
                      let session = store.sessionsByID[id], GroupTurnDriver.canSend(session),
                      store.groups.ready, store.groupEditor == nil else { return false }
                close()
                if let owner = store.groups.owner(of: id) {
                    store.select(.groups(owner.id))
                    if group != owner.id { store.alert = GroupIssue.occupied.rawValue }
                } else if let group {
                    guard store.groups.room(group) != nil else { return false }
                    store.groupEditor = .join(group, id)
                } else { store.groupEditor = .create(id) }
                return true
            } isTargeted: { targeted = $0 }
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
                close()
                store.select(.groups(owner.id))
            }
        } else {
            Menu(lang.text("Add to group")) {
                Button(lang.text("New group…")) {
                    close()
                    store.groupEditor = .create(session.id)
                }
                if !shelf.rooms.isEmpty { Divider() }
                ForEach(shelf.rooms) { room in
                    Button(room.profile.title) {
                        close()
                        store.groupEditor = .join(room.id, session.id)
                    }.disabled(shelf.running.contains(room.id))
                }
            }.disabled(!shelf.ready)
        }
    }
}

struct GroupRail: View {
    @ObservedObject var shelf: GroupShelf
    var compact = false
    var close: () -> Void = {}
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @ViewState private var folded = false
    @ViewState private var hoveringHeader = false
    private enum HeaderAction { case groups, disclosure, create }
    @FocusState private var focusedHeader: HeaderAction?

    private var header: some View {
        let title = lang.text("Groups")
        let showActions = hoveringHeader || focusedHeader != nil || voiceOver
        return HStack(spacing: 5) {
            Button {
                if compact { close() }
                store.select(.groups(nil))
            } label: {
                Text(verbatim: title).font(.system(size: compact ? 13 : 11, weight: .regular)).lineLimit(1)
                    .foregroundStyle(compact ? .primary : .secondary)
            }
            .buttonStyle(.plain)
            .focused($focusedHeader, equals: .groups)
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                if !compact && !shelf.rooms.isEmpty {
                    let label = lang.text(folded ? "Expand %@" : "Collapse %@", title)
                    Button { folded.toggle() } label: {
                        Image(systemName: folded ? "chevron.right" : "chevron.down")
                            .font(.system(size: RailActionStyle.chevronSize, weight: .medium))
                    }
                    .buttonStyle(RailActionStyle(hitHeight: 23))
                    .focused($focusedHeader, equals: .disclosure)
                    .accessibilityLabel(label).help(label)
                    .accessibilityValue(lang.text(folded ? "Collapsed" : "Expanded"))
                }
                Button {
                    close()
                    folded = false
                    store.groupEditor = .create(nil)
                } label: {
                    Image(systemName: "plus").font(.system(size: RailActionStyle.symbolSize, weight: .medium))
                }
                .buttonStyle(RailActionStyle())
                .focused($focusedHeader, equals: .create)
                .help(lang.text("New group")).accessibilityLabel(lang.text("New group"))
                .disabled(!shelf.ready || shelf.issue != nil)
            }
            .opacity(showActions ? 1 : 0)
            .allowsHitTesting(showActions)
        }
        .padding(.leading, 10).padding(.trailing, 4)
        .contentShape(Rectangle())
        .modifier(GroupDrop(group: nil, close: close))
        .onHover { hoveringHeader = $0 }
    }

    private var entries: some View {
        VStack(alignment: .leading, spacing: 2) {
            if shelf.rooms.isEmpty || shelf.issue != nil {
                Button { close(); store.select(.groups(nil)) } label: {
                    HStack(spacing: 8) {
                        RailGlyph(icon: .symbol("person.2")).frame(width: 18)
                        Text(lang.text(shelf.issue == nil ? "Start a group" : "Open groups"))
                            .font(.system(size: 12.5)).lineLimit(1)
                        Spacer(minLength: 0)
                    }.padding(.horizontal, 10).frame(height: 31).contentShape(Rectangle())
                }
                .buttonStyle(DetailRowStyle()).modifier(GroupDrop(group: nil, close: close))
            }
            ForEach(shelf.rooms) { room in
                GroupRailRow(profile: room.profile, running: shelf.running.contains(room.id), close: close)
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            header.padding(.top, compact ? 0 : 9)
            if compact && shelf.rooms.count > 7 {
                ScrollView { entries }.frame(height: 257)
            } else if !folded || compact { entries }
        }
    }
}

private struct GroupRailRow: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    let profile: GroupProfile
    let running: Bool
    let close: () -> Void
    @ViewState private var hovering = false

    private var selected: Bool { store.route == .groups(profile.id) && store.trail.isEmpty }

    private func openGroup() {
        close()
        store.select(.groups(profile.id))
    }

    var body: some View {
        Button(action: openGroup) {
            HStack(spacing: 8) {
                RailEntryLabel(title: profile.title) {
                    RoomMark(index: profile.motif, size: RailGlyph.side).accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if running {
                    ProgressView().controlSize(.mini).accessibilityHidden(true)
                }
            }
            .padding(.trailing, 10)
            .frame(height: 35)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(profile.title)
        .accessibilityValue(running ? lang.text("Running") : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .background(RoundedRectangle(cornerRadius: 8).fill(Surface.row(selected, hovering, opacity: 0.045)))
        .modifier(GroupDrop(group: profile.id, close: close))
        .onHover { hovering = $0 }
        .contextMenu {
            Button(lang.text("Add member…")) { close(); store.groupEditor = .join(profile.id, nil) }
            Button(lang.text("Edit group…")) {
                openGroup()
                guard selected else { return }
                store.groupEditor = .settings(profile.id)
            }
        }
    }
}
