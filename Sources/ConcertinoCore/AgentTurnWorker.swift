import Darwin
import Foundation

public struct AgentTurnStatus: Codable {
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
}

enum AgentTurnWorker {
    static func start<T: Encodable>(ticket: T, job: URL, owner: String, request: String, command: String,
                                    preflight: () throws -> Void = {}) throws {
        // Pass the locked file description as stdin. The worker owns it even if the MCP
        // host exits immediately. Another host polling this request cannot launch it twice.
        let fd = open(job.appendingPathComponent("worker.lock").path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw SourceError.unavailable("Could not open the turn lock.") }
        let lock = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? lock.close() }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            if errno == EWOULDBLOCK { return }
            throw SourceError.unavailable("Could not lock the agent turn.")
        }
        // The previous worker may have published its result just before releasing the lock.
        let fm = FileManager.default
        guard !["receipt.json", "failed", "error"].contains(where: { fm.fileExists(atPath: job.appendingPathComponent($0).path) }) else { return }
        try preflight()
        try JSONEncoder().encode(ticket).write(to: job.appendingPathComponent("ticket.json"), options: .atomic)
        let syncing = job.appendingPathComponent("syncing")
        if fm.fileExists(atPath: syncing.path) { try fm.removeItem(at: syncing) }
        let worker = Process()
        worker.executableURL = Bundle.main.executableURL
        worker.arguments = [command, owner, request]
        worker.standardInput = lock
        worker.standardOutput = FileHandle.nullDevice
        worker.standardError = FileHandle.nullDevice
        try worker.run()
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
