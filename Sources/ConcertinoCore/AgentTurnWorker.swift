import Darwin
import Foundation

public struct AgentTurnStatus: Codable, Sendable {
    public let surface: String
    public let status: String
    public let requestID: String
    public let callerURI: String
    public let projectPath: String
    public let uri: String?
    public let projectID: String?
    public var observedModel: String? = nil
    public var replyOffset: Int? = nil
    public var replyLength: Int? = nil
    public var replyRef: String? = nil
    // Only an explicitly configured, single-submission group reply uses
    // this local journal field. Existing app and MCP responses omit it.
    var selectionFingerprint: Data? = nil

    func refreshedReply(codexHome: URL? = nil, legacy: (String, [Message]) -> ReplyReference? = { _, _ in nil }) -> Self {
        guard let uri, let url = URL(string: uri), let id = Session.id(from: url) else { return self }
        var result = self
        result.replyOffset = nil
        result.replyLength = nil
        result.replyRef = nil
        guard replyRef != nil || replyLength != nil else { return result }
        if let current = try? SessionLinkReader.session(id, codexHome: codexHome) {
            let messages = (try? LocalIndex.messages(for: current)) ?? []
            let reference = replyRef.flatMap { ReplyReference($0, sessionID: id) } ?? legacy(id, messages)
            if let reference, let index = reference.index(in: messages) {
                result.replyOffset = SessionLinkReader.offset(of: messages[index], in: messages)
                result.replyRef = reference.token
                result.replyLength = reference.length
                return result
            }
            if let alternate = SessionLinkReader.alternateMessages(for: current),
               let confirmed = reference ?? legacy(id, alternate), confirmed.index(in: alternate) != nil {
                result.replyRef = confirmed.token
                result.replyLength = confirmed.length
                return result
            }
            if reference != nil { return awaitingReplySync() }
        }
        // Older receipts without corroborating evidence can still identify the chat.
        return replyRef == nil ? result : awaitingReplySync()
    }

    private func awaitingReplySync() -> Self {
        Self(surface: surface, status: "syncing", requestID: requestID, callerURI: callerURI,
             projectPath: projectPath, uri: uri, projectID: projectID, observedModel: observedModel)
    }
}

enum AgentTurnWorker {
    static func start<T: Encodable>(ticket: T, job: URL, owner: String, request: String, command: String,
                                    review: Bool, local: ((FileHandle) -> Void)? = nil,
                                    preflight: () throws -> Void = {}) throws {
        // Pass the locked file description as stdin. The worker owns it even if the MCP
        // host exits immediately. Another host polling this request cannot launch it twice.
        let fd = open(job.appendingPathComponent("worker.lock").path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw SourceError.unavailable("Could not open the turn lock.") }
        let lock = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var transferred = false
        defer { if !transferred { try? lock.close() } }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            if errno == EWOULDBLOCK { return }
            throw SourceError.unavailable("Could not lock the agent turn.")
        }
        // The previous worker may have published its result just before releasing the lock.
        let fm = FileManager.default
        guard !isObserving(in: job),
              !["receipt.json", "failed", "error"].contains(where: { fm.fileExists(atPath: job.appendingPathComponent($0).path) }) else { return }
        try preflight()
        // Ticket text is temporary. Keep only the review flag for the handoff history
        // and for the no-forwarding guard between two same-ID polls.
        let reviewFlag = job.appendingPathComponent("independent-review")
        if review, !fm.fileExists(atPath: reviewFlag.path) { try Data().write(to: reviewFlag, options: .atomic) }
        try JSONEncoder().encode(ticket).write(to: job.appendingPathComponent("ticket.json"), options: .atomic)
        let syncing = job.appendingPathComponent("syncing")
        if fm.fileExists(atPath: syncing.path) { try fm.removeItem(at: syncing) }
        // A native Ensemble keeps one Codex client alive for successive roles.
        // Its serial queue takes the same exclusive ticket lock as a child process.
        if let local {
            transferred = true
            local(lock)
            return
        }
        let worker = Process()
        worker.executableURL = Bundle.main.executableURL
        worker.arguments = [command, owner, request]
        worker.standardInput = lock
        worker.standardOutput = FileHandle.nullDevice
        worker.standardError = FileHandle.nullDevice
        try worker.run()
    }

    static func isRunning(in job: URL) -> Bool {
        isLocked(job.appendingPathComponent("worker.lock"))
    }

    // A same-ID retry needs to take worker.lock. Do not invite it while the
    // previous worker is still winding down and owns the old ticket.
    static func readyToPoll(in job: URL, elapsed: TimeInterval = 0) -> Bool {
        // A child may need a moment to publish its first file. A live observer
        // owns the turn even after releasing the submission lock.
        (elapsed >= 0.5 || FileManager.default.fileExists(atPath: job.appendingPathComponent("syncing").path))
            && !isRunning(in: job) && !isObserving(in: job)
    }

    static func isObserving(in job: URL) -> Bool {
        isLocked(job.appendingPathComponent("observer.lock"))
    }

    // The existing marker indicates a released dispatch lock, not that Desktop
    // finished generating. Empty markers from older observers still mean syncing.
    static func markObservation(in job: URL, running: Bool) throws {
        let file = job.appendingPathComponent("syncing")
        let value = running ? Data("running".utf8) : Data()
        if (try? Data(contentsOf: file)) != value {
            try value.write(to: file, options: .atomic)
        }
    }

    static func observedPhase(in job: URL) -> AgentLoopRecord.Phase? {
        guard isObserving(in: job) else { return nil }
        let marker = try? String(contentsOf: job.appendingPathComponent("syncing"), encoding: .utf8)
        return marker == "running" ? .running : .syncing
    }

    // A signed-for native turn can outlive the polling client. Keep a single observer
    // between checks without holding either its submission lock or its conversation lock.
    static func observing(in job: URL, _ body: () throws -> Void) throws {
        let fd = open(job.appendingPathComponent("observer.lock").path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw SourceError.unavailable("Could not open the observation lock.") }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0, flock(STDIN_FILENO, LOCK_UN) == 0 else {
            throw SourceError.unavailable("Could not observe the acknowledged turn.")
        }
        // start() checks observer.lock nonblockingly under worker.lock. Retake the
        // submission lock before releasing the observer so ticket cleanup cannot race a retry.
        defer { while flock(STDIN_FILENO, LOCK_EX) != 0 && errno == EINTR {} }
        try body()
    }

    private static func isLocked(_ file: URL) -> Bool {
        let fd = open(file.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        if flock(fd, LOCK_SH | LOCK_NB) == 0 {
            flock(fd, LOCK_UN)
            return false
        }
        return errno == EWOULDBLOCK
    }

    static func checkFailure(in job: URL) throws {
        let fm = FileManager.default
        let failure = job.appendingPathComponent("failed")
        if fm.fileExists(atPath: failure.path) {
            throw SourceError.unavailable(try String(contentsOf: failure, encoding: .utf8))
        }
        // Surface a retryable error once before a subsequent same-ID request can restart the worker.
        let retryable = job.appendingPathComponent("error")
        guard fm.fileExists(atPath: retryable.path) else { return }
        try SessionLinks.withLock(at: job) {
            guard fm.fileExists(atPath: retryable.path) else { return }
            let reason = try String(contentsOf: retryable, encoding: .utf8)
            try fm.removeItem(at: retryable)
            throw SourceError.unavailable(reason)
        }
    }
}
