import Foundation
#if !CONCERTINO_PORTABLE_TEST
@testable import ConcertinoCore
#endif

enum WorkSummaryChecks {
    private struct Failure: Error { let reason: String }
    private static func check(_ condition: Bool, _ reason: String) throws {
        if !condition { throw Failure(reason: reason) }
    }

    static func run() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let id = UUID().uuidString.lowercased()
        let contexts = directory.appendingPathComponent("CallerContexts")
        let codex = try AntigravityWorkflow.hookContext(uuid: id, in: contexts)
        let ag = try AntigravityWorkflow.hookContext(uuid: id, in: contexts.appendingPathComponent("antigravity"))
        let now = Date(timeIntervalSince1970: 1_797_000_000)
        let interval = now.addingTimeInterval(-8 * 86_400)...now
        let title = "VPN route selection"
        let summary = "Switched the policy group to a newly verified route."
        @discardableResult
        func save(_ context: String, _ sentence: String, topic: String = "VPN route selection",
                  client: Agent = .codex, status: WorkSummary.Status = .completed,
                  at date: Date = now, owner: String? = id) throws -> Bool {
            try WorkSummary.record(client: client, context: context, topic: topic, summary: sentence,
                                   status: status, supportDirectory: directory, now: date, thread: owner)
        }
        func read(_ agents: Set<Agent>) -> [WorkSummary] {
            WorkSummary.read(agents: agents, during: interval, supportDirectory: directory)
        }
        func rejects(_ description: String, _ attempt: () throws -> Bool) throws {
            do { _ = try attempt() } catch { return }
            throw Failure(reason: description)
        }
        try rejects("Invalid context") { try save(id, summary) }
        try rejects("Unrelated thread") { try save(codex, summary, owner: UUID().uuidString) }
        try rejects("Cross-client context") { try save(ag, summary) }
        try rejects("Wrong agent host") { try save(codex, summary, client: .antigravity) }
        try rejects("Generic topic") { try save(codex, summary, topic: "Update") }
        try rejects("File name as a topic") { try save(codex, summary, topic: "Settings.swift") }
        let notDone = ["请确认是否已完成更新。", "已完成页面设计，但测试未通过。", "已修复侧栏，上传失败。",
                       "Please confirm whether the bug was fixed.", "Fixed the sidebar but deployment failed.",
                       "The report is still pending.", "既に修正しましたが、まだ確認できません。", "我已确认登录页将在周一更新。", "已確認要修復下載頁的排版。", "测试通过后才会部署。",
                       "无法确认已完成发布。", "The upload bug is not fixed.", "I did not complete the deployment.",
                       "テストが成功したら公開します。", "The deployment failed.", "Failed to refresh the index.",
                       "本次安装失败。", "テストに失敗しました。", "升级仍未通过。"]
        for sentence in notDone + ["Fixed one. Added another.", "Updated a file.\n", "Fixed /tmp/test placement.",
                         "Updated a file at https://example.org", "已更新/workspace/team/file中的记录。", "I will fix it later.", "稍后我会更新菜单。",
                         "未完成这次检修。", "The migration is not finished.", "Updated the API key.", "Added a note for test@example.org.", "刚才两个安装包是因为临时上传。",
                         "另外几处也已调整。", "已完成并同步至 GitHub，提交为 abc1234。", "Tests passed.",
                         "Changed " + String(repeating: "X", count: 36), "Updated " + String(repeating: "界", count: 200)] {
            try rejects("Invalid or non-specific summary") { try save(codex, sentence) }
        }
        try check(read([.codex, .antigravity]).isEmpty, "Rejected calls wrote to disk")
        let redirected = directory.appendingPathComponent("WorkHistory")
        try FileManager.default.createSymbolicLink(at: redirected, withDestinationURL: contexts)
        try rejects("History path must not follow a symlink") { try save(codex, summary) }
        try check(!FileManager.default.fileExists(atPath: contexts.appendingPathComponent("codex.json").path),
                  "Work history escaped its local directory")
        try FileManager.default.removeItem(at: redirected)
        try save(codex, "Fixed an older release.", at: interval.lowerBound)
        try save(codex, "已修复导出失败时进度条未消失的问题。", at: interval.lowerBound)
        try save(codex, "Fixed the retry path for failed uploads.", at: interval.lowerBound)
        try check(try save(codex, summary, owner: nil), "A shared host must accept a valid hook")
        try check(try !save(codex, summary), "Duplicate delivery")
        try save(ag, "正在复核切换后的网络响应。", client: .antigravity, status: .progress)
        let entries = read([.codex])
        try check(entries.count == 1 && entries.first?.sessionID == "codex/" + id && entries.first?.topic == title,
                  "Retention, identity or isolation failure")
        try check(read([]).isEmpty && read([.antigravity]).count == 1, "Disabled source leaked")
        let progress = read([.antigravity]).map(SessionReply.init).first
        try check(progress?.isProgress == true && progress?.isOutcome == false, "Progress treated as completed")
        let reply = SessionReply(entries[0])
        try check(reply.preview == summary && reply.isWeeklyResult && reply.isSummary && reply.messageID(in: []) == nil,
                  "An authored result has no transcript bookmark")
        let file = directory.appendingPathComponent("WorkHistory/codex.json")
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
        try check(mode?.intValue == 0o600, "Work history permissions")
        let data = try Data(contentsOf: file)
        try check(String(decoding: data, as: UTF8.self).contains(codex) == false, "History retained caller context")
        let invalid = Data("malformed".utf8)
        try invalid.write(to: file)
        try rejects("Overwrote malformed history") { try save(codex, summary) }
        try check(try Data(contentsOf: file) == invalid && read([.codex, .antigravity]).count == 1,
                  "Damaged files must be isolated and left intact")

