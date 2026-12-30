import Darwin
import Foundation

extension GroupSessionActivity {
    /// A local observation, never a resume. Only the writer knows about live approval and input requests.
    static func codex(_ sessions: [Session], root: URL, now: Date) -> [String: GroupSessionActivity] {
        let codex = sessions.filter { $0.agent == .codex }
        var result = Dictionary(codex.map { ($0.id, Self.unavailable) }, uniquingKeysWith: { first, _ in first })
        // Check every copy before narrowing the set. A stale copy outside the native
        // sessions tree must veto its matching ID, not quietly disappear from the group.
        let prefix = root.path + "/sessions/"
        let targets = Dictionary(grouping: codex, by: \.id).values.compactMap { copies -> (Session, String)? in
            guard let session = copies.first, copies.dropFirst().allSatisfy({ $0 == session }),
                  session.sourceFile.isFileURL, session.sourceFile.host?.isEmpty != false,
                  session.sourceFile.pathExtension == "jsonl", session.sourceFile.path.hasPrefix(prefix),
                  !session.sourceFile.pathComponents.contains(".."), session.parentSessionID == nil,
                  let directory = session.replyDirectory(), session.supportsGroupReply(in: directory) else { return nil }
            return (session, directory)
        }
        guard !targets.isEmpty, !Task.isCancelled, let reader = try? CodexActivityIndex(root: root) else { return result }
        for (session, directory) in targets {
            if Task.isCancelled { break }
            result[session.id] = (try? reader.activity(session, directory: directory, now: now)) ?? .unavailable
        }
        return result
    }
}

private struct CodexActivityIndex {
    private let root: URL
    private let state, history: ReadDatabase
    private let identity: String
    private let latest: String

    init?(root: URL) throws {
        let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [])
        func newest(_ prefix: String) -> URL? {
            files.compactMap { file -> (UInt, URL)? in
                let name = file.lastPathComponent
                guard name.hasPrefix(prefix), name.hasSuffix(".sqlite"),
                      let version = UInt(name.dropFirst(prefix.count).dropLast(7)) else { return nil }
                return (version, file)
            }.max { $0.0 < $1.0 }?.1
        }
        // A busy or unrecognized current index must not fall back to a stale pre-migration copy.
        guard let stateFile = newest("state_"), let historyFile = newest("thread_history_") else { return nil }
        self.root = root
        state = try ReadDatabase(stateFile, waitIfBusy: false)
        history = try ReadDatabase(historyFile, waitIfBusy: false)
        let threads = try state.columns("threads")
        let turns = try history.columns("thread_turns")
        let projection = try history.columns("thread_history_projection_state")
        guard threads.isSuperset(of: ["id", "source", "archived", "rollout_path", "cwd"]),
              turns.isSuperset(of: ["thread_id", "rollout_ordinal", "turn_id", "status"]),
              projection.isSuperset(of: ["thread_id", "next_rollout_byte_offset"]) else { return nil }
        let project = threads.contains("project_id") ? "project_id" : "NULL"
        var filters = [
            "archived = 0",
            #"source IN ('vscode','desktop','{"custom":"atlas"}','{"custom":"chatgpt"}')"#
        ]
        if threads.contains("archived_at") { filters.append("archived_at IS NULL") }
        if threads.contains("thread_source") { filters.append("COALESCE(thread_source, '') IN ('','user')") }
        if threads.contains("attached_thread_parent_id") { filters.append("COALESCE(attached_thread_parent_id, '') = ''") }
        if try state.columns("thread_spawn_edges").contains("child_thread_id") {
            filters.append("NOT EXISTS (SELECT 1 FROM thread_spawn_edges WHERE child_thread_id = threads.id)")
        }
        identity = "SELECT rollout_path, cwd, \(project), " + filters.joined(separator: " AND ") + " FROM threads"
        let start = turns.contains("started_at") ? "COALESCE(t.started_at, 0)" : "0"
        let end = turns.contains("completed_at") ? "COALESCE(t.completed_at, 0)" : "0"
        let next = projection.contains("next_rollout_ordinal") ? "p.next_rollout_ordinal" : "NULL"
        latest = """
            SELECT t.status, p.next_rollout_byte_offset, t.rollout_ordinal, \(next), \(start), \(end), length(t.turn_id)
            FROM thread_turns AS t JOIN thread_history_projection_state AS p ON t.thread_id = p.thread_id
            """
    }

    func activity(_ session: Session, directory: String, now: Date) throws -> GroupSessionActivity {
        // Only a canonical UUID can enter either query. Never resolve a path supplied solely by the database.
        let id = session.uuid
        var rows = 0, matches = false
        try state.rows(identity + " WHERE id = '\(id)' LIMIT 2") { row in
            rows += 1
            let value = row.string(0)
            let path = value.hasPrefix("/") ? value : root.path + "/" + value
            matches = row.number(3) == 1 && path == session.sourceFile.path && path.hasPrefix(root.path + "/")
                && !path.contains("/../") && !path.contains("/archived_sessions/")
                && row.string(1) == directory && row.string(2) == (session.codexProjectID ?? "")
        }
        guard rows == 1, matches else { return .unavailable }
        var result: GroupSessionActivity = .unavailable
        var latestOrdinal: Int64?
        let query = latest + " WHERE t.thread_id = '\(id)' ORDER BY t.rollout_ordinal DESC LIMIT 2"
        try history.rows(query) { row in
            // Older schemas may not guarantee a unique position within a thread.
            if let latestOrdinal {
                if row.number(2) >= latestOrdinal { result = .unavailable }
                return
            }
            latestOrdinal = row.number(2)
            var info = stat()
            guard row.number(6) > 0, let ordinal = Int64(row.string(2)), ordinal >= 0,
                  let offset = Int64(row.string(1)), offset >= 0,
                  row.string(3).isEmpty || row.number(3) > ordinal,
                  lstat(session.sourceFile.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_size > 0, offset <= info.st_size else { return }
            // A turn can run for hours. Use the last native write, never its start or a title edit.
            let age = now.timeIntervalSince1970 - TimeInterval(info.st_mtimespec.tv_sec)
            guard age >= -1 else { return }
            let stale = age > GroupSessionActivity.staleInterval
            guard offset == info.st_size else {
                result = stale ? .stale : .syncing
                return
            }
            guard let start = Int64(row.string(4)), let end = Int64(row.string(5)),
                  start >= 0, end >= 0, end == 0 || end >= start,
                  TimeInterval(max(start, end)) <= now.timeIntervalSince1970 + 1 else { return }
            switch row.string(0) {
            case "inProgress" where end == 0: result = stale ? .stale : .running
            case "completed": result = .completed
            case "interrupted": result = .stopped
            case "failed": result = .failed
            default: break
            }
        }
        return result
    }
}
