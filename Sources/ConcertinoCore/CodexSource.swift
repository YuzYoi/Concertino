import Darwin
import Foundation

private let eventMarker = Data("event_msg".utf8)
private let usageMarker = Data("token_count".utf8)
private let metaMarker = Data("session_meta".utf8)

private final class TimestampReader {
    let fractional = ISO8601DateFormatter()
    let whole = ISO8601DateFormatter()
    init() { fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds] }
    func read(_ string: String) -> Date? { fractional.date(from: string) ?? whole.date(from: string) }
}

// Reads one JSONL record at a time, including Codex's compressed archives.
// Returning false lets the metadata reader stop immediately after the header.
private func readLines(_ url: URL, _ visit: (Data) -> Bool) throws {
    let file = open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
    guard file >= 0 else { throw SourceError.unavailable("The session file could not be opened.") }
    defer { close(file) }
    var info = stat()
    guard fstat(file, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
        throw SourceError.unavailable("The session file is not a regular file.")
    }
    if url.pathExtension != "zst" {
        _ = try readJSONLines(file, waitsForOutput: false, visit)
        return
    }
    let candidates = ["/usr/bin/zstd", "/opt/homebrew/bin/zstd", "/usr/local/bin/zstd"]
    guard let binary = candidates.first(where: FileManager.default.isExecutableFile(atPath:)) else {
        throw SourceError.unavailable("Some sessions are compressed. Install zstd to read them.")
    }
    let process = Process(), pipe = Pipe()
    let output = pipe.fileHandleForReading
    process.executableURL = URL(fileURLWithPath: binary)
    process.arguments = ["-q", "-d", "-c"]
    process.standardInput = FileHandle(fileDescriptor: file, closeOnDealloc: false)
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    try process.run()
    defer {
        try? output.close()
        if process.isRunning {
            process.terminate()
            if !waitForRolloutReader(process, seconds: 0.25) { kill(process.processIdentifier, SIGKILL) }
        }
    }
    if try readJSONLines(output.fileDescriptor, waitsForOutput: true, visit) {
        guard waitForRolloutReader(process, seconds: 2), process.terminationStatus == 0 else {
            throw SourceError.unavailable("The compressed session could not be read.")
        }
    }
}

private func waitForRolloutReader(_ process: Process, seconds: TimeInterval) -> Bool {
    let clock = ProcessInfo.processInfo
    let deadline = clock.systemUptime + seconds
    while process.isRunning, clock.systemUptime < deadline { Thread.sleep(forTimeInterval: 0.01) }
    return !process.isRunning
}

private func readJSONLines(_ fd: Int32, waitsForOutput: Bool, _ visit: (Data) -> Bool) throws -> Bool {
    let maximum = 64 * 1024 * 1024
    let chunkSize = 64 * 1024
    var buffer = [UInt8](repeating: 0, count: chunkSize)
    var remainder = Data()
    while true {
        if waitsForOutput {
            var input = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&input, 1, 10_000)
            if ready < 0, errno == EINTR { continue }
            guard ready > 0 else { throw SourceError.unavailable("The compressed session stopped producing output.") }
        }
        let count = Darwin.read(fd, &buffer, chunkSize)
        if count < 0, errno == EINTR { continue }
        guard count >= 0 else { throw SourceError.unavailable("Reading the session file was interrupted.") }
        if count == 0 { return remainder.isEmpty || visit(remainder) }
        let chunk = Data(buffer.prefix(count))
        var start = chunk.startIndex
        while let newline = chunk[start...].firstIndex(of: 10) {
            let line = chunk[start...newline]
            if remainder.isEmpty {
                if !visit(line) { return false }
            } else {
                guard remainder.count + line.count <= maximum else { throw SourceError.unavailable("A session record is too large to read.") }
                remainder.append(line)
                if !visit(remainder) { return false }
                remainder.removeAll(keepingCapacity: true)
            }
            start = newline + 1
        }
        guard remainder.count + chunk.count - start <= maximum else { throw SourceError.unavailable("A session record is too large to read.") }
        remainder.append(chunk[start...])
    }
}

struct SourceIndex {
    var sessions: [Session] = []
    var registered: Set<String> = []
    var issues: [String] = []
    var available = false
    var usageIndexIncomplete = false
}

