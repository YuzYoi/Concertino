import Darwin
import Foundation

// A bounds-checked reader for the few scalar fields used in Antigravity's local
// protobuf metadata. Length-delimited fields stay as slices of the original blob.
struct WireMessage {
    let data: Data
    init(_ data: Data) { self.data = data }

    private func varint(_ cursor: inout Int) -> UInt64? {
        var value: UInt64 = 0
        for shift in stride(from: 0, through: 63, by: 7) {
            guard cursor < data.endIndex else { return nil }
            let byte = data[cursor]
            cursor += 1
            if shift == 63 && byte > 1 { return nil }
            value |= UInt64(byte & 0x7f) << shift
            if byte < 128 { return value }
        }
        return nil
    }

    private func fields(_ visit: (Int, UInt64?, Data?) -> Bool) {
        var cursor = data.startIndex
        while cursor < data.endIndex {
            guard let tag = varint(&cursor), tag > 0, tag >> 3 <= UInt64(Int32.max) else { return }
            let number = Int(tag >> 3)
            switch tag & 7 {
            case 0:
                guard let n = varint(&cursor) else { return }
                if !visit(number, n, nil) { return }
            case 2:
                guard let length = varint(&cursor), length <= UInt64(data.endIndex - cursor) else { return }
                let end = cursor + Int(length)
                if !visit(number, nil, data[cursor..<end]) { return }
                cursor = end
            case 1, 5:
                let length = tag & 7 == 1 ? 8 : 4
                guard length <= data.endIndex - cursor else { return }
                cursor += length
            default: return
            }
        }
    }
    private func unsignedInteger(_ field: Int) -> UInt64? {
        var result: UInt64?
        fields { n, value, _ in
            if n == field, let value { result = value; return false }
            return true
        }
        return result
    }
    func integer(_ field: Int) -> Int? {
        unsignedInteger(field).flatMap(Int.init(exactly:))
    }
    fileprivate func tokenCount(_ field: Int) -> Int? {
        // Protobuf omits zero counters. A present, overflowing value is a damaged request.
        Int32(exactly: unsignedInteger(field) ?? 0).map(Int.init)
    }
    func message(_ field: Int) -> WireMessage? {
        var result: WireMessage?
        fields { n, _, bytes in
            if n == field, let bytes { result = WireMessage(bytes); return false }
            return true
        }
        return result
    }
    func messages(_ field: Int) -> [WireMessage] {
        var result: [WireMessage] = []
        fields { n, _, bytes in
            if n == field, let bytes { result.append(WireMessage(bytes)) }
            return true
        }
        return result
    }
    func text(_ field: Int) -> String? {
        guard let bytes = message(field)?.data else { return nil }
        return String(data: bytes, encoding: .utf8)
    }
    func nonemptyText(_ field: Int) -> String? {
        guard let value = text(field), !value.isEmpty else { return nil }
        return value
    }
    var timestamp: Date? {
        guard let seconds = integer(1), seconds > 0 else { return nil }
        return Date(timeIntervalSince1970: Double(seconds) + Double(integer(2) ?? 0) / 1e9)
    }
}

enum AntigravitySource {
    enum Origin: String {
        case desktop, cli

        init?(source: String, dataDirectory: String) {
            switch source {
            case "CORTEX_TRAJECTORY_SOURCE_CLI", "cli": self = .cli
            case "desktop": self = .desktop
            default:
                switch dataDirectory {
                case "antigravity": self = .desktop
                case "antigravity-cli": self = .cli
                default: return nil
                }
            }
        }
    }

    struct FolderConfig: Decodable {
        struct Resources: Decodable {
            struct Resource: Decodable {
                struct GitFolder: Decodable { let folderUri: String? }
                let folderUri: String?
                let gitFolder: GitFolder?
            }
            let resources: [Resource]?
        }
        let id: String
        let name: String?
        struct Sidecar: Decodable { let sidecarId: String? }
        let sidecar: Sidecar?
        struct Grants: Decodable {
            struct Rules: Decodable { let allow: [String]? }
            let permissionGrants: Rules?
        }
        let permissionGrants: Grants?
        let projectResources: Resources?
        // Desktop can create a second project when it discovers a sidecar. The
        // original may carry the same sidecar ID, but its own ID matches the suffix.
        var automationCopyOwner: String? {
            let prefix = "concertino-"
            guard let name = sidecar?.sidecarId, name.hasPrefix(prefix),
                  let owner = UUID(uuidString: String(name.dropFirst(prefix.count))),
                  owner != UUID(uuidString: id) else { return nil }
            return owner.uuidString.lowercased()
        }

        var folders: [String] {
            (projectResources?.resources ?? []).compactMap { IndexedPath.root($0.folderUri ?? $0.gitFolder?.folderUri ?? "") }
        }
    }

