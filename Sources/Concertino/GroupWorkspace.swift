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
    let icons: [Int]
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
            }
            HStack(spacing: compact ? 5 : 12) {
                ForEach(icons.indices, id: \.self) { i in
                    let lead = icons.count == 1 || (icons.count == 3 && i == 1)
                    PlayerFace(icons[i], size: lead ? (compact ? 66 : 89) : (compact ? 45 : 63))
                        .padding(5).background(Surface.canvas, in: Circle())
                        .offset(y: lead ? -7 : (i == 0 ? 5 : 13))
                }
            }
        }.frame(maxWidth: compact ? 278 : 432).frame(height: compact ? 96 : 124).accessibilityHidden(true)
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
                        HStack {
                            Text(lang.text("Groups")).font(.system(size: 24, weight: .semibold))
                            Spacer()
                            create
                        }.padding(.horizontal, 10)
                        cover(latest, featured: true, wide: space.size.width >= 700)
                            .padding(.top, 24)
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
                        GroupOverture(icons: [1, 0, 3])
                        Text(lang.text("Groups")).font(.system(size: 25, weight: .semibold))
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
        let cast = members.isEmpty ? [room.profile.motif] : members.prefix(3).map(\.motif)
        return Button { open(room, topic: selected?.id) } label: {
            HStack(spacing: featured ? 18 : 8) {
                VStack(alignment: .leading, spacing: featured ? 11 : 8) {
                    HStack(spacing: 9) {
                        Text(verbatim: room.profile.title)
                            .font(.system(size: featured ? 27 : 18, weight: .semibold)).lineLimit(1)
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
                }.frame(maxWidth: .infinity, alignment: .leading)
                if featured {
                    GroupOverture(icons: cast, compact: !wide).frame(width: wide ? 303 : 218)
                } else {
                    PlayerFace(room.profile.motif, size: wide ? 54 : 42)
                }
            }
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 10).padding(.vertical, featured ? 16 : 10)
            .contentShape(Rectangle())
        }.buttonStyle(DetailRowStyle()).modifier(GroupDrop(group: room.id))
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
                Text(lang.text("Topics")).font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                    .padding(.leading, 10)
                ForEach(links.prefix(6), id: \.1.id) { room, topic in
                    Button { open(room, topic: topic.id) } label: {
                        HStack(spacing: 10) {
                            Text(verbatim: topic.title).font(.system(size: 14, weight: .medium)).lineLimit(1)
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
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var shelf: GroupShelf
    let room: GroupRoom
    @ViewState private var showDetails = false
    @ViewState private var jump: UUID?
    @ViewState private var quote: UUID?
    @ViewState private var mention: UUID?

    private var profile: GroupProfile { room.profile }
    private var topic: UUID? { shelf.lastTopic[room.id] }
    private var running: Bool { shelf.running.contains(room.id) }

    var body: some View {
        GeometryReader { space in
            let docked = space.size.width >= 956 && space.size.height >= 450
            let inspector = showDetails && docked
            let width = max(260, min(1060, space.size.width - (inspector ? 292 : 0)) - 48)
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    header(docked: docked, width: width)
                    GroupStream(room: room, topic: topic, jump: $jump, quote: $quote, mention: $mention)
                        .id(topic).frame(maxWidth: .infinity, maxHeight: .infinity)
                    if running { queue }
                    GroupComposer(shelf: shelf, room: room, topic: topic, mention: $mention,
                                  quote: $quote, jump: $jump).id(topic).padding(.bottom, 18)
                }
                .frame(width: width).frame(maxWidth: .infinity)
                if inspector {
                    Hairline(axis: .vertical)
                    details.frame(width: 291)
                }
            }
        }
        .onChange(of: topic) { _, _ in quote = nil; mention = nil; jump = nil }
        .onChange(of: shelf.activityJump, initial: true) { _, request in
            guard let request, request.group == room.id, request.topic == topic else { return }
            shelf.activityJump = nil
            if let target = room.message(request.message), target.topic == topic { jump = target.id }
        }
    }

    private func header(docked: Bool, width: CGFloat) -> some View {
        let slots = width >= 820 ? 5 : width >= 608 ? 3 : 2
        let count = min(slots, profile.members.count)
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Button { store.groupEditor = .settings(room.id) } label: {
                        Text(verbatim: profile.title).font(.system(size: 23, weight: .semibold))
                            .lineLimit(1).truncationMode(.middle).contentShape(Rectangle())
                    }.buttonStyle(.plain).help(lang.text("Group settings"))
                    topicPicker.padding(.leading, -6)
                }
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    ForEach(profile.members.prefix(count)) { member in
                        let label = lang.text("Mention %@", "@" + member.alias)
                        Button { mention = member.id } label: {
                            PlayerFace(member.motif, size: width >= 608 ? 41 : 33)
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                            .disabled(cannotMention(member))
                            .help([label, member.agent.name, member.role].filter { !$0.isEmpty }.joined(separator: " · "))
                            .accessibilityLabel(label)
                    }
                    if profile.members.count > count {
                        Menu {
                            ForEach(profile.members.dropFirst(count)) { member in
                                Button("@" + member.alias) { mention = member.id }.disabled(cannotMention(member))
                            }
                        } label: {
                            Text(verbatim: "+" + String(profile.members.count - count))
                                .font(.system(size: 12, weight: .medium)).monospacedDigit()
                                .frame(minWidth: 22, minHeight: 28)
                        }.menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain)
                            .help(lang.text("Members")).accessibilityLabel(lang.text("Members"))
                    }
                }.fixedSize()
                Button { store.groupEditor = .join(room.id, nil) } label: {
                    Image(systemName: "person.badge.plus").font(.system(size: 15))
                }.buttonStyle(InlineActionStyle(inset: 6)).disabled(running)
                    .help(lang.text("Add member")).accessibilityLabel(lang.text("Add member"))
                Button { showDetails.toggle() } label: {
                    Image(systemName: "sidebar.right").font(.system(size: 15))
                        .foregroundStyle(showDetails ? Color.accentColor : .secondary)
                }.buttonStyle(InlineActionStyle(inset: 6))
                    .accessibilityLabel(lang.text("Group details")).help(lang.text("Group details"))
                    .popover(isPresented: Binding(get: { showDetails && !docked },
                                                  set: { if !docked { showDetails = $0 } }), arrowEdge: .bottom) {
                        details.frame(width: 310, height: 410)
                    }
            }
        }.padding(.top, 17).padding(.bottom, 12)
    }

    private func cannotMention(_ member: GroupMember) -> Bool {
        member.participation == .paused || shelf.session(member, store: store) == nil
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
                    .lineLimit(1).font(.system(size: 12.5, weight: .medium))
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

    private var details: some View {
        GroupInspector(shelf: shelf, room: room, close: { showDetails = false })
    }
}