enum CodexSource {
    static func session(uuid rawUUID: String, at root: URL) -> Session? {
        guard let uuid = UUID(uuidString: rawUUID)?.uuidString.lowercased() else { return nil }
        let fm = FileManager.default
        let state = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil))?
            .compactMap { url -> (Int, URL)? in
                let name = url.lastPathComponent
                guard name.hasPrefix("state_"), name.hasSuffix(".sqlite"),
                      let n = Int(name.dropFirst(6).dropLast(7)) else { return nil }
                return (n, url)
            }
            .max { $0.0 < $1.0 }?.1
        if let state, let db = try? ReadDatabase(state), let columns = try? db.columns("threads") {
            let title = columns.contains("name") ? "COALESCE(NULLIF(name, ''), title)" : "title"
            let kind = columns.contains("thread_source") ? "COALESCE(thread_source, '')" : "''"
            let archived = columns.contains("archived") ? "archived" : "0"
            let hasAttachmentColumn = columns.contains("attached_thread_parent_id")
            let parent = hasAttachmentColumn ? "attached_thread_parent_id" : "NULL"
            var found: Session?
            try? db.rows("SELECT id, \(title), cwd, created_at, updated_at, rollout_path, \(archived), source, \(kind), \(parent) FROM threads WHERE lower(id) = '\(uuid)' LIMIT 1") { r in
                guard r.string(8) != "guardian_review" else { return }
                var file = URL(fileURLWithPath: r.string(5))
                if file.pathExtension == "jsonl", !fm.fileExists(atPath: file.path),
                   fm.fileExists(atPath: file.path + ".zst") { file = file.appendingPathExtension("zst") }
                guard fm.fileExists(atPath: file.path) else { return }
                let cwd = canonicalRoot(r.string(2))
                let isSideChat = hasAttachmentColumn ? !r.string(9).isEmpty
                    : (try? metadata(in: file)?["attached_thread"] as? Bool) == true
                found = Session(agent: .codex, uuid: uuid, title: titleOrFallback(r.string(1)),
                    roots: cwd.map { [$0] } ?? [], created: date(r.number(3)), updated: date(r.number(4)),
                    archived: r.number(6) != 0,
                    isChild: r.string(8) == "subagent" || r.string(7).contains("\"subagent\""),
                    isSideChat: isSideChat, projectID: nil, sourceFile: file, isProjectless: cwd == nil,
                    isHeadlessExec: r.string(7) == "exec", isCodexCLI: r.string(7) == "cli")
            }
            if let found { return found }
        }
        return index(at: root).sessions.first { $0.uuid == uuid }
    }

    static func index(at root: URL) -> SourceIndex {
        var index = SourceIndex()
        let fm = FileManager.default
        let stateData = try? Data(contentsOf: root.appendingPathComponent(".codex-global-state.json"))
        let desktopState = stateData.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        let projectless = Set((desktopState["projectless-thread-ids"] as? [String] ?? []).map { $0.lowercased() })
        let dbs = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        let state = dbs.filter { $0.lastPathComponent.range(of: #"^state_\d+\.sqlite$"#, options: .regularExpression) != nil }
            .sorted { $0.lastPathComponent.compare($1.lastPathComponent, options: .numeric) == .orderedDescending }.first
        var indexed: Set<String> = []
        var indexedFiles: Set<URL> = []
        var missingRollouts: [String: Int] = [:]
        var hasProjectRegistry = false
        var projectPaths: [String: [String]] = [:]
        let legacyProjects = desktopState["local-projects"] as? [String: [String: Any]]
        let legacyPaths = legacyProjects?.mapValues { ($0["rootPaths"] as? [String] ?? []).compactMap(canonicalRoot) } ?? [:]
        if let order = desktopState["project-order"] as? [String], legacyProjects != nil {
            for id in order {
                projectPaths[id] = legacyPaths[id]
            }
            index.registered = Set(projectPaths.values.joined())
        } else {
            index.registered = Set((desktopState["electron-saved-workspace-roots"] as? [String] ?? []).compactMap(canonicalRoot))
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
            let day = URL(fileURLWithPath: cwd).deletingLastPathComponent()
            guard day.lastPathComponent.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}$"#, options: .regularExpression) != nil,
                  let meta = header(), meta["thread_source"] as? String != "voice_chat",
                  let roots = meta["runtime_workspace_roots"] as? [String] else { return false }
            return roots.compactMap(canonicalRoot).contains(day.deletingLastPathComponent().path)
        }
        if let state {
            do {
                let db = try ReadDatabase(state), columns = try db.columns("threads")
                let title = columns.contains("name") ? "COALESCE(NULLIF(name, ''), title)" : "title"
                let kind = columns.contains("thread_source") ? "COALESCE(thread_source, '')" : "''"
                let archived = columns.contains("archived") ? "archived" : "0"
                let hasAttachmentColumn = columns.contains("attached_thread_parent_id")
                let parent = hasAttachmentColumn ? "attached_thread_parent_id" : "NULL"
                if (try? db.columns("project_roots").contains("path")) == true {
                    hasProjectRegistry = true
                    projectPaths.removeAll()
                    index.registered.removeAll()
                    try db.rows("SELECT r.project_id, r.path FROM project_roots AS r JOIN projects AS p ON p.id = r.project_id ORDER BY r.position") { row in
                        if let path = canonicalRoot(row.string(1)) {
                            projectPaths[row.string(0), default: []].append(path)
                            index.registered.insert(path)
                        }
                    }
                }
                let project = columns.contains("project_id") ? "COALESCE(project_id, '')" : "''"
                try db.rows("SELECT id, \(title), cwd, created_at, updated_at, rollout_path, \(archived), source, \(kind), \(project), \(parent) FROM threads") { r in
                    guard let uuid = UUID(uuidString: r.string(0))?.uuidString.lowercased() else { return }
                    indexed.insert(uuid)
                    var file = URL(fileURLWithPath: r.string(5))
                    if file.pathExtension == "jsonl", !fm.fileExists(atPath: file.path),
                       fm.fileExists(atPath: file.path + ".zst") { file = file.appendingPathExtension("zst") }
                    indexedFiles.insert(file.standardizedFileURL)
                    // Automated approval reviews are internal system threads, separate from Agent conversations.
                    guard r.string(8) != "guardian_review" else { return }
                    let isSideChat = hasAttachmentColumn ? !r.string(10).isEmpty
                        : (try? metadata(in: file)?["attached_thread"] as? Bool) == true
                    let cwd = canonicalRoot(r.string(2))
                    let isProjectless = isChat(uuid, cwd: cwd, project: r.string(9), kind: r.string(8)) {
                        try? metadata(in: file)
                    }
                    let roots = isProjectless ? [] : sessionRoots(uuid, project: r.string(9), cwd: cwd)
                    if !fm.fileExists(atPath: file.path) { missingRollouts[uuid] = index.sessions.count }
                    index.sessions.append(Session(agent: .codex, uuid: uuid, title: titleOrFallback(r.string(1)),
                        roots: roots, created: date(r.number(3)), updated: date(r.number(4)), archived: r.number(6) != 0,
                        isChild: r.string(8) == "subagent" || r.string(7).contains("\"subagent\""),
                        isSideChat: isSideChat, projectID: nil, sourceFile: file, isProjectless: isProjectless,
                        isHeadlessExec: r.string(7) == "exec", isCodexCLI: r.string(7) == "cli"))
                }
                index.available = true
            } catch {
                index.issues.append(error.localizedDescription)
                index.usageIndexIncomplete = true
            }
        }
        // CLI-only installs and just-created threads may not have a SQLite index entry.
        lazy var titles = readTitles(root.appendingPathComponent("session_index.jsonl"))
        for dir in ["sessions", "archived_sessions"] {
            let folder = root.appendingPathComponent(dir)
            guard fm.fileExists(atPath: folder.path), let files = fm.enumerator(at: folder, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles) else { continue }
            index.available = true
            for case let file as URL in files {
                var stem = file
                if stem.pathExtension == "zst" { stem.deletePathExtension() }
                guard stem.pathExtension == "jsonl", !indexedFiles.contains(file.standardizedFileURL) else { continue }
                do {
                    guard let meta = try metadata(in: file), meta["thread_source"] as? String != "guardian_review" else { continue }
                    // Desktop rollout names can append another UUID after the thread ID.
                    let basename = stem.deletingPathExtension().lastPathComponent.prefix { $0 != "_" }
                    let rawID = meta["id"] as? String ?? String(basename.suffix(36))
                    guard let id = UUID(uuidString: rawID)?.uuidString.lowercased() else { continue }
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
                    let cwd = canonicalRoot(meta["cwd"] as? String ?? "")
                    let project = meta["project_id"] as? String ?? ""
                    let isProjectless = state == nil && isChat(id, cwd: cwd, project: project,
                                                               kind: meta["thread_source"] as? String ?? "") { meta }
                    let roots = isProjectless || (state != nil && projectless.contains(id)) ? [] : sessionRoots(id, project: project, cwd: cwd)
                    index.sessions.append(Session(agent: .codex, uuid: id, title: titleOrFallback(titles[id] ?? ""),
                        roots: roots, created: created, updated: modified ?? created ?? .distantPast,
                        archived: dir == "archived_sessions",
                        isChild: meta["thread_source"] as? String == "subagent" || meta["source"] is [String: Any],
                        isSideChat: meta["attached_thread"] as? Bool == true, projectID: nil, sourceFile: file,
                        isProjectless: isProjectless, isHeadlessExec: meta["source"] as? String == "exec",
                        isCodexCLI: meta["source"] as? String == "cli"))
                } catch { continue }
            }
        }
        return index
    }

    private static func date(_ seconds: Int64) -> Date { Date(timeIntervalSince1970: TimeInterval(seconds)) }
    private static func titleOrFallback(_ title: String) -> String { title.isEmpty ? "Untitled session" : title }

    private static func readTitles(_ url: URL) -> [String: String] {
        var titles: [String: String] = [:]
        try? readLines(url) { line in
            if let entry = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
               let id = entry["id"] as? String, let name = entry["thread_name"] as? String { titles[id.lowercased()] = name }
            return true
        }
        return titles
    }

    private static func metadata(in file: URL) throws -> [String: Any]? {
        var result: [String: Any]?
        try readLines(file) { line in
            guard line.range(of: metaMarker) != nil,
                  let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  obj["type"] as? String == "session_meta" else { return false }
            result = obj["payload"] as? [String: Any]
            return false
        }
        return result
    }

    static func usage(in session: Session) throws -> Metering {
        let clock = TimestampReader()
        let turnContextMarker = Data("\"turn_context\"".utf8)
        var meter = Metering(), previous: Int?, currentModel: String?
        var pendingTokens = 0
        try readLines(session.sourceFile) { line in
            if line.range(of: turnContextMarker) != nil,
               let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
               obj["type"] as? String == "turn_context" {
                currentModel = (obj["payload"] as? [String: Any])?["model"] as? String
                return true
            }
            // The payload can precede either type field and be longer than any fixed prefix.
            guard line.range(of: usageMarker) != nil, line.range(of: eventMarker) != nil,
                  let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any], obj["type"] as? String == "event_msg",
                  let payload = obj["payload"] as? [String: Any], payload["type"] as? String == "token_count" else { return true }
            let info = payload["info"] as? [String: Any]
            let totalUsage = info?["total_token_usage"] as? [String: Any]
            let lastUsage = info?["last_token_usage"] as? [String: Any]
            let total = (totalUsage?["total_tokens"] as? Int).flatMap { $0 >= 0 ? $0 : nil }
            let last = (lastUsage?["total_tokens"] as? Int).flatMap { $0 >= 0 ? $0 : nil }
            var delta = last ?? total ?? 0
            if let total {
                // Only a drop below the last reported total is a reset. An
                // incremental-only event may precede a repeated or lagging total.
                if let previous, total < previous {
                    pendingTokens = 0
                } else if previous != nil || pendingTokens > 0 {
                    let advance = total - (previous ?? 0)
                    let uncounted = max(0, advance - pendingTokens)
                    // The first total may include tokens inherited from a fork.
                    delta = previous == nil ? min(delta, uncounted) : uncounted
                    pendingTokens = max(0, pendingTokens - advance)
                }
                previous = total
            } else if let last {
                let sum = pendingTokens.addingReportingOverflow(last)
                pendingTokens = sum.overflow ? .max : sum.partialValue
            }
            guard let stamp = obj["timestamp"] as? String, let at = clock.read(stamp) else {
                meter.unattributed += max(0, delta)
                return true
            }
            // Forks can carry earlier messages and the parent's cumulative baseline.
            guard at >= (session.created ?? .distantPast) else { return true }
            if delta > 0 {
                let key = "\(stamp)/\(total ?? -1)/\(delta)"
                var newInput: Int?, cached: Int?, output: Int?
                if let lastUsage, last == delta,
                   let rawIn = lastUsage["input_tokens"] as? Int, rawIn >= 0,
                   let cachedIn = lastUsage["cached_input_tokens"] as? Int, (0...rawIn).contains(cachedIn),
                   let out = lastUsage["output_tokens"] as? Int, out >= 0 {
                    newInput = rawIn - cachedIn
                    cached = cachedIn
                    output = out
                }
                meter.events.append(UsageEvent(
                    date: at, tokens: delta, requestID: key,
                    inputTokens: newInput, cachedTokens: cached, outputTokens: output, model: currentModel
                ))
            }
            if let limits = payload["rate_limits"] as? [String: Any],
               (limits["limit_id"] as? String ?? "codex") == "codex" {
                let windows = ["primary", "secondary"].compactMap { field -> Quota? in
                    guard let window = limits[field] as? [String: Any], let minutes = window["window_minutes"] as? Int,
                          let used = window["used_percent"] as? Double, (0...100).contains(used) else { return nil }
                    let resets = (window["resets_at"] as? Double).map(Date.init(timeIntervalSince1970:))
                    return Quota(minutes: minutes, usedPercent: used, resets: resets, observed: at)
                }
                if !windows.isEmpty || (limits["primary"] is NSNull && limits["secondary"] is NSNull) {
                    meter.recordQuotas(windows, observed: at)
                }
            }
            return true
        }
        return meter
    }

    static func messages(in session: Session) throws -> [Message] {
        try transcript(in: session, turn: nil, answer: nil).messages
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

    static func transcript(in session: Session, turn: String?, answer: String?) throws -> (messages: [Message], reply: Message?) {
        var active: String?
        var reply: Message?
        var messages: [Message] = []
        var lastWasItem: Bool?
        let item = Data("response_item".utf8), message = Data("\"message\"".utf8)
        let user = Data("\"user\"".utf8), assistant = Data("\"assistant\"".utf8)
        let userEvent = Data("user_message".utf8), agentEvent = Data("agent_message".utf8)
        let started = Data("task_started".utf8), context = Data("turn_context".utf8)
        try readLines(session.sourceFile) { line in
            // Key order is arbitrary. A long content field can precede the type, role or turn ID.
            let isItem = line.range(of: item) != nil && line.range(of: message) != nil &&
                (line.range(of: user) != nil || line.range(of: assistant) != nil)
            let isEvent = line.range(of: eventMarker) != nil && (line.range(of: userEvent) != nil || line.range(of: agentEvent) != nil)
            let isBoundary = turn != nil && (line.range(of: started) != nil || line.range(of: context) != nil)
            guard isItem || isEvent || isBoundary, let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let payload = obj["payload"] as? [String: Any] else { return true }
            if isBoundary, obj["type"] as? String == "turn_context" || payload["type"] as? String == "task_started",
               let id = payload["turn_id"] as? String { active = id }
            guard let type = payload["type"] as? String else { return true }
            let text: String, isUser: Bool, fromItem: Bool
            if obj["type"] as? String == "response_item", type == "message",
               let role = payload["role"] as? String, ["user", "assistant"].contains(role),
               let content = payload["content"] as? [[String: Any]] {
                text = content.compactMap { block -> String? in
                    guard let kind = block["type"] as? String, ["input_text", "output_text", "text"].contains(kind) else { return nil }
                    return block["text"] as? String
                }.joined(separator: "\n")
                isUser = role == "user"
                fromItem = true
                if isUser && (text.hasPrefix("<environment_context>") || text.hasPrefix("# AGENTS.md instructions") || text.hasPrefix("<subagent_notification>")) { return true }
            } else if obj["type"] as? String == "event_msg", ["user_message", "agent_message"].contains(type),
                      let body = payload["message"] as? String {
                text = body
                isUser = type == "user_message"
                fromItem = false
            } else { return true }
            guard !text.isEmpty else { return true }
            if let origin = lastWasItem, origin != fromItem, let last = messages.last, last.isUser == isUser && last.text == text {
                lastWasItem = nil
                return true
            }
            messages.append(Message(id: messages.count, isUser: isUser, text: text))
            if let turn, active == turn, !isUser, text == answer { reply = messages.last }
            lastWasItem = fromItem
            return true
        }
        return (messages, reply)
    }
}
