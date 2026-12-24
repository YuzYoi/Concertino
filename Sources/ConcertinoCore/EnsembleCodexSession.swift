import Foundation

/// A native Ensemble has one Codex conversation. Keeping its owner alive across
/// the confirmation and peer turns prevents a second client from taking the
/// writer between a successful plan and its first assignment.
public final class EnsembleCodexSession: @unchecked Sendable {
    // All mutable state and the stdio connection live on this queue. A poll
    // reads the regular durable receipt without blocking the application.
    private let queue = DispatchQueue(label: "concertino.ensemble.codex", qos: .userInitiated)
    private var server: CodexAppServer?
    private var directory: String?
    private var closed = false
    private var idle: DispatchWorkItem?
    private let idleTimeout: TimeInterval
    private(set) var thread: String?
    private(set) var model: String?

    public convenience init() { self.init(idleTimeout: 600) }
    init(idleTimeout: TimeInterval) { self.idleTimeout = idleTimeout }

    func enqueue(lock: FileHandle, work: @escaping @Sendable () -> Void) {
        queue.async { [self] in
            defer { try? lock.close() }
            idle?.cancel()
            work()
            if server != nil {
                // A pending confirmation must not lock the chat indefinitely.
                let timeout = DispatchWorkItem { [weak self] in self?.releaseServer() }
                idle = timeout
                queue.asyncAfter(deadline: .now() + idleTimeout, execute: timeout)
            }
        }
    }

    func connection(directory: String, target: String?, open: () throws -> CodexAppServer) throws -> CodexAppServer {
        dispatchPrecondition(condition: .onQueue(queue))
        guard !closed, self.directory.map({ $0 == directory }) ?? true,
              thread.map({ $0 == target }) ?? true else {
            throw SourceError.unavailable("The calling project or session link has changed.")
        }
        if let server { return server }
        let rpc = try open()
        self.directory = directory
        server = rpc
        return rpc
    }

    func bind(thread: String, model: String?) {
        dispatchPrecondition(condition: .onQueue(queue))
        self.thread = thread
        self.model = model
    }

    private func releaseServer() {
        server?.close()
        server = nil
        model = nil
    }

    /// Never interrupt an acknowledged turn while it is writing its receipt.
    public func finish() {
        queue.async { [self] in
            closed = true
            idle?.cancel()
            releaseServer()
        }
    }

    deinit { server?.close() }
}
