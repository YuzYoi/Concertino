import ConcertinoCore
import Foundation

/// Transient evidence for this turn. Never written to the group archive.
struct GroupHostObservation: Encodable, Sendable {
    let action: String
    let arguments: String?
    let result: String?
    let error: String?

    init(_ action: String, arguments: String? = nil, result: String? = nil, error: String? = nil) {
        self.action = action
        self.arguments = arguments
        self.result = result
        self.error = error
    }
}

/// Both providers request the same app operations. No host process inherits
/// a member's working directory, command line, conversation or MCP identity.
@MainActor enum GroupHostTools {
    typealias Call = GroupArrangement.HostCall
    typealias Authorized = @MainActor @Sendable () -> Bool
    private typealias Action = LocalCommand.Action
    private typealias Object = LocalCommand.Object

    // Keep discovery and help in sync with the live read-only interface.
    // Transcript lookups use a narrower, single-session reader in groups.
    private nonisolated static let queries = Action.allCases.filter { $0.isQuery && $0 != .read && $0 != .search }
    private nonisolated static let controls = Action.allCases.filter { !$0.isQuery }
    private nonisolated static let scopedQueries = [
        "members()": "Current group, conversation, host, roster, portraits and activity.",
        "reports(member,offset?)": "Published replies in this conversation from one numbered member, newest first. Offset counts replies.",
        "read(session,view?,offset?,limit?)": "One explicitly named conversation. Use view=latest_reply for the newest answer, otherwise read from offset. Offsets count characters.",
        "search(session,query,offset?,limit?)": "Visible messages matching query in one explicitly named conversation."
    ]

    nonisolated static let catalog: String = {
        func list(_ actions: [Action]) -> String {
            actions.map { $0.rawValue + "(" + $0.fields.joined(separator: ",") + ")" }.joined(separator: " ")
        }
        return """
        You have standing read-only access to Concertino. Whenever app facts would help, look them up yourself
        without asking permission, requesting a screenshot, or assigning a member. No special wording is required.
        Use fresh results over older statements. Never claim to have checked something without evidence.
        Read-only: \(list(queries)) \(scopedQueries.keys.sorted().joined(separator: " "))
        members refreshes activity, host and portraits. Use it for the full roster, including unnumbered members
        who cannot be assigned work. For missing details use reports with the member number
        for the latest reply shared here (offset 1 for the previous one). This never opens a private chat.
        projects, sessions and links locate work and session titles. Listing a session does not read its messages.
        Use usage for tokens/quota and timestamps, insights for recorded work, activity for app time, settings
        for preferences, status for the running app, network/profiles/nodes/rules/vps for live network details,
        logs for saved network events. Prefer the smallest relevant lookup. If asked what you can do, explain
        these capabilities and their limits briefly.
        Request up to four independent checks together with
        reply="", assignments=[], calls=[{"action":"usage","arguments":"{}"}]. arguments is a JSON object encoded
        as a string. Agents: codex, antigravity. Use help for exact options. Optional fields end with ?.
        For private read/search, use the unique name, alias or link explicitly requested in the current posts.
        Use read with view="latest_reply" for an original review. hasMore, incomplete or truncated means partial.
        file.read(path,offset?,limit?) requires the exact file named in these posts. No second confirmation.
        A portrait, earlier mention, quote or search result grants no access. Clarify only genuinely ambiguous targets.
        web.search(query) accepts a short PUBLIC topic copied exactly from the latest explicit online research
        request. Never include private data. Controls (only on explicit request, one alone): \(list(controls))
        Changes, tests and member work need separate confirmation. Never retry a change or use controls for a query.
        Keep internal errors, raw JSON and tool details out of the reply. State the concrete outcome in the user’s language.
        """
    }()

    nonisolated static func isOperation(_ call: Call) -> Bool {
        Action(rawValue: call.action)?.isQuery == false
    }

    nonisolated static func isSensitive(_ call: Call) -> Bool {
        ["web.search", "read", "search", "file.read"].contains(call.action)
    }

