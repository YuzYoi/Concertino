import Darwin
import Foundation
#if !CONCERTINO_PORTABLE_TEST
import XCTest
@testable import ConcertinoCore
#endif

enum VPSRouteProfileChecks {
    static func recovery() async throws {
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: scratch) }
        let profile = scratch.appendingPathComponent("clash.yaml")
        let provider = scratch.appendingPathComponent("provider.yaml")
        try """
        proxy-providers:
          local:
            type: file
            path: provider.yaml
        """.write(to: profile, atomically: true, encoding: .utf8)
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let probe = VPSRouteProbe(script: root.appendingPathComponent("Sources/Concertino/Probe/vps_routes.rb"),
                                  engine: scratch.appendingPathComponent("unused"), profile: profile)
        let missing = await VPSDiagnostics.routeProfileRevision(probe, after: nil)
        let unchanged = await VPSDiagnostics.routeProfileRevision(probe, after: missing)
        guard unchanged == missing else { throw Failure("An unchanged profile should keep its revision") }

        try "proxies: [{name: First, server: 192.0.2.10, port: 9443, type: anytls}]"
            .write(to: provider, atomically: true, encoding: .utf8)
        let appeared = await VPSDiagnostics.routeProfileRevision(probe, after: missing)
        guard appeared != missing else { throw Failure("A local provider appearing without a main profile edit should invalidate the revision") }

        let originalTime = try fm.attributesOfItem(atPath: provider.path)[.modificationDate]
        try "proxies: [{name: Other, server: 192.0.2.10, port: 8443, type: anytls}]"
            .write(to: provider, atomically: true, encoding: .utf8)
        if let originalTime { try fm.setAttributes([.modificationDate: originalTime], ofItemAtPath: provider.path) }
        let edited = await VPSDiagnostics.routeProfileRevision(probe, after: appeared)
        guard edited != appeared else { throw Failure("Replacing just the provider should invalidate even if its modification time is unchanged") }

        try fm.removeItem(at: provider)
        let removed = await VPSDiagnostics.routeProfileRevision(probe, after: edited)
        guard removed == missing else { throw Failure("A provider removed while the page is open should invalidate the revision") }

        let config = scratch.appendingPathComponent("ssh_config")
        try """
        Host gateway.example
          HostName 198.51.100.22
        """.write(to: config, atomically: true, encoding: .utf8)
        try """
        proxies:
          - {name: Effective host, type: anytls, server: 198.51.100.22, port: 443}
          - {name: Effective hostname, type: vless, server: effective.example, port: 8443}
          - {name: Wrong host, type: vless, server: 203.0.113.99, port: 8443}
          - {name: Wrong hostname, type: anytls, server: gateway.example, port: 443}
        """.write(to: profile, atomically: true, encoding: .utf8)
        let wrapper = scratch.appendingPathComponent("probe.rb")
        try """
        require \(String(reflecting: probe.script.path))
        abort 'Expected one effective endpoint' unless ARGV.length == 6
        answers = {'gateway.example' => ['203.0.113.99'], 'effective.example' => ['198.51.100.22']}
        puts JSON.generate(VPSRoutes.routes(ARGV.fetch(1), ARGV.fetch(5), resolver: -> (host) { answers.fetch(host) }))
        """.write(to: wrapper, atomically: true, encoding: .utf8)
        let isolated = VPSRouteProbe(script: wrapper, engine: probe.engine, profile: profile)
        let target = try VPSEndpoint(host: "gateway.example")
        guard case .proxy(let routes) = await VPSDiagnostics.routes(target, probe: isolated, sshConfiguration: config),
              Set(routes.map(\.name)) == ["Effective host", "Effective hostname"] else {
            throw Failure("Only proxies for the effective SSH HostName should match")
        }

        let streamed = await VPSDiagnostics.run("/bin/sh", ["-c", "printf 'report\\nflow\\ntail'"], timeout: 5) {
            String(decoding: $0, as: UTF8.self) == "flow"
        }
        guard streamed?.0 == 0 && streamed?.1 == "report\ntail" else {
            throw Failure("Streamed lines and trailing output should retain their existing behavior")
        }
        let interrupted = await VPSDiagnostics.run("/bin/sh", ["-c", "trap 'printf summary; exit' INT; /bin/sleep 10"],
                                                    timeout: 1, timeoutSignal: SIGINT)
        guard interrupted?.1 == "summary" else {
            throw Failure("An interrupt at the deadline should preserve a probe's partial summary")
        }

        let started = scratch.appendingPathComponent("runner-started")
        let child = Task {
            await VPSDiagnostics.run("/bin/sh", ["-c", "trap '' TERM; printf ready > \"$1\"; exec /bin/sleep 30", "probe", started.path], timeout: 8)
        }
        let readyDeadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !fm.fileExists(atPath: started.path), ContinuousClock.now < readyDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let ran = fm.fileExists(atPath: started.path)
        let cancelledAt = ContinuousClock.now
        child.cancel()
        let stopped = await child.value
        guard ran, stopped == nil, cancelledAt.duration(to: .now) < .seconds(3) else {
            throw Failure("Cancelling a running probe should clean up promptly even if it ignores SIGTERM")
        }
    }

    private struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }
}

#if !CONCERTINO_PORTABLE_TEST
final class VPSRouteProfileTests: XCTestCase {
    func testRecovery() async throws { try await VPSRouteProfileChecks.recovery() }
}
#endif
