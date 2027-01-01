import ConcertinoCore
import Darwin
import Foundation

/// Only a current human request can authorize one private conversation. A
/// suggested name, an earlier answer or the host's own lookup is not consent.
enum GroupHostSession {
    private enum Failure: Error { case unavailable }

    static func resolve(_ reference: String, posts: [String], sessions: [Session],
                        members: [GroupMember], theme: ScoreTheme, opening: Bool = false,
                        latestReply: Bool = false, reservedLabels: [String] = []) throws -> Session {
        let key = normalized(reference)
        guard !key.isEmpty, reference.utf8.count <= 1024, posts.count <= GroupHostTurn.batchLimit,
              !key.contains(where: { $0.isNewline }), !key.contains("§"), !key.contains("¤")
        else { throw Failure.unavailable }

        let direct = sessions.filter { identifiers($0).contains(key) }
        let explicit = !direct.isEmpty
        let matches: [Session]
        let memberName: Bool
        if explicit {
            matches = direct
            memberName = false
        } else {
            guard !key.contains("://"), !key.hasPrefix("codex/"), !key.hasPrefix("antigravity/"),
                  key != normalized(Session.untitledTitle) else { throw Failure.unavailable }
            let alias = key.hasPrefix("@") ? String(key.dropFirst()) : key
            let named = members.filter { normalized($0.alias) == alias }
            guard named.count <= 1 else { throw Failure.unavailable }
            memberName = !named.isEmpty
            matches = sessions.filter { session in
                normalized(session.title) == key || named.contains { $0.matches(session) }
            }
            if let member = named.first, !matches.contains(where: { member.matches($0) }) {
                throw Failure.unavailable
            }
        }
        guard matches.count == 1, let session = matches.first, visible(session) else { throw Failure.unavailable }

        // A portrait can make a private title ambiguous, never authorize one.
        // Keep explicit IDs and links available as unambiguous alternatives.
        if !explicit {
            let name = key.hasPrefix("@") ? String(key.dropFirst()) : key
            guard !reservedLabels.contains(where: { normalized($0) == name }),
                  !members.contains(where: { member in
                member.sessionID != session.id && theme.portraitLabels(member.motif).contains { normalized($0) == name }
            }) else { throw Failure.unavailable }
        }

        let uniqueUUID = sessions.lazy.filter { $0.uuid == session.uuid }.prefix(2).count == 1
        let ids = identifiers(session).filter { $0 != session.uuid || uniqueUUID }
        let names = explicit ? [] : [key]
        let fileName = found(#"(?:[/\\]|\.[a-z0-9]{1,12}$|^~)"#, key)
        let unclear = key.count == 1 || found(#"^(?:我的|你的|他的|她的|所有|全部|默认|目前|当前|最近|最新|之前|刚才|上个|上一个|all|the|your|my|this|latest|previous)$"#, key)
        var granted = false
        for post in opening ? posts.suffix(1) : posts[...] {
            guard post.utf8.count <= 64_000, !post.contains("§"), !post.contains("¤"),
                  !post.unicodeScalars.contains(where: { $0.properties.isBidiControl || $0.value == 0x200b })
            else { throw Failure.unavailable }
            let raw = normalized(post)
            if GroupHostIntent.isReported(raw) || GroupHostIntent.isWithdrawn(raw) {
                granted = false
                continue
            }
            if found(negative, raw) || GroupHostIntent.isCorrection(raw) { granted = false }
            // Do not interpret commands inside a transcript, example or code block.
            if found(#"(?:\x60{3}|~~~|(?:^|\n)\s*>|(?:引用|示例|转发|轉發|原文|转述|example|quote|transcript|forwarded message)[:：\s]|<[/!a-z])"#, raw) {
                granted = false
                continue
            }
            var text = raw
            let hasLink = found(#"://|(?:codex|antigravity)/|[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}"#, raw)
            // A request for the reviews of named client sessions grants only
            // their latest replies. It cannot be used to scan or open a chat.
            if !opening, !hasLink, let requested = replyTitles(in: raw) {
                let title = normalized(session.title)
                guard latestReply, requested.agent == session.agent, title != normalized(Session.untitledTitle),
                      let alternatives = requested.names[title] else {
                    granted = false
                    continue
                }
                granted = !reservedLabels.contains(where: { alternatives.contains(normalized($0)) }) &&
                    !sessions.contains { $0.id != session.id && alternatives.contains(normalized($0.title)) } &&
                    !members.contains { member in
                        member.sessionID != session.id && (alternatives.contains(normalized(member.alias)) ||
                            theme.portraitLabels(member.motif).contains { alternatives.contains(normalized($0)) })
                    }
                continue
            }
            let targets = hasLink ? ids : names
            for target in targets.sorted(by: { $0.count > $1.count }) {
                let start = found(#"^[a-z0-9_]"#, target) ? #"(?<![a-z0-9_])"# : ""
                let end = found(#"[a-z0-9_]$"#, target) ? #"(?![a-z0-9_])"# : ""
                text = text.replacingOccurrences(of: start + NSRegularExpression.escapedPattern(for: target) + end,
                                                 with: "§", options: .regularExpression)
            }
            if hasLink, found(#"§[?#/]"#, text) { throw Failure.unavailable }
            text = text.replacingOccurrences(of: #"\[[^\]\n]*\]\(§\)"#, with: "§", options: .regularExpression)
            // Only an exact quoted name is data usable as the object of a
            // command. Mask the rest before splitting sentences.
            text = quoted.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text),
                                                     withTemplate: "¤$1¤")
            if found(#"["“「」『』《》\x60]"#, text) { throw Failure.unavailable }
            if hasLink { granted = false }
            for part in text.split(whereSeparator: { "。；;，,\n".contains($0) }) {
                let clause = part.trimmingCharacters(in: .whitespaces)
                if found(negative, clause) {
                    if clause.contains("§") || found(revocation, clause) { granted = false }
                    continue
                }
                if found(replacement, clause) || GroupHostIntent.isCorrection(clause) { granted = false }
                guard clause.contains("§"), clause.utf8.count <= 4096 else { continue }
                let tagged = memberName && (clause.contains("@§") || key.hasPrefix("@"))
                let standalone = hasLink || (!fileName && (clause.contains("¤§¤") || tagged))
                let alias = memberName && !fileName && (key.count > 1 || clause.contains("只读"))
                if unclear && !standalone && !(alias && clause.contains("只读")) { continue }
                if permits(clause, opening: opening, standalone: standalone, alias: alias) { granted = true }
            }
        }
        guard granted else { throw Failure.unavailable }
        return session
    }

    // Require a complete request, an explicit client, and exact title boundaries.
    // Never split a loose mention, an attributed quotation, or a search result.
    private static let replyRequests = [
        #"^(?:不[对對][，,] *)?(?:然后|然後)?(?:你|请|請|帮我|幫我|麻烦|麻煩|再|也|改为|改為|改成|改|只){0,5} *(?:看看|看|查看|查阅|查閱|读|讀|对比|對比|总结|總結|汇总|彙總)(?:一下|下)? *(codex|antigravity) *(?:里|裡|中)?的? *(?:会话|會話)? *(.+?) *的 *(?:最新|最后|最後)?(?:一条|一條)?(?:审查意见|審查意見|审查报告|審查報告|回复|回覆|报告|報告)[。.!！?？]?$"#,
        #"^(?:please )?(?:read|check|compare|summari[sz]e|look at) (?:the )?(?:latest |last )?(?:reviews?|replies|reply|reports?) (?:from|in) (codex|antigravity) (?:sessions? )?(.+?)[.!?]?$"#,
        #"^(codex|antigravity) *の *(?:セッション *)?(.+?) *の(?:最新の)?(?:レビュー|返信|報告)を(?:見て|読んで|比較して|まとめて)(?:ください)?[。！？]?$"#
    ].map { try! NSRegularExpression(pattern: $0) }

    /// Choose a narrower default for a bare read call. This never authorizes the source.
    static func requestsLatestReply(in posts: [String]) -> Bool {
        posts.contains { replyTitles(in: normalized($0)) != nil }
    }

    private static func replyTitles(in post: String) -> (agent: Agent, names: [String: Set<String>])? {
        guard !GroupHostIntent.isReported(post), !GroupHostIntent.isWithdrawn(post) else { return nil }
        // A separate final paragraph may follow unrelated questions. Do not
        // interpret quoted instructions or a continuation of an earlier refusal.
        let text: String
        if let boundary = post.range(of: "\n\n", options: .backwards) {
            let prefix = String(post[..<boundary.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let last = prefix.last, "。？！?!.".contains(last),
                  !found(#"["“”「」『』《》<>]|转述|轉述|示例|例如|引用|\b(?:example|quote|transcript)\b"#, prefix),
                  !found(negative, prefix.replacingOccurrences(of: #"(?:不需要|无需|無需|不用)(?:再)?(?:询问|詢問|征求|徵求)(?:用户|用戶|我)"#,
                                                               with: "", options: .regularExpression))
            else { return nil }
            text = normalized(String(post[boundary.upperBound...]))
        } else {
            text = post
        }
        guard text.utf8.count <= 2048, !text.contains(where: \.isNewline), !found(negative, text) else { return nil }
        for pattern in replyRequests {
            guard let result = pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let client = Range(result.range(at: 1), in: text), let list = Range(result.range(at: 2), in: text),
                  let agent = Agent(rawValue: String(text[client])) else { continue }
            guard let names = replyNames(normalized(String(text[list]))) else { return nil }
            return (agent, names)
        }
        return nil
    }

    private static let separator = try! NSRegularExpression(pattern: #" +(?:and|和|与|與|と) +|、"#)

    // In "A and B and C", "A and B" might itself be a title. Check every
    // contiguous spelling containing each name, leaving C usable on its own.
    private static func replyNames(_ list: String) -> [String: Set<String>]? {
        let separators = separator.matches(in: list, range: NSRange(list.startIndex..., in: list))
        guard separators.count < 4 else { return nil }
        var ranges: [Range<String.Index>] = []
        var start = list.startIndex
        for match in separators {
            guard let range = Range(match.range, in: list) else { return nil }
            ranges.append(start..<range.lowerBound)
            start = range.upperBound
        }
        ranges.append(start..<list.endIndex)
        let names = ranges.map { normalized(String(list[$0])) }
        guard names.allSatisfy({ $0.count > 1 && !found(#"[^\p{L}\p{N}_. -]"#, $0) }) else { return nil }
        var alternatives: [String: Set<String>] = [:]
        for i in ranges.indices {
            for j in i..<ranges.count {
                let span = normalized(String(list[ranges[i].lowerBound..<ranges[j].upperBound]))
                for key in names[i...j] { alternatives[key, default: []].insert(span) }
            }
        }
        return alternatives
    }

    private static func visible(_ session: Session) -> Bool {
        UUID(uuidString: session.uuid)?.uuidString.lowercased() == session.uuid &&
            SessionFilter(includesAntigravityCLI: true).matches(session)
    }

    private static func identifiers(_ session: Session) -> [String] {
        var names = [session.id, session.uuid, "concertino://session/" + session.id]
        if session.agent == .codex { names.append("codex://threads/" + session.uuid) }
        return names
    }

    private static func normalized(_ value: String) -> String {
        let lower = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard lower.contains("  ") || lower.contains("\t") else { return lower }
        return lower.replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
    }

    private static func found(_ pattern: String, _ value: String) -> Bool {
        value.range(of: pattern, options: .regularExpression) != nil
    }

    private static let quoted = try! NSRegularExpression(pattern:
        #"(?:["“‘「『《\x60]|(?<![a-z])')\s*(?:(§)|[^"”’」』》\x60'\n]*)\s*["”’」』》\x60']"#)
    private static let negative = #"(?:不(?:用|必|许|准|要|能|可|看|再|需要|读|去|搜|查|读取|访问|允许|授权|想|同意|准许)|別|别|禁止|拒绝|撤[回销]|取消|忽略|算了|停[止下]|勿|無需|无需|不讀|やめ|ないで|取り消し|キャンセル|\b(?:no|not|never[ ]?mind|withdraw|never|stop|cancel|ignore|without|don't|don’t|revoke)\b)"#
    private static let revocation = #"(?:上(?:一|面)?[条條个個文]|[这那][个条]|它|刚才|剛才|之前|前面|任何|所有|全部|先别|取消|撤[回销]|算了|(?:别|別|不要|不用|不必|不准|无需)(?:再)?(?:读|看|查|搜|读取|读了|看了|查了|搜了|读取了|了)?[。.!！]*$|やめ|取り消し|キャンセル|\b(?:that|it|previous|any|anything|all|never[ ]?mind|withdraw|stop|cancel|ignore|revoke)\b)"#
    private static let replacement = #"(?:只(?:读|讀|看|查|搜|要)|改(?:为|為|成|读|看|查)|换成|換成|\b(?:only|instead|actually)\b)"#
    private static let chat = #"(?:私聊|私信|会话|會話|对话|對話|聊天|谈话|談話|セッション|チャット|(?:private )?(?:chat|thread|conversation|session|transcript))(?:记录|記錄|消息|訊息|内容|內容|历史|歷史| history| messages)?"#

    private static func permits(_ text: String, opening: Bool, standalone: Bool, alias: Bool) -> Bool {
        guard !found(#"(?:文件|文档|网页|網頁|公开搜索|公开资料|全网|网站|忙吗|空闲|工作中|状态|狀態|在线|\b(?:web|website|file|document|online|busy|status|available|idle)\b)"#, text)
        else { return false }
        let target = #"(?:[＠@]?§|¤§¤)"#
        let start = #"^(?:(?:请|請|麻烦|麻煩|帮我|幫我|只|改为|改成|please |only |can you |could you ) *){0,4}"#
        let end = #"(?: *[。.!！?？])?$"#
        let noun = chat
        let possessive = #"(?: *的? *(?:最近|之前|最后)? *|['’]s +)"#
        let addressed = "(?:" + noun + " *(?:[:：] *)?" + target + "|" + target + possessive + noun + ")"
        let subject = standalone ? "(?:" + addressed + "|" + target + ")" : addressed
        if opening {
            return found(start + #"(?:打开|打開|前往|切换到|切換到|跳到|open |go to |show me ) *(?:the )?"# + "(?:" + addressed + "|" + target + ")" + end, text)
                || found("^" + subject + "を開いて(?:ください)?" + end, text)
        }
        let strong = #"(?:阅读|閱讀|读取|讀取|读|讀|翻阅|查阅|总结|總結|read |summari[sz]e )"#
        let check = #"(?:查看|看看|看|查找|查|搜|搜索|检索|檢索|核对|分析|search |check |review |look at |find )"#
        let verb = "(?:" + strong + "|" + check + ") *(?:一下|下|一眼|the |my )? *"
        let detail = #"(?: *(?:里|裡|中|内|內|的)? *(?:(?:最近|最后)?(?:说了什么|聊了什么|提到过什么)|(?:搜|查找|搜索|检索|查一下|找一下|search |for |about ).{1,512}))?"#
        if found(start + verb + "(?:我和|与|和|跟|with )? *" + subject + detail + end, text) { return true }
        if alias, found(start + #"(?:读|读取|閱讀|阅读|讀|讀取|read ) *(?:一下|下)? *"# + target + end, text) { return true }
        if found(start + "(?:在|从|從|到|search in |search ) *" + subject +
                 " *(?:里|裡|内|中)? *(?:搜|找|查|検索|search |for ).{1,512}" + end, text) { return true }
        return found(start + subject + "(?:里|中)?(?:聊了什么|说了什么|を読んで|を検索して)(?:ください)?" + end, text)
    }

    private struct Passage: Encodable {
        let messageIndex: Int
        let role: String
        let characterOffset: Int
        let text: String
    }

    private struct Page: Encodable {
        let offset: Int
        let nextOffset: Int
        let hasMore: Bool
        let incomplete: Bool
        let totalMessages: Int
        let messages: [Passage]
    }

    nonisolated static func read(_ session: Session, search: String?, offset: Int, limit: Int,
                                 latestReply: Bool = false) async throws -> Data {
        let defaults = SessionLinks.preferences
        func enabled() -> Set<Agent> { WorkspacePreferences.load(from: defaults).enabledAgents }
        let data = try await read(session, search: search, offset: offset, limit: limit, latestReply: latestReply,
                                  home: FileManager.default.homeDirectoryForCurrentUser,
                                  codexHome: LocalIndex.codexDirectory(), enabled: enabled())
        guard enabled().contains(session.agent) else { throw Failure.unavailable }
        return data
    }

    // Tests supply isolated homes. Never discover a replacement transcript
    // by searching the library when the selected source is missing.
    nonisolated static func read(_ session: Session, search: String?, offset: Int, limit: Int, latestReply: Bool = false,
                                 home: URL, codexHome: URL, enabled: Set<Agent>) async throws -> Data {
        do {
            try Task.checkCancellation()
            guard enabled.contains(session.agent), visible(session), !session.isCodexCLI, (0...10_000_000).contains(offset),
                  !latestReply || search == nil, (1...(latestReply ? 16_000 : 4096)).contains(limit),
                  search.map({ $0.utf8.count <= 512 &&
                      !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) ?? true,
                  validSource(session, home: home, codexHome: codexHome),
                  let before = TranscriptVersion(session) else { throw Failure.unavailable }
            let source = try SessionLinkReader.currentSource(for: session, home: home, codexHome: codexHome)
            guard visible(source), source.title == session.title, source.isProjectless == session.isProjectless,
                  source.isCodexCLI == session.isCodexCLI, source.isAntigravityCLI == session.isAntigravityCLI,
                  source.codexDirectory == session.codexDirectory else { throw Failure.unavailable }
            try Task.checkCancellation()
            let messages: [Message], incomplete: Bool
            switch source.agent {
            case .codex:
                (messages, incomplete) = try source.codexMessageSlice()
            case .antigravity:
                (messages, incomplete) = try source.antigravityMessageSlice()
            }
            let result = try page(messages, search: search, offset: offset, limit: limit, incomplete: incomplete,
                                  latestReply: latestReply)
            // Archive and rename events can land in the catalog without
            // touching the transcript itself. Check both before returning.
            try Task.checkCancellation()
            guard validSource(source, home: home, codexHome: codexHome),
                  try SessionLinkReader.currentSource(for: source, home: home, codexHome: codexHome) == source,
                  before == TranscriptVersion(source)
            else { throw Failure.unavailable }
            return result
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw Failure.unavailable
        }
    }

    private static func validSource(_ session: Session, home: URL, codexHome: URL) -> Bool {
        let file = session.sourceFile
        guard file.isFileURL, file.host?.isEmpty != false, file.standardizedFileURL.path == file.path,
              !file.pathComponents.contains("..") else { return false }
        let roots: [URL]
        if session.agent == .codex {
            guard file.pathExtension == "jsonl" else { return false }
            roots = [codexHome.appendingPathComponent("sessions")]
        } else {
            guard file.lastPathComponent == session.uuid + ".db" else { return false }
            roots = ["antigravity", "antigravity-cli"].map { home.appendingPathComponent(".gemini/" + $0 + "/conversations") }
        }
        guard roots.contains(where: { root in
            guard file.path.hasPrefix(root.path + "/") else { return false }
            let anchor = session.agent == .codex ? codexHome : home
            let expected = anchor.resolvingSymlinksInPath().path + file.path.dropFirst(anchor.path.count)
            return file.resolvingSymlinksInPath().path == expected
        }) else { return false }
        for suffix in session.agent == .codex ? [""] : ["", "-wal", "-shm", "-journal"] {
            var info = stat()
            if lstat(file.path + suffix, &info) != 0 {
                guard !suffix.isEmpty, errno == ENOENT else { return false }
                continue
            }
            guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1, info.st_uid == geteuid(),
                  info.st_flags & UInt32(SF_DATALESS) == 0 else { return false }
        }
        return true
    }

    // Character offsets refer to the same concatenated visible messages as
    // read_session. Search narrows that stream to matching messages only.
    private static func page(_ messages: [Message], search: String?, offset: Int, limit: Int,
                             incomplete: Bool, latestReply: Bool) throws -> Data {
        let terms = search.map { Set(MessageQuery($0).terms) } ?? []
        guard search == nil || (1...32).contains(terms.count) else { throw Failure.unavailable }
        var rows: [Passage] = []
        var position = 0, copied = 0, bytes = 0, more = false
        // For a requested answer, spend the page on that one reply, never the
        // preceding prompts. Offsets in this view are relative to the reply.
        let selected = latestReply ? messages.lastIndex(where: { !$0.isUser && !$0.isDelegatedTask }) : nil
        let indices = latestReply ? (selected.map { $0..<($0 + 1) } ?? 0..<0) : messages.indices
        let byteLimit = latestReply ? 15_872 : 12_288
        for index in indices {
            try Task.checkCancellation()
            let message = messages[index]
            let text = ResponseAnnotations.removingMemoryFooter(message.displayText) ?? message.displayText
            guard !text.isEmpty, !message.isDelegatedTask, !text.hasPrefix("<environment_context>"),
                  !text.hasPrefix("# AGENTS.md instructions"), !text.hasPrefix("<subagent_notification>"),
                  terms.allSatisfy({ text.range(of: $0, options: MessageQuery.options)?.isEmpty == false })
            else { continue }
            let count = text.count
            defer { position += count }
            guard position + count > offset else { continue }
            guard copied < limit, rows.count < 32 else { more = true; break }
            let start = max(0, offset - position)
            let first = text.index(text.startIndex, offsetBy: start)
            var end = first
            while copied < limit, end < text.endIndex {
                let next = text.index(after: end)
                let cost = text[end..<next].utf8.reduce(0) { $0 + ($1 < 32 ? 6 : ($1 == 34 || $1 == 92 ? 2 : 1)) }
                guard bytes + cost <= byteLimit else { break }
                bytes += cost
                copied += 1
                end = next
            }
            if first < end {
                rows.append(Passage(messageIndex: index, role: message.isUser ? "user" : "assistant",
                                    characterOffset: start, text: String(text[first..<end])))
            }
            if end < text.endIndex { more = true; break }
        }
        guard position >= offset, !more || copied > 0 else { throw Failure.unavailable }
        let page = Page(offset: offset, nextOffset: offset + copied, hasMore: more, incomplete: incomplete,
                        totalMessages: messages.count, messages: rows)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let output = try encoder.encode(page)
        guard output.count <= 16_384 else { throw Failure.unavailable }
        return output
    }
}
