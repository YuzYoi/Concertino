import Darwin
import Foundation
#if !CONCERTINO_PORTABLE_TEST
import XCTest
@testable import ConcertinoCore
#endif

enum CodexAppServerChecks {
    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    static func boundedWrites() throws {
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: directory) }
        let command = directory.appendingPathComponent("codex-fixture")
        try """
        #!/bin/sh
        trap '' TERM
        printf '%s\\n' "$$" > fixture-pid
        IFS= read -r initialize
        printf '%s\\n' '{"id":1,"result":{}}'
        IFS= read -r initialized
        exec /bin/sleep 30
        """.write(to: command, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: command.path)
        let rpc = try CodexAppServer(command: command, home: directory, codexHome: directory)
        defer { rpc.close() }
        try rpc.initialize()
        do {
            _ = try rpc.request("turn/start", [:], timeout: 0)
            throw Failure(errorDescription: "An expired request wrote to the pipe.")
        } catch let error as CodexAppServer.RequestTimeout where error.unsent {}

        let started = ContinuousClock.now
        do {
            let prompt = String(repeating: "\u{0001}", count: 63_000)
            _ = try rpc.request("turn/start", ["prompt": prompt], timeout: 0.25)
            throw Failure(errorDescription: "The request unexpectedly fit in the stalled pipe.")
        } catch let error as CodexAppServer.RequestTimeout where !error.unsent {
            guard started.duration(to: .now) < .seconds(1.5) else {
                throw Failure(errorDescription: "The write exceeded the request timeout.")
            }
        }
        do {
            _ = try rpc.request("thread/read", [:])
            throw Failure(errorDescription: "A second frame followed an incomplete request.")
        } catch let error as CodexAppServer.WriteFailure where error.unsent {}
        let rawPID = try String(contentsOf: directory.appendingPathComponent("fixture-pid"), encoding: .utf8)
        guard let pid = Int32(rawPID.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 0 else {
            throw Failure(errorDescription: "The stubborn app-server fixture did not report its PID.")
        }
        rpc.close()
        let deadline = ContinuousClock.now + .seconds(2)
        while kill(pid, 0) == 0 && ContinuousClock.now < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        guard kill(pid, 0) != 0, errno == ESRCH else {
            throw Failure(errorDescription: "The app-server child outlived bounded shutdown.")
        }
    }
}

#if !CONCERTINO_PORTABLE_TEST
final class CodexAppServerTests: XCTestCase {
    func testBoundedWrites() throws { try CodexAppServerChecks.boundedWrites() }
}
#endif