private struct GroupInspector: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @ObservedObject var shelf: GroupShelf
    let room: GroupRoom
    let close: () -> Void

    private func open(_ editor: GroupEditor) {
        close()
        store.groupEditor = editor
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(lang.text("Group details")).font(.system(size: 15, weight: .semibold))
                Spacer()
                Button(action: close) { Image(systemName: "xmark") }.buttonStyle(InlineActionStyle(inset: 6))
                    .accessibilityLabel(lang.text("Close"))
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(lang.text("Members")).fontWeight(.medium)
                        Spacer()
                        Button { open(.join(room.id, nil)) } label: { Image(systemName: "plus") }
                            .buttonStyle(.plain).help(lang.text("Add member")).accessibilityLabel(lang.text("Add member"))
                    }.padding(.top, 6)
                    ForEach(room.profile.members) { member in
                        HStack(spacing: 9) {
                            Button { open(.edit(room.id, member.id)) } label: {
                                HStack(spacing: 10) {
                                    PlayerFace(member.motif, size: 36)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(verbatim: member.alias).fontWeight(.medium)
                                        let title = shelf.session(member, store: store)?.displayTitle(in: lang) ?? lang.text("Session unavailable")
                                        HStack(spacing: 4) {
                                            AgentIcon(agent: member.agent, size: .inline)
                                            Text(verbatim: title).truncationMode(.middle)
                                        }.font(.system(size: 11)).foregroundStyle(.secondary)
                                        if !member.role.isEmpty {
                                            Text(verbatim: member.role).font(.callout).foregroundStyle(.secondary)
                                        }
                                        if member.participation != .smart {
                                            Text(lang.text(member.participation.title)).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }.lineLimit(1)
                                    Spacer(minLength: 0)
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain).help(lang.text("Edit member"))
                            if let actual = shelf.session(member, store: store) {
                                Button { close(); store.openInLibrary(actual.id, rememberRoute: true) } label: {
                                    Image(systemName: "arrow.up.right")
                                }.buttonStyle(.plain).foregroundStyle(.secondary).help(lang.text("Open original session"))
                                    .accessibilityLabel(lang.text("Open original session"))
                            }
                        }.padding(.vertical, 3)
                    }
                }
            }
            Button { open(.settings(room.id)) } label: {
                Label(lang.text("Group settings"), systemImage: "gearshape")
            }.buttonStyle(InlineActionStyle(inset: 7))
        }.padding(18)
    }
}
