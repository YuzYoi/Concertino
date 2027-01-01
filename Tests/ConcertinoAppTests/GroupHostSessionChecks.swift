import Foundation
import SQLite3
@testable import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

enum GroupHostSessionChecks {
    static func run() async throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            .resolvingSymlinksInPath()
        let root = home.appendingPathComponent(".codex", isDirectory: true)
        let folder = root.appendingPathComponent("sessions", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: home) }

        func make(_ title: String) -> Session {
            let uuid = UUID().uuidString.lowercased()
            return Session(agent: .codex, uuid: uuid, title: title, roots: [home.path], updated: Date(),
                           archived: false, isChild: false, isSideChat: false, projectID: nil,
                           sourceFile: folder.appendingPathComponent(uuid + ".jsonl"), codexDirectory: home.path)
        }
        let dev = make("Alpha Dev"), other = make("UI Review")
        let roster = [GroupMember(session: dev, directory: home.path, alias: "开发", role: "", motif: 0,
                                  participation: .smart, joinedAfter: 0)]
        let sessions = [dev, other, make("进度"), make("README.md"), make("甲"), make("我"), make("最近")]
        func resolve(_ reference: String, _ posts: [String], extra: [Session] = [],
                     opening: Bool = false) -> String? {
            let match = try? GroupHostSession.resolve(reference, posts: posts, sessions: sessions + extra,
                                                      members: roster, theme: .mystery, opening: opening)
            return match?.id
        }
        for (ref, text) in [
            ("Alpha Dev", "帮我读取会话「Alpha Dev」"), ("开发", "请查看开发的私聊"),
            ("@开发", "读取 @开发 的聊天记录"), ("Alpha Dev", "read private chat Alpha Dev"),
            ("Alpha Dev", "在「Alpha Dev」会话中找图标"), (dev.id, "请读 \(dev.link.absoluteString)"),
            (dev.uuid, "请看 \(dev.uuid)"), (dev.link.absoluteString, "请看 [UI Review](\(dev.link.absoluteString))"),
            (dev.id, "read session codex://threads/\(dev.uuid)"), ("开发", "只读开发，不读 UI Review")
        ] {
            try expect(resolve(ref, [text]) == dev.id, "A precise private-chat request must resolve: \(text)")
        }
        try expect(resolve("UI Review", ["打开 UI Review"], opening: true) == other.id,
                   "Opening a precise thread requires a separate explicit navigation command")
        try expect(resolve("甲", ["请读私聊「甲」"]) != nil &&
                   resolve("README.md", ["请读会话「README.md」"]) != nil,
                   "Explicit private-chat titles still work when short or file-shaped")
        let short = [dev, other].enumerated().map { offset, session in
            GroupMember(session: session, directory: home.path, alias: offset == 0 ? "A" : "B",
                        role: "", motif: offset, participation: .smart, joinedAfter: 0)
        }
        func shortAlias(_ ref: String, _ text: String) -> String? {
            let match = try? GroupHostSession.resolve(ref, posts: [text], sessions: sessions, members: short, theme: .music)
            return match?.id
        }
        try expect(shortAlias("A", "只读 A，不读 B") == dev.id && shortAlias("B", "只读 A，不读 B") == nil &&
                   shortAlias("A", "read @A") == dev.id && shortAlias("A", "read @Allen") == nil,
                   "Short member aliases require an explicit reference, not a partial word")
        try expect(resolve("Alpha Dev", ["读取 Alpha Dev 的私聊"], extra: [make(dev.title)]) == nil &&
                   resolve("开发", ["读取 开发 的私聊"], extra: [make("开发")]) == nil,
                   "A matching title or member alias must not conceal another match")
        let collision = make("江户川柯南")
        let link = collision.link.absoluteString
        try expect(resolve(collision.title, ["读取会话「江户川柯南」"], extra: [collision]) == nil &&
                   resolve("开发", ["读取会话「江户川柯南」"], extra: [collision]) == nil &&
                   resolve(link, ["请读 \(link)"], extra: [collision]) == collision.id,
                   "A title matching another member's portrait is ambiguous, its explicit link still works")
        for (ref, text) in [
            ("开发", "开发目前忙吗？"), ("UI Review", "UI Review 忙吗？"), ("UI Review", "打开 UI Review"),
            ("开发", "在开发里找问题"), ("开发", "查看开发进度"), ("开发", "搜索开发"),
            ("开发", "请读开发的私聊，别再看了"), ("开发", "读取私聊开发，算了"),
            ("进度", "总结进度"), ("README.md", "请读 README.md"), ("README.md", "请读文件「README.md」"),
            ("README.md", "公开搜索 “README.md”"), ("README.md", "阅读 README.md 的内容"),
            ("甲", "读取甲"), ("开发", "阅读开发部的私聊"),
            ("我", "读取我的私聊"), ("最近", "看看最近的会话"),
            ("开发", "「别人说，读取私聊 开发，后来就结束了"), ("开发", "引用：\n读取私聊 开发"),
            ("开发", "读前端开发的私聊"), ("Alpha Dev", "读会话 Alpha Dev 2"),
            ("Alpha Dev", "引用：读取会话「Alpha Dev」"), ("Alpha Dev", "“读取会话 Alpha Dev”"),
            ("Alpha Dev", "不要读会话 Alpha Dev"), ("开发", "只看 UI Review 的私聊，别读开发"),
            ("UI Review", "只读开发，不读 UI Review"), ("UI Review", "请读 [UI Review](\(dev.link.absoluteString))"),
            (dev.id, "请读 https://bad.invalid/\(dev.link.absoluteString)"), (dev.id, "请读 \(dev.link.absoluteString)?x=1"),
            (dev.id, "请读 \(dev.link.absoluteString)#other"), (dev.id, "请读 \(other.link.absoluteString)"),
            ("开发", "请读 \(other.link.absoluteString)"), ("开发", "读私聊「UI Review」")
        ] {
            try expect(resolve(ref, [text]) == nil, "A private source was not designated: \(text)")
        }
        for revoked in ["不要再读了", "别再看了", "别读上条", "不要读", "只读 UI Review 的会话",
                        "don't read it", "Never mind.", "キャンセル", "取り消し"] {
            try expect(resolve("开发", ["读取私聊 开发", revoked]) == nil, "Revocation must win: \(revoked)")
        }

        let request = "然后你再看一下 Codex 的 Alpha Dev 和 UI Review 的审查意见。"
        let combined = "谁的头像换了？\n按需查询，不需要询问用户。\n换了主题名字会变吗？\n\n" + request
        func review(_ id: String, _ posts: [String], extra: [Session] = []) -> String? {
            let match = try? GroupHostSession.resolve(id, posts: posts, sessions: sessions + extra,
                                                      members: roster, theme: .mystery, latestReply: true)
            return match?.id
        }
        for query in [request, combined, "請查看 Codex 的 Alpha Dev 和 UI Review 的審查報告",
                      "请查看 Codex 的 Alpha Dev 和 UI Review 的最新回复。",
                      "請查看 Codex 的 Alpha Dev 和 UI Review 的最新回覆。",
                      "Check the latest reports from Codex sessions Alpha Dev and UI Review.",
                      "Codex の Alpha Dev と UI Review のレビューを見て"] {
            try expect(GroupHostSession.requestsLatestReply(in: [query]) && review(dev.title, [query]) == dev.id &&
                       review(other.link.absoluteString, [query]) == other.id,
                       "Read both requested answers by name or resolved link")
        }
        try expect(resolve(dev.title, [request]) == nil && resolve(other.title, [request], opening: true) == nil &&
                   review(dev.title, [request], extra: [make(dev.title)]) == nil && review("进度", [request]) == nil &&
                   review(dev.title, [request], extra: [make("Alpha Dev 和 UI Review")]) == nil,
                   "A review request allows neither a full transcript, navigation, an ambiguous name nor an unrelated session")
        let hostName = try? GroupHostSession.resolve(dev.link.absoluteString, posts: [request], sessions: sessions,
                                                    members: roster, theme: .mystery, latestReply: true, reservedLabels: [dev.title])
        try expect(hostName == nil, "A resolved URI cannot disambiguate a title that is also a host portrait")
        let qa = make("QA"), third = make("Test")
        let list = "查看 Codex 的 Alpha Dev 和 UI Review 和 QA 的报告。"
        let overlap = [qa, make("Alpha Dev 和 UI Review")]
        try expect(review(dev.title, [list], extra: overlap) == nil &&
                   review(other.title, [list], extra: overlap) == nil &&
                   review(qa.title, [list], extra: overlap) == qa.id &&
                   review(qa.title, [list], extra: [qa, make("UI Review 和 QA")]) == nil,
                   "Reject ambiguous spans of a list without hiding the other exact titles")
        let four = "Check the latest replies from Codex sessions Alpha Dev and UI Review and QA and Test."
        let five = String(four.dropLast()) + " and Another."
        try expect(review(third.title, [four], extra: [qa, third]) == third.id &&
                   review(dev.title, [five], extra: [qa, third, make("Another")]) == nil,
                   "Accept four named reports but do not silently take a subset of five")
        for attribution in ["他是这样说的。", "她這樣寫道。", "客户说：", "原文如下：", "请翻译以下内容。", "请解释下面这条消息：",
                             "客户问我：", "客户告诉我：", "他問我：", "客户发来以下内容：", "客戶發來這段文字：",
                             "She asked me:", "He told us:", "They sent me the following message:",
                             "She wrote this.", "Please translate:", "He asked:", "彼はこう言った。", "彼に言われた："] {
            let quoted = attribution + "\n\n" + request
            try expect(!GroupHostSession.requestsLatestReply(in: [quoted]) && review(dev.title, [quoted]) == nil &&
                       resolve(dev.title, [attribution + "\n请读会话 Alpha Dev"]) == nil,
                       "A reported command does not grant a chat or its latest reply")
        }
        for withdrawal in ["先暂停一下", "不对，我要看 QA 的报告", "撤銷", "我说错了，是 QA", "应该是 QA",
                           "前一条作废", "不查了", "请忽略上一条", "discard that", "skip it",
                             "先等等", "等一下", "Please forget that.", "Hold off.", "ちょっと待って",
                             "Please disregard my previous message.", "Scratch that.", "取り消して"] {
            try expect(review(dev.title, [request, withdrawal]) == nil &&
                       resolve(dev.title, ["请读会话 Alpha Dev", withdrawal]) == nil,
                       "Do not reuse an outdated designation: \(withdrawal)")
        }
        let changed = [request, "请改为查看 Codex 的 QA 的报告。"]
        try expect(review(dev.title, changed, extra: [qa]) == nil && review(qa.title, changed, extra: [qa]) == qa.id &&
                   review(dev.title, [request, "停止", request]) == dev.id,
                   "An explicit new request can replace or follow a withdrawn request")
        for posts in [[request, "算了"], [request, "只看 UI Review 的私聊"], ["引用：" + request], ["“" + request + "”"],
                      ["引用一段话。\n\n" + request], ["请不要读。\n\n" + request], ["示例：\n\n" + request],
                      [request + "\n\n撤回"], [combined, "取消"], ["请问用户说的是不是这句话：\n\n" + request],
                      ["不要查看 Codex 的 Alpha Dev 的报告"], ["查看 Antigravity 的 Alpha Dev 的审查意见"],
                      ["查看 Codex 的 Alpha Dev 2 的报告"], ["Alpha Dev 忙吗？"]] {
            try expect(review(dev.link.absoluteString, posts) == nil, "Do not infer access from \(posts)")
        }

        func write(_ session: Session, body: String, at url: URL? = nil, preceding: Int = 0) throws {
            var data = Data()
            func append(_ type: String, _ payload: [String: String]) throws {
                data.append(try JSONSerialization.data(withJSONObject: ["type": type, "payload": payload]))
                data.append(10)
            }
            try append("session_meta", ["id": session.uuid, "source": "vscode", "cwd": home.path])
            for index in 0..<preceding {
                try append("event_msg", ["type": "user_message", "message": "Older row #\(index)."])
            }
            try append("event_msg", ["type": "user_message", "message": body])
            try append("response_item", ["type": "function_call_output", "output": "PRIVATE_TOOL_OUTPUT"])
            try append("event_msg", ["type": "agent_message", "message": "改好图标了"])
            try data.write(to: url ?? session.sourceFile)
        }
        try write(dev, body: "请👩🏽‍💻看看")
        try write(other, body: "UNRELATED")
        let selected = try SessionLinkReader.currentSource(for: dev, home: home, codexHome: root)
        struct Page: Decodable {
            struct Row: Decodable { let role: String, text: String; let characterOffset: Int }
            let nextOffset: Int, hasMore: Bool, incomplete: Bool, messages: [Row]
        }
        func read(_ search: String? = nil, offset: Int = 0, limit: Int = 4096,
                  enabled: Set<Agent> = [.codex], source: Session? = nil) async throws -> Page {
            let data = try await GroupHostSession.read(source ?? selected, search: search, offset: offset, limit: limit,
                                                       home: home, codexHome: root, enabled: enabled)
            let text = String(decoding: data, as: UTF8.self)
            try expect(data.count <= 16_384 && !text.contains("PRIVATE_TOOL_OUTPUT") &&
                       !text.contains("UNRELATED") && !text.contains(home.path) && !text.contains(dev.uuid),
                       "Only bounded visible text from the requested thread may leave the reader")
            return try JSONDecoder().decode(Page.self, from: data)
        }
        let first = try await read(limit: 2), next = try await read(offset: first.nextOffset)
        try expect(first.messages.map(\.text) == ["请👩🏽‍💻"] && first.nextOffset == 2 && first.hasMore &&
                   !first.incomplete && next.messages.map(\.text) == ["看看", "改好图标了"] &&
                   next.messages.first?.characterOffset == 2 && !next.hasMore,
                   "Paging preserves grapheme boundaries and message identity")
        let matches = try await read("图标 改好")
        try expect(matches.messages.map(\.role) == ["assistant"] && matches.messages.map(\.text) == ["改好图标了"],
                   "Search is restricted to matching visible messages")
        let latestData = try await GroupHostSession.read(selected, search: nil, offset: 0, limit: 16_000, latestReply: true,
                                                          home: home, codexHome: root, enabled: [.codex])
        let latest = try JSONDecoder().decode(Page.self, from: latestData)
        try expect(!latest.hasMore && latest.messages.map(\.text) == ["改好图标了"],
                   "Latest Codex result includes the requested answer and no preceding prompt or tool event")
        for term in ["UNRELATED", "PRIVATE_TOOL_OUTPUT", dev.uuid] {
            try expect(try await read(term).messages.isEmpty, "Metadata and other sessions are not searchable")
        }
        var renamed = selected
        renamed.title = "Changed"
        let invalid = [try? await read("", limit: 1), try? await read(offset: -1), try? await read(limit: 0),
                       try? await read(limit: 4097), try? await read(enabled: []), try? await read(source: renamed)]
        try expect(invalid.allSatisfy { $0 == nil }, "Reject disabled, changed and invalid requests")
        try write(dev, body: String(repeating: "👩🏽‍💻", count: 3400))
        let bounded = try await read()
        try expect(bounded.hasMore && (1..<3400).contains(bounded.nextOffset), "Enforce encoded-byte and character limits")
        try write(dev, body: "Recent", preceding: 140)
        let earlier = try await read("#0.")
        try expect(earlier.incomplete && earlier.messages.isEmpty && !earlier.hasMore,
                   "A search miss inside a truncated tail is not a claim about the complete transcript")
        let extra = folder.appendingPathComponent("duplicate.jsonl")
        try fm.linkItem(at: dev.sourceFile, to: extra)
        try expect((try? await read()) == nil, "A hard-linked private source is not authorized")
        try fm.removeItem(at: extra)
        try write(other, body: "WRONG_ID", at: dev.sourceFile)
        try expect((try? await read()) == nil, "A changed transcript identity is never readable")
        try fm.removeItem(at: dev.sourceFile)
        try fm.createSymbolicLink(at: dev.sourceFile, withDestinationURL: other.sourceFile)
        try expect((try? await read()) == nil, "A symlink must not redirect a read")
        try await antigravity(home: home)
    }

    private static func antigravity(home: URL) async throws {
        let root = home.appendingPathComponent(".gemini/antigravity")
        let id = UUID().uuidString.lowercased(), project = UUID().uuidString.lowercased()
        let db = root.appendingPathComponent("conversation_summaries.db")
        let file = root.appendingPathComponent("conversations/\(id).db")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        func execute(_ sql: String, at url: URL) throws {
            var handle: OpaquePointer?
            defer { sqlite3_close(handle) }
            guard sqlite3_open(url.path, &handle) == SQLITE_OK, let handle,
                  sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
                throw AppCheckFailure("Antigravity read fixture")
            }
        }
        try execute("""
            CREATE TABLE conversation_summaries(conversation_id, title, last_modified_time, project_id,
                                                workspace_uris, app_data_dir, archived);
            INSERT INTO conversation_summaries VALUES ('\(id)', 'Design', 0, '\(project)', '[]', 'antigravity', 0);
            """, at: db)
        // Two visible native steps and one ignored tool event.
        try execute("""
            CREATE TABLE steps(idx INTEGER, step_payload BLOB);
            INSERT INTO steps VALUES (1, X'9A01070A055265616479'), (2, X'0A0648494444454E'), (3, X'A201060A04446F6E65');
            """, at: file)
        let selected = Session(agent: .antigravity, uuid: id, title: "Design", roots: [home.path], updated: Date(),
                               archived: false, isChild: false, isSideChat: false, projectID: project,
                               sourceFile: file, antigravityOrigin: .desktop)
        func selectedResult() async throws -> String {
            let bytes = try await GroupHostSession.read(selected, search: "done", offset: 0, limit: 500,
                                                        home: home, codexHome: home.appendingPathComponent(".codex"),
                                                        enabled: [.antigravity])
            return String(decoding: bytes, as: UTF8.self)
        }
        let result = try await selectedResult()
        try expect(result.contains("Done") && !result.contains("Ready") && !result.contains("HIDDEN"),
                   "Search reads only the selected Antigravity transcript")
        // A large database may contain only a handful of visible messages.
        // The latest reply here also exceeds the ordinary 4,096-character page.
        let review = "START" + String(repeating: "审", count: 4_500) + "END"
        func length(_ count: Int) -> [UInt8] { [UInt8(count % 128) | 0x80, UInt8(count / 128)] }
        let body = [UInt8(10)] + length(review.utf8.count) + Array(review.utf8)
        let payload = ([0xA2, 0x01] + length(body.count) + body).map { String(format: "%02x", $0) }.joined()
        try execute("""
            CREATE TABLE unrelated(data BLOB);
            INSERT INTO unrelated VALUES(zeroblob(9000000));
            INSERT INTO steps VALUES (4, X'\(payload)'), (5, X'0A0648494444454E'), (6, X'9A01070A055265616479');
            """, at: file)
        func latest() async throws -> Data {
            try await GroupHostSession.read(selected, search: nil, offset: 0, limit: 16_000, latestReply: true,
                                            home: home, codexHome: home.appendingPathComponent(".codex"), enabled: [.antigravity])
        }
        let response = try await latest()
        let raw = String(decoding: response, as: UTF8.self)
        try expect(response.count <= 16_384 && raw.contains(review) && raw.contains(#""hasMore":false"#) &&
                   raw.contains(#""incomplete":false"#) && !["Ready", "HIDDEN", "Done"].contains(where: raw.contains),
                   "A large database should yield one complete latest answer without unrelated messages")
        try execute("INSERT INTO steps VALUES (0, zeroblob(8388609))", at: file)
        let bounded = String(decoding: try await latest(), as: UTF8.self)
        try expect(bounded.contains(review) && bounded.contains(#""incomplete":true"#),
                   "A bounded tail must retain the newest answer and disclose omitted older steps")
        try execute("UPDATE conversation_summaries SET archived = 1", at: db)
        try expect((try? await selectedResult()) == nil, "Stop reading when a selected session becomes archived")
        try expect((try? await latest()) == nil, "The latest-reply path must also revalidate the source")
    }
}
