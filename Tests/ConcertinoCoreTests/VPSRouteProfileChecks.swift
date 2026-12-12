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
        try damagedHistory(in: scratch)
        let profile = scratch.appendingPathComponent("clash.yaml")
        let provider = scratch.appendingPathComponent("provider.yaml")
        try """
        external-controller-unix: /tmp/fixture-custom.sock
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
        guard unchanged == missing, unchanged.controllerSocket == "/tmp/fixture-custom.sock" else {
            throw Failure("An unchanged profile should retain its controller socket and revision")
        }
        let controllers = VPSDiagnostics.controllerPaths(configured: unchanged.controllerSocket)
        guard controllers.count == 3, controllers[1] == unchanged.controllerSocket,
              VPSDiagnostics.controllerPaths(configured: controllers[0]).count == 2,
              VPSDiagnostics.controllerPaths(configured: "relative.sock").count == 2 else {
            throw Failure("Live traffic should try the service override, configured socket and temp fallback in that order")
        }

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
        abort 'Expected a discovery request with one effective endpoint' unless ARGV.length == 3 && ARGV.first == 'discover'
        answers = {'gateway.example' => ['203.0.113.99'], 'effective.example' => ['198.51.100.22']}
        answers['effective.example'] = [] unless File.exist?(File.join(File.dirname(__FILE__), 'dns-ready'))
        puts JSON.generate(VPSRoutes.route_discovery(ARGV.fetch(1), ARGV.fetch(2), resolver: -> (host) { answers.fetch(host) }))
        """.write(to: wrapper, atomically: true, encoding: .utf8)
        let isolated = VPSRouteProbe(script: wrapper, engine: probe.engine, profile: profile)
        let target = try VPSEndpoint(host: "gateway.example")
        let partial = await VPSDiagnostics.routes(target, probe: isolated, sshConfiguration: config)
        guard case .proxy(let known, true) = partial, known.map(\.name) == ["Effective host"], partial.needsRetry else {
            throw Failure("A DNS failure must keep working routes visible and mark the result for retry")
        }
        try Data().write(to: scratch.appendingPathComponent("dns-ready"))
        let recovered = await VPSDiagnostics.routes(target, probe: isolated, sshConfiguration: config)
        guard case .proxy(let routes, false) = recovered, !recovered.needsRetry,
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

    private static func damagedHistory(in scratch: URL) throws {
        let fm = FileManager.default
        let file = scratch.appendingPathComponent("VPS-tests.json")
        let sample = ["id": 1, "tcpMilliseconds": []] as [String: Any]
        var badPing = sample
        badPing["ping"] = ["sent": 0, "received": 0]
        badPing["pingLoss"] = 150
        badPing["downloadMbps"] = [8.25]
        let damaged = try JSONSerialization.data(withJSONObject: ["server-A": [sample, ["id": "bad"]], "server-B": [badPing]])
        try damaged.write(to: file)
        let saved = try VPSHistoryFile.read(at: file)
        guard let repaired = saved["server-B"]?.first, repaired.ping == nil, repaired.measuredPingLoss == nil,
              repaired.downloadMbps == [8.25] else {
            throw Failure("Bad packet counts must not hide throughput or produce an invalid loss percentage")
        }
        guard saved["server-A"]?.count == 1, saved["server-B"]?.count == 1, try Data(contentsOf: file) == damaged else {
            throw Failure("Reading a damaged sample should salvage both servers without modifying the source")
        }
        try VPSHistoryFile.update(at: file) { log in log["server-C"] = saved["server-B"]; return true }
        let recovered = try VPSHistoryFile.read(at: file)
        let backups = try fm.contentsOfDirectory(at: scratch, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("VPS-tests.damaged-") }
        guard recovered.count == 3, backups.count == 1, try Data(contentsOf: backups[0]) == damaged else {
            throw Failure("Updating a damaged history must keep healthy samples and an exact copy of the original")
        }
        let truncated = Data("{".utf8)
        try truncated.write(to: file)
        try VPSHistoryFile.update(at: file) { $0 = saved; return true }
        let originals = try fm.contentsOfDirectory(at: scratch, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("VPS-tests.damaged-") }.map { try Data(contentsOf: $0) }
        guard originals.contains(truncated), originals.contains(damaged), try VPSHistoryFile.read(at: file).count == 2 else {
            throw Failure("A truncated log must be preserved even when none of its entries can be recovered")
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