    static func folderProjects(at root: URL) -> [FolderConfig] {
        let config = root.deletingLastPathComponent().appendingPathComponent("config/projects")
        let files = (try? FileManager.default.contentsOfDirectory(at: config, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { file in
            guard file.pathExtension == "json", let data = try? Data(contentsOf: file) else { return nil }
            return try? JSONDecoder().decode(FolderConfig.self, from: data)
        }
    }

    static func projectPaths(at root: URL, includeSidecars: Bool = true) -> [String: [String]] {
        folderProjects(at: root).reduce(into: [:]) { paths, project in
            guard project.automationCopyOwner == nil, includeSidecars || project.sidecar == nil else { return }
            paths[project.id] = project.folders
        }
    }

    static func index(at root: URL, conversation: UUID? = nil) -> SourceIndex {
        index(at: root, conversation: conversation, reusing: nil).0
    }

    /// The host has permission for one already selected file. Revalidate its
    /// matching summary without selecting a transcript or opening a mirror.
    static func currentGroupSource(_ original: Session, at root: URL) throws -> Session {
        let changed = SourceError.unavailable("The source changed.")
        guard original.agent == .antigravity, original.sourceFile.isFileURL,
              let id = UUID(uuidString: original.uuid), id.uuidString.lowercased() == original.uuid,
              let origin = original.antigravityOrigin, original.parentSessionID == nil,
              SessionFilter(includesAntigravityCLI: true).matches(original) else { throw changed }

        let directory = original.sourceFile.deletingLastPathComponent().deletingLastPathComponent()
        guard directory.path == root.path || directory.path == root.deletingLastPathComponent().path + "/antigravity-cli",
              original.sourceFile.path == directory.path + "/conversations/" + original.uuid + ".db" else { throw changed }
        let database = directory.appendingPathComponent("conversation_summaries.db")
        for suffix in ["", "-wal", "-shm", "-journal"] {
            var info = stat()
            if lstat(database.path + suffix, &info) != 0 {
                guard !suffix.isEmpty, errno == ENOENT else { throw changed }
                continue
            }
            guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1, info.st_uid == geteuid(),
                  info.st_flags & UInt32(SF_DATALESS) == 0 else { throw changed }
        }
        let paths = original.projectID.map { [$0: original.roots] } ?? [:]
        let index = summaries(at: directory, conversation: id, projectPaths: paths,
                              forDispatch: true, groupIdentityOnly: true)
        guard index.issues.isEmpty, index.sessions.count == 1, let current = index.sessions.first,
              current.id == original.id, current.sourceFile == original.sourceFile,
              current.antigravityOrigin == origin, current.projectID == original.projectID,
              current.isProjectless == original.isProjectless, Set(current.roots) == Set(original.roots),
              !current.archived, !current.isChild, current.title == original.title else { throw changed }
        return current
    }

    // The dispatch lock protects a single queue write. Check both native
    // summaries once, without choosing a transcript or waiting for a sync.
    static func canSendToDesktop(_ uuid: String, at root: URL, project: String, directory: String) -> Bool {
        guard let id = UUID(uuidString: uuid) else { return false }
        let paths = projectPaths(at: root)
        guard paths[project]?.contains(directory) == true else { return false }
        let desktop = summaries(at: root, conversation: id, projectPaths: paths, forDispatch: true)
        guard desktop.issues.isEmpty, desktop.sessions.count == 1, let current = desktop.sessions.first,
              current.projectID == project, current.roots.contains(directory), current.allowsStoredLink,
              !current.isAntigravityCLI else { return false }
        let cli = root.deletingLastPathComponent().appendingPathComponent("antigravity-cli")
        let mirror = summaries(at: cli, conversation: id, projectPaths: paths, forDispatch: true)
        // A mirror can supply the origin, but can't override an archive or
        // turn a CLI conversation into a desktop destination.
        guard mirror.issues.isEmpty, mirror.sessions.count <= 1 else { return false }
        guard let other = mirror.sessions.first else { return current.isAntigravityDesktop }
        return !other.archived && !other.isChild && !other.isAntigravityCLI &&
            (other.updated <= current.updated || (other.projectID == project && other.roots.contains(directory))) &&
            (current.isAntigravityDesktop || other.isAntigravityDesktop)
    }

    // Retain only which database covered the other. Never cache dialogue or
    // summary fields here, and revalidate both files and their WALs on every scan.
    struct MirrorChoice: Sendable {
        let preferred: TranscriptVersion
        let alternate: TranscriptVersion
        let origin: Origin?
        let useAlternate: Bool
        let keepPreferredUsage: Bool
    }

    static func index(at root: URL, conversation: UUID? = nil, reusing previous: [String: MirrorChoice]?)
        -> (SourceIndex, [String: MirrorChoice]) {
        let configs = folderProjects(at: root).filter { $0.automationCopyOwner == nil }
        let projectPaths = Dictionary(configs.map { ($0.id, $0.folders) }, uniquingKeysWith: { first, _ in first })
        let cli = root.deletingLastPathComponent().appendingPathComponent("antigravity-cli")
        var index = SourceIndex()
        index.registered = Set(projectPaths.values.joined())
        for project in configs {
            guard let name = project.name, !name.isEmpty else { continue }
            for path in project.folders { index.projectNames[path, default: []].insert(name) }
        }
        var sessions: [String: Session] = [:]
        for directory in [root, cli] {
            let source = summaries(at: directory, conversation: conversation, projectPaths: projectPaths)
            index.available = index.available || source.available
            index.issues.append(contentsOf: source.issues)
            index.usageIndexIncomplete = index.usageIndexIncomplete || source.usageIndexIncomplete
            for var session in source.sessions {
                if let previous = sessions[session.uuid] {
                    let desktop = previous.antigravityOrigin
                    let mirror = session.antigravityOrigin
                    let archived = previous.archived || session.archived
                    let parents = Set([previous.parentSessionID, session.parentSessionID].compactMap { $0 })
                    let isChild = previous.isChild || session.isChild
                    let other = previous.updated >= session.updated ? session : previous
                    if previous.updated >= session.updated { session = previous }
                    session.isChild = isChild
                    session.parentSessionID = parents.count == 1 ? parents.first : nil
                    if isChild, session.parentSessionID != nil {
                        // A newer mirror can lack the native child metadata.
                        session.agentNickname = session.agentNickname ?? other.agentNickname
                        if session.title == Session.untitledTitle { session.title = other.title }
                    }
                    // Dates choose fresh metadata. Conflicting origin evidence must never dispatch a turn.
                    session.antigravityOrigin = desktop != nil && mirror != nil && desktop != mirror ? nil : desktop ?? mirror
                    // Never resurrect an archived conversation when a desktop/CLI mirror updates later.
                    session.archived = archived
                }
                sessions[session.uuid] = session
            }
        }
        var choices: [String: MirrorChoice] = [:]
        index.sessions = sessions.values.map {
            selectBody(for: $0, at: root, readsUsage: conversation == nil, previous: previous, choices: &choices)
        }
        return (index, choices)
    }

    static func nativeBody(for origin: Origin, conversation: String, at root: URL) -> URL {
        let directory = origin == .desktop ? root : root.deletingLastPathComponent().appendingPathComponent("antigravity-cli")
        return directory.appendingPathComponent("conversations/\(conversation).db")
    }

    static func alternateBody(for session: Session, at root: URL) -> URL? {
        let desktop = nativeBody(for: .desktop, conversation: session.uuid, at: root)
        let cli = nativeBody(for: .cli, conversation: session.uuid, at: root)
        let candidate = session.sourceFile.path == desktop.path ? cli : desktop
        return FileManager.default.fileExists(atPath: candidate.path) ? candidate : nil
    }

    private static func selectBody(for item: Session, at root: URL, readsUsage: Bool,
                                   previous: [String: MirrorChoice]?, choices: inout [String: MirrorChoice]) -> Session {
        var preferred = item
        if let origin = item.antigravityOrigin {
            preferred.sourceFile = nativeBody(for: origin, conversation: item.uuid, at: root)
        }
        guard let alternate = alternateBody(for: preferred, at: root) else { return preferred }
        var mirror = preferred
        mirror.sourceFile = alternate
        if !FileManager.default.fileExists(atPath: preferred.sourceFile.path) { return mirror }
        let cacheable = readsUsage && previous != nil
        let first = cacheable ? TranscriptVersion(preferred) : nil
        let second = cacheable ? TranscriptVersion(mirror) : nil
        if let choice = previous?[item.uuid], choice.preferred == first, choice.alternate == second,
           choice.origin == item.antigravityOrigin {
            choices[item.uuid] = choice
            if choice.keepPreferredUsage { mirror.antigravityMeteringFile = preferred.sourceFile }
            return choice.useAlternate ? mirror : preferred
        }
        let mirrorRank = bodyRank(alternate), preferredRank = bodyRank(preferred.sourceFile)
        let newer = mirrorRank > preferredRank
        let useAlternate: Bool
        if !newer && item.antigravityOrigin != nil {
            // A native lead or tie needs no dialogue read, but still cache
            // the decision after validating both databases and their WALs.
            useAlternate = false
        } else {
            guard let mirrorMessages = try? messages(in: mirror) else { return preferred }
            guard let preferredMessages = try? messages(in: preferred) else { return mirror }
            // A higher step number can belong to a partial mirror. Require the
            // original dialogue in order, allowing inserted messages and renumbering.
            useAlternate = (newer || mirrorMessages.count > preferredMessages.count)
                && preserves(preferredMessages, in: mirrorMessages)
        }
        var reliable = mirrorRank.0 >= -1 && preferredRank.0 >= -1
        if useAlternate && readsUsage {
            // Transcript sync and usage sync can finish independently. Read one
            // metering stream to avoid adding replicated events without request IDs.
            if !preservesUsage(from: preferred.sourceFile, in: alternate, reliable: &reliable) {
                mirror.antigravityMeteringFile = preferred.sourceFile
            }
        }
        if reliable, let first, let second,
           first == TranscriptVersion(preferred), second == TranscriptVersion(mirror) {
            choices[item.uuid] = MirrorChoice(preferred: first, alternate: second, origin: item.antigravityOrigin,
                useAlternate: useAlternate, keepPreferredUsage: mirror.antigravityMeteringFile != nil)
        }
        return useAlternate ? mirror : preferred
    }

    private static func preserves(_ original: [Message], in candidate: [Message]) -> Bool {
        var next = 0
        for message in candidate where next < original.count {
            if message.isUser == original[next].isUser, message.text == original[next].text { next += 1 }
        }
        return next == original.count
    }

    private static func preservesUsage(from original: URL, in candidate: URL, reliable: inout Bool) -> Bool {
        guard let known = try? usage(in: ReadDatabase(original)) else { reliable = false; return true }
        guard !known.events.isEmpty || known.unattributed > 0 else { return true }
        guard let mirrored = try? usage(in: ReadDatabase(candidate)) else { reliable = false; return false }
        guard mirrored.unattributed >= known.unattributed else { return false }
        var counts: [UsageEvent: Int] = [:]
        for event in mirrored.events { counts[event, default: 0] += 1 }
        for event in known.events {
            guard let count = counts[event], count > 0 else { return false }
            counts[event] = count - 1
        }
        return true
    }

    private static func bodyRank(_ url: URL) -> (Int64, Date) {
        do {
            let db = try ReadDatabase(url)
            var last: Int64 = -1
            try db.rows("SELECT idx FROM steps WHERE step_payload IS NOT NULL ORDER BY idx DESC LIMIT 1") { last = $0.number(0) }
            let stamp = UsageFileStamp(url)
            return (last, max(stamp?.file ?? .distantPast, stamp?.wal ?? .distantPast))
        } catch { return (-2, .distantPast) }
    }

    private static func summaries(at root: URL, conversation: UUID?, projectPaths: [String: [String]],
                                  forDispatch: Bool = false, groupIdentityOnly: Bool = false) -> SourceIndex {
        var index = SourceIndex()
        let fm = FileManager.default
        let database = root.appendingPathComponent("conversation_summaries.db")
        guard access(database.path, F_OK) == 0 else {
            if errno != ENOENT {
                index.reportUnreadableRecords()
            } else if !forDispatch && fm.fileExists(atPath: root.appendingPathComponent("conversations").path) {
                index.issues.append("This version does not contain a conversation_summaries.db index.")
                index.usageIndexIncomplete = true
            }
            return index
        }
        do {
            let db = try ReadDatabase(database, waitIfBusy: !forDispatch)
            let columns = try db.columns("conversation_summaries")
            let parent = columns.contains("parent_conversation_id") ? "parent_conversation_id" : "''"
            let project = columns.contains("project_id") ? "project_id" : "''"
            let archived = groupIdentityOnly ? "COALESCE(CAST(archived AS TEXT), '') != '0'" : "archived"
            let archiveFlag = columns.contains("archived") ? archived : "0"
            let source = columns.contains("source") ? "source" : "''"
            let directory = columns.contains("app_data_dir") ? "app_data_dir" : "''"
            let filter = conversation.map { " WHERE conversation_id = '\($0.uuidString.lowercased())' COLLATE NOCASE" } ?? ""
            var archivedIDs: Set<String> = []
            // Antigravity 2.x stores the archive flag on the conversation's search chunks.
            // Older local indexes can lack the search table entirely.
            if !columns.contains("archived") {
                do {
                    let fts = groupIdentityOnly ? try db.columns("conversations_fts") : try? db.columns("conversations_fts")
                    if fts?.contains("archived") == true {
                        let flag = groupIdentityOnly ? archived : "archived = 1"
                        let clause = filter.isEmpty ? " WHERE " + flag : filter + " AND " + flag
                        try db.rows("SELECT DISTINCT conversation_id FROM conversations_fts" + clause) {
                            archivedIDs.insert($0.string(0).lowercased())
                        }
                    }
                } catch { index.issues.append("The Antigravity archive index could not be read.") }
            }
            let workspace = columns.contains("workspace_uris") ? "workspace_uris" : "''"
            let title = columns.contains("title") ? "title" : "''"
            let nickname = !groupIdentityOnly && columns.contains("agent_name") ? "agent_name" : "''"
            // Desktop stores a short task name in the native summary, independently
            // of the agent's role. Don't scan each child's transcript at startup.
            let summary = !groupIdentityOnly && columns.contains("raw_summary") && columns.contains("parent_conversation_id")
                ? "CASE WHEN parent_conversation_id <> '' AND length(raw_summary) BETWEEN 1 AND 65536 THEN raw_summary END"
                : "NULL"
            // Some local databases use epoch seconds or milliseconds instead of ISO 8601.
            let modified = """
                CASE WHEN typeof(last_modified_time) IN ('integer', 'real') OR
                          (length(last_modified_time) IN (10, 13) AND last_modified_time NOT GLOB '*[^0-9]*')
                     THEN CASE WHEN CAST(last_modified_time AS INTEGER) >= 100000000000
                               THEN CAST(last_modified_time AS INTEGER) / 1000 ELSE last_modified_time END
                     ELSE strftime('%s', last_modified_time) END
                """
            try db.rows("""
                SELECT conversation_id, \(title), \(workspace), \(modified), \(project), \(parent), \(archiveFlag),
                       \(source), \(directory), \(nickname), \(summary) FROM conversation_summaries
                """ + filter) { row in
                guard let uuid = UUID(uuidString: row.string(0))?.uuidString.lowercased() else { return }
                let raw = row.string(2)
                let uris = (try? JSONDecoder().decode([String].self, from: Data(raw.utf8))) ?? [raw]
                let direct = uris.compactMap(groupIdentityOnly ? IndexedPath.absolute : IndexedPath.root)
                if groupIdentityOnly && !raw.isEmpty && direct.count != uris.count {
                    throw SourceError.unavailable("The source changed.")
                }
                let pid = row.string(4)
                let isProjectless = pid == "outside-of-project"
                let roots = isProjectless ? [] : (direct.isEmpty ? projectPaths[pid] ?? [] : direct)
                let file = root.appendingPathComponent("conversations/\(uuid).db")
                let updated = Date(timeIntervalSince1970: Double(row.number(3)))
                let parent = UUID(uuidString: row.string(5))?.uuidString.lowercased()
                let owner = parent.flatMap { $0 == uuid ? nil : $0 }
                let task = owner.flatMap { childMetadata(row.bytes(10), owner: $0) }
                let agent = owner == nil ? nil : shortLabel(row.string(9)) ?? task?.role
                let name = row.string(1).trimmingCharacters(in: .whitespacesAndNewlines)
                index.sessions.append(Session(agent: .antigravity, uuid: uuid,
                    title: name.isEmpty || name == Session.untitledTitle
                        ? task?.title ?? Session.untitledTitle : Session.clientTitle(name), roots: roots,
                    created: nil, updated: updated, archived: row.number(6) != 0 || archivedIDs.contains(uuid),
                    isChild: !row.string(5).isEmpty, isSideChat: false, projectID: pid, sourceFile: file,
                    isProjectless: isProjectless, antigravityOrigin: Origin(source: row.string(7), dataDirectory: row.string(8)),
                    parentSessionID: owner.map { "antigravity/" + $0 }, agentNickname: agent))
            }
            index.available = true
        } catch {
            index.issues.append(error.localizedDescription)
            index.usageIndexIncomplete = true
        }
        return index
    }

    private static func shortLabel(_ text: String?) -> String? {
        guard let value = text?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty,
              value.utf8.count <= 512, value.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return value
    }

    private static func childMetadata(_ data: Data, owner: String) -> (role: String?, title: String?)? {
        guard let child = WireMessage(data).message(17), child.text(5)?.lowercased() == owner else { return nil }
        let task = child.message(8)
        return (shortLabel(child.message(4)?.text(1)) ?? shortLabel(task?.text(1)), shortLabel(task?.text(2)))
    }

    static func created(in db: ReadDatabase) throws -> Date? {
        var date: Date?
        try db.rows("SELECT metadata FROM steps WHERE metadata IS NOT NULL ORDER BY idx LIMIT 1") {
            date = WireMessage($0.bytes(0)).message(1)?.timestamp
        }
        return date
    }

    struct GenerationModel {
        let requestID: Data
        let id: String
        let label: String
        let modelEnum: Int?

        init?(_ data: Data) {
            guard let generation = WireMessage(data).message(1),
                  let usage = generation.message(4),
                  let request = usage.message(11)?.data, !request.isEmpty, request.count <= 512,
                  let model = generation.text(19), !model.isEmpty else { return nil }
            let name = generation.text(21)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            requestID = request
            id = model
            label = name.isEmpty ? model : name
            modelEnum = usage.integer(1)
        }

        func matches(_ variant: String) -> Bool {
            func normalized(_ value: String) -> String {
                value.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: "-")
            }
            return id == variant || normalized(label) == normalized(variant)
        }

        /// Only the generation that produced this specific assistant reply
        /// counts. A more recent generation can be a tool call or a summary.
        static func read(in db: ReadDatabase, reply: Int, recentOnly: Bool) throws -> Self? {
            var requestID: Data?
            try db.rows("SELECT metadata FROM steps WHERE idx=\(reply)") {
                requestID = WireMessage($0.bytes(0)).message(9)?.message(11)?.data
            }
            guard let requestID, !requestID.isEmpty, requestID.count <= 512 else { return nil }
            let hex = requestID.map { String(format: "%02x", $0) }.joined()
            // The composer is advisory. Bound its work without limiting delivery verification.
            let recent = recentOnly
                ? "idx IN (SELECT idx FROM gen_metadata ORDER BY idx DESC LIMIT 16) AND length(data) BETWEEN 1 AND 4194304 AND "
                : ""
            var observed: Self?
            try db.rows("SELECT data FROM gen_metadata WHERE \(recent)instr(data, X'\(hex)') > 0 ORDER BY idx DESC") { row in
                guard observed == nil, let model = Self(row.bytes(0)), model.requestID == requestID else { return }
                observed = model
            }
            return observed
        }

        var effortInID: String? { ReplyCatalog.antigravityEfforts.first { id.hasSuffix("-" + $0) } }

        var replySettings: RecordedReplySettings {
            let suffix = effortInID
            let level = ReplyCatalog.antigravityEfforts.first { label.lowercased().hasSuffix(" (" + $0 + ")") }
            let model = suffix.map { String(id.dropLast($0.count + 1)) } ?? id
            let title = level.map { String(label.dropLast($0.count + 3)) } ?? (label == id ? model : label)
            return RecordedReplySettings(model: model, title: title, effort: level ?? suffix)
        }
    }

    static func normalizedUsageLabel(_ label: String) -> String {
        for (legacy, current) in [
            ("Gemini 4 Neon", "Gemini Neon"),
            ("Gemini 4 Carbon", "Gemini Carbon"),
            ("Gemini 4 Hydrogen", "Gemini Hydrogen"),
            ("Gemini 4 Helium", "Gemini Helium")
        ] {
            if label == legacy { return current }
            if label.hasPrefix(legacy + " (") {
                return current + label.dropFirst(legacy.count)
            }
        }
        return label
    }

    private static func modelLabels(in db: ReadDatabase) -> (byRequest: [String: String], byEnum: [Int: String]) {
        var byRequest: [String: String] = [:]
        var byEnum: [Int: String] = [:]
        var ambiguousEnums: Set<Int> = []
        // Some older stores have no generation table. Read each bounded record
        // once, and retain only a label keyed by the exact native request ID
        // (plus an unambiguous same-database model-enum fallback).
        try? db.rows("SELECT data FROM gen_metadata WHERE length(data) BETWEEN 1 AND 33554432 ORDER BY idx DESC") { row in
            guard let model = GenerationModel(row.bytes(0)),
                  let key = String(data: model.requestID, encoding: .utf8) else { return }
            let normalized = normalizedUsageLabel(model.label)
            if byRequest[key] == nil { byRequest[key] = normalized }
            if let code = model.modelEnum, !ambiguousEnums.contains(code) {
                if let existing = byEnum[code], existing != normalized {
                    byEnum.removeValue(forKey: code)
                    ambiguousEnums.insert(code)
                } else {
                    byEnum[code] = normalized
                }
            }
        }
        return (byRequest, byEnum)
    }

    static func usage(in db: ReadDatabase, includingModels: Bool = false) throws -> Metering {
        var meter = Metering()
        let models = includingModels ? modelLabels(in: db) : (byRequest: [:], byEnum: [:])
        // CortexStepMetadata.model_usage is the same request also stored in gen_metadata.
        // Read once. Output already includes the thinking and response subtotals.
        try db.rows("SELECT metadata FROM steps WHERE metadata IS NOT NULL ORDER BY idx") { row in
            let meta = WireMessage(row.bytes(0))
            guard let usage = meta.message(9) else { return }
            guard let rawInput = usage.tokenCount(2), let output = usage.tokenCount(3),
                  let cacheWrite = usage.tokenCount(4), let cacheRead = usage.tokenCount(5) else {
                meter.invalidUsage = true
                return
            }
            let tokens = rawInput + output + cacheWrite + cacheRead
            guard tokens > 0 else { return }
            guard let date = meta.message(8)?.timestamp ?? meta.message(7)?.timestamp ?? meta.message(1)?.timestamp else {
                meter.unattributed += tokens
                return
            }
            let modelRequest = usage.nonemptyText(11)
            let key = modelRequest ?? usage.nonemptyText(12) ?? usage.nonemptyText(7)
            let resolvedModel = modelRequest.flatMap { models.byRequest[$0] }
                ?? usage.integer(1).flatMap { models.byEnum[$0] }
            meter.events.append(UsageEvent(
                date: date, tokens: tokens, requestID: key,
                inputTokens: rawInput + cacheWrite, cachedTokens: cacheRead, outputTokens: output,
                cacheWriteTokens: cacheWrite, model: resolvedModel
            ))
        }
        return meter
    }

    static func messages(in session: Session) throws -> [Message] {
        try transcript(in: session).messages
    }

    struct Transcript {
        var messages: [Message] = []
        var incomplete = false
        var settings = RecordedReplySettings()
        var replyModels: [Int: RecordedReplySettings] = [:]
        var sidecarInputs: Set<Int> = []
        var endedInputs: Set<Int> = []
    }

    // A generation can also belong to a tool or a summary. Only join on
    // the exact request bytes from this reply, never on order or model enum.
    private static func replyModels(in db: ReadDatabase, requests: [Int: Data]) throws -> [Int: RecordedReplySettings] {
        guard !requests.isEmpty else { return [:] }
        var wanted = Set(requests.values)
        var matched: [Data: RecordedReplySettings] = [:]
        do {
            try db.rows("SELECT data FROM gen_metadata WHERE length(data) BETWEEN 1 AND 4194304") { row in
                try Task.checkCancellation()
                guard let generation = GenerationModel(row.bytes(0)),
                      let index = wanted.firstIndex(of: generation.requestID) else { return }
                let key = wanted[index]
                let settings = generation.replySettings
                if settings.model == nil || generation.effortInID.map({ $0 != settings.effort }) == true
                    || matched[key].map({ $0 != settings }) == true {
                    // Never resolve contradictory labels or duplicates by picking the latest.
                    wanted.remove(key)
                    matched[key] = nil
                } else {
                    matched[key] = settings
                }
            }
        } catch is SourceError {
            // Older stores may have only steps. Keep their transcript readable.
            return [:]
        }
        return requests.compactMapValues { matched[$0] }
    }

    // A database may mostly contain model metadata, media or unused pages. Count
    // the steps we actually decode, newest first, on one read-only SQLite cursor.
    private static func recentSteps(in db: ReadDatabase, visit: (Row) throws -> Void) throws -> Bool {
        enum Window: Error { case full }
        let byteLimit = 8 << 20, stepLimit = 16_384
        var bytes = byteLimit, steps = stepLimit
        do {
            // SQLite can measure a BLOB without first loading it into memory.
            try db.rows("""
                SELECT idx, CASE WHEN length(step_payload) <= \(byteLimit) THEN step_payload END,
                       CASE WHEN typeof(step_payload) = 'blob' THEN length(step_payload) ELSE -1 END
                FROM steps WHERE step_payload IS NOT NULL ORDER BY idx DESC LIMIT \(stepLimit + 1)
                """) { row in
                try Task.checkCancellation()
                let size = row.number(2)
                guard steps > 0, size >= 0, size <= bytes else { throw Window.full }
                steps -= 1
                bytes -= Int(size)
                try visit(row)
            }
            return false
        } catch Window.full {
            return true
        }
    }

    static func transcript(in session: Session, checkTermination: Bool = false, forSearch: Bool = false,
                           includeSettings: Bool = false, includeAssignments: Bool = false,
                           includeActivity: Bool = false, recentOnly: Bool = false) throws -> Transcript {
        if includeActivity { try Task.checkCancellation() }
        let db = try ReadDatabase(session.sourceFile)
        if includeActivity { try db.rows("BEGIN") { _ in } }
        var transcript = Transcript()
        var requests: [Int: Data] = [:]
        var currentInput: Int?
        let columns = checkTermination || forSearch || includeActivity ? try db.columns("steps") : []
        let statusColumns = columns.isSuperset(of: ["step_type", "status"]) ? "step_type, status" : "0, 0"
        let payloadOnly = !columns.contains("step_type") && !columns.contains("status")
        let metadata: String
        if forSearch && columns.contains("metadata") { metadata = ", metadata" }
        else if includeActivity && columns.contains("metadata") {
            metadata = ", CASE WHEN length(metadata) BETWEEN 1 AND 4194304 THEN metadata END"
        } else { metadata = "" }
        func consume(_ r: Row) throws {
            if forSearch || includeSettings || includeActivity { try Task.checkCancellation() }
            let id = Int(r.number(0))
            let step = WireMessage(r.bytes(1))
            let input = step.message(19), response = step.message(20), systemMessage = step.message(114)
            if checkTermination {
                let kind = r.number(2)
                let inputStep = kind == 14 || kind == 101 || input != nil || systemMessage != nil
                if inputStep { currentInput = id }
                // Native Cortex steps store CANCELED (6), ERROR (7) or INTERRUPTED (12).
                // Only the input itself or its planner generation can end this turn.
                let status = r.number(3)
                if let currentInput {
                    if (inputStep || kind == 15) && (status == 6 || status == 7 || status == 12) {
                        transcript.endedInputs.insert(currentInput)
                    } else if kind != 17 && step.message(24) == nil {
                        transcript.endedInputs.remove(currentInput)
                    }
                }
            }
            let text: String?
            let isUser: Bool
            var delegated = false
            if let input {
                let parts = input.messages(3).compactMap { $0.text(1) }.joined(separator: "\n")
                text = parts.isEmpty ? input.text(1) ?? input.text(2) : parts
                isUser = true
            } else if let response {
                text = response.nonemptyText(8) ?? response.nonemptyText(1)
                isUser = false
            } else if includeAssignments, session.isChild, let parent = session.parentSessionID,
                      let envelope = systemMessage?.message(4), envelope.text(2)?.lowercased() == session.uuid,
                      let sender = envelope.text(3)?.lowercased(), "antigravity/" + sender == parent,
                      let source = envelope.message(12), source.text(4)?.lowercased() == sender,
                      source.message(1) != nil {
                // Show the addressed instruction only in the child's reader.
                // It isn't a human prompt, a sidecar receipt or part of the MCP transcript.
                text = envelope.text(4)
                isUser = true
                delegated = true
            } else if let envelope = systemMessage?.message(4),
                      let project = session.projectID,
                      envelope.text(2)?.lowercased() == session.uuid,
                      envelope.text(3) == "system",
                      envelope.message(12)?.message(2)?.text(1) == "concertino-" + project {
                // Desktop represents messages delivered by our project sidecar as
                // system events. Only the addressed Concertino message is a chat turn.
                text = envelope.text(4)
                isUser = true
                transcript.sidecarInputs.insert(id)
            } else { return }
            if let text, !text.isEmpty {
                var message = Message(id: id, isUser: isUser, text: text)
                message.isDelegatedTask = delegated
                if !metadata.isEmpty, forSearch || !isUser {
                    let meta = WireMessage(r.bytes(4))
                    if forSearch {
                        message.timestamp = meta.message(8)?.timestamp ?? meta.message(7)?.timestamp ?? meta.message(1)?.timestamp
                    }
                    if includeActivity, !isUser, payloadOnly || (r.number(2) == 15 && r.number(3) == 3),
                       let request = meta.message(9)?.message(11)?.data, (1...512).contains(request.count) {
                        // A Data slice would keep the entire metadata blob alive.
                        requests[id] = request.withUnsafeBytes { Data($0) }
                    }
                }
                transcript.messages.append(message)
            }
        }
        if recentOnly {
            guard !checkTermination, !forSearch, !includeSettings, !includeAssignments, !includeActivity
            else { throw SourceError.unavailable("Unsupported transcript window.") }
            transcript.incomplete = try recentSteps(in: db, visit: consume)
            transcript.messages.reverse()
        } else {
            try db.rows("SELECT idx, step_payload, \(statusColumns)\(metadata) FROM steps ORDER BY idx", consume)
        }
        if includeSettings, let reply = transcript.messages.last(where: { !$0.isUser }),
           let model = try? GenerationModel.read(in: db, reply: reply.id, recentOnly: true) {
            transcript.settings = model.replySettings
        }
        if includeActivity {
            transcript.replyModels = try replyModels(in: db, requests: requests)
            try Task.checkCancellation()
        }
        return transcript
    }
}

extension Session {
    /// Read a bounded window of an explicitly selected conversation, in display order.
    public func antigravityMessageSlice() throws -> (messages: [Message], incomplete: Bool) {
        try Task.checkCancellation()
        guard agent == .antigravity, SessionFilter(includesAntigravityCLI: true).matches(self) else {
            throw SourceError.unavailable("The original session could not be verified.")
        }
        let window = try AntigravitySource.transcript(in: self, recentOnly: true)
        return (window.messages, window.incomplete)
    }