    static func check(_ calls: [Call], turn: GroupHostTurn, store: AppStore,
                      authorized: @escaping Authorized) async throws -> [GroupHostObservation] {
        try await withThrowingTaskGroup(of: (Int, GroupHostObservation).self) { group in
            for (index, call) in calls.enumerated() {
                group.addTask {
                    (index, try await check(call, turn: turn, store: store, authorized: authorized))
                }
            }
            var results: [(Int, GroupHostObservation)] = []
            for try await value in group { results.append(value) }
            return results.sorted { $0.0 < $1.0 }.map { $0.1 }
        }
    }

    static func check(_ call: Call, turn: GroupHostTurn, store: AppStore,
                      authorized: @escaping Authorized) async throws -> GroupHostObservation {
        guard authorized(), !Task.isCancelled else { throw CancellationError() }
        do {
            let data = try await invoke(call, turn: turn, store: store, authorized: authorized)
            guard authorized(), !Task.isCancelled else { throw CancellationError() }
            guard data.count <= 16_384 else {
                return GroupHostObservation(call.action, error: "Too large. Narrow the query or request a smaller page.")
            }
            return GroupHostObservation(call.action, arguments: call.arguments == "{}" ? nil : call.arguments,
                                        result: String(decoding: data, as: UTF8.self))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            guard authorized(), !Task.isCancelled else { throw CancellationError() }
            // Local errors can contain private paths or unsanitized labels.
            let reason: String
            switch call.action {
            case "read", "search", "file.read":
                reason = "Not read. Require a unique, accessible file or session explicitly requested by the user."
            case "web.search":
                reason = "No verified results. Use only a public phrase the user supplied."
            default:
                reason = isOperation(call) ? "Change not confirmed. Do not retry." : "Unavailable or invalid arguments."
            }
            return GroupHostObservation(String(call.action.prefix(96)), error: reason)
        }
    }