        func excerpt(_ text: String) -> SessionReply? {
            SessionReply(sessionID: id, date: now, text: text)
        }
        let noise = ["已修复这个问题。", "我已经更新了。", "完成了这次调整。", "已完成本轮修改。",
                     "Updated the app.", "Updated the settings.", "已建立一份提交。", "Fixed the issue.", "I fixed everything as requested.", "こちらも修正しました。",
                     "すべての修正が完了しました。", "已更新相關內容。", "已通过全部 38 项回归测试。", "通过了 17 项测试。",
                     "All 43 tests passed in 0.32 seconds.", "I verified the build.", "Merged pull request #47.",
                     "Updated Concertino to Build 15.", "Tests passed on my Mac."]
        for text in noise {
            try check(excerpt(text)?.isWeeklyResult != true, "Routine or anonymous outcome: " + text)
        }
        let actual = "已修复导出失败时进度条未消失的问题。"
        try check(excerpt("已更新说明。\n" + actual)?.preview == actual, "Select the specific change, not the preamble")
        for text in [actual, "已修復側欄收合時訊息位置不一致的問題。", "Fixed missing thumbnails for failed uploads.",
                     "Fixed a crash when copying a weekly review.", "Fixed lost selection when no projects matched.",
                     "已修复侧栏收起时，聊天区位置不一致的问题。", "已为项目增加筛选。", "已添加回顾中重复会话的过滤。",
                     "已整理下个月的复习计划。", "缩短了上传时的等待时间。", "已增加模拟数据。",
                     "公開ページの表記を修正しました。"] {
            try check(excerpt(text)?.isWeeklyResult == true, "Lost a fix that describes its symptom: " + text)
        }
        for text in ["Example:\n- Fixed the export menu.", "### Next steps\n- Fixed the export menu.",
                     "计划在周报里写入已完成的任务。", "## 计划\n1. 已修复丢失的数据。", "示例：\n已补齐项目筛选。", "例：\n公開画面を修正しました。",
                     "- [ ] Fixed the sidebar.", "已修复导出的问题，但仍需核对。", "请验证是否已经完成导出。"] {
            try check(excerpt(text)?.isWeeklyResult != true, "Promoted an example or open task: " + text)
        }
        let finding = "切换弹窗省略了判定规则。"
        let review = "已直接查看 build/Previews/ 下的全部 8 张离屏截图。\n1. **【高】" + finding + "**"
        try check(excerpt("已完成，课程网站已更新上线。")?.preview == "课程网站已更新上线。", "Remove the acknowledgement")
        try check(excerpt(review)?.preview == finding && excerpt(review)?.isWeeklyResult == false,
                  "Keep the finding instead of the review scope")
        let fix = "已修复设置页的间距。"
        try check(excerpt("Tests passed.\n另外几处也已调整。\n" + fix)?.preview == fix, "Prefer a concrete outcome")
        try check(excerpt("全部测试均通过。")?.isWeeklyResult != true, "A receipt is not a weekly accomplishment")
        try check(SessionReply.meaningfulTitle("Update") == nil && SessionReply.meaningfulTitle(title) == title,
                  "Suppress placeholder headings")
        for text in notDone + ["Did we fix this issue?", "已修复这个问题吗？", "尚未完成账号迁移。", "Fixed it.", "We updated the above.", "另外几处也已调整。", "已经优化并更新到你本机了。", "已完成并同步至 GitHub，提交为 abc1234。",
                     "刚才两个 DMG 是因为我把新包临时上传到了正式发布页。", "已直接查看全部 8 张离屏截图。",
                     "GitHub 自动生成的两个源码压缩包也已验证，仅包含核心项目，能够独立编译。"] {
            try check(excerpt(text)?.isWeeklyResult != true, "Non-specific weekly result: " + text)
        }
    }
}
