import Darwin
import Foundation

enum DesktopAgentTurn {
    struct Request: Encodable {
        let project: String
        let target: String?
        let prompt: String
        let model: String?
    }
    private struct Ready: Decodable {
        let project: String
        let revision: String?
        let pid: Int32?
        let modelSelection: Bool?
        let replyModelSelection: Bool?
    }
    private struct Result: Decodable {
        let exitCode: Int?
        let error: String?
        let retryable: Bool?
        let deliveryUncertain: Bool?
        let acknowledgement: Envelope?
    }
    struct Acknowledgement {
        let uuid: String
        let prompt: String
    }

    struct UncertainDelivery: LocalizedError {
        let errorDescription: String?
    }

    private struct Envelope: Decodable {
        struct Response: Decodable {
            struct NewConversation: Decodable { let conversationId: UUID; let prompt: String }
            struct SendMessage: Decodable { let recipientId: UUID; let content: String }
            let newConversation: NewConversation?
            let sendMessage: SendMessage?
        }
        let response: Response
    }

    private static let fm = FileManager.default
    private static var root: URL { fm.homeDirectoryForCurrentUser.appendingPathComponent(".gemini/antigravity") }

    static func configured(project: String) -> Bool {
        configuredProjects().contains(project)
    }

    static func configuredProjects() -> Set<String> {
        struct Config: Decodable {
            struct Entry: Decodable { let enabled: Bool?; let projectId: String? }
            let sidecars: [String: Entry?]?
        }
        let file = root.deletingLastPathComponent().appendingPathComponent("config/config.json")
        guard let data = try? Data(contentsOf: file),
              let entries = (try? JSONDecoder().decode(Config.self, from: data))?.sidecars else { return [] }
        return Set(entries.compactMap { name, entry in
            guard let entry, entry.enabled == true, let id = entry.projectId, UUID(uuidString: id) != nil,
                  name == "concertino-" + id else { return nil }
            return id
        })
    }

    static func desktopBody(_ uuid: String) -> URL {
        root.appendingPathComponent("conversations/\(uuid).db")
    }

    static func surface(of uuid: String) throws -> String {
        guard let id = UUID(uuidString: uuid) else { throw SourceError.unavailable("Invalid conversation ID.") }
        let index = AntigravitySource.index(at: root, conversation: id)
        guard let origin = index.sessions.first?.antigravityOrigin else {
            throw SourceError.unavailable("The session's origin has not synced. Retry the same request after its project index updates.")
        }
        return origin.rawValue
    }

    private static func queue(for project: String) -> URL {
        root.appendingPathComponent("sidecar_data/concertino-\(project)/data/concertino-turns")
    }

    private struct DispatchFiles {
        let base: URL

        func file(_ ext: String) -> URL { base.appendingPathExtension(ext) }
        func exists(_ ext: String) -> Bool { fm.fileExists(atPath: file(ext).path) }
        var exists: Bool { ["request", "claimed", "output", "result"].contains(where: exists) }
    }

    private static func dispatchFiles(project: String, owner: String, request: String) -> DispatchFiles {
        DispatchFiles(base: queue(for: project).appendingPathComponent("\(owner)_\(request)"))
    }

    static func dispatchRecorded(project: String, owner: String, request: String) -> Bool {
        let files = dispatchFiles(project: project, owner: owner, request: request)
        if files.exists("output") { return true }
        if files.exists("result") {
            guard let data = try? Data(contentsOf: files.file("result")),
                  let result = try? JSONDecoder().decode(Result.self, from: data) else { return true }
            // A preflight error can coexist with a claim left by older workers.
            // A sender exit code or uncertain receipt still requires recovery.
            return result.exitCode != nil || result.deliveryUncertain == true || result.acknowledgement != nil
        }
        return files.exists("request") || files.exists("claimed")
    }