    /// Read only the last completed planner's model metadata, never message
    /// bodies. A tool or summary can have a newer, unrelated generation.
    public func lastAntigravityReplySettings() -> RecordedReplySettings? {
        guard agent == .antigravity, let db = try? ReadDatabase(sourceFile) else { return nil }
        do {
            // Keep the size check, step and matching generation on one snapshot.
            try db.rows("BEGIN") { _ in }
            var reply: Int?
            try db.rows("""
                SELECT idx, length(metadata) FROM steps
                WHERE step_type = 15 AND status = 3
                  AND idx IN (SELECT idx FROM steps ORDER BY idx DESC LIMIT 64)
                ORDER BY idx DESC LIMIT 1
                """) { row in
                if (1...4_194_304).contains(row.number(1)) { reply = Int(row.number(0)) }
            }
            guard let reply else { return nil }
            return try AntigravitySource.GenerationModel.read(in: db, reply: reply, recentOnly: true)?.replySettings
        } catch { return nil }
    }
}

extension AntigravitySource {
    static func history(in session: Session, since start: Date, reusing previous: [SessionReply] = []) throws -> [SessionReply] {
        let db = try ReadDatabase(session.sourceFile)
        guard try db.columns("steps").isSuperset(of: ["idx", "step_type", "status", "step_payload", "metadata"]) else {
            return []
        }
        var replies: [SessionReply] = []
        var pending: (date: Date, step: Int, text: String)?
        let id = session.id
        func finish() {
            guard let turn = pending else { return }
            pending = nil
            // An append usually leaves earlier replies in place. Treat the
            // position as a hint and revalidate each completed turn in full.
            if let prior = previous.dropFirst(replies.count).first,
               prior.matchesCompletedStep(sessionID: id, date: turn.date, step: turn.step, text: turn.text) {
                replies.append(prior)
            } else if let reply = SessionReply(sessionID: id, date: turn.date, text: turn.text, step: turn.step) {
                replies.append(reply)
            }
        }

        // Tool calls and failures invalidate intermediate planner messages.
        // Only inspect the body of successfully finished assistant steps.
        try db.rows("""
            SELECT idx, step_type, status,
                   CASE WHEN step_type = 15 AND status = 3 THEN step_payload END,
                   CASE WHEN step_type = 15 AND status = 3 THEN metadata END
            FROM steps ORDER BY idx
            """) { row in
            try Task.checkCancellation()
            switch row.number(1) {
            case 14, 101: finish()
            case 17: break
            case 15 where row.number(2) == 3:
                pending = nil
                let meta = WireMessage(row.bytes(4))
                guard let date = meta.message(8)?.timestamp ?? meta.message(7)?.timestamp ?? meta.message(1)?.timestamp,
                      date >= start, let answer = WireMessage(row.bytes(3)).message(20),
                      let text = answer.nonemptyText(8) ?? answer.nonemptyText(1) else { return }
                pending = (date, Int(row.number(0)), text)
            default: pending = nil
            }
        }
        finish()
        return replies
    }
}
