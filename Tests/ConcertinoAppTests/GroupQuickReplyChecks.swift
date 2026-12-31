import Foundation
@testable import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

enum GroupQuickReplyChecks {
    static func run() throws {
        typealias Seat = GroupHostTurn.Seat
        let free = Seat(member: 1, name: "UI Review", role: "private role", status: "no_known_turn",
                        client: "antigravity", activity: .idle)
        let busy = Seat(member: 2, name: "Alpha Dev", role: "", status: "no_known_turn",
                        client: "codex", activity: .running)
        let pair = [free, busy]
        for (query, idle, working) in [
            ("谁有空？", "空闲", "工作"), ("大家忙吗？", "空闲", "工作"),
            ("你们目前是空闲的 还是在 working 呢", "空闲", "工作"),
            ("你们现在是空闲还是在 working 呀", "空闲", "工作"),
            ("你們目前是空閒的，還是在工作呢？", "空閒", "工作"),
            ("现在谁还在忙，谁有空？", "空闲", "工作"), ("誰有空，誰還在工作？", "空閒", "工作"),
            ("誰現在有空？", "空閒", "工作"), ("你們忙嗎？", "空閒", "工作"),
            ("Who is free?", "idle", "working"), ("  Who’s   busy right now? ", "idle", "working"),
            ("Who is working?", "idle", "working"), ("Are you all available right now?", "idle", "working"),
            ("Who is currently free？", "idle", "working"),
            ("Who is busy and who’s free?", "idle", "working"),
            ("Who is free, and who is working right now?", "idle", "working"),
            ("今誰が忙しくて誰が空いてる？", "空いて", "作業中"),
            ("みんな、今手が空いてる？", "空いて", "作業中"),
            ("今、誰が空いていますか？", "空いて", "作業中"), ("みんな忙しい？", "空いて", "作業中")
        ] {
            let answer = GroupQuickReply.answer(query, seats: pair, language: "en") ?? ""
            try expect(GroupQuickReply.supports(query) && answer.contains("UI Review") && answer.contains("Alpha Dev")
                       && answer.contains(idle) && answer.contains(working) && !answer.contains("private role"),
                       "A standalone group question gets a localized answer by member: \(query)")
        }
        for query in [
            "", "忙吗？", "开发忙吗？", "校对和开发有空吗？", "大家都在忙什么？", "谁有空帮我审一下？", "谁还在处理？",
            "谁有空？请安排一下。", "谁有空？\n大家忙吗？", "大家明天有空吗？", "谁最适合接任务？", "大家忙还是忙？",
            "谁有空，谁能负责？", "现在谁还在忙，谁有空帮我提交？", "谁今天忙，谁明天有空？",
            "Who is busy and who is available to deploy?", "今誰が忙しくて誰が空いてる？割り当てて",
            "> 谁有空？", "「誰有空？」", "@All 谁有空？", "＠开发 大家忙吗？", "谁有空？\u{200B}",
            "Who is free tomorrow?", "Who is free? Tell me why.", "Who is working on this?",
            "Is UI Review free?", "Are you busy?", "`Who is free?`", "Do not ask who is free.",
            "誰か手伝ってくれる？", "開発は忙しい？", "明日は誰が空いていますか？", "みんな忙しい？確認して"
        ] {
            try expect(!GroupQuickReply.supports(query) && GroupQuickReply.answer(query, seats: pair, language: "zh-Hans") == nil,
                       "Leave ambiguous, directed, quoted or mixed requests to the host: \(query)")
        }
        try expect(GroupQuickReply.answer("谁有空？", seats: [], language: "zh-Hans") == nil,
                   "An empty roster supplies no evidence")
        let states: [(GroupSessionActivity, String)] = [
            (.completed, "已完成"), (.stopped, "已停止"), (.failed, "失败"), (.queued, "排队"),
            (.waitingForInput, "输入"), (.waitingForApproval, "批准"), (.syncing, "同步"),
            (.stale, "过期"), (.unavailable, "无法确认")
        ]
        for (activity, fragment) in states {
            var seat = free
            seat.activity = activity
            let answer = GroupQuickReply.answer("谁有空？", seats: [seat], language: "zh-Hans") ?? ""
            try expect(answer.contains(seat.name) && answer.contains(fragment) && !answer.contains("空闲") && !answer.contains("有空"),
                       "The native activity must be reported without inferring availability: \(activity)")
        }
        let local = Seat(member: 1, name: "校对", role: "", status: "in_progress", client: "codex", activity: .idle)
        let unresolved = Seat(member: 3, name: "开发", role: "", status: "in_progress", client: "codex")
        let answer = GroupQuickReply.answer("大家忙吗？", seats: [local, unresolved, busy], language: "zh-Hans") ?? ""
        try expect(answer.contains("校对") && answer.contains("空闲") && answer.contains("开发") && answer.contains("无法确认")
                   && answer.components(separatedBy: "Concertino").count == 2 && answer.contains("Alpha Dev")
                   && answer.hasPrefix("校对的原会话空闲。") && answer.contains("Alpha Dev 正在工作。")
                   && answer.hasSuffix("校对、开发在 Concertino 中还有未完成的任务。"),
                   "A pending local turn does not replace native activity or leak into other members")
        let roster = (1...11).map { Seat(member: $0, name: "Agent \($0)", role: "", status: "unavailable", client: "codex") }
        let unknown = GroupQuickReply.answer("誰有空？", seats: roster, language: "zh-Hans") ?? ""
        try expect(unknown.split(separator: "\n").count == 1 && unknown.components(separatedBy: "無法確認").count == 2
                   && unknown.contains(roster.map(\.name).joined(separator: "、")),
                   "Combine all unconfirmed members once and retain roster order")
        var working = free
        working.activity = .running
        try expect(GroupQuickReply.answer("Who is free?", seats: [working, busy], language: "zh-Hans") ==
                   "UI Review and Alpha Dev are working.", "Use grammatical plural agreement")
        let activities = states.map(\.0) + [.running, .idle]
        for query in ["Who is free?", "大家忙吗？", "誰有空？", "みんな忙しい？"] {
            for activity in activities {
                var member = local, other = unresolved
                member.activity = activity
                other.activity = activity
                for seats in [[member], [member, other]] {
                    let value = GroupQuickReply.answer(query, seats: seats, language: "en") ?? ""
                    try expect(!value.contains("GroupQuickReply.") && value.contains(member.name) && value.contains("Concertino"),
                               "Localize each state and local work independently for \(query), \(activity)")
                }
            }
        }
    }
}