    static func recordedProjects(owner: String, request: String) throws -> [String] {
        let directory = root.appendingPathComponent("sidecar_data")
        let folders: [String]
        do { folders = try fm.contentsOfDirectory(atPath: directory.path) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile { return [] }
        return folders.compactMap { name in
            guard name.hasPrefix("concertino-") else { return nil }
            let project = String(name.dropFirst("concertino-".count))
            guard UUID(uuidString: project) != nil, dispatchFiles(project: project, owner: owner, request: request).exists else { return nil }
            return project
        }
    }

    @discardableResult
    static func checkWorker(project: String, needsModelSelection: Bool = false, needsReplyModel: Bool = false) throws -> String? {
        let queue = queue(for: project)
        let offline = SourceError.unavailable("The desktop sidecar is offline. Reopen Antigravity and retry the same request.")
        let fd = open(queue.appendingPathComponent("worker.lock").path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { throw offline }
        defer { close(fd) }
        guard flock(fd, LOCK_SH | LOCK_NB) < 0, errno == EWOULDBLOCK else { throw offline }
        guard let info = try? JSONDecoder().decode(Ready.self, from: Data(contentsOf: queue.appendingPathComponent("ready.json"))),
              info.project == project, let pid = info.pid, pid > 0, kill(pid, 0) == 0 else { throw offline }
        // Earlier bridges held the same lock but did not write their PID into it.
        let owner = try FileHandle(fileDescriptor: fd, closeOnDealloc: false).readToEnd() ?? Data()
        guard owner.isEmpty || String(decoding: owner, as: UTF8.self) == String(pid) else { throw offline }
        if needsModelSelection && info.modelSelection != true {
            throw SourceError.unavailable("Update the Concertino project sidecar before requesting a model.")
        }
        if needsReplyModel && info.replyModelSelection != true {
            throw SourceError.unavailable("This Antigravity connection can’t change the model in an existing conversation.")
        }
        return info.revision
    }

    static func send(_ turn: Request, source: Session, request: String) throws -> Acknowledgement {
        let override = turn.target != nil && turn.model != nil
        guard !override || (source.agent == .antigravity && source.uuid == turn.target) else {
            throw SourceError.unavailable("Reply settings apply only to the original conversation.")
        }
        func checkReady() throws {
            try checkWorker(project: turn.project, needsModelSelection: turn.model != nil, needsReplyModel: override)
        }
        let files = dispatchFiles(project: turn.project, owner: source.uuid, request: request)
        let file = files.file, exists = files.exists(_:)
        if !exists("output"), let data = try? Data(contentsOf: file("result")),
           let prior = try? JSONDecoder().decode(Result.self, from: data) {
            // Older workers saved Python's agy-models failure verbatim and retained the claim.
            let legacyCatalogError = prior.error?.range(of: #"^Command '\['[^']*/agy', 'models'\]' (returned non-zero exit status|timed out after)"#, options: .regularExpression) != nil
            if prior.retryable == true || legacyCatalogError {
                try checkReady()
                if exists("claimed") { try fm.removeItem(at: file("claimed")) }
                try fm.removeItem(at: file("result"))
            }
        }
        if !exists("result") {
            try checkReady()
            // Check in dispatch order so a simultaneous rename cannot hide the ticket.
            if !exists("request") && !exists("claimed") && !exists("result") {
                guard !exists("output") else {
                    throw SourceError.unavailable("The earlier desktop delivery is uncertain. Inspect the original conversation before sending again.")
                }
                try SessionLinks.dispatch(from: source, to: turn.target) {
                    try JSONEncoder().encode(turn).write(to: file("request"), options: .atomic)
                }
            }
        }
        let waitStart = ProcessInfo.processInfo.systemUptime
        let deadline = waitStart + 60
        while !exists("result") {
            try checkReady()
            let now = ProcessInfo.processInfo.systemUptime
            guard now < deadline else {
                throw SourceError.unavailable("The project sidecar has not confirmed this turn. Retry the same request_id to check delivery.")
            }
            Thread.sleep(forTimeInterval: now - waitStart < 2.0 ? 0.04 : 0.15)
        }
        let result = try JSONDecoder().decode(Result.self, from: Data(contentsOf: file("result")))
        let output = try? JSONDecoder().decode(Envelope.self, from: Data(contentsOf: file("output")))
        for envelope in [result.acknowledgement, output].compactMap({ $0 }) {
            let response = envelope.response
            if let target = turn.target, let message = response.sendMessage,
               message.recipientId.uuidString.lowercased() == target,
               message.content == turn.prompt || message.content == "-- " + turn.prompt {
                // Early sidecar versions passed "--" as part of the follow-up text.
                return Acknowledgement(uuid: target, prompt: message.content)
            }
            if turn.target == nil, let created = response.newConversation, created.prompt == turn.prompt {
                return Acknowledgement(uuid: created.conversationId.uuidString.lowercased(), prompt: created.prompt)
            }
        }
        let reason = "The project sidecar could not confirm this turn. "
            + (result.error ?? "Inspect the agentapi response at \(file("output").path).")
        if result.deliveryUncertain == true || exists("output") {
            // Older workers only persisted an exit code. Once output exists, even a
            // nonzero exit cannot rule out delivery, so allow native history recovery.
            let suffix = result.deliveryUncertain == true ? "" : " Delivery is uncertain."
            throw UncertainDelivery(errorDescription: reason + suffix)
        }
        throw SourceError.unavailable(reason)
    }

    static func model(in file: URL, reply: Int) throws -> AntigravitySource.GenerationModel? {
        let db = try ReadDatabase(file)
        var requestID: Data?
        try db.rows("SELECT metadata FROM steps WHERE idx=\(reply)") {
            requestID = WireMessage($0.bytes(0)).message(9)?.message(11)?.data
        }
        guard let requestID, !requestID.isEmpty, requestID.count <= 512 else { return nil }
        let hex = requestID.map { String(format: "%02x", $0) }.joined()
        var observed: AntigravitySource.GenerationModel?
        // Match the generation of this reply, excluding prior replies, internal
        // calls and model names quoted in the prompt.
        try db.rows("SELECT data FROM gen_metadata WHERE instr(data, X'\(hex)') > 0 ORDER BY idx DESC") { row in
            guard observed == nil, let model = AntigravitySource.GenerationModel(row.bytes(0)),
                  model.requestID == requestID else { return }
            observed = model
        }
        return observed
    }

    enum Activity { case running, syncing, idle }

    static func activity(_ uuid: String, project: String) throws -> Activity? {
        guard UUID(uuidString: uuid) != nil, UUID(uuidString: project) != nil else { return nil }
        let file = root.appendingPathComponent("conversation_summaries.db")
        guard fm.fileExists(atPath: file.path) else { return nil }
        let db = try ReadDatabase(file)
        let columns = try db.columns("conversation_summaries")
        guard columns.isSuperset(of: ["status", "project_id", "conversation_id"]) else { return nil }
        let parent = columns.contains("parent_conversation_id") ? "parent_conversation_id" : "''"
        let busy = columns.contains("not_fully_idle") ? "not_fully_idle" : "0"
        var activity: Activity?
        try db.rows("SELECT status, \(busy), \(parent), project_id FROM conversation_summaries WHERE conversation_id='\(uuid)' COLLATE NOCASE") { row in
            guard row.string(2).isEmpty, row.string(3) == project, try surface(of: uuid) == "desktop" else {
                throw SourceError.unavailable("Antigravity recorded this conversation outside the requested desktop project: concertino://session/antigravity/" + uuid)
            }
            switch row.string(0) {
            case "CASCADE_RUN_STATUS_RUNNING": activity = .running
            case "CASCADE_RUN_STATUS_IDLE" where row.number(1) == 0: activity = .idle
            default: activity = .syncing
            }
        }
        return activity
    }
}
