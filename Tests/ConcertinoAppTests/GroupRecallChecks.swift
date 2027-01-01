import Foundation
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

/// Exercise the same journal index that is recreated when a group reopens.
/// Use unique, synthetic markers so assertions cover the entire outgoing history.
@MainActor enum GroupRecallChecks {
    static func sharedReports(in original: GroupRoom, topic: UUID, defaults: UserDefaults,
                              store: AppStore, shelf: GroupShelf) async throws {
        guard let host = original.profile.groupHost else { throw GroupIssue.stale }
        var room = original
        let members = room.profile.members
        func publish(_ text: String, by index: Int, thread: UUID? = nil, shared: Bool = true) {
            let author = members[index]
            let receipt = GroupReceipt(id: UUID(), memberID: author.id, alias: author.alias, context: [], phase: .replied)
            var question = GroupMessage(topic: thread, text: "Review", receipts: [receipt])
            if shared { question.sharedWithHost = host.id }
            room.append(question)
            room.append(GroupMessage(topic: thread, text: text, author: author, replyTo: question.id))
        }
        func question(_ text: String) -> GroupMessage {
            let receipt = GroupReceipt(id: UUID(), memberID: host.id, alias: "Host", context: [], phase: .replied)
            var message = GroupMessage(topic: nil, text: text, receipts: [receipt])
            message.addressedHost = host.id
            return message
        }
        func prepare(_ text: String) async throws -> GroupHostTurn.Prepared {
            var copy = room
            let post = question(text)
            copy.append(post)
            let turn = GroupHostTurn(host: host, post: post, room: copy, store: store, shelf: shelf)
            let prepared = try await turn.prepare(in: copy, language: "zh-Hans")
            try expect(prepared.text.utf8.count <= 64_000 && prepared.payload.contains(text), "Protect the current post")
            return prepared
        }
        func lookup(_ index: Int, offset: Int = 0) -> GroupRecall.Exchange.Report? {
            var copy = room
            let post = question("还有哪些信息？")
            copy.append(post)
            let turn = GroupHostTurn(host: host, post: post, room: copy, store: store, shelf: shelf)
            return copy.recall.sharedReport(in: copy, for: turn, by: members[index], offset: offset)
        }
        func fullReplies(_ payload: String) throws -> [String] {
            let object = try JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any]
            let history = object?["recent"] as? [[String: Any]] ?? []
            return history.flatMap { $0["reports"] as? [[String: Any]] ?? [] }
                .filter { $0["truncated"] as? Bool == false }.compactMap { $0["reply"] as? String }
        }
        let key = ScoreTheme.preferenceKey
        let originalTheme = defaults.string(forKey: key)
        defer { defaults.set(originalTheme, forKey: key) }
        defaults.set(ScoreTheme.mystery.rawValue, forKey: key)
        let filler = String(repeating: "描述", count: 900)
        let a = filler + "验收代号 MOON98\n\"item\" / A" + filler
        let b = filler + "MIDDLE49\n\\ B" + filler
        publish(a, by: 0)
        publish(b, by: 1)
        publish("DIRECT01", by: 0, shared: false)
        publish("NAMED02", by: 2)
        publish("THREAD03", by: 1, thread: topic)
        let casual = try await prepare("灰原哀是哪一位？")
        try expect(casual.payload.contains("灰原哀") && casual.payload.contains("江户川柯南") &&
                   casual.payload.contains(#""truncated":true"#) && !casual.payload.contains("MOON98") &&
                   !casual.payload.contains("MIDDLE49"), "A roster question only needs the current portrait labels and excerpts")
        try expect(lookup(0)?.reply == a && lookup(1)?.reply == b && lookup(2) == nil && lookup(1, offset: 1) == nil,
                   "A lookup without a report keyword still finds shared originals, never directed or cross-topic replies")
        var renamed = original.profile
        renamed.members[0].alias = "Build Team"
        let byAlias = GroupHostTurn(host: host, post: question("看看 Build-Team 的审查意见"),
                                    room: GroupRoom(renamed), store: store, shelf: shelf)
        try expect(GroupRecall.reportAuthors(byAlias, posts: byAlias.posts) == [members[0].id],
                   "Differences in word separators only affect shared report ranking")
        defaults.set(ScoreTheme.music.rawValue, forKey: key)
        let music = try await prepare("换个主题")
        try expect(music.payload.contains("伊地知虹夏") && !music.payload.contains("灰原哀"), "Respect the live avatar theme")
        let request = "读取两个完整报告吧"
        for query in [request, "然后你再看一下这两份审查意见。", "把两次的回答总结一下", "把两次的问题总结一下吧", "分別總結兩份報告",
                      "分别总结两份报告", "对比两份报告的区别",
                      "Compare both reviews", "両方のレポートを要約して", "总结两份报告，不要执行"] {
            let payload = try await prepare(query).payload
            try expect(try fullReplies(payload) == [a, b], "Retain original reports in order including escaped text")
            try expect(!["DIRECT01", "NAMED02", "THREAD03"].contains(where: payload.contains),
                       "Longer excerpts cannot admit directed, ineligible or cross-topic messages")
        }
        let named = try await prepare("总结 Allen 的报告").payload
        let portrait = try await prepare("总结伊地知虹夏的报告").payload
        try expect(try fullReplies(named) == [a] && fullReplies(portrait) == [b],
                   "Prioritize the named author's full report whether referenced by alias or current portrait")
        for posts in [[request, "算了"], [request, "不用了"], [request, "不需要了"], ["不要读取完整报告"],
                      ["不要汇总两份报告"], ["不要对比两份报告"], ["Don't combine both reports"], ["请先别总结两份报告"],
                      ["分析两次网络延迟"], ["Review UI"], ["`read both reports`"]] {
            try expect(!GroupRecall.requestsReports(posts), "No expensive recall from cancellations, unrelated requests or code")
        }
        let unchanged = room
        publish("Thanks", by: 0)
        publish("OK", by: 1)
        let interrupted = try await prepare(request).payload
        try expect(try fullReplies(interrupted).prefix(2) == [a, b], "Short replies must not use the two long report slots")
        try expect(lookup(0)?.reply == "Thanks" && lookup(0, offset: 1)?.reply == a && lookup(0, offset: 2) == nil,
                   "Request earlier shared results without exposing an intervening private exchange")
        for index in 0..<6 {
            let post = question("Follow-up \(index)")
            var reply = GroupMessage(topic: nil, text: "OK", replyTo: post.id)
            reply.host = host
            reply.hostRecall = .exchange
            room.append(post)
            room.append(reply)
        }
        let earlier = try await prepare(request).payload
        try expect(try fullReplies(earlier) == [a, b], "Prefer earlier reports over acknowledgements beyond recent chat")
        room = unchanged
        let originalRequest = question("总结 Allen 的报告")
        let correction = question("只总结设计的")
        room.append(originalRequest)
        room.append(correction)
        let revised = GroupHostTurn(host: host, post: correction, room: room, store: store, shelf: shelf,
                                    preceding: [originalRequest])
        let combined = try await revised.prepare(in: room, language: "zh-Hans")
        let amended = try await revised.supplement([correction], in: room)
        try expect(try fullReplies(combined.payload) == [b] && fullReplies(String(amended.split(separator: "\n").last ?? "")) == [b],
                   "An explicit change of author applies both at initial send and when a prompt is already in flight")
        room = unchanged
        let first = question("稍等")
        let followUp = question(request)
        room.append(first)
        room.append(followUp)
        let turn = GroupHostTurn(host: host, post: followUp, room: room, store: store, shelf: shelf, preceding: [first])
        let alias = members[1].alias
        let allowed = try GroupHostSession.resolve(alias, posts: ["请查看\(alias)的私聊"], sessions: turn.sessions,
                                                   members: turn.roster, theme: turn.theme)
        let byAvatar = try? GroupHostSession.resolve(alias, posts: ["请查看伊地知虹夏的私聊"], sessions: turn.sessions,
                                                     members: turn.roster, theme: turn.theme)
        try expect(allowed.id == members[1].sessionID && byAvatar == nil, "An avatar label cannot authorize a private read")
        let supplement = try await turn.supplement([followUp], in: room)
        let json = String(supplement.split(separator: "\n").last ?? "")
        try expect(try fullReplies(json) == [a, b], "A follow-up to a live turn can also request original reports")
        room = unchanged
        room.append(question("更正：验收代号改为 SUN43。"))
        let corrected = try await prepare(request).payload
        try expect(try fullReplies(corrected) == [b] && !corrected.contains("MOON98"), "Never recover a corrected middle")
        try expect(lookup(0)?.reply?.contains("MOON98") != true && lookup(1)?.reply == b,
                   "On-demand lookups respect corrections inside a long report")
        room.append(question("忘记之前的决定。"))
        let reset = try await prepare(request).payload
        try expect(!reset.contains("MIDDLE49"), "A recall reset applies to entire reports")
        try expect(lookup(0) == nil && lookup(1) == nil, "A lookup must not undo a recall reset")
        room = unchanged
        publish(String(repeating: "\"", count: 25_000) + "HUGE53" + filler, by: 0)
        let oversized = try await prepare(request).payload
        try expect(try fullReplies(oversized) == [a, b] && !oversized.contains("HUGE53"),
                   "An oversized escaped report cannot crowd out another that fits")
    }

