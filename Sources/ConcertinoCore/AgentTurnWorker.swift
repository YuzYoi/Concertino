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
                                    shouldStart: () -> Bool = { true }) throws {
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
        guard shouldStart() else { return }
        try JSONEncoder().encode(ticket).write(to: job.appendingPathComponent("ticket.json"), options: .atomic)
        for name in ["error", "syncing"] {
            let transient = job.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: transient.path) { try FileManager.default.removeItem(at: transient) }
        }
        let worker = Process()
        worker.executableURL = Bundle.main.executableURL
        worker.arguments = [command, owner, request]
        worker.standardInput = lock
        worker.standardOutput = FileHandle.nullDevice
        worker.standardError = FileHandle.nullDevice
        try worker.run()
    }
}
