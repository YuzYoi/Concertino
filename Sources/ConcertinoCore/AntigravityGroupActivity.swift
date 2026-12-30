import Darwin
import Foundation

extension GroupSessionActivity {
    /// Only the desktop summary is evidence of current activity. A CLI mirror
    /// can veto an identity or archive conflict, never supply a newer status.
    static func antigravity(_ sessions: [Session], root: URL, now: Date) -> [String: GroupSessionActivity] {
        let members = sessions.filter { $0.agent == .antigravity }
        var result = Dictionary(members.map { ($0.id, Self.unavailable) }, uniquingKeysWith: { first, _ in first })
        var targets: [String: Session] = [:]
        for (id, copies) in Dictionary(grouping: members, by: { $0.uuid.lowercased() }) {
            guard let session = copies.first, let directory = session.roots.first,
                  session.parentSessionID == nil, session.supportsGroupReply(in: directory),
                  copies.dropFirst().allSatisfy({ $0 == session }) else { continue }
            // The library may display a more complete mirror. Neither file is
            // opened by this reader, but its identity must still match.
            let sources = [AntigravitySource.Origin.desktop, .cli].map {
                AntigravitySource.nativeBody(for: $0, conversation: id, at: root).path
            }
            guard session.sourceFile.isFileURL, sources.contains(session.sourceFile.path) else { continue }
            targets[id] = session
        }
        guard !targets.isEmpty, !Task.isCancelled else { return result }

        do {
            let desktop = try AGActivityIndex.read(root, targets: targets, mirror: false, now: now)
            let cli = root.deletingLastPathComponent().appendingPathComponent("antigravity-cli")
            let mirror = try AGActivityIndex.read(cli, targets: targets, mirror: true, now: now)
            for (id, status) in desktop where mirror[id] == nil {
                if let session = targets[id] { result[session.id] = status }
            }
        } catch {
            // No wait, retries or transcript fallback when an index is busy or unreadable.
        }
        return result
    }
}

private enum AGActivityIndex {
    typealias Activity = GroupSessionActivity

    static func read(_ directory: URL, targets: [String: Session], mirror: Bool, now: Date) throws -> [String: Activity] {
        let file = directory.appendingPathComponent("conversation_summaries.db")
        if mirror && access(file.path, F_OK) != 0 && errno == ENOENT { return [:] }
        let db = try ReadDatabase(file, waitIfBusy: false)
        let columns = try db.columns("conversation_summaries")
        guard columns.contains("conversation_id") else { throw SourceError.unavailable("Missing conversation index.") }

        // Only canonical UUIDs make it here. Query all members once, without
        // selecting title, preview, raw_summary, search text or any transcript.
        let ids = targets.keys.map { "'\($0)'" }.joined(separator: ",")
        let filter = "conversation_id COLLATE NOCASE IN (\(ids))"
        let archived: String
        if columns.contains("archived") {
            archived = "COALESCE(CAST(archived AS TEXT), '') != '0'"
        } else if try db.columns("conversations_fts").contains("archived") {
            archived = """
                conversation_id COLLATE NOCASE IN
                    (SELECT conversation_id FROM conversations_fts WHERE \(filter)
                     AND COALESCE(CAST(archived AS TEXT), '') != '0')
                """
        } else {
            // Older clients have neither archive column. The group roster
            // has already excluded archived and child sessions.
            archived = "0"
        }
        func field(_ name: String) -> String { columns.contains(name) ? name : "NULL" }
        let state = mirror ? "NULL, NULL, NULL" :
            "\(field("status")), \(field("not_fully_idle")), \(field("last_modified_time"))"
        let sql = """
            SELECT conversation_id, \(field("project_id")), \(field("parent_conversation_id")),
                   \(field("source")), \(field("app_data_dir")), \(field("workspace_uris")), \(archived),
                   \(state)
            FROM conversation_summaries WHERE \(filter)
            """
        var seen: Set<String> = []
        var found: [String: Activity] = [:]
        try db.rows(sql) { row in
            let id = row.string(0).lowercased()
            guard let session = targets[id] else { return }
            let origin = AntigravitySource.Origin(source: row.string(3), dataDirectory: row.string(4))
            guard seen.insert(id).inserted, row.number(6) == 0, row.string(2).isEmpty,
                  row.string(1) == session.projectID, origin != .cli, mirror || origin == .desktop,
                  matches(row.string(5), session: session) else {
                found[id] = .unavailable
                return
            }
            if !mirror {
                found[id] = activity(row.string(7), busy: row.string(8), timestamp: row.string(9), now: now)
            }
        }
        return found
    }

    private static func matches(_ value: String, session: Session) -> Bool {
        // Empty workspaces use the indexed project's roots, not the process
        // directory. An explicit workspace must still match the saved roots.
        guard !value.isEmpty else { return true }
        let paths = (try? JSONDecoder().decode([String].self, from: Data(value.utf8))) ?? [value]
        if paths.isEmpty { return true }
        // Compare the index values without probing potentially remote folders.
        let roots = paths.compactMap(IndexedPath.absolute)
        return roots.count == paths.count && Set(roots) == Set(session.roots)
    }

    private static func activity(_ status: String, busy: String, timestamp: String, now: Date) -> Activity {
        let state: Activity
        switch (status, busy) {
        case ("CASCADE_RUN_STATUS_IDLE", "0"): return .idle
        case ("CASCADE_RUN_STATUS_IDLE", "1"): state = .syncing
        case ("CASCADE_RUN_STATUS_RUNNING", _): state = .running
        default: return .unavailable
        }
        // last_modified_time is not a required heartbeat for a resting conversation.
        guard let date = modified(timestamp) else { return .stale }
        let age = now.timeIntervalSince(date)
        guard age >= -1 else { return .unavailable }
        return age > Activity.staleInterval ? .stale : state
    }

    private static func modified(_ value: String) -> Date? {
        if let seconds = Double(value), seconds.isFinite {
            return Date(timeIntervalSince1970: seconds >= 100_000_000_000 ? seconds / 1000 : seconds)
        }
        var date = value
        if date.count > 10 {
            let separator = date.index(date.startIndex, offsetBy: 10)
            if date[separator] == " " { date.replaceSubrange(separator...separator, with: "T") }
            // SQLite datetime('now') is UTC with no explicit zone suffix.
            if date.count == 19 { date += "Z" }
        }
        return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(date))
            ?? (try? Date.ISO8601FormatStyle().parse(date))
    }
}
