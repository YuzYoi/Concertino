import ConcertinoCore
import SwiftUI

struct GroupWorkspace: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @ObservedObject var shelf: GroupShelf
    let id: UUID?

    var body: some View {
        VStack(spacing: 0) {
            if let issue = shelf.issue {
                HStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle")
                    Text(lang.text(issue.rawValue)).fixedSize(horizontal: false, vertical: true)
                    Button(lang.text("Reload")) { Task { await shelf.load(retry: true) } }
                        .disabled(!shelf.running.isEmpty)
                }.padding()
            }
            if !shelf.ready {
                if shelf.issue == nil { ProgressView().controlSize(.small) }
            } else if let id, let room = shelf.room(id) {
                GroupConversation(shelf: shelf, room: room)
                    .modifier(GroupDrop(group: room.id))
            } else {
                GroupLanding(shelf: shelf).modifier(GroupDrop(group: nil))
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Five fine curves tie the identities together only on the cover.
struct GroupOverture: View {
    var icons: [Int] = []
    var role: GroupIconRole = .room
    var compact = false

    var body: some View {
        ZStack {
            Canvas { context, size in
                for line in 0..<5 {
                    let y = size.height / 2 + CGFloat(line - 2) * (compact ? 4.5 : 6)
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
            HStack(spacing: compact ? 5 : 12) {
                ForEach(icons.indices, id: \.self) { i in
                    let lead = icons.count == 1 || (icons.count == 3 && i == 1)
                    role.mark(icons[i], size: lead ? (compact ? 66 : 89) : (compact ? 45 : 63))
                        .padding(5).background(Surface.page, in: Circle())
                        .offset(y: lead ? -7 : (i == 0 ? 5 : 13))
                }
            }
        }.frame(maxWidth: compact ? 278 : 432).frame(height: compact ? 96 : 124)
            .accessibilityHidden(true)
    }
}

private struct GroupLanding: View {
    @ObservedObject var shelf: GroupShelf
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang

    private var recent: [GroupRoom] {
        shelf.rooms.sorted { ($0.messages.last?.date ?? .distantPast) > ($1.messages.last?.date ?? .distantPast) }
    }

    var body: some View {
        GeometryReader { space in
            let rooms = recent
            ScrollView {
                if let latest = rooms.first {
                    VStack(alignment: .leading, spacing: 0) {
                        create.frame(maxWidth: .infinity, alignment: .trailing)
                            .padding(.horizontal, 10)
                        cover(latest, featured: true, wide: space.size.width >= 700).id(latest.id)
                        if rooms.count > 1 {
                            let columns = space.size.width >= 684 && rooms.count >= 3 ? 2 : 1
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 26), count: columns),
                                      alignment: .leading, spacing: 22) {
                                ForEach(rooms.dropFirst()) { room in
                                    cover(room, featured: false, wide: columns == 1)
                                }
                            }.padding(.top, 32)
                        }
                        if rooms.count < 4 { recentTopics(rooms) }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 22).frame(maxWidth: 970)
                    .frame(maxWidth: .infinity)
                } else {
                    VStack(spacing: 17) {
                        GroupOverture(icons: [2, 8, 4])
                        create
                    }
                    .padding(26).frame(maxWidth: .infinity, minHeight: space.size.height)
                }
            }
        }
    }

    private var create: some View {
        Button { store.groupEditor = .create(nil) } label: {
            Label(lang.text("New group"), systemImage: "plus").padding(.horizontal, 3)
        }.buttonStyle(InlineActionStyle(appearance: shelf.rooms.isEmpty ? .primary : .tinted, inset: 12, minimumHeight: 31))
    }

    private func open(_ room: GroupRoom, topic: UUID?) {
        shelf.lastTopic[room.id] = topic
        store.select(.groups(room.id))
    }

    private func cover(_ room: GroupRoom, featured: Bool, wide: Bool) -> some View {
        let latest = room.messages.last { !$0.isNote }
        let members = room.profile.members
        let selected = latest?.topic.flatMap { id in room.profile.topics.first { $0.id == id } }
        return Button { open(room, topic: selected?.id) } label: {
            HStack(spacing: featured ? 18 : 8) {
                VStack(alignment: .leading, spacing: featured ? 11 : 8) {
                    HStack(spacing: 9) {
                        Text(verbatim: room.profile.title)
                            .font(.system(size: featured ? 27 : 18)).lineLimit(1)
                        Image(systemName: "chevron.forward").font(.system(size: 11, weight: .medium)).foregroundStyle(.tertiary)
                    }
                    if let latest {
                        Text(verbatim: latest.preview)
                            .font(.system(size: featured ? 15 : 13.5)).lineSpacing(4).lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 7) {
                            if let selected {
                                Text(verbatim: selected.title).lineLimit(1)
                                Text("·")
                            }
                            Text(verbatim: latest.author?.alias ?? lang.text("You")).lineLimit(1)
                            Text("·")
                            Text(verbatim: lang.timestamp(latest.date)).lineLimit(1)
                        }.font(.system(size: 12)).foregroundStyle(.secondary)
                    } else {
                        Text(verbatim: members.isEmpty ? lang.text("Add member") : members.map(\.alias).joined(separator: " · "))
                            .font(.callout).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .multilineTextAlignment(.leading)
                if featured {
                    GroupOverture(icons: [room.profile.motif], compact: !wide).frame(width: wide ? 303 : 218)
                } else {
                    GroupIconRole.room.mark(room.profile.motif, size: wide ? 54 : 42).accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, featured ? 16 : 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(DetailRowStyle())
        .modifier(GroupDrop(group: room.id))
    }

    // Bring inactive topics forward without exposing any private notes or
    // the original conversations in the list of groups.
    @ViewBuilder private func recentTopics(_ rooms: [GroupRoom]) -> some View {
        let links = rooms.flatMap { room in
            let last = room.messages.last { !$0.isNote }
            return room.profile.topics.filter { $0.id != last?.topic }.map { (room, $0) }
        }
        if !links.isEmpty {
            VStack(alignment: .leading, spacing: 7) {
                Text(lang.text("Topics")).font(.system(size: 13)).foregroundStyle(.secondary)
                    .padding(.leading, 10)
                ForEach(links.prefix(6), id: \.1.id) { room, topic in
                    Button { open(room, topic: topic.id) } label: {
                        HStack(spacing: 10) {
                            Text(verbatim: topic.title).font(.system(size: 14)).lineLimit(1)
                            Spacer()
                            Text(verbatim: room.profile.title).foregroundStyle(.secondary).lineLimit(1)
                            Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.tertiary)
                        }.padding(10).contentShape(Rectangle())
                    }.buttonStyle(DetailRowStyle())
                }
            }.padding(.top, 36)
        }
    }
}

private struct GroupConversation: View {
    @Environment(\.detailLayout) private var layout
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @ObservedObject var shelf: GroupShelf
    let room: GroupRoom
    @ViewState private var jump: UUID?
    @ViewState private var quote: UUID?
    @ViewState private var mention: UUID?

    private var profile: GroupProfile { room.profile }
    private var topic: UUID? { shelf.lastTopic[room.id] }
    private var running: Bool { shelf.running.contains(room.id) }

    var body: some View {
        GeometryReader { space in
            let width = max(260, min(1060, space.size.width) - 48)
            VStack(spacing: 0) {
                header(width: width)
                GroupStream(room: room, topic: topic, jump: $jump, quote: $quote, mention: $mention)
                    .id(topic).frame(maxWidth: .infinity, maxHeight: .infinity)
                if running { queue }
                GroupComposer(shelf: shelf, room: room, topic: topic, mention: $mention,
                              quote: $quote, jump: $jump).id(topic).padding(.bottom, 18)
            }
            .frame(width: width).frame(maxWidth: .infinity)
        }
        .onChange(of: topic) { _, _ in quote = nil; mention = nil; jump = nil }
    }

    private func header(width: CGFloat) -> some View {
        let target = DesignTokens.iconButtonSize
        // Only reserve a slot for a menu when it contains at least two members.
        let slots = max(1, min(6, Int((width - 240) / (target + 4))))
        let count = profile.members.count <= slots ? profile.members.count : slots - 1
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                MotifChoice(profile: profile, size: 38)
                VStack(alignment: .leading, spacing: 1) {
                    Button { store.groupEditor = .settings(room.id) } label: {
                        Text(verbatim: profile.title).font(.system(size: 23))
                            .lineLimit(1).truncationMode(.middle).contentShape(Rectangle())
                    }.buttonStyle(.plain).help(lang.text("Group settings"))
                    topicPicker.padding(.leading, -6)
                }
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
                    HeaderAddButton(title: lang.text("Add member")) {
                        store.groupEditor = .join(room.id, nil)
                    }.disabled(running)
                }.buttonStyle(DetailIconStyle(size: target)).fixedSize()
            }
        }.padding(.top, layout.topInset).padding(.bottom, 12)
    }

    private var topicPicker: some View {
        Menu {
            Button(lang.text("Main conversation")) { shelf.lastTopic[room.id] = nil }
            ForEach(profile.topics) { item in
                Button(item.title) { shelf.lastTopic[room.id] = item.id }
            }
            Divider()
            Button(lang.text("New topic…")) { store.groupEditor = .topic(room.id) }.disabled(running)
        } label: {
            HStack(spacing: 4) {
                Text(verbatim: profile.topics.first { $0.id == topic }?.title ?? lang.text("Main conversation"))
                    .lineLimit(1).font(.system(size: 12.5))
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
            }
            .foregroundStyle(.secondary)
        }
        .menuStyle(.button).buttonStyle(InlineActionStyle(inset: 6)).menuIndicator(.hidden)
        .help(lang.text("Topics"))
    }

    private var queue: some View {
        HStack(spacing: 7) {
            ProgressView().controlSize(.mini)
            let pending = room.messages.last { $0.receipts.contains { $0.phase.inProgress } }?.receipts ?? []
            if let next = pending.first(where: { $0.phase.inProgress }) {
                Text(lang.text("Waiting for %@", next.alias)).lineLimit(1)
            }
            Spacer()
            if pending.contains(where: { $0.phase == .queued }) {
                Button(lang.text("Stop next steps")) { shelf.stopAfterCurrent(room.id) }
                    .disabled(shelf.stopping.contains(room.id))
            }
        }.font(.callout).foregroundStyle(.secondary).padding(.bottom, 10)
    }
}
