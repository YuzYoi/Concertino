import ConcertinoCore
import SwiftUI

struct GroupWorkspace: View {
    @ObservedObject var shelf: GroupShelf
    let id: UUID

    var body: some View {
        VStack(spacing: 0) {
            if shelf.issue != nil { GroupLoadIssue(shelf: shelf).padding() }
            if !shelf.ready {
                if shelf.issue == nil { ProgressView().controlSize(.small) }
            } else if let room = shelf.room(id) {
                GroupConversationView(shelf: shelf, room: room)
                    .modifier(GroupDrop(group: room.id))
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct GroupLoadIssue: View {
    @ObservedObject var shelf: GroupShelf
    @Environment(\.appLanguage) private var lang

    var body: some View {
        if let issue = shelf.issue {
            let message = Text(lang.text(issue.rawValue)).fixedSize(horizontal: false, vertical: true)
            let reload = Button(lang.text("Reload")) { Task { await shelf.load(retry: true) } }
                .fixedSize()
                .disabled(!shelf.running.isEmpty || !shelf.locked.isEmpty)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle")
                    message
                    reload
                }.fixedSize()
                VStack(alignment: .leading, spacing: 6) {
                    message.font(.system(size: 12.5))
                    reload
                }
            }
        }
    }
}

/// Five fine curves behind the artwork in an empty conversation.
struct GroupOverture: View {
    var icons: [Int] = []
    var role: GroupIconRole = .room

    var body: some View {
        ZStack {
            Canvas { context, size in
                for line in 0..<5 {
                    let y = size.height / 2 + CGFloat(line - 2) * 6
                    var curve = Path()
                    curve.move(to: CGPoint(x: 0, y: y + 6))
                    curve.addCurve(to: CGPoint(x: size.width, y: y - 8),
                                   control1: CGPoint(x: size.width * 0.32, y: y - 24),
                                   control2: CGPoint(x: size.width * 0.64, y: y + 26))
                    let ink = Color.primary
                    context.stroke(curve, with: .linearGradient(Gradient(colors: [.clear, ink.opacity(0.17),
                                                                                  ink.opacity(0.15), .clear]),
                                                               startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0)),
                                   lineWidth: 0.8)
                }
            }.accessibilityHidden(true)
            HStack(spacing: 12) {
                ForEach(icons.indices, id: \.self) { i in
                    let lead = icons.count == 1 || (icons.count == 3 && i == 1)
                    role.mark(icons[i], size: lead ? 89 : 63)
                        .padding(5).background(Surface.page, in: Circle())
                        .offset(y: lead ? -7 : (i == 0 ? 5 : 13))
                }
            }
        }.frame(maxWidth: 432).frame(height: 124)
            .accessibilityHidden(true)
    }
}

private struct GroupConversationView: View {
    @Environment(\.detailLayout) private var layout
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @ObservedObject var shelf: GroupShelf
    let room: GroupRoom
    @ViewState private var jump: UUID?
    @ViewState private var quote: UUID?
    @ViewState private var quoteBlocked = false

    private var profile: GroupProfile { room.profile }
    private var topic: UUID? { shelf.selectedTopic(in: room) }
    private var running: Bool { shelf.running.contains(room.id) }

    private var conversation: some View {
        GeometryReader { space in
            let width = max(260, min(1060, space.size.width) - 48)
            let inset = max(0, (space.size.width - width) / 2)
            VStack(spacing: 0) {
                header(width: width).frame(width: width)
                GroupStream(room: room, topic: topic, jump: $jump, quote: $quote,
                            quoteBlocked: quoteBlocked, horizontalInset: inset)
                    .id(topic).frame(maxWidth: .infinity, maxHeight: .infinity)
                GroupComposer(shelf: shelf, outbox: store.conversationOutbox,
                              room: room, topic: topic, quoteBlocked: $quoteBlocked, quote: $quote, jump: $jump).id(topic)
                    .frame(width: width).padding(.bottom, 18)
            }
            .frame(maxWidth: .infinity)
        }
    }

    var body: some View {
        let key = GroupDraftKey(group: room.id, topic: topic)
        ConversationColumns(target: room.latestPost(in: topic) == nil ? nil : .group(key)) {
            conversation
        } inspector: {
            GroupInspector(room: room, topic: topic, jump: $jump)
        }
        .onChange(of: topic) { _, _ in quote = nil; quoteBlocked = false; jump = nil }
    }

    private func header(width: CGFloat) -> some View {
        let target = DesignTokens.iconButtonSize
        // Only reserve a slot for a menu when it contains at least two members.
        let slots = max(1, min(6, Int((width - 240) / (target + 4))))
        let count = profile.members.count <= slots ? profile.members.count : slots - 1
        return HStack(spacing: 10) {
            MotifChoice(profile: profile, size: 38)
            Button { store.groupEditor = .settings(room.id) } label: {
                Text(verbatim: profile.title).font(.system(size: 23))
                    .lineLimit(1).truncationMode(.middle).contentShape(Rectangle())
            }.buttonStyle(.plain).help(lang.text("Group settings"))
            Spacer(minLength: 0)
            HStack(spacing: 4) {
                ForEach(profile.members.prefix(count)) { member in
                    let label = lang.text("Edit member") + " · " + member.alias
                    Button { store.groupEditor = .edit(room.id, member.id) } label: {
                        PlayerFace(member.motif, size: 22)
                    }
                    .help([label, member.agent.name, member.role].filter { !$0.isEmpty }.joined(separator: " · "))
                    .accessibilityLabel(label)
                }
                if profile.members.count > count {
                    Menu {
                        ForEach(profile.members.dropFirst(count)) { member in
                            Button(member.alias) { store.groupEditor = .edit(room.id, member.id) }
                        }
                    } label: {
                        Text(verbatim: "+" + String(profile.members.count - count))
                            .font(.system(size: 12)).monospacedDigit()
                            .frame(minWidth: target, minHeight: target)
                    }.menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain)
                        .help(lang.text("Members")).accessibilityLabel(lang.text("Members"))
                }
                if !profile.isFull {
                    HeaderAddButton(title: lang.text("Add member")) {
                        store.groupEditor = .join(room.id, nil)
                    }.disabled(running)
                }
            }.buttonStyle(DetailIconStyle(size: target)).fixedSize()
        }.padding(.top, layout.topInset).padding(.bottom, 12)
    }
}
