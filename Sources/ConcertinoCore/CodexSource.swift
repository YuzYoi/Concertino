import CZstd
import Darwin
import Foundation
import zlib

private let metaMarker = Data("session_meta".utf8)

private extension Data {
    func containsMarker(_ marker: StaticString) -> Bool {
        withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return false }
            return memmem(base, bytes.count, marker.utf8Start, marker.utf8CodeUnitCount) != nil
        }
    }
}

private final class TimestampReader {
    private let iso = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private lazy var fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private lazy var whole = ISO8601DateFormatter()

    func read(_ string: String) -> Date? {
        if string.utf8.count == 24, string.hasSuffix("Z"), let date = try? iso.parse(string) {
            // Keep the same epoch-millisecond rounding as existing event caches.
            return Date(timeIntervalSince1970: (date.timeIntervalSince1970 * 1000).rounded() / 1000)
        }
        return fractional.date(from: string) ?? whole.date(from: string)
    }
}

// Reads one JSONL record at a time, including Codex's compressed archives.
// Returning false lets the metadata reader stop immediately after the header.
private func readLines(_ url: URL, prepare: ((Int32) -> Void)? = nil, _ visit: (Data) throws -> Bool) throws {
    let file = open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
    guard file >= 0 else { throw SourceError.unavailable("The session file could not be opened.") }
    defer { close(file) }
    var info = stat()
    guard fstat(file, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
        throw SourceError.unavailable("The session file is not a regular file.")
    }
    if url.pathExtension == "zst" {
        guard let reader = CZstdOpen(file) else { throw SourceError.unavailable("Cannot decode the compressed session.") }
        defer { CZstdClose(reader) }
        try readJSONLines({ CZstdRead(reader, $0, $1) }, visit)
    } else {
        prepare?(file)
        try readJSONLines({ buffer, capacity in
            var count: Int
            repeat { count = Darwin.read(file, buffer, capacity) } while count < 0 && errno == EINTR
            return count
        }, visit)
    }
}

private func readJSONLines(_ read: (UnsafeMutableRawPointer, Int) -> Int, _ visit: (Data) throws -> Bool) throws {
    let maximum = 64 * 1024 * 1024
    let chunkSize = 64 * 1024
    var buffer = Data(count: chunkSize)
    // Keep a partial line at the front. Grow only for a long record, and never
    // search its previous chunks again. The buffer always has at least 64 KiB.
    var filled = 0
    while true {
        if filled == buffer.count { buffer.count = min(buffer.count * 2, maximum + 1) }
        let count = buffer.withUnsafeMutableBytes {
            read($0.baseAddress! + filled, min(chunkSize, $0.count - filled))
        }
        guard count >= 0 else { throw SourceError.unavailable("Reading the session file was interrupted.") }
        if count == 0 {
            if filled > 0 { _ = try visit(buffer.prefix(filled)) }
            return
        }
        let end = filled + count
        guard end <= maximum else { throw SourceError.unavailable("A session record is too large to read.") }
        var start = 0, search = filled
        while let newline = buffer.withUnsafeBytes({ bytes -> Int? in
            guard let base = bytes.baseAddress, let match = memchr(base + search, 10, end - search) else { return nil }
            return base.distance(to: UnsafeRawPointer(match))
        }) {
            if try !visit(buffer[start...newline]) { return }
            start = newline + 1
            search = start
        }
        filled = end - start
        if start > 0, filled > 0 {
            buffer.withUnsafeMutableBytes { bytes in
                _ = memmove(bytes.baseAddress!, bytes.baseAddress! + start, filled)
            }
        }
    }
}

struct SourceIndex {
    var sessions: [Session] = []
    var registered: Set<String> = []
    var projectNames: [String: Set<String>] = [:]
    var projectIDs: [String: Set<String>] = [:]
    var issues: [String] = []
    var available = false
    var usageIndexIncomplete = false

    mutating func reportUnreadableRecords() {
        usageIndexIncomplete = true
        let issue = "Some session files could not be read."
        if !issues.contains(issue) { issues.append(issue) }
    }
}

extension Session {
    /// Recheck the indexed file immediately before using it as a destination
    /// or workspace reference. Never read the reference conversation's body.
    public func verifyCodexTranscriptIdentity() throws {
        guard agent == .codex else { return }
        try CodexSource.validate(CodexSource.metadata(in: sourceFile), for: self)
    }

    /// For an explicitly selected original conversation only. IDs are local to this excerpt.
    public func codexMessageSlice() throws -> (messages: [Message], incomplete: Bool) {
        try CodexSource.messageSlice(in: self)
    }
}

enum CodexSource {
    // Both direct session links and full scans must agree across schema migrations.
    // All SQL identifiers below are constants, never names supplied by the index.
    private struct Threads {
        let query: String
        let hasParent: Bool
        init(_ db: ReadDatabase) throws {
            let columns = try db.columns("threads")
            func field(_ name: String, or fallback: String = "''") -> String {
                columns.contains(name) ? name : fallback
            }
            func milliseconds(_ name: String) -> String {
                let precise = name + "_ms"
                guard columns.contains(precise) else { return name + " * 1000" }
                return columns.contains(name) ? "COALESCE(\(precise), \(name) * 1000)" : precise
            }
            let title = field("title")
            let name = columns.contains("name") ? "COALESCE(NULLIF(name, ''), \(title))" : title
            hasParent = columns.contains("attached_thread_parent_id")
            let edges = try db.columns("thread_spawn_edges")
            let parent = edges.isSuperset(of: ["child_thread_id", "parent_thread_id"])
                ? """
                    (SELECT CASE WHEN count(*) = 0 THEN '' WHEN min(e.parent_thread_id) = max(e.parent_thread_id)
                        THEN min(e.parent_thread_id) ELSE 'ambiguous' END
                     FROM thread_spawn_edges e WHERE e.child_thread_id = threads.id)
                    """ : "''"
            let projection = ["id", name, field("cwd"), milliseconds("created_at"), milliseconds("updated_at"),
                              "rollout_path", field("archived", or: "0"), "source", field("thread_source"),
                              field("project_id"), field("attached_thread_parent_id"), parent, field("agent_nickname"),
                              field("model"), field("reasoning_effort"), field("collaboration_mode_kind"), field("service_tier")]
            query = "SELECT " + projection.joined(separator: ", ") + " FROM threads"
        }
    }

