import ConcertinoCore
import Foundation

/// A successful request through the new listener says nothing about TCP
/// streams already accepted by the previous one. Observe states only. Never
/// collect destination addresses, command lines or conversation contents.
enum UpdateConnections {
    enum Failure: Error { case inUse, unavailable }

    static func inUse(_ port: Int) async throws -> Bool {
        guard (1024...65535).contains(port),
              let (status, output) = await VPSDiagnostics.run("/usr/sbin/lsof", [
                "-nP", "-a", "-iTCP@127.0.0.1:\(port)", "-sTCP:LISTEN,ESTABLISHED", "-FT"
              ], timeout: 4), status == 0 else { throw Failure.unavailable }
        return try inUse(snapshot: output)
    }

    static func inUse(snapshot: String) throws -> Bool {
        let states = snapshot.split(separator: "\n").filter { $0.hasPrefix("TST=") }
        guard states.filter({ $0 == "TST=LISTEN" }).count == 1,
              states.allSatisfy({ $0 == "TST=LISTEN" || $0 == "TST=ESTABLISHED" })
        else { throw Failure.unavailable }
        return states.contains("TST=ESTABLISHED")
    }

    /// Require two consecutive quiet observations. This check runs *before*
    /// changing the system route, and again before retiring the old app.
    static func check(_ ports: [Int], allowReconnect: Bool, attempts: Int = 7,
                      busy: (Int) async throws -> Bool = { try await inUse($0) },
                      pause: () async throws -> Void = { try await Task.sleep(for: .milliseconds(400)) }) async throws {
        guard !ports.isEmpty, attempts >= 2 else { throw Failure.unavailable }
        var quiet = false
        for attempt in 0..<attempts {
            if attempt != 0 { try await pause() }
            try Task.checkCancellation()
            var active = false
            for port in ports {
                if try await busy(port) { active = true }
            }
            if !active && quiet { return }
            quiet = !active
        }
        if !allowReconnect { throw Failure.inUse }
    }

    /// An unreferenced relay may still have a download or a streaming reply.
    /// Keep just this worker alive, with no further proxy writes. Stop when
    /// its last client leaves or the replacement service is shut down.
    static func drain(busy: () async throws -> Bool, serving: () async -> Bool,
                      pause: (Duration) async -> Void = { try? await Task.sleep(for: $0) }) async {
        var quiet = false
        var delay = 1
        while true {
            await pause(.seconds(quiet ? 1 : delay))
            guard await serving() else { return }
            // An interrupted probe is not evidence that the listener is idle.
            if (try? await busy()) == false {
                if quiet { return }
                quiet = true
            } else {
                quiet = false
                delay = min(10, delay + 1)
            }
        }
    }
}