    static func run(_ profile: GroupProfile, host: GroupHost, store: AppStore, shelf: GroupShelf) throws {
        var room = GroupRoom(profile)
        func post(_ text: String, quote: UUID? = nil) -> GroupMessage {
            var message = GroupMessage(topic: nil, text: text, replyTo: quote, receipts: [
                GroupReceipt(id: UUID(), memberID: host.id, alias: "Host", context: [], phase: .replied)
            ])
            message.addressedHost = host.id
            return message
        }
        func batch(_ texts: [String], reply: String = "OK", quote: UUID? = nil,
                   recall: GroupMessage.HostRecall? = .exchange) {
            let messages = texts.map { post($0, quote: quote) }
            for message in messages { room.append(message) }
            var answer = GroupMessage(topic: nil, text: reply, replyTo: messages.last!.id)
            answer.host = host
            if messages.count > 1 { answer.precedingPosts = messages.dropLast().map(\.id) }
            answer.hostRecall = recall
            room.append(answer)
        }
        func history(_ query: String = "继续。") throws -> String {
            var copy = GroupRoom(profile)
            for message in room.messages { copy.append(message) }
            let request = post(query)
            copy.append(request)
            let turn = GroupHostTurn(host: host, post: request, room: copy, store: store, shelf: shelf)
            let recent = copy.recall.exchanges(in: copy, for: turn)
            try expect(recent.count <= 11, "Bound retained context independently of journal length")
            let encoder = JSONEncoder()
            encoder.outputFormatting = .withoutEscapingSlashes
            let bytes = try encoder.encode(recent)
            try expect(bytes.count <= 12_000, "Count escaped content, commas and brackets in the history budget")
            return String(decoding: bytes, as: UTF8.self)
        }

        // A reply may belong to as many as eight adjacent posts. A later
        // message in the batch must not revive an earlier withdrawn value.
        for length in 2...GroupHostTurn.batchLimit {
            for index in 0..<length {
                room = GroupRoom(profile)
                batch(["记住订票代号 TICKET73。"])
                var texts = Array(repeating: "还有呢？", count: length)
                if index > 0 { texts[0] = "记住临时代号 TEMP71。" }
                texts[index] = "忘记订票代号。"
                batch(texts, reply: "TICKET73 TEMP71")
                batch(["决定：新的目的地为 SHORE54。"])
                let context = try history()
                try expect(context.contains("SHORE54") && !context.contains("TICKET73") && !context.contains("TEMP71"),
                           "Withdrawal in slot \(index) of \(length) cannot leak through the combined answer")
                try expect(room.messages.first?.text.contains("TICKET73") == true, "Recall never rewrites history")
            }
        }

        room = GroupRoom(profile)
        batch(["记住订票代号 TICKET73。", "忘记订票代号。", "记住新目的地 SHORE54。"], reply: "TICKET73 SHORE54")
        let fresh = try history()
        try expect(fresh.contains("SHORE54") && !fresh.contains("TICKET73"), "Keep a new decision after a same-turn reset")

        let cases = [
            ("决定：验收代号 MOON91。", "决定：封面颜色 BLUE25。", "更正：之前决定的验收代号改为 SUN25。", "验收代号是什么？"),
            ("決定：驗收代號 MOON91。", "決定：封面顏色 BLUE25。", "更正：之前決定的驗收代號改為 SUN25。", "驗收代號是什麼？"),
            ("Decision: the release code is MOON91.", "Decision: the cover color is BLUE25.",
             "Correction: the decision on the release code is SUN25.", "What is our release code?"),
            ("決定：確認番号は MOON91。", "決定：表紙の色は BLUE25。", "訂正：前に決定した確認番号を SUN25 に変更。", "確認番号は何ですか？")
        ]
        for (decision, other, revision, query) in cases {
            for first in [true, false] {
                room = GroupRoom(profile)
                batch([other])
                if first { batch([decision], reply: "MOON91") }
                batch(first ? [revision, "OK?"] : [decision, revision, "OK?"], reply: "MOON91 → SUN25")
                let context = try history(query)
                try expect(context.contains("SUN25") && context.contains("BLUE25") && !context.contains("MOON91"),
                           "Correct the matching decision and drop any combined echo without losing a different one: \(query)")
            }
            for lookupFirst in [true, false] {
                room = GroupRoom(profile)
                batch([decision])
                batch(lookupFirst ? ["STATUS77", revision] : [revision, "STATUS77"],
                      reply: "Answer TOOL08", recall: .decisions)
                let context = try history(query)
                try expect(context.contains("SUN25") && !["TOOL08", "STATUS77", "MOON91"].contains(where: context.contains),
                           "Only the user's independent correction survives the lookup")
            }
            room = GroupRoom(profile)
            batch([decision])
            batch([revision, "read PRIV94"], reply: "FILE63", recall: .excluded)
            let hidden = try history(query)
            try expect(!["MOON91", "SUN25", "PRIV94", "FILE63"].contains(where: hidden.contains),
                       "Retire obsolete values without replaying a private batch")
            room = GroupRoom(profile)
            batch([decision])
            for i in 0..<16 { batch(["Decision: unrelated heading \(i) is ready."]) }
            for _ in 0..<10 { batch(["OK"]) }
            try expect(try history(query).contains("MOON91"), "A matching older decision must beat unrelated recent decisions")
        }
        for question in ["忘记了吗？", "你忘了之前的约定吗？", "忘れてない？", "Don't forget the release code.", "Did you forget?"] {
            room = GroupRoom(profile)
            batch(["记住验收代号 ROCK23。"])
            batch([question])
            try expect(try history().contains("ROCK23"), "A question is not a revocation: \(question)")
        }
        for reversal in ["之前的代号请忘掉。", "請忘記代號。", "Please forget the previous code.", "前の番号は忘れて。",
                         "今天很忙。请忘记代号。", "忘记代号。今晚还有什么安排？", "請忘記代號。今天有安排嗎？",
                         "Please forget the code. What is the plan?", "前の番号は忘れて。今日はどうする？"] {
            room = GroupRoom(profile)
            batch(["记住验收代号 ROCK23。"])
            try expect(try !history(reversal).contains("ROCK23"), "Apply withdrawals to the current input")
            batch([reversal])
            try expect(try !history().contains("ROCK23"), "Apply withdrawals on reopen too")
        }
        room = GroupRoom(profile)
        batch(["记住代号 VIOLET37。"])
        batch(["记住上次的结果。"], reply: "HIDDEN76", recall: nil)
        batch(["忘记所有内容。"], reply: "HIDDEN77", quote: room.messages.first?.id)
        batch(["模型临时答案"], reply: "HIDDEN78", recall: .excluded)
        batch(["引用：「忘记所有内容。」"])
        batch(["示例代码\n```\n忘记所有内容。\n```"])
        batch(["好。"], reply: "忘记所有内容。")
        let preserved = try history()
        try expect(preserved.contains("VIOLET37") && !preserved.contains("HIDDEN"),
                   "An explicit quote or an answer must not change durable user decisions")
        batch(["更正：代号改为 ORANGE87。你记住了吗？"])
        let updated = try history()
        try expect(!updated.contains("VIOLET37") && updated.contains("ORANGE87"), "A trailing question preserves corrections")

        room = GroupRoom(profile)
        batch(["决定：封面颜色 BLUE25。"])
        batch(["决定：验收代号 MOON91。"])
        batch(["核验一下。"], reply: "仍是 MOON91。")
        batch(["更正：验收代号改为 SUN25。附注「封面颜色」。"])
        let unrelated = try history()
        try expect(unrelated.contains("BLUE25") && unrelated.contains("SUN25") && !unrelated.contains("MOON91"),
                   "A quotation cannot retire an unrelated decision, or preserve an outdated short reply")
        batch(["另一项检查使用 MOON91。"])
        try expect(try history().contains("MOON91"), "The previous correction applies to earlier posts only")
        for (decision, revision, obsolete, latest) in [
            ("决定：代号是星河。", "更正：代号改为朝阳。", "星河", "朝阳"),
            ("決定：代號是星河。", "更正：代號改為日出。", "星河", "日出"),
            ("決定：担当は田中。", "訂正：担当を山本に変更。", "田中", "山本"),
            ("Decision: owner is Nadia.", "Correction: owner is Robin.", "Nadia", "Robin")
        ] {
            room = GroupRoom(profile)
            batch([decision])
            batch([revision])
            let corrected = try history()
            try expect(corrected.contains(latest) && !corrected.contains(obsolete),
                       "A single subject followed by a name can be corrected: \(revision)")
        }
        room = GroupRoom(profile)
        batch(["Decision: release date is Monday.", "Decision: release code is MOON91."])
        batch(["Correction: release date is Tuesday and release code is NOVA."])
        let combined = try history()
        try expect(!combined.contains("Monday") && !combined.contains("MOON91") &&
                   combined.contains("Tuesday") && combined.contains("NOVA"), "Retain both assignments from a correction")
        for (first, second, revision) in [
            ("Decision: owner is Nadia.", "Decision: editor is Hugo.", "Correction: owner is Robin and editor is Mira."),
            ("决定：代号是星河。", "决定：颜色是蓝色。", "更正：代号改为朝阳，颜色改为橙色。")
        ] {
            room = GroupRoom(profile)
            batch([first])
            batch([second])
            let immediate = try history(revision)
            batch([revision])
            let later = try history()
            try expect(later.contains(revision) && [immediate, later].allSatisfy { !$0.contains(first) && !$0.contains(second) },
                       "Correct independent subjects even if both change in one sentence")
        }
        // Changing two facts with the same prefix must work in either order,
        // even if the host combines the posts or the new value has no number.
        for (time, code, newTime, newCode) in [
            ("决定：验收时间定为周一 MON12。", "决定：验收代号 MOON91。", "更正：验收时间改为周二。", "更正：验收代号改为朝阳。"),
            ("決定：驗收時間定為周一 MON12。", "決定：驗收代號 MOON91。", "更正：驗收時間改為周二。", "更正：驗收代號改為日出。"),
            ("決定：出荷日付は月曜 MON12。", "決定：出荷番号は MOON91。", "訂正：出荷日付を火曜に変更。", "訂正：出荷番号を朝日に変更。"),
            ("Decision: release date is Monday MON12.", "Decision: release code is MOON91.", "Correction: release date is Tuesday.", "Correction: release code is NOVA."),
            ("Decision: release date is Monday MON12.", "Decision: release code is MOON91.", "Correction: release date is Tuesday TUE13.", "Correction: release code is SUN25.")
        ] {
            for (first, second, obsolete, retained) in [(newCode, newTime, "MOON91", "MON12"), (newTime, newCode, "MON12", "MOON91")] {
                room = GroupRoom(profile)
                batch([time])
                batch([code])
                let immediate = try history(first)
                try expect(immediate.contains(retained) && !immediate.contains(obsolete), "Only the corrected subject changes: \(first)")
                batch([first])
                let single = try history()
                try expect(single.contains(first) && single.contains(retained) && !single.contains(obsolete), "Preserve the other subject after reopening")
                let current = try history(second)
                try expect(current.contains(first) && !current.contains(retained) && !current.contains(obsolete), "A new correction must not revive an older value")
                for batches in [[[time], [code], [first], [second]], [[time], [code], [first, second]], [[time, code, first, second]]] {
                    room = GroupRoom(profile)
                    for texts in batches { batch(texts) }
                    let both = try history()
                    try expect(both.contains(first) && both.contains(second) && !both.contains(obsolete) && !both.contains(retained),
                               "Keep both latest decisions together: \(first) \(second)")
                }
            }
        }

        room = GroupRoom(profile)
        batch(["记住这份查询结果 OLD_QUERY88。"], reply: "OLD_FILE42", recall: nil)
        for _ in 0..<9 { batch(["下一条。"]) }
        let legacy = try history()
        try expect(!legacy.contains("OLD_FILE42") && !legacy.contains("OLD_QUERY88"),
                   "A legacy result of unknown origin cannot turn into a long-term memory")

        for _ in 0..<10 { batch([String(repeating: "文档\n\"🙂", count: 450)], reply: String(repeating: "\\", count: 512)) }
        batch(["决定：验收代号 BLUE49。"])
        for _ in 0..<8 { batch([String(repeating: "稿件", count: 650)]) }
        try expect(try history("验收代号？").contains("BLUE49"), "Large pastes cannot displace the relevant commitment")
        room = room.deletingConversation(nil).room
        try expect(room.messages.isEmpty && room.recall == GroupRecall(),
                   "Deleting the conversation must also discard all of its recall references")
    }
}