    // Attached side chats and forks are not agent spawns. Only trust native
    // edges or the structured spawn field, never text in a prompt or title.
    private static func identity(_ session: Session, cwd: String?, project: String, source: Any?, row: Row? = nil) -> Session {
        var result = session
        let edge = row?.string(11) ?? ""
        let nickname = row?.string(12) ?? ""
        if let row {
            result.recordedReply = RecordedReplySettings(model: row.string(13), effort: row.string(14),
                                                         mode: row.string(15), speed: row.string(16))
        }
        result.codexDirectory = cwd
        result.codexProjectID = project.isEmpty ? nil : project
        guard !session.isSideChat, session.isChild || !edge.isEmpty else { return result }
        result.isChild = true
        var data = source as? [String: Any]
        if let raw = source as? String, raw.contains("thread_spawn") {
            data = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any]
        }
        let spawn = (data?["subagent"] as? [String: Any])?["thread_spawn"] as? [String: Any]
        let parent = spawn?["parent_thread_id"] as? String
        let parents = [edge, parent ?? ""].filter { !$0.isEmpty }
        let ids = parents.compactMap { UUID(uuidString: $0)?.uuidString.lowercased() }
        if ids.count == parents.count, Set(ids).count == 1, let id = ids.first, id != session.uuid {
            result.parentSessionID = "codex/" + id
        }
        let name = nickname.isEmpty ? (spawn?["agent_nickname"] as? String ?? "") : nickname
        if !name.isEmpty { result.agentNickname = String(name.prefix(80)) }
        return result
    }

    private static func stateDatabase(in files: [URL]) -> URL? {
        files.compactMap { url -> (Int, URL)? in
            let name = url.lastPathComponent
            guard name.hasPrefix("state_"), name.hasSuffix(".sqlite"),
                  let n = Int(name.dropFirst(6).dropLast(7)), n >= 0 else { return nil }
            return (n, url)
        }.max { $0.0 < $1.0 }?.1
    }

    // A relative rollout path belongs to the data directory, never to the
    // current working directory of the GUI or the MCP client.
    private static func rollout(_ path: String, at root: URL) -> (file: URL, exists: Bool)? {
        guard !path.isEmpty, !path.utf8.contains(0) else { return nil }
        let file: URL
        if path.hasPrefix("/") {
            // A stale database row is not consent to inspect unrelated user files.
            if IndexedPath.metadataOnly(path) {
                guard path.hasPrefix(root.path + "/"), !path.split(separator: "/").contains("..") else { return nil }
            }
            file = URL(fileURLWithPath: path, isDirectory: false)
        } else {
            guard !path.split(separator: "/").contains("..") else { return nil }
            file = root.appendingPathComponent(path, isDirectory: false).standardizedFileURL
        }
        let fm = FileManager.default
        let exists = fm.fileExists(atPath: file.path)
        if !exists, file.pathExtension == "jsonl", fm.fileExists(atPath: file.path + ".zst") {
            return (file.appendingPathExtension("zst"), true)
        }
        return (file, exists)
    }

    static func session(uuid rawUUID: String, at root: URL, matching file: URL? = nil) -> Session? {
        guard let uuid = UUID(uuidString: rawUUID) else { return nil }
        let result = index(at: root, conversation: uuid, fallbackFile: file)
        guard result.sessions.count == 1, let match = result.sessions.first,
              file == nil || (match.sourceFile == file && result.issues.isEmpty) else { return nil }
        return match
    }

    /// With no project identity, require the native index and the rollout's
    /// own header to agree on both the thread and its process directory.
    static func standaloneSession(_ uuid: String, at root: URL, directory: String, file: URL) throws -> Session {
        var isDirectory: ObjCBool = false
        guard let current = session(uuid: uuid, at: root), current.isProjectless, current.sourceFile == file,
              current.supportsGroupReply(in: directory), canonicalRoot(directory) == directory,
              FileManager.default.fileExists(atPath: directory, isDirectory: &isDirectory), isDirectory.boolValue,
              let meta = try? metadata(in: file),
              (meta["id"] as? String)?.lowercased() == uuid,
              (meta["cwd"] as? String).flatMap(IndexedPath.root) == directory,
              (meta["project_id"] as? String ?? "").isEmpty, meta["attached_thread"] as? Bool != true,
              !["subagent", "voice_chat", "guardian_review"].contains(meta["thread_source"] as? String ?? ""),
              !(meta["source"] is [String: Any]), !["cli", "exec"].contains(meta["source"] as? String ?? "")
        else { throw ConversationTurn.OriginalIssue.changed }
        return current
    }

    static func index(at root: URL, conversation: UUID? = nil, fallbackFile: URL? = nil) -> SourceIndex {
        var index = SourceIndex()
        let lookup = conversation?.uuidString.lowercased()
        let fm = FileManager.default
        let stateData = try? Data(contentsOf: root.appendingPathComponent(".codex-global-state.json"))
        let desktopState = stateData.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        let projectless = Set((desktopState["projectless-thread-ids"] as? [String] ?? []).map { $0.lowercased() })
        let dbs: [URL]
        do {
            dbs = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        } catch {
            let failure = error as NSError
            if failure.domain != NSCocoaErrorDomain || ![NSFileReadNoSuchFileError, NSFileNoSuchFileError].contains(failure.code) {
                index.reportUnreadableRecords()
            }
            return index
        }
        let state = stateDatabase(in: dbs)
        var indexed: Set<String> = []
        var indexedFiles: Set<String> = []
        var resolvedRoots: [String: String] = [:]
        func resolve(_ path: String) -> String? {
            if let known = resolvedRoots[path] { return known }
            let value = IndexedPath.root(path)
            resolvedRoots[path] = value
            return value
        }
        var missingRollouts: [String: Int] = [:]
        var hasProjectRegistry = false
        var projectPaths: [String: [String]] = [:]
        let legacyProjects = desktopState["local-projects"] as? [String: [String: Any]]
        let legacyPaths = legacyProjects?.mapValues { ($0["rootPaths"] as? [String] ?? []).compactMap(IndexedPath.root) } ?? [:]
        if let order = desktopState["project-order"] as? [String], legacyProjects != nil {
            for id in order {
                projectPaths[id] = legacyPaths[id]
            }
            index.registered = Set(projectPaths.values.joined())
            for (id, paths) in projectPaths {
                if let name = legacyProjects?[id]?["name"] as? String, !name.isEmpty {
                    for path in paths { index.projectNames[path, default: []].insert(name) }
                }
            }
        } else {
            index.registered = Set((desktopState["electron-saved-workspace-roots"] as? [String] ?? []).compactMap(IndexedPath.root))
        }
        let assignments = desktopState["thread-project-assignments"] as? [String: [String: Any]] ?? [:]
        let migrations = desktopState["app-server-project-id-by-legacy-project-id-by-host"] as? [String: [String: String]]
        let migratedIDs = migrations?["local:" + root.path] ?? [:]
        func enclosingRoot(_ cwd: String, in roots: Set<String>) -> String? {
            roots.filter { cwd == $0 || cwd.hasPrefix($0 == "/" ? "/" : $0 + "/") }
                .max { $0.count < $1.count }
        }
        func sessionRoots(_ id: String, project: String, cwd: String?) -> [String] {
            if !project.isEmpty, hasProjectRegistry || !projectPaths.isEmpty { return projectPaths[project] ?? [] }
            guard let assigned = assignments[id]?["projectId"] as? String, !assigned.isEmpty else {
                return cwd.map { [enclosingRoot($0, in: index.registered) ?? $0] } ?? []
            }
            if let paths = projectPaths[assigned] ?? migratedIDs[assigned].flatMap({ projectPaths[$0] }) {
                return paths
            }
            // A migrated ID may have retired even though the assigned folder is still registered.
            let remaining = Set(legacyPaths[assigned] ?? []).intersection(index.registered)
            if remaining.count <= 1 { return Array(remaining) }
            if let sameProject = projectPaths.values.first(where: { Set($0) == remaining }) { return sameProject }
            // The old project was split. A working directory can distinguish only its surviving roots.
            return cwd.flatMap { enclosingRoot($0, in: remaining) }.map { [$0] } ?? []
        }
        func isChat(_ id: String, cwd: String?, project: String, kind: String, header: () -> [String: Any]?) -> Bool {
            guard project.isEmpty, kind != "voice_chat", assignments[id]?["projectId"] as? String == nil else { return false }
            if let cwd, enclosingRoot(cwd, in: index.registered) != nil { return false }
            if !hasProjectRegistry && projectless.contains(id) {
                return !kind.isEmpty || header()?["thread_source"] as? String != "voice_chat"
            }
            // The desktop creates <workspace>/<date>/<chat> and records the workspace
            // itself as a runtime root. The workspace can be outside Documents/Codex.
            guard let cwd else { return false }
            let day = URL(fileURLWithPath: cwd, isDirectory: true).deletingLastPathComponent()
            guard day.lastPathComponent.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}$"#, options: .regularExpression) != nil,
                  let meta = header(), meta["thread_source"] as? String != "voice_chat",
                  let roots = meta["runtime_workspace_roots"] as? [String] else { return false }
            return roots.compactMap(IndexedPath.root).contains(day.deletingLastPathComponent().path)
        }
        if let state {
            do {
                let db = try ReadDatabase(state), threads = try Threads(db)
                let rootColumns = try db.columns("project_roots")
                if rootColumns.isSuperset(of: ["project_id", "path"]), try db.columns("projects").contains("id") {
                    var paths: [String: [String]] = [:]
                    let order = rootColumns.contains("position") ? " ORDER BY r.position" : ""
                    let name = try db.columns("projects").contains("name") ? "p.name" : "''"
                    index.projectNames.removeAll()
                    try db.rows("SELECT r.project_id, r.path, \(name) FROM project_roots AS r JOIN projects AS p ON p.id = r.project_id" + order) { row in
                        if let path = IndexedPath.root(row.string(1)) {
                            paths[row.string(0), default: []].append(path)
                            index.projectIDs[path, default: []].insert(row.string(0))
                            if !row.string(2).isEmpty { index.projectNames[path, default: []].insert(row.string(2)) }
                        }
                    }
                    hasProjectRegistry = true
                    projectPaths = paths
                    index.registered = Set(paths.values.joined())
                }
                // A standalone thread still has a cwd. Reuse the desktop's
                // classification for single-thread reads without walking logs.
                let filter = lookup.map { " WHERE lower(id) = '\($0)' LIMIT 2" } ?? ""
                try db.rows(threads.query + filter) { r in
                    guard let uuid = UUID(uuidString: r.string(0))?.uuidString.lowercased() else { return }
                    // An index-only thread may not have a rollout path yet. Keep
                    // its metadata and let the directory walk match a body by ID.
                    let (file, exists) = rollout(r.string(5), at: root)
                        ?? (root.appendingPathComponent("sessions/\(uuid).jsonl"), false)
                    indexed.insert(uuid)
                    if exists { indexedFiles.insert(file.path) }
                    // Automated approval reviews are internal system threads, separate from Agent conversations.
                    guard r.string(8) != "guardian_review" else { return }
                    let isSideChat = threads.hasParent ? !r.string(10).isEmpty
                        : exists && (try? metadata(in: file)?["attached_thread"] as? Bool) == true
                    let cwd = resolve(r.string(2))
                    let isProjectless = isChat(uuid, cwd: cwd, project: r.string(9), kind: r.string(8)) {
                        try? metadata(in: file)
                    }
                    // A direct lookup without a native cwd must not acquire
                    // linking privileges from the project registry alone.
                    let roots = isProjectless || (lookup != nil && cwd == nil) ? []
                        : sessionRoots(uuid, project: r.string(9), cwd: cwd)
                    if !exists { missingRollouts[uuid] = index.sessions.count }
                    index.sessions.append(identity(Session(agent: .codex, uuid: uuid, title: titleOrFallback(r.string(1)),
                        roots: roots, created: date(r.number(3)), updated: date(r.number(4)), archived: r.number(6) != 0,
                        isChild: r.string(8) == "subagent" || r.string(7).contains("\"subagent\""),
                        isSideChat: isSideChat, projectID: nil, sourceFile: file, isProjectless: isProjectless,
                        isHeadlessExec: r.string(7) == "exec", isCodexCLI: r.string(7) == "cli"),
                        cwd: cwd, project: r.string(9), source: r.string(7), row: r))
                }
                index.available = true
                if fallbackFile != nil, !missingRollouts.isEmpty { return SourceIndex() }
                if lookup != nil, !index.sessions.isEmpty, missingRollouts.isEmpty { return index }
            } catch {
                index.issues.append(error.localizedDescription)
                index.usageIndexIncomplete = true
            }
        }
        // CLI-only installs and just-created threads may not have a SQLite index entry.
        lazy var titles = fallbackFile == nil ? readTitles(root.appendingPathComponent("session_index.jsonl")) : [:]
        for dir in ["sessions", "archived_sessions"] {
            let folder = root.appendingPathComponent(dir)
            guard dbs.contains(where: { $0.lastPathComponent == dir }) else { continue }
            var traversalFailed = false
            let files: NSEnumerator
            if let fallbackFile {
                // A send rechecks only its original rollout. Never look for a
                // replacement in another directory or scan unrelated chats.
                guard fallbackFile.path.hasPrefix(folder.path + "/") else { continue }
                files = NSArray(object: fallbackFile).objectEnumerator()
            } else {
                guard let walk = fm.enumerator(at: folder, includingPropertiesForKeys: [], options: .skipsHiddenFiles,
                                               errorHandler: { _, _ in traversalFailed = true; return true }) else {
                    index.reportUnreadableRecords()
                    continue
                }
                files = walk
            }
            index.available = true
            for case let file as URL in files {
                guard !indexedFiles.contains(file.path) else { continue }
                var stem = file
                if stem.pathExtension == "zst" { stem.deletePathExtension() }
                guard stem.pathExtension == "jsonl" else { continue }
                do {
                    guard let meta = try metadata(in: file) else {
                        if UsageFileStamp(file)?.size != 0 { index.reportUnreadableRecords() }
                        continue
                    }
                    guard meta["thread_source"] as? String != "guardian_review" else { continue }
                    // Desktop rollout names can append another UUID after the thread ID.
                    let basename = stem.deletingPathExtension().lastPathComponent.prefix { $0 != "_" }
                    let rawID = meta["id"] as? String ?? String(basename.suffix(36))
                    guard let id = UUID(uuidString: rawID)?.uuidString.lowercased(),
                          lookup == nil || id == lookup else { continue }
                    if let slot = missingRollouts.removeValue(forKey: id) {
                        // Archiving can move the body before SQLite's path is updated.
                        // Never clear an already-recorded archive bit when locating a missing rollout.
                        index.sessions[slot].sourceFile = file
                        index.sessions[slot].archived = index.sessions[slot].archived || dir == "archived_sessions"
                        continue
                    }
                    guard indexed.insert(id).inserted else { continue }
                    let created = TimestampReader().read(meta["timestamp"] as? String ?? "")
                    let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                    // The desktop can retain both a marker and a rollout after removing the thread from its index.
                    let cwd = resolve(meta["cwd"] as? String ?? "")
                    let project = meta["project_id"] as? String ?? ""
                    let isProjectless = state == nil && isChat(id, cwd: cwd, project: project,
                                                               kind: meta["thread_source"] as? String ?? "") { meta }
                    let roots = isProjectless || (state != nil && projectless.contains(id)) ? [] : sessionRoots(id, project: project, cwd: cwd)
                    index.sessions.append(identity(Session(agent: .codex, uuid: id, title: titleOrFallback(titles[id] ?? ""),
                        roots: roots, created: created, updated: modified ?? created ?? .distantPast,
                        archived: dir == "archived_sessions",
                        isChild: meta["thread_source"] as? String == "subagent" || meta["source"] is [String: Any],
                        isSideChat: meta["attached_thread"] as? Bool == true, projectID: nil, sourceFile: file,
                        isProjectless: isProjectless, isHeadlessExec: meta["source"] as? String == "exec",
                        isCodexCLI: meta["source"] as? String == "cli"), cwd: cwd, project: project, source: meta["source"]))
                } catch { index.reportUnreadableRecords() }
            }
            if traversalFailed { index.reportUnreadableRecords() }
        }
        return index
    }

    private static func date(_ milliseconds: Int64) -> Date {
        Date(timeIntervalSince1970: TimeInterval(milliseconds) / 1000)
    }
    private static func titleOrFallback(_ title: String) -> String {
        title.isEmpty ? Session.untitledTitle : Session.clientTitle(title)
    }

    private static func readTitles(_ url: URL) -> [String: String] {
        var titles: [String: String] = [:]
        try? readLines(url) { line in
            if let entry = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
               let id = entry["id"] as? String, let name = entry["thread_name"] as? String { titles[id.lowercased()] = name }
            return true
        }
        return titles
    }

    private static func blank(_ line: Data) -> Bool {
        line.allSatisfy { $0 == 9 || $0 == 10 || $0 == 13 || $0 == 32 }
    }

    private static func metadata(from line: Data) -> [String: Any]? {
        guard line.range(of: metaMarker) != nil,
              let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              obj["type"] as? String == "session_meta" else { return nil }
        return obj["payload"] as? [String: Any]
    }

    fileprivate static func validate(_ metadata: [String: Any]?, for session: Session) throws {
        // Old rollouts can omit the entire header or its ID. An explicit
        // conflicting identity must never be treated as an old file.
        guard let id = metadata?["id"], !(id is NSNull) else { return }
        guard let text = id as? String, text.lowercased() == session.uuid.lowercased() else {
            throw SourceError.unavailable("The session file belongs to a different conversation.")
        }
    }

    fileprivate static func metadata(in file: URL) throws -> [String: Any]? {
        var result: [String: Any]?
        try readLines(file) { line in
            if blank(line) { return true }
            result = metadata(from: line)
            return false
        }
        return result
    }

    // A growing file can also be a rewritten history. Verify the old bytes on
    // the same descriptor before skipping them, without saving any chat text.
    struct Cursor: Codable, Sendable {
        var previous: Int?
        var pendingTokens = 0
        var currentModel: String?
        var checksum: uLong = 0

        func resume(_ fd: Int32, after size: Int) -> Bool {
            guard size > 0 else { return false }
            var buffer = [UInt8](repeating: 0, count: min(size, 512 * 1024))
            var offset = 0, sum: uLong = 0
            while offset < size {
                let n = pread(fd, &buffer, min(size - offset, buffer.count), off_t(offset))
                guard n > 0 else { return false }
                sum = crc32(sum, buffer, uInt(n))
                offset += n
            }
            return sum == checksum && lseek(fd, off_t(size), SEEK_SET) == size
        }
    }

    // A cumulative observation is identified by its timestamp and counter.
    // Its derived increment can change if an earlier line was replayed.
    static func observation(_ request: String) -> Substring {
        guard let split = request.lastIndex(of: "/"), !request[..<split].hasSuffix("/-1") else {
            return request[...]
        }
        return request[..<split]
    }

    static func cumulative(_ event: UsageEvent) -> Int? {
        guard let id = event.requestID else { return nil }
        let prefix = observation(id)
        guard prefix.endIndex != id.endIndex, let slash = prefix.lastIndex(of: "/") else { return nil }
        return Int(prefix[prefix.index(after: slash)...])
    }

    // JSONSerialization bridges both booleans and measurements to NSNumber.
    private static func number(_ value: Any?) -> NSNumber? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number
    }

    private static func counter(_ value: Any?) -> Int? {
        guard let count = number(value) as? Int, Metering.counterRange.contains(count) else { return nil }
        return count
    }

    static func usage(in session: Session, prior: (meter: Metering, size: Int)? = nil) throws -> Metering {
        let clock = TimestampReader()
        let plain = session.sourceFile.pathExtension == "jsonl"
        var meter = Metering(), cursor = Cursor(), complete = false
        var seen = Set<Substring>()
        var resumedCutoff: Date?, replayParent = false
        try readLines(session.sourceFile, prepare: { fd in
            if plain, let prior, let saved = prior.meter.cursor, saved.resume(fd, after: prior.size) {
                meter = prior.meter
                cursor = saved
                resumedCutoff = session.created
                seen = Set(meter.events.lazy.compactMap { $0.requestID.map(observation) })
            }
        }) { line in
            if plain {
                complete = line.last == 10
                cursor.checksum = line.withUnsafeBytes {
                    crc32(cursor.checksum, $0.bindMemory(to: UInt8.self).baseAddress, uInt($0.count))
                }
            }
            if line.containsMarker("\"turn_context\""),
               let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
               obj["type"] as? String == "turn_context" {
                cursor.currentModel = (obj["payload"] as? [String: Any])?["model"] as? String
                return true
            }
            // The payload can precede either type field and be longer than any fixed prefix.
            guard line.containsMarker("\"token_count\""), line.containsMarker("\"event_msg\""),
                  let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any], obj["type"] as? String == "event_msg",
                  let payload = obj["payload"] as? [String: Any], payload["type"] as? String == "token_count" else { return true }
            let stamp = obj["timestamp"] as? String
            let at = stamp.flatMap(clock.read)
            if let at, at >= (session.created ?? .distantPast) {
                recordQuota(payload, at: at, into: &meter)
            }
            guard let info = payload["info"] as? [String: Any] else {
                if let value = payload["info"], !(value is NSNull) { meter.invalidUsage = true }
                return true
            }
            let totalUsage = info["total_token_usage"] as? [String: Any]
            let lastUsage = info["last_token_usage"] as? [String: Any]
            let total = counter(totalUsage?["total_tokens"])
            let last = counter(lastUsage?["total_tokens"])
            if total == nil, let value = info["total_token_usage"], !(value is NSNull) {
                meter.invalidUsage = true
            }
            if last == nil, let value = info["last_token_usage"], !(value is NSNull) {
                meter.invalidUsage = true
            }
            guard total != nil || last != nil else { return true }
            // A fork's parent contributes to the cursor but not to cached
            // events. Rebuild that hidden baseline only if it is replayed.
            if let resumedCutoff, let at, at < resumedCutoff {
                replayParent = true
                return false
            }
            // Replay must not add to pending increments or reset the next
            // cumulative baseline, even when the first copy is in the cache.
            if let stamp, at != nil,
               !seen.insert(observation("\(stamp)/\(total ?? -1)/\(last ?? 0)")).inserted { return true }
            var delta = last ?? total ?? 0
            if let total {
                // Only a drop below the last reported total is a reset. An
                // incremental-only event may precede a repeated or lagging total.
                if let previous = cursor.previous, total < previous {
                    cursor.pendingTokens = 0
                } else if cursor.previous != nil || cursor.pendingTokens > 0 {
                    let advance = total - (cursor.previous ?? 0)
                    let uncounted = max(0, advance - cursor.pendingTokens)
                    // The first total may include tokens inherited from a fork.
                    delta = cursor.previous == nil ? min(delta, uncounted) : uncounted
                    cursor.pendingTokens = max(0, cursor.pendingTokens - advance)
                }
                cursor.previous = total
            } else if let last {
                let sum = cursor.pendingTokens.addingReportingOverflow(last)
                cursor.pendingTokens = sum.overflow ? .max : sum.partialValue
            }
            guard let stamp, let at else {
                meter.unattributed += max(0, delta)
                return true
            }
            // Forks can carry earlier messages and the parent's cumulative baseline.
            guard at >= (session.created ?? .distantPast) else { return true }
            if delta > 0 {
                let key = "\(stamp)/\(total ?? -1)/\(delta)"
                var newInput: Int?, cached: Int?, output: Int?
                if let lastUsage, last == delta,
                   let rawIn = counter(lastUsage["input_tokens"]),
                   let cachedIn = counter(lastUsage["cached_input_tokens"]), cachedIn <= rawIn,
                   let out = counter(lastUsage["output_tokens"]), rawIn + out == delta {
                    newInput = rawIn - cachedIn
                    cached = cachedIn
                    output = out
                }
                meter.events.append(UsageEvent(
                    date: at, tokens: delta, requestID: key,
                    inputTokens: newInput, cachedTokens: cached, outputTokens: output, model: cursor.currentModel
                ))
            }
            return true
        }
        if replayParent { return try usage(in: session) }
        // An unterminated final line may be completed by the next write.
        meter.cursor = complete ? cursor : nil
        return meter
    }

    private static func recordQuota(_ payload: [String: Any], at: Date, into meter: inout Metering) {
        if let limits = payload["rate_limits"] as? [String: Any],
           limits["limit_id"] == nil || limits["limit_id"] is NSNull || limits["limit_id"] as? String == "codex" {
            let windows = ["primary", "secondary"].compactMap { field -> Quota? in
                guard let window = limits[field] as? [String: Any],
                      let minutes = number(window["window_minutes"]) as? Int, Quota.validMinutes.contains(minutes),
                      let used = number(window["used_percent"])?.doubleValue, (0...100).contains(used) else { return nil }
                var resets: Date?
                if let raw = window["resets_at"], !(raw is NSNull) {
                    guard let seconds = number(raw)?.doubleValue, seconds.isFinite, seconds >= 0 else { return nil }
                    resets = Date(timeIntervalSince1970: seconds)
                }
                var quota = Quota(minutes: minutes, usedPercent: used, resets: resets, observed: at)
                quota.planName = CodexQuotaReport.planName(limits["plan_type"])
                return quota
            }
            if !windows.isEmpty || (limits["primary"] is NSNull && limits["secondary"] is NSNull) {
                meter.recordQuotas(windows, observed: at, keepChanges: true)
            }
        }
    }

    // Usage caches intentionally omit plan names and quota history. Read a
    // bounded tail of recent local logs, never the whole chat on each launch.
    static func recentQuotas(in session: Session, size: Int, since: Date) throws -> Metering {
        var result = Metering()
        guard session.sourceFile.pathExtension == "jsonl", size > 0 else { return result }
        let clock = TimestampReader()
        let offset = max(0, size - 256 * 1024)
        var skipPartial = offset != 0
        var left = size - offset
        try readLines(session.sourceFile, prepare: { fd in
            if lseek(fd, off_t(offset), SEEK_SET) != offset { left = 0 }
        }) { line in
            left -= line.count
            guard left >= 0 else { return false }
            if skipPartial { skipPartial = false; return true }
            guard line.containsMarker(#""rate_limits""#), line.containsMarker(#""token_count""#),
                  let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  obj["type"] as? String == "event_msg", let payload = obj["payload"] as? [String: Any],
                  payload["type"] as? String == "token_count",
                  let at = clock.read(obj["timestamp"] as? String ?? ""),
                  at >= since, at >= (session.created ?? .distantPast) else { return true }
            recordQuota(payload, at: at, into: &result)
            return true
        }
        return result
    }

    static func messages(in session: Session) throws -> [Message] {
        try transcript(in: session, turn: nil, answer: nil).messages
    }

    /// Check the header and read only a bounded tail on the same descriptor. Never follow a
    /// replacement file, search sibling sessions, decompress an archive, or fetch attachments.
    fileprivate static func messageSlice(in session: Session) throws -> (messages: [Message], incomplete: Bool) {
        try Task.checkCancellation()
        let unavailable = SourceError.unavailable("The original session could not be verified.")
        guard session.agent == .codex, !session.isCodexCLI, SessionFilter().matches(session),
              UUID(uuidString: session.uuid)?.uuidString.lowercased() == session.uuid,
              session.sourceFile.isFileURL, session.sourceFile.host?.isEmpty != false,
              session.sourceFile.pathExtension == "jsonl" else { throw unavailable }
        let fd = open(session.sourceFile.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
        guard fd >= 0 else { throw unavailable }
        defer { close(fd) }
        var initial = stat()
        guard fstat(fd, &initial) == 0, initial.st_mode & S_IFMT == S_IFREG, initial.st_size > 0,
              initial.st_nlink == 1, initial.st_uid == geteuid(), initial.st_flags & UInt32(SF_DATALESS) == 0
        else { throw unavailable }
        let size = Int(initial.st_size)
        let recordLimit = 1 << 20, window = 8 << 20
        func bytes(at offset: Int, count: Int) throws -> Data {
            var data = Data(count: count)
            try data.withUnsafeMutableBytes { buffer in
                var position = 0
                while position < count {
                    try Task.checkCancellation()
                    let n = pread(fd, buffer.baseAddress!.advanced(by: position), min(262_144, count - position),
                                  off_t(offset + position))
                    if n < 0 && errno == EINTR { continue }
                    guard n > 0 else { throw unavailable }
                    position += n
                }
            }
            return data
        }
        let head = try bytes(at: 0, count: min(size, recordLimit))
        let first = head.drop { $0 == 9 || $0 == 10 || $0 == 13 || $0 == 32 }.prefix { $0 != 10 }
        guard first.endIndex < head.endIndex || head.count == size,
              let meta = metadata(from: first), meta["id"] is String,
              meta["attached_thread"] as? Bool != true, !(meta["source"] is [String: Any]),
              !["cli", "exec"].contains(meta["source"] as? String ?? ""),
              !["subagent", "guardian_review", "voice_chat"].contains(meta["thread_source"] as? String ?? "")
        else { throw unavailable }
        try validate(meta, for: session)

        // Include the preceding byte to distinguish a full line starting exactly at the boundary.
        let offset = max(0, size - window - 1)
        let tail = size == head.count ? head : try bytes(at: offset, count: size - offset)
        let newline = Data([10])
        var end = tail.endIndex, records: [Data] = []
        var incomplete = offset > 0
        // Bound work even when a damaged file contains millions of empty lines or tiny records.
        for _ in 0..<8192 {
            try Task.checkCancellation()
            guard end > 0, records.count < 512 else { break }
            let before = tail[end - 1] == 10 ? end - 1 : end
            let start = tail.range(of: newline, options: .backwards, in: 0..<before)?.upperBound ?? 0
            if start == 0 && offset > 0 { break }
            let line = tail[start..<end]
            end = start
            guard line.count <= recordLimit else { incomplete = true; continue }
            if isLargeNonChatRecord(line) { continue }
            // Release each decoded tool result before advancing to another record.
            try autoreleasepool {
                guard let record = try? JSONSerialization.jsonObject(with: line) as? NSDictionary else {
                    if !blank(line) { incomplete = true }
                    return
                }
                if record["type"] as? String == "session_meta" {
                    guard let metadata = record["payload"] as? [String: Any], metadata["id"] is String else { throw unavailable }
                    try validate(metadata, for: session)
                    return
                }
                if let kind = (record["payload"] as? NSDictionary)?["type"] as? String,
                   kind == "message" || kind == "user_message" || kind == "agent_message" { records.append(line) }
            }
        }
        let decoded = try transcript(in: session, turn: nil, answer: nil, forSearch: true, tailRecords: records)
        var current = stat()
        guard lstat(session.sourceFile.path, &current) == 0,
              current.st_dev == initial.st_dev, current.st_ino == initial.st_ino, current.st_nlink == 1,
              current.st_size >= initial.st_size else { throw unavailable }
        incomplete = incomplete || end > 0 || current.st_size != initial.st_size

        var remaining = 512 * 1024, selected: [Message] = []
        for message in decoded.messages.reversed() {
            try Task.checkCancellation()
            guard selected.count < 128, remaining > 0 else { incomplete = true; break }
            let body = message.bodyText
            if message.isUser {
                let prefix = body.prefix(96).trimmingCharacters(in: .whitespacesAndNewlines)
                if prefix.hasPrefix("<environment_context>") || prefix.hasPrefix("# AGENTS.md instructions") ||
                    prefix.hasPrefix("<subagent_notification>") { continue }
                // Malformed wrappers can still contain a local path or selected source text.
                if prefix.hasPrefix("# Files mentioned by the user:") || prefix.hasPrefix("# Response annotations:") ||
                    prefix.hasPrefix("<response-annotations>") { incomplete = true; continue }
            } else if body.hasPrefix("〔"), body.hasSuffix("〕"), body.utf8.count <= 10,
                      message.text.contains(":codex-annotation{") {
                // Citation-only responses have no new text to display in an excerpt.
                incomplete = true
                continue
            }
            let comments = message.annotations?.selections.compactMap(\.comment) ?? []
            var text = (comments + [body]).filter { !$0.isEmpty }.joined(separator: "\n\n")
            guard !text.isEmpty else { incomplete = true; continue }
            if text.utf8.count > remaining {
                incomplete = true
                let suffix = text.utf8.suffix(remaining).drop { $0 & 0xc0 == 0x80 }
                text = String(decoding: suffix, as: UTF8.self)
                if text.isEmpty { break }
            }
            remaining -= text.utf8.count
            selected.append(Message(id: 0, isUser: message.isUser, text: text, timestamp: message.timestamp))
        }
        let messages = selected.reversed().enumerated().map { index, item in
            Message(id: index, isUser: item.isUser, text: item.text, timestamp: item.timestamp)
        }
        return (messages, incomplete)
    }

    /// Live JSONL files support a direct seek. For an archived transcript
    /// the same offsets refer to the stream after decompression.
    static func record(in file: URL, at offset: Int64) throws -> Data? {
        var cursor: Int64 = 0
        var result: Data?
        try readLines(file, prepare: { fd in
            cursor = lseek(fd, offset, SEEK_SET)
        }) { line in
            guard cursor >= 0, !Task.isCancelled else { return false }
            if cursor == offset {
                result = line
                return false
            }
            cursor += Int64(line.count)
            return cursor <= offset
        }
        return result
    }

    static func recordedInterruption(in session: Session, turn: String) throws -> Bool {
        try recordedLifecycleEvent("turn_aborted", in: session, turn: turn)
    }

    static func recordedCompletion(in session: Session, turn: String) throws -> Bool {
        try recordedLifecycleEvent("task_complete", in: session, turn: turn)
    }

    private static func recordedLifecycleEvent(_ type: String, in session: Session, turn: String) throws -> Bool {
        let marker = Data(type.utf8)
        var found = false
        try readLines(session.sourceFile) { line in
            guard line.range(of: marker) != nil,
                  let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  event["type"] as? String == "event_msg",
                  let payload = event["payload"] as? [String: Any],
                  payload["type"] as? String == type, payload["turn_id"] as? String == turn else { return true }
            found = true
            return false
        }
        return found
    }

    /// Keep the same text for plain messages. Render only embedded HTML
    /// explicitly carried by an assistant message, never a path or a tool result.
    private static func messageText(_ blocks: [[String: Any]], assistant: Bool) -> String {
        blocks.compactMap { block -> String? in
            guard let kind = block["type"] as? String else { return nil }
            if kind == "text" || kind == "output_text" || kind == "input_text" {
                return block["text"] as? String
            }
            guard assistant, ["output_html", "html", "intelligence_ui", "intelligence-ui"].contains(kind),
                  let html = block["html"] as? String ?? block["text"] as? String, !html.isEmpty else { return nil }
            guard html.utf8.count <= 256 * 1024 else { return html }
            var maximum = 2, run = 0
            for byte in html.utf8 {
                run = byte == 96 ? run + 1 : 0
                maximum = max(maximum, run)
            }
            let fence = String(repeating: "\u{60}", count: maximum + 1)
            return "\n\(fence)html\n\(html)\n\(fence)\n"
        }.joined(separator: "\n")
    }

    /// Some clients only store the mode on task_started. Keep it paired with
    /// its turn and never infer settings from a message or tool output.
    private struct TurnSettings {
        private var startID: String?
        private var startMode: String?
        private var value = RecordedReplySettings()
        private var pending: [Data] = []
        private var bytes = 0

        mutating func read(_ line: Data) {
            guard line.count <= 1_048_576 else { return }
            let header = line.prefix(2048)
            guard header.containsMarker("\"turn_context\"") || header.containsMarker("\"task_started\"") else { return }
            // Resolve only the newest turn in a small batch. Copy the slice
            // so the streaming JSONL buffer remains reusable across reads.
            if pending.count == 32 || bytes + line.count > 256 * 1024 { resolve() }
            pending.append(line.withUnsafeBytes { Data($0) })
            bytes += line.count
        }

        @discardableResult mutating func resolve() -> RecordedReplySettings {
            var context: NSDictionary?
            for line in pending.reversed() {
                guard let record = try? JSONSerialization.jsonObject(with: line) as? NSDictionary,
                      let payload = record["payload"] as? NSDictionary else { continue }
                if record["type"] as? String == "event_msg", payload["type"] as? String == "task_started" {
                    startID = payload["turn_id"] as? String
                    startMode = payload["collaboration_mode_kind"] as? String
                    value = RecordedReplySettings(mode: startMode)
                    break
                }
                if context == nil, record["type"] as? String == "turn_context" { context = payload }
            }
            if let payload = context {
                let id = payload["turn_id"] as? String
                value = RecordedReplySettings(codexContext: payload, startMode: id != nil && id == startID ? startMode : nil)
            }
            pending.removeAll(keepingCapacity: true)
            bytes = 0
            return value
        }
    }

    // Compaction records can embed megabytes of previous "message" items.
    // Match only a known outer JSONL header. Nonstandard key order and any
    // unfamiliar record still go through the normal message decoder below.
    private static let turnIDMarker = Data("\"turn_id\"".utf8)
    private static let nonChatHeader = try? NSRegularExpression(pattern: #"""
        (?x) ^\{ (?:"timestamp":"[0-9T.:Z+-]+",)? (?:"ordinal":[0-9]+,)?
        "type":(?:
            "(?<compaction>compacted)"
          | "response_item","payload":\{"type":"(?:(?<thinking>reasoning)|(?<call>(?:custom_tool|function)_call)(?<result>_output)?)"
          | "event_msg","payload":\{"type":"(?:item_started|(?<completed>item_completed)|token_count)"
        )
        """#)

    private static func isLargeNonChatRecord(_ line: Data, activity: CodexActivityReader? = nil) -> Bool {
        guard line.count >= 8 * 1024, let nonChatHeader else { return false }
        let header = String(decoding: line.prefix(256), as: UTF8.self)
        guard let match = nonChatHeader.firstMatch(in: header, range: NSRange(header.startIndex..., in: header)) else {
            return false
        }
        guard let activity else { return true }
        func matches(_ name: String) -> Bool { match.range(withName: name).location != NSNotFound }
        if matches("compaction") { activity.compacted() }
        else if matches("thinking") && line.range(of: turnIDMarker) == nil { activity.thought() }
        else if line.count <= 1_048_576,
                matches("completed") || matches("thinking") || (matches("call") && (!matches("result") || activity.hasPending)),
                let event = try? JSONSerialization.jsonObject(with: line) as? NSDictionary {
            activity.read(event)
        }
        return true
    }

    private static func mayContainActivity(_ line: Data) -> Bool {
        // Field order varies between clients. Validate the type after decoding.
        line.containsMarker("\"turn_context\"") || line.containsMarker("\"compacted\"") ||
            line.containsMarker("\"task_started\"") || line.containsMarker("\"turn_aborted\"") ||
            line.containsMarker("\"task_complete\"") || line.containsMarker("\"context_compacted\"") ||
            line.containsMarker("\"reasoning\"") || line.containsMarker("\"agent_reasoning\"") ||
            line.containsMarker("\"exec_command_end\"") || line.containsMarker("\"item_completed\"") ||
            line.containsMarker("\"function_call") || line.containsMarker("\"custom_tool_call")
    }

    static func transcript(in session: Session, turn: String?, answer: String?, forSearch: Bool = false,
                           includeSettings: Bool = false, tailRecords: [Data]? = nil,
                           activity: CodexActivityReader? = nil) throws
        -> (messages: [Message], reply: Message?, settings: RecordedReplySettings) {
        let clock = forSearch ? TimestampReader() : nil
        var settings = TurnSettings()
        var annotations = ResponseAnnotations.Reader()
        var active: String?
        var reply: Message?
        var messages: [Message] = []
        var lastWasItem: Bool?
        var offset: Int64 = 0
        let readingSettings = includeSettings && turn == nil
        var replySettings: RecordedReplySettings?
        var awaitingHeader = true
        func consume(_ line: Data) throws -> Bool {
            defer { offset += Int64(line.count) }
            if (forSearch || includeSettings) && Task.isCancelled { return false }
            if awaitingHeader && !blank(line) {
                awaitingHeader = false
                try validate(metadata(from: line), for: session)
            }
            if isLargeNonChatRecord(line, activity: activity) { return true }
            if let activity, line.count <= 1_048_576, Self.mayContainActivity(line),
               let event = try? JSONSerialization.jsonObject(with: line) as? NSDictionary {
                activity.read(event)
            }
            if readingSettings { settings.read(line) }
            // Every supported chat record contains "message". Skip long tool
            // outputs in one pass, but still inspect turn boundaries for handoffs.
            guard turn != nil || line.containsMarker("message") else { return true }
            // Key order is arbitrary. Long content can precede the type, role or turn ID.
            let isItem = line.containsMarker("response_item") && line.containsMarker("\"message\"") &&
                (line.containsMarker("\"user\"") || line.containsMarker("\"assistant\""))
            let isEvent = line.containsMarker("event_msg") && (line.containsMarker("user_message") || line.containsMarker("agent_message"))
            let isBoundary = turn != nil && (line.containsMarker("task_started") || line.containsMarker("turn_context"))
            guard isItem || isEvent || isBoundary, let obj = try? JSONSerialization.jsonObject(with: line) as? NSDictionary,
                  let payload = obj["payload"] as? NSDictionary else { return true }
            if isBoundary, obj["type"] as? String == "turn_context" || payload["type"] as? String == "task_started",
               let id = payload["turn_id"] as? String {
                active = id
                // An explicit group selection needs this turn's evidence,
                // even if a later turn is already present in the same file.
                if includeSettings, id == turn, obj["type"] as? String == "turn_context" { settings.read(line) }
            }
            guard let type = payload["type"] as? String else { return true }
            let text: String, isUser: Bool, fromItem: Bool, images: Int
            if obj["type"] as? String == "response_item", type == "message",
               let role = payload["role"] as? String, ["user", "assistant"].contains(role),
               let content = payload["content"] as? [[String: Any]] {
                isUser = role == "user"
                text = messageText(content, assistant: !isUser)
                fromItem = true
                if isUser && (text.hasPrefix("<environment_context>") || text.hasPrefix("# AGENTS.md instructions") || text.hasPrefix("<subagent_notification>")) { return true }
                images = isUser ? content.lazy.filter { $0["type"] as? String == "input_image" }.count : 0
            } else if obj["type"] as? String == "event_msg", ["user_message", "agent_message"].contains(type),
                      let body = payload["message"] as? String {
                text = body
                isUser = type == "user_message"
                fromItem = false
                images = isUser ? (payload["images"] as? [String])?.count ?? 0 : 0
            } else { return true }
            let duplicate = lastWasItem.map { $0 != fromItem } == true &&
                messages.last?.isUser == isUser && messages.last?.text == text
            let current = activity.flatMap { $0.belongsToTurn(payload["turn_id"] as? String) ? $0 : nil }
            if let activity = current {
                let pictures = isUser ? [] : MessageAttachment.images(in: payload)
                activity.pictures(pictures, fromItem: fromItem, emptyText: text.isEmpty,
                                  duplicateOf: duplicate ? messages.last : nil,
                                  source: .init(file: session.sourceFile, offset: offset, line: line,
                                                singleImage: pictures.count == 1 ? pictures[0] : nil))
            }
            guard !text.isEmpty || images > 0 else { return true }
            let record = readingSettings && images > 0
                ? MessageAttachment.Record(file: session.sourceFile, offset: offset, line: line,
                                           singleImage: images == 1 ? MessageAttachment.images(in: payload).first : nil) : nil
            if duplicate, let last = messages.last {
                if images > 0, readingSettings || forSearch,
                   fromItem || last.annotations?.attachments.contains(where: { $0.record != nil }) != true {
                    messages[messages.count - 1].annotations = annotations.read(text, isUser: true, imageCount: images, record: record)
                }
                lastWasItem = nil
                return true
            }
            var message = Message(id: messages.count, isUser: isUser, text: text)
            if readingSettings || forSearch {
                message.annotations = annotations.read(text, isUser: isUser, imageCount: images, record: record)
            }
            if let clock, let stamp = obj["timestamp"] as? String { message.timestamp = clock.read(stamp) }
            current?.message(message)
            messages.append(message)
            if let turn, active == turn, !isUser, text == answer {
                reply = messages.last
                if includeSettings { replySettings = settings.resolve() }
            }
            lastWasItem = fromItem
            return true
        }
        if let tailRecords {
            for line in tailRecords.reversed() {
                // A slice never needs to expand prior quotes. Keeping the resolver local to
                // each record prevents short citation-only replies multiplying previous text.
                annotations = ResponseAnnotations.Reader()
                if try !autoreleasepool(invoking: { try consume(line) }) { break }
            }
        } else {
            // An activity record can contain a large tool result. Release
            // transient JSON objects as we go, including on detached tasks.
            try readLines(session.sourceFile) { line in try autoreleasepool { try consume(line) } }
        }
        if includeSettings || tailRecords != nil { try Task.checkCancellation() }
        return (messages, reply, replySettings ?? settings.resolve())
    }
}

extension CodexSource {
    static func history(in session: Session, since start: Date) throws -> [SessionReply] {
        let clock = TimestampReader()
        let earliest = max(start, session.created ?? .distantPast)
        let id = session.id
        var turn: String?, final: String?
        var lastProgress: (text: String, date: Date)?
        var interrupted = false
        var replies: [SessionReply] = []
        try readLines(session.sourceFile) { line in
            guard !Task.isCancelled else { return false }
            guard line.containsMarker(#""task_complete""#) || line.containsMarker(#""task_started""#)
                    || line.containsMarker(#""turn_aborted""#) || line.containsMarker(#""final_answer""#)
                    || line.containsMarker(#""commentary""#)
                    || (final != nil && line.containsMarker(#""user_message""#)),
                  let obj = try? JSONSerialization.jsonObject(with: line) as? NSDictionary,
                  let payload = obj["payload"] as? NSDictionary, let kind = obj["type"] as? String,
                  let type = payload["type"] as? String else { return true }
            switch (kind, type) {
            case ("event_msg", "task_started"):
                turn = payload["turn_id"] as? String
                interrupted = false
                lastProgress = nil
                final = nil
            case ("event_msg", "turn_aborted"):
                turn = payload["turn_id"] as? String ?? turn
                interrupted = true
                final = nil
            case ("event_msg", "user_message"):
                final = nil
            case ("event_msg", "agent_message"), ("response_item", "message"):
                let phase = payload["phase"] as? String
                guard phase == "final_answer" || phase == "commentary" else { return true }
                let message: String?
                if kind == "event_msg" {
                    message = payload["message"] as? String
                } else {
                    guard payload["role"] as? String == "assistant" else { return true }
                    // Timeline entries use visible assistant output only. Input
                    // blocks and embedded documents are not completed work.
                    message = (payload["content"] as? [[String: Any]])?.compactMap {
                        ["output_text", "text"].contains($0["type"] as? String ?? "") ? $0["text"] as? String : nil
                    }.joined(separator: "\n")
                }
                if phase == "final_answer" {
                    final = message
                    return true
                }
                // Codex may echo a public progress message in both record formats.
                guard !interrupted, let text = message,
                      let stamp = obj["timestamp"] as? String, let date = clock.read(stamp), date >= earliest,
                      date != lastProgress?.date || text != lastProgress?.text,
                      let reply = SessionReply(sessionID: id, date: date, text: text, isProgress: true) else { return true }
                lastProgress = (text, date)
                replies.append(reply)
            case ("event_msg", "task_complete"):
                defer { turn = nil; final = nil; lastProgress = nil; interrupted = false }
                let completed = payload["turn_id"] as? String
                // A cancelled turn can still carry its last partial answer on the receipt.
                if interrupted && (turn == nil || completed == nil || turn == completed) { return true }
                guard let stamp = obj["timestamp"] as? String, let date = clock.read(stamp), date >= earliest else { return true }
                // Prefer the final answer on the receipt. Some versions only
                // include it on the corresponding turn's final message.
                let message = payload["last_agent_message"] as? String
                let sameTurn = turn != nil && turn == completed
                guard let text = message ?? (sameTurn ? final : nil),
                      text != lastProgress?.text || (sameTurn && text == final),
                      let reply = SessionReply(sessionID: id, date: date, text: text) else { return true }
                replies.append(reply)
            default: break
            }
            return true
        }
        return replies
    }
}
