import ConcertinoCore
import SwiftUI

/// Read only this topic's journal. A proposal describes tasks, not evidence
/// of execution, and a member's reply is never a completion check.
struct GroupInspectorData {
    let plan: GroupMessage?
    let context: [GroupMessage]

    init(room: GroupRoom, topic: UUID?) {
        guard room.profile.contains(topic: topic) else { plan = nil; context = []; return }
        var prompts = [GroupMessage]()
        for message in room.messages.reversed() where message.topic == topic && message.departure == nil {
            if !message.isAnswer { prompts.append(message) }
            if prompts.count == 8 { break }
        }
        plan = room.lastPlanMessage(in: topic)
        context = prompts.reversed()
    }
}

struct GroupInspector: View {
    let room: GroupRoom
    let topic: UUID?
    @Binding var jump: UUID?
    @Environment(\.appLanguage) private var lang
    @EnvironmentObject private var store: AppStore

    var body: some View {
        let data = GroupInspectorData(room: room, topic: topic)
        if let plan = data.plan, let parts = plan.proposal?.parts {
            InspectorSection(section: .assignments) {
                ForEach(parts.indices, id: \.self) { index in
                    let part = parts[index]
                    Button { reveal(plan) } label: {
                        InspectorRow {
                            if let member = room.profile.member(part.memberID) {
                                PlayerFace(member.motif, size: 18).frame(width: RailGlyph.side, height: 22)
                            }
                            Text(verbatim: part.alias)
                            Text(verbatim: part.task).font(.system(size: 12)).foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                            stamp(plan.date)
                        }
                    }.buttonStyle(DetailRowStyle()).help(part.task)
                }
            }
        }
        if !data.context.isEmpty {
            InspectorSection(section: .messages) {
                ForEach(data.context) { post in
                    Button { reveal(post) } label: {
                        InspectorRow {
                            InspectorSymbol(name: "bubble.left")
                            Text(verbatim: post.preview)
                            Spacer(minLength: 0)
                            stamp(post.date)
                        }
                    }.buttonStyle(DetailRowStyle()).help(post.preview)
                }
            }
        }
    }

    private func stamp(_ date: Date) -> some View {
        Text(lang.compactDateOrTime(date, relativeTo: .now))
            .font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize()
    }

    private func reveal(_ message: GroupMessage) {
        let key = GroupDraftKey(group: room.id, topic: topic)
        guard let current = store.currentGroupMessage(message.id, at: key),
              current.text == message.text, current.proposal == message.proposal else { return }
        jump = message.id
    }
}
