import Darwin
import Foundation
import ConcertinoCore

/// The privileged instance only moves packets between utun and loopback.
/// Subscription material and the writable controller stay in the unprivileged
/// engine. The two processes have separate working directories and caches.
struct TunnelBridge: Equatable, Sendable {
    let interface: String
    let device: String
    let port: Int
    let dnsPort: Int
    let lease: URL

    static func prepare(files: MihomoFiles, port: Int) async throws -> Self {
        guard let primary = SystemProxy.primary(), !primary.interface.hasPrefix("utun"),
              await defaultRoute()?.hasPrefix("utun") == false else { throw ProxyFailure.otherTunnel }
        guard let index = (20...198).first(where: { if_nametoindex("utun\($0)") == 0 }),
              let dns = (17898...17998).first(where: { $0 != port && MihomoRuntime.portFree($0) })
        else { throw ProxyFailure.port }
        return Self(interface: primary.interface, device: "utun\(index)", port: port, dnsPort: dns,
                    lease: files.root.appendingPathComponent("tun-" + UUID().uuidString))
    }

    private static func defaultRoute() async -> String? {
        // This is a kernel route lookup only. It sends no packets.
        guard let (code, output) = await VPSDiagnostics.run("/sbin/route", ["-n", "get", "1.1.1.1"], timeout: 2),
              code == 0 else { return nil }
        return output.split(separator: "\n").compactMap { line -> String? in
            let fields = line.split(whereSeparator: \.isWhitespace)
            return fields.count == 2 && fields[0] == "interface:" ? String(fields[1]) : nil
        }.first
    }

    var parameters: TunnelParameters {
        TunnelParameters(device: device, port: port, dnsPort: dnsPort)
    }

    func configuration() throws -> Data {
        guard let data = try parameters.configuration() else { throw ProxyFailure.tunnel }
        return data
    }

    func start(files: MihomoFiles, enginePID: Int32) async throws {
        guard SystemProxy.primary()?.interface == interface, if_nametoindex(device) == 0,
              !MihomoRuntime.portFree(dnsPort), !MihomoRuntime.portFree(port)
        else { throw ProxyFailure.tunnel }
        try files.write(Data(), to: lease)
        do {
            try TunnelService.start(self, files: files, worker: enginePID)
        } catch {
            try await stop()
            throw error
        }
        for _ in 0..<60 {
            if if_nametoindex(device) != 0, await Self.defaultRoute() == device { return }
            try? await Task.sleep(for: .milliseconds(120))
        }
        try await stop()
        throw ProxyFailure.tunnel
    }

    func stop() async throws {
        guard unlink(lease.path) == 0 || errno == ENOENT else { throw ProxyFailure.restore }
        for _ in 0..<60 {
            if if_nametoindex(device) == 0 { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
        throw ProxyFailure.restore
    }
}
