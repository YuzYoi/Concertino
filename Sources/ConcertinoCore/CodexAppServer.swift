import Darwin
import Foundation

final class CodexAppServer {
    typealias Object = [String: Any]
    /// The app server rejected the request at admission, before dispatch.
    struct Overloaded: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
    struct RequestError: LocalizedError {
        let code: Int?
        let message: String
        var errorDescription: String? { message }
    }
    struct RequestTimeout: LocalizedError {
        let method: String
        var errorDescription: String? { "Codex did not answer " + method + " in time. Retry the same request." }
    }
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private var buffered = Data()
    private var id = 0

    static func executable(home: URL) -> URL? {
        var paths: [String] = []
        for base in [home.appendingPathComponent("Applications").path, "/Applications"] {
            paths.append(base + "/Codex.app/Contents/Resources/codex")
            paths.append(base + "/ChatGPT.app/Contents/Resources/codex-cli/bin/codex")
        }
        paths += ["/opt/homebrew/bin/codex", "/usr/local/bin/codex"]
        for directory in (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":") where directory.hasPrefix("/") {
            paths.append(String(directory) + "/codex")
        }
        let installed = paths.first { FileManager.default.isExecutableFile(atPath: $0) }
        return installed.map { URL(fileURLWithPath: $0) }
    }

    init(command: URL, home: URL, codexHome: URL) throws {
        process.executableURL = command
        process.arguments = ["app-server"]
        process.currentDirectoryURL = home
        var env = ProcessInfo.processInfo.environment
        env.removeValue(forKey: "CODEX_THREAD_ID")
        env["CODEX_HOME"] = codexHome.path
        process.environment = env
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try process.run()
    }

    func close() {
        try? input.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
    }

    func send(_ object: [String: Any]) throws {
        try input.fileHandleForWriting.write(contentsOf: JSONSerialization.data(withJSONObject: object) + Data([10]))
    }

    func initialize(experimental: Bool = false) throws {
        _ = try request("initialize", ["clientInfo": ["name": "concertino", "version": "1"],
                                       "capabilities": ["experimentalApi": experimental]])
        try send(["method": "initialized"])
    }

    private var completed: [String: Object] = [:]

    func request(_ method: String, _ params: Object, timeout: TimeInterval = 10) throws -> Object {
        id += 1
        try send(["id": id, "method": method, "params": params])
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while true {
            guard let message = try receive(until: deadline) else {
                throw RequestTimeout(method: method)
            }
            if try handleEvent(message) { continue }
            guard message["id"] as? Int == id else { continue }
            guard let result = message["result"] as? Object else {
                let error = message["error"] as? Object
                let details = error?["message"] as? String ?? "Request failed."
                let reason = "Codex " + method + ": " + String(details.prefix(320))
                if error?["code"] as? Int == -32001 { throw Overloaded(message: reason) }
                throw RequestError(code: error?["code"] as? Int, message: reason)
            }
            return result
        }
    }

    func waitForTurn(thread: String, turn: String, readTurn: () throws -> Object?) throws -> Object {
        let key = thread + "/" + turn
        var interval: TimeInterval = 3
        var deadline = ProcessInfo.processInfo.systemUptime + interval
        while true {
            if let result = completed.removeValue(forKey: key) { return result }
            if let message = try receive(until: deadline) {
                _ = try handleEvent(message)
                continue
            }
            // The turn may already be durable even if its completion event never arrived.
            let record: Object?
            do { record = try readTurn() }
            catch where error is Overloaded || error is RequestError {
                // A history query can be refused or delayed while the live turn is still running.
                record = nil
            }
            if let result = completed.removeValue(forKey: key) { return result }
            if let record, let status = record["status"] as? String, status != "inProgress" { return record }
            interval = min(interval * 2, 30)
            deadline = ProcessInfo.processInfo.systemUptime + interval
        }
    }

    private func handleEvent(_ message: Object) throws -> Bool {
        guard let method = message["method"] as? String else { return false }
        if let requestID = message["id"] {
            // The desktop host owns approvals. A headless caller cannot answer for the user.
            try send(["id": requestID, "error": ["code": -32601, "message": "User interaction required in Codex."] as Object])
            throw SourceError.unavailable("Codex requested user interaction (" + method + "). Open the linked Codex chat to continue.")
        }
        if method == "turn/completed", let params = message["params"] as? Object,
           let thread = params["threadId"] as? String, let turn = params["turn"] as? Object, let id = turn["id"] as? String {
            completed[thread + "/" + id] = turn
        }
        return true
    }

    private func receive(until deadline: TimeInterval) throws -> Object? {
        let fd = output.fileHandleForReading.fileDescriptor
        var bytes = [UInt8](repeating: 0, count: 16_384)
        while ProcessInfo.processInfo.systemUptime < deadline {
            if let end = buffered.firstIndex(of: 10) {
                let line = buffered.prefix(upTo: end)
                buffered.removeSubrange(...end)
                guard let message = try JSONSerialization.jsonObject(with: line) as? Object else { throw SourceError.unavailable("Codex returned an unreadable app-server message.") }
                return message
            }
            var event = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&event, 1, 250)
            if ready == 0 || (ready < 0 && errno == EINTR) { continue }
            guard ready > 0 else { throw lostContact() }
            let count = Darwin.read(fd, &bytes, bytes.count)
            if count < 0 && errno == EINTR { continue }
            guard count > 0, buffered.count + count <= 32 * 1024 * 1024 else { throw lostContact() }
            buffered.append(contentsOf: bytes.prefix(count))
        }
        return nil
    }

    private func lostContact() -> SourceError {
        .unavailable("Lost contact with the Codex app server. Retry the same request.")
    }
}
