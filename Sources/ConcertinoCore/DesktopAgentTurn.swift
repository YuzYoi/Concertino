import Darwin
import Foundation

enum DesktopAgentTurn {
    struct Request: Encodable {
        let project: String
        let target: String?
        let prompt: String
        let model: String?
    }
    private struct Ready: Decodable { let project: String; let modelSelection: Bool? }
    private struct Result: Decodable { let exitCode: Int?; let error: String? }
    struct Acknowledgement {
        let uuid: String
        let prompt: String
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
        guard UUID(uuidString: project) != nil else { return false }
        struct Config: Decodable {
            struct Entry: Decodable { let enabled: Bool?; let projectId: String? }
            let sidecars: [String: Entry]?
        }
        let file = root.deletingLastPathComponent().appendingPathComponent("config/config.json")
        guard let data = try? Data(contentsOf: file),
              let entry = (try? JSONDecoder().decode(Config.self, from: data))?.sidecars?["concertino-" + project] else { return false }
        return entry.enabled == true && entry.projectId == project
    }

    static func desktopBody(_ uuid: String) -> URL {
        root.appendingPathComponent("conversations/\(uuid).db")
    }

    static func usesDesktop(_ uuid: String) throws -> Bool {
        guard UUID(uuidString: uuid) != nil, fm.fileExists(atPath: desktopBody(uuid).path) else { return false }
        let database = try ReadDatabase(root.appendingPathComponent("conversation_summaries.db"))
        var found = false
        try database.rows("SELECT source FROM conversation_summaries WHERE conversation_id='\(uuid)'") {
            found = !$0.string(0).contains("SOURCE_CLI")
        }
        return found
    }

    static func send(_ turn: Request, owner: String, request: String) throws -> Acknowledgement {
        let queue = root.appendingPathComponent("sidecar_data/concertino-\(turn.project)/data/concertino-turns")
        func file(_ ext: String) -> URL { queue.appendingPathComponent("\(owner)_\(request).\(ext)") }
        func exists(_ ext: String) -> Bool { fm.fileExists(atPath: file(ext).path) }
        func checkWorker() throws {
            guard let info = try? JSONDecoder().decode(Ready.self, from: Data(contentsOf: queue.appendingPathComponent("ready.json"))),
                  info.project == turn.project else {
                throw SourceError.unavailable("Enable the Concertino desktop sidecar for project \(turn.project) and start Antigravity Desktop.")
            }
            if turn.model != nil, info.modelSelection != true {
                throw SourceError.unavailable("Update the Concertino project sidecar before requesting a model.")
            }
            let fd = open(queue.appendingPathComponent("worker.lock").path, O_RDONLY | O_CLOEXEC)
            guard fd >= 0 else { throw SourceError.unavailable("Cannot verify the desktop sidecar.") }
            defer { close(fd) }
            guard flock(fd, LOCK_SH | LOCK_NB) < 0, errno == EWOULDBLOCK else {
                throw SourceError.unavailable("The desktop sidecar is offline. Reopen Antigravity and retry the same request.")
            }
        }
        if !exists("result") {
            try checkWorker()
            // Check in dispatch order so a simultaneous rename cannot hide the ticket.
            if !exists("request") && !exists("claimed") && !exists("result") {
                try JSONEncoder().encode(turn).write(to: file("request"), options: .atomic)
            }
        }
        while !exists("result") {
            try checkWorker()
            Thread.sleep(forTimeInterval: 0.5)
        }
        let result = try JSONDecoder().decode(Result.self, from: Data(contentsOf: file("result")))
        guard result.exitCode == 0 else {
            throw SourceError.unavailable("The project sidecar could not send this turn. " + (result.error ?? "Inspect the agentapi response at \(file("output").path)."))
        }
        let response = try JSONDecoder().decode(Envelope.self, from: Data(contentsOf: file("output"))).response
        if let target = turn.target, let message = response.sendMessage,
           message.recipientId.uuidString.lowercased() == target,
           message.content == turn.prompt || message.content == "-- " + turn.prompt {
            // Early sidecar versions passed "--" as part of the follow-up text.
            return Acknowledgement(uuid: target, prompt: message.content)
        }
        if turn.target == nil, let created = response.newConversation, created.prompt == turn.prompt {
            return Acknowledgement(uuid: created.conversationId.uuidString.lowercased(), prompt: created.prompt)
        }
        throw SourceError.unavailable("The desktop receipt does not match this request. Inspect " + file("output").path)
    }

    struct ObservedModel {
        let id: String
        let label: String

        func matches(_ variant: String) -> Bool {
            let normalized = label.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: "-")
            return id == variant || normalized == variant
        }
    }

    static func model(in file: URL, reply: Int) throws -> ObservedModel? {
        let db = try ReadDatabase(file)
        var requestID: Data?
        try db.rows("SELECT metadata FROM steps WHERE idx=\(reply)") {
            requestID = WireMessage($0.bytes(0)).message(9)?.message(11)?.data
        }
        guard let requestID, !requestID.isEmpty, requestID.count <= 512 else { return nil }
        let hex = requestID.map { String(format: "%02x", $0) }.joined()
        var observed: ObservedModel?
        // Match the generation of this reply, excluding prior replies, internal
        // calls and model names quoted in the prompt.
        try db.rows("SELECT data FROM gen_metadata WHERE instr(data, X'\(hex)') > 0 ORDER BY idx DESC") { row in
            guard observed == nil, let generation = WireMessage(row.bytes(0)).message(1),
                  generation.message(4)?.message(11)?.data == requestID,
                  let id = generation.text(19), !id.isEmpty else { return }
            observed = ObservedModel(id: id, label: generation.text(21) ?? id)
        }
        return observed
    }

    static func idle(_ uuid: String, project: String) throws -> Bool {
        guard UUID(uuidString: uuid) != nil, UUID(uuidString: project) != nil else { return false }
        let db = try ReadDatabase(root.appendingPathComponent("conversation_summaries.db"))
        var idle = false
        try db.rows("SELECT source, status, not_fully_idle, parent_conversation_id, project_id FROM conversation_summaries WHERE conversation_id='\(uuid)'") { row in
            guard !row.string(0).contains("SOURCE_CLI"), row.string(3).isEmpty, row.string(4) == project else {
                throw SourceError.unavailable("Antigravity recorded this conversation outside the requested desktop project: concertino://session/antigravity/" + uuid)
            }
            idle = row.string(1) == "CASCADE_RUN_STATUS_IDLE" && row.number(2) == 0
        }
        return idle
    }
}