    private static func invoke(_ call: Call, turn: GroupHostTurn, store: AppStore,
                               authorized: @escaping Authorized) async throws -> Data {
        guard let fields = try JSONSerialization.jsonObject(with: Data(call.arguments.utf8)) as? Object,
              fields["action"] == nil, fields["request_id"] == nil else { throw GroupIssue.invalid }
        switch call.action {
        case "help":
            guard fields.isEmpty else { throw GroupIssue.invalid }
            func descriptions(_ actions: [Action]) -> [String: String] {
                Dictionary(uniqueKeysWithValues: actions.map { ($0.rawValue, $0.hint) })
            }
            return try LocalCommand.encode(["queries": descriptions(queries), "scoped_queries": scopedQueries,
                                            "controls": descriptions(controls)])
        case "members", "reports":
            guard let room = store.groups.room(turn.groupID), room.profile.host(in: turn.post.topic) == turn.host,
                  room.profile.discussionMembers == turn.roster else { throw GroupIssue.stale }
            if call.action == "members" {
                guard fields.isEmpty else { throw GroupIssue.invalid }
                let profile = room.profile
                let topic = profile.topics.first { $0.id == turn.post.topic }?.title ?? profile.mainConversationTitle(in: store.language)
                // The refreshed numbered seats come back with the observations.
                // Other members are visible in the roster but cannot be assigned.
                let others = profile.members.filter { member in !turn.roster.contains { $0.id == member.id } }
                let labels: [Object] = others.map { member in
                    ["name": member.alias, "role": member.role, "avatar": store.scoreTheme.portraitName(member.motif),
                     "participation": member.participation.rawValue, "canPropose": false]
                }
                return try LocalCommand.encode(["source": "members", "group": profile.title, "conversation": topic,
                                                "host": ["client": turn.host.agent.rawValue, "model": turn.host.model,
                                                         "effort": turn.host.effort], "other_members": labels])
            }
            guard let number = fields["member"] as? Int, number > 0, number <= turn.roster.count else {
                throw GroupIssue.invalid
            }
            let page = try page(fields, keys: ["member", "offset"])
            return try await sharedReport(room: room, turn: turn, member: turn.roster[number - 1], offset: page.offset)
        case "web.search":
            guard fields.count == 1, let query = fields["query"] as? String else { throw GroupIssue.invalid }
            return try await GroupHostWeb.search(query, posts: turn.posts)
        case "file.read":
            guard let path = fields["path"] as? String else { throw GroupIssue.invalid }
            let page = try page(fields, keys: ["path", "limit", "offset"])
            let live = Set(turn.sessions.map(\.id))
            let roots = turn.roster.filter { $0.standalone != true && live.contains($0.sessionID) }.map(\.directory)
            return try await file(path, page, turn.posts, roots)
        case "read", "search":
            guard let reference = fields["session"] as? String else { throw GroupIssue.invalid }
            let searching = call.action == "search"
            let query = fields["query"] as? String
            if searching {
                guard let query, query.utf8.count <= 512,
                      !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw GroupIssue.invalid }
            }
            guard fields["view"] == nil || fields["view"] as? String == "latest_reply" else { throw GroupIssue.invalid }
            let latest = !searching && (fields["view"] != nil || GroupHostSession.requestsLatestReply(in: turn.posts))
            let page = try page(fields, keys: searching ? ["session", "limit", "offset", "query"] :
                                    ["session", "limit", "offset", "view"], latestReply: latest)
            let candidate = try resolve(reference, turn: turn, store: store, latestReply: latest)
            let data = try await GroupHostSession.read(candidate, search: query, offset: page.offset, limit: page.limit,
                                                       latestReply: latest)
            guard try resolve(reference, turn: turn, store: store, latestReply: latest) == candidate else { throw GroupIssue.stale }
            return data
        default: break
        }
        guard let action = Action(rawValue: call.action), action != .search, action != .read else { throw GroupIssue.invalid }
        var args = fields
        args["action"] = action.rawValue
        if action == .open, let reference = fields["session"] as? String {
            args["session"] = try resolve(reference, turn: turn, store: store, opening: true).link.absoluteString
        }
        let command = try LocalCommand(args, generateID: true)
        if action.scope == .local {
            return try await store.hostQuery(command)
        }
        if action.scope == .navigate {
            guard navigates(command, posts: turn.posts, store: store) else { throw GroupIssue.invalid }
        }
        let needsNetwork = action != .status && (action.scope == .live || action.scope == .network)
        guard !needsNetwork || store.workspace.networkEnabled else { throw GroupIssue.unavailable }
        guard let control = store.groupControl, control.store === store else { throw GroupIssue.unavailable }
        let data = try await control.handle(command, origin: turn.host.agent.rawValue,
                                            connected: {
            !Task.isCancelled && authorized() && (!needsNetwork || store.workspace.networkEnabled)
        })
        guard action == .rules else { return data }
        return try sanitizedRules(data)
    }

    // Opening a window can take focus. A lookup, quotation or earlier exchange
    // never authorizes it. Session opens also need an explicit, unique reference.
    private static func navigates(_ command: LocalCommand, posts: [String], store: AppStore) -> Bool {
        guard let latest = posts.last else { return false }
        let text = latest.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let prefix = #"^(?:please +|请|請|麻烦|麻煩|帮我|幫我)?(?:open\b|go to\b|show me\b|打开|打開|切换到|切換到|跳到|前往)"#
        if command.action == .refresh {
            return text.range(of: #"^(?:please +|请|請|帮我|幫我)?(?:refresh|rescan|刷新|重新扫描|重新掃描)(?: *(?:the )?(?:library|records|sessions|本地记录|本地記錄|会话|會話|资料库|資料庫))?[。.！! ]*$|^(?:ライブラリ|記録)を更新(?:して)?[。！! ]*$"#,
                              options: .regularExpression) != nil
        }
        guard !text.contains("\n"), text.range(of: #"(?:不要|别再|別再|不必|不要再|取消|instead|don't|do not|やめて|ないで)"#,
                                              options: .regularExpression) == nil,
              text.range(of: prefix, options: .regularExpression) != nil ||
              text.hasSuffix("を開いて") || text.hasSuffix("を開いてください") else { return false }
        if command.target == "session" { return true }
        if command.target == "project", let path = command.project {
            let name = URL(fileURLWithPath: path).lastPathComponent.lowercased()
            let matches = store.tree.projects.filter { URL(fileURLWithPath: $0.path).lastPathComponent.lowercased() == name }
            return !name.isEmpty && text.contains(name) && matches.count == 1 && matches[0].path == path
        }
        let names = ["settings": ["设置", "設定"], "standalone": ["独立会话", "獨立會話", "独立した会話"],
                     "insights": ["洞察", "インサイト"], "proxy": ["代理", "网络", "網路", "プロキシ", "network"]]
        return ([command.target] + (names[command.target] ?? [])).contains { name in
            guard !name.isEmpty else { return false }
            let token = NSRegularExpression.escapedPattern(for: name)
            return text.range(of: "(?<![a-z0-9_])" + token + "(?![a-z0-9_])", options: .regularExpression) != nil
        }
    }

    private static func resolve(_ reference: String, turn: GroupHostTurn, store: AppStore,
                                opening: Bool = false, latestReply: Bool = false) throws -> Session {
        let sessions = store.sessionsByID.values.filter { store.workspace.enabledAgents.contains($0.agent) }
        let profile = store.groups.room(turn.groupID)?.profile
        // A host or a non-participating member can make a title ambiguous.
        // Their labels must not become new ways to grant a private lookup.
        func match(_ theme: ScoreTheme) throws -> Session {
            var reserved = profile?.hostMotif.map(theme.portraitLabels) ?? []
            for member in profile?.members ?? [] where !turn.roster.contains(where: { $0.id == member.id }) {
                reserved.append(member.alias)
                reserved += theme.portraitLabels(member.motif)
            }
            return try GroupHostSession.resolve(reference, posts: turn.posts, sessions: sessions, members: turn.roster,
                                                theme: theme, opening: opening, latestReply: latestReply, reservedLabels: reserved)
        }
        let target = try match(turn.theme)
        if store.scoreTheme != turn.theme {
            guard try match(store.scoreTheme) == target else { throw GroupIssue.stale }
        }
        return target
    }

    private nonisolated static func sharedReport(room: GroupRoom, turn: GroupHostTurn, member: GroupMember,
                                                 offset: Int) async throws -> Data {
        try Task.checkCancellation()
        let report = room.recall.sharedReport(in: room, for: turn, by: member, offset: offset)
        try Task.checkCancellation()
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return try encoder.encode(report.map { [$0] } ?? [])
    }

    private typealias Page = (offset: Int, limit: Int)

    private static func page(_ fields: Object, keys: Set<String>, latestReply: Bool = false) throws -> Page {
        guard Set(fields.keys).isSubset(of: keys) else { throw GroupIssue.invalid }
        func number(_ key: String, fallback: Int) throws -> Int {
            guard let field = fields[key] else { return fallback }
            guard let value = field as? Int else { throw GroupIssue.invalid }
            return value
        }
        let offset = try number("offset", fallback: 0), limit = try number("limit", fallback: latestReply ? 16_000 : 3000)
        guard (0...10_000_000).contains(offset), (1...(latestReply ? 16_000 : 4096)).contains(limit) else { throw GroupIssue.invalid }
        return (offset, limit)
    }

    private nonisolated static func file(_ path: String, _ page: Page, _ posts: [String],
                                         _ roots: [String]) async throws -> Data {
        try Task.checkCancellation()
        return try GroupHostFile.read(path: path, offset: page.offset, limit: page.limit, posts: posts, roots: roots)
    }

    private static func sanitizedRules(_ data: Data) throws -> Data {
        guard var result = try JSONSerialization.jsonObject(with: data) as? Object,
              var items = result["items"] as? [Object] else { throw GroupIssue.invalid }
        for index in items.indices {
            guard let text = items[index]["text"] as? String else { throw GroupIssue.invalid }
            if ["PROCESS-PATH", "IN-USER", "INUSER,", "UID,", "/USERS/", "/HOME/", "://", "TOKEN=", "PASSWORD="]
                .contains(where: text.uppercased().contains) {
                items[index]["text"] = "[private]"
            }
        }
        result["items"] = items
        return try LocalCommand.encode(result)
    }
}
