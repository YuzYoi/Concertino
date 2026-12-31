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
    /// A correlated rejection known to precede input submission. Other errors are ambiguous.
    struct SteerRejected: Error {}
    struct RequestTimeout: LocalizedError {
        let method: String
        var unsent = false
        var errorDescription: String? { "Codex did not answer " + method + " in time. Retry the same request." }
    }
    struct WriteFailure: LocalizedError {
        let unsent: Bool
        var errorDescription: String? { "Lost contact with the Codex app server while sending. Retry the same request." }
    }
    struct ConnectionLost: LocalizedError {
        var errorDescription: String? { "Lost contact with the Codex app server. Retry the same request." }
    }

    static func transportFailed(_ error: any Error) -> Bool {
        error is RequestTimeout || error is WriteFailure || error is ConnectionLost
    }
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private var buffered = Data()
    private var id = 0
    private var canWrite = true
    var checkIO: (() throws -> Void)?
    var onNotification: ((_ method: String, _ params: Object) throws -> Void)?

    static func executable(home: URL) -> URL? {
        var paths: [String] = []
        for base in [home.appendingPathComponent("Applications").path, "/Applications"] {
            paths.append(base + "/Codex.app/Contents/Resources/codex")
            paths.append(base + "/ChatGPT.app/Contents/Resources/codex-cli/bin/codex")
        }
        paths += [home.appendingPathComponent(".local/bin/codex").path, "/opt/homebrew/bin/codex", "/usr/local/bin/codex"]
        for directory in (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":") where directory.hasPrefix("/") {
            paths.append(String(directory) + "/codex")
        }
        let installed = paths.first { path in
            var info = stat()
            return stat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG && FileManager.default.isExecutableFile(atPath: path)
        }
        return installed.map { URL(fileURLWithPath: $0) }
    }

    init(command: URL, home: URL, codexHome: URL, arguments: [String] = [], environment: [String: String]? = nil) throws {
        process.executableURL = command
        process.arguments = ["app-server"] + arguments
        process.currentDirectoryURL = home
        var env = environment ?? ProcessInfo.processInfo.environment
        env.removeValue(forKey: "CODEX_THREAD_ID")
        env["CODEX_HOME"] = codexHome.path
        process.environment = env
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let fd = input.fileHandleForWriting.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0,
              fcntl(fd, F_SETNOSIGPIPE, 1) == 0 else {
            throw SourceError.unavailable("Could not configure the Codex app server input.")
        }
        try process.run()
    }

    func close() {
        closeInput()
        try? output.fileHandleForReading.close()
        guard process.isRunning else { return }
        process.terminate()
        let deadline = ProcessInfo.processInfo.systemUptime + 0.25
        while process.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        if process.isRunning { _ = Darwin.kill(process.processIdentifier, SIGKILL) }
    }

    func send(_ object: [String: Any]) throws {
        try send(object, method: object["method"] as? String ?? "notification", until: ProcessInfo.processInfo.systemUptime + 10)
    }

    private func send(_ object: Object, method: String, until deadline: TimeInterval) throws {
        guard canWrite else { throw WriteFailure(unsent: true) }
        let frame = try JSONSerialization.data(withJSONObject: object) + Data([10])
        let fd = input.fileHandleForWriting.fileDescriptor
        var sent = 0
        try frame.withUnsafeBytes { bytes in
            guard let start = bytes.baseAddress else { return }
            while sent < bytes.count {
                try checkIO?()
                guard let wait = Self.pollWait(until: deadline) else {
                    if sent > 0 { closeInput() }
                    throw RequestTimeout(method: method, unsent: sent == 0)
                }
                let count = Darwin.write(fd, start.advanced(by: sent), bytes.count - sent)
                if count > 0 { sent += count; continue }
                if count < 0 {
                    if errno == EINTR { continue }
                    if errno == EAGAIN || errno == EWOULDBLOCK {
                        var event = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                        let ready = poll(&event, 1, wait)
                        if ready >= 0 || errno == EINTR { continue }
                    }
                }
                closeInput()
                throw WriteFailure(unsent: sent == 0)
            }
        }
    }

    private func closeInput() {
        canWrite = false
        try? input.fileHandleForWriting.close()
    }

    private static func pollWait(until deadline: TimeInterval) -> Int32? {
        let remaining = deadline - ProcessInfo.processInfo.systemUptime
        guard remaining > 0 else { return nil }
        return Int32(min(250, (remaining * 1_000).rounded(.up)))
    }

    func initialize(experimental: Bool = false) throws {
        _ = try request("initialize", ["clientInfo": ["name": "concertino", "version": "1"],
                                       "capabilities": ["experimentalApi": experimental]])
        try send(["method": "initialized"])
    }

    private var completed: [String: Object] = [:]

    func request(_ method: String, _ params: Object, timeout: TimeInterval = 10) throws -> Object {
        id += 1
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        try send(["id": id, "method": method, "params": params], method: method, until: deadline)
        while true {
            guard let message = try receive(until: deadline) else {
                throw RequestTimeout(method: method)
            }
            if try handleEvent(message, until: deadline) { continue }
            guard message["id"] as? Int == id else {
                if method == "turn/steer" { throw ConnectionLost() }
                continue
            }
            if method == "turn/steer", let error = message["error"] {
                guard message["result"] == nil, let refusal = error as? Object,
                      let code = refusal["code"] as? Int, let detail = refusal["message"] as? String else {
                    throw ConnectionLost()
                }
                // Codex app-server turn_processor.rs reports these NotSubmittedReason cases as -32600.
                if code == -32001 || (code == -32600 && [
                    "no active turn to steer", "cannot steer a review turn", "cannot steer a compact turn",
                    "active turn uses a different output schema"
                ].contains(detail)) { throw SteerRejected() }
            }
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

    /// Before adding input, process events which already arrived on this same connection.
    func drainNotifications(thread: String, turn: String) throws {
        let key = thread + "/" + turn
        let deadline = ProcessInfo.processInfo.systemUptime + 10
        var fd = pollfd(fd: output.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
        while completed[key] == nil {
            try checkIO?()
            if buffered.isEmpty {
                let ready = poll(&fd, 1, 0)
                if ready == 0 { return }
                if ready < 0 && errno == EINTR { continue }
                guard ready > 0 else { throw ConnectionLost() }
            }
            guard let message = try receive(until: deadline), try handleEvent(message, until: deadline) else {
                throw ConnectionLost()
            }
        }
    }

    func waitForTurn(thread: String, turn: String, whileWaiting: (() throws -> Int32?)? = nil,
                     readTurn: () throws -> Object?) throws -> Object {
        let key = thread + "/" + turn
        var interval: TimeInterval = 3
        var deadline = ProcessInfo.processInfo.systemUptime + interval
        while true {
            if let result = completed.removeValue(forKey: key) { return result }
            let signal = try whileWaiting?()
            if let result = completed.removeValue(forKey: key) { return result }
            // Keep cancellation and fallback checks on the original cadence.
            // A supplement can now interrupt the wait without moving the history deadline.
            let wake = whileWaiting == nil ? deadline : min(deadline, ProcessInfo.processInfo.systemUptime + 0.25)
            if let message = try receive(until: wake, signal: signal) {
                _ = try handleEvent(message, until: deadline)
                continue
            }
            if ProcessInfo.processInfo.systemUptime < deadline { continue }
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

    private func handleEvent(_ message: Object, until deadline: TimeInterval) throws -> Bool {
        guard let method = message["method"] as? String else { return false }
        if let requestID = message["id"], !(requestID is NSNull) {
            // The desktop host owns approvals. A headless caller cannot answer for the user.
            try? send(["id": requestID, "error": ["code": -32601, "message": "User interaction required in Codex."] as Object],
                      method: method, until: deadline)
            throw SourceError.unavailable("Codex requested user interaction (" + method + "). Open the linked Codex chat to continue.")
        }
        try onNotification?(method, message["params"] as? Object ?? [:])
        if method == "turn/completed", let params = message["params"] as? Object,
           let thread = params["threadId"] as? String, let turn = params["turn"] as? Object, let id = turn["id"] as? String {
            completed[thread + "/" + id] = turn
        }
        return true
    }

    private func receive(until deadline: TimeInterval, signal: Int32? = nil) throws -> Object? {
        let fd = output.fileHandleForReading.fileDescriptor
        var events = [pollfd(fd: fd, events: Int16(POLLIN), revents: 0)]
        if let signal { events.append(pollfd(fd: signal, events: Int16(POLLIN), revents: 0)) }
        var bytes = [UInt8](repeating: 0, count: 16_384)
        while true {
            try checkIO?()
            if let end = buffered.firstIndex(of: 10) {
                let line = buffered.prefix(upTo: end)
                buffered.removeSubrange(...end)
                guard let message = try JSONSerialization.jsonObject(with: line) as? Object else { throw SourceError.unavailable("Codex returned an unreadable app-server message.") }
                return message
            }
            guard let wait = Self.pollWait(until: deadline) else { return nil }
            let ready = poll(&events, nfds_t(events.count), wait)
            if ready == 0 || (ready < 0 && errno == EINTR) { continue }
            guard ready > 0 else { throw ConnectionLost() }
            // Buffered and newly arrived server events always win over a wake.
            if events[0].revents == 0 {
                guard events.count == 2, events[1].revents & Int16(POLLIN) != 0 else { throw ConnectionLost() }
                return nil
            }
            let count = Darwin.read(fd, &bytes, bytes.count)
            if count < 0 && errno == EINTR { continue }
            guard count > 0, buffered.count + count <= 32 * 1024 * 1024 else { throw ConnectionLost() }
            buffered.append(contentsOf: bytes.prefix(count))
        }
    }

}
