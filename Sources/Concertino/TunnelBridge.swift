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

    func configuration() throws -> Data {
        guard device.range(of: #"^utun[0-9]{1,3}$"#, options: .regularExpression) != nil,
              (1024...65535).contains(port), (1024...65535).contains(dnsPort), port != dnsPort
        else { throw ProxyFailure.tunnel }
        let tun: [String: Any] = ["enable": true, "device": device, "stack": "gvisor", "mtu": 1500,
                                  "auto-route": true, "auto-detect-interface": true,
                                  "dns-hijack": ["any:53", "tcp://any:53"]]
        let peer: [String: Any] = ["name": "Local", "type": "socks5", "server": "127.0.0.1",
                                   "port": port, "udp": true, "interface-name": "lo0"]
        let dns: [String: Any] = ["enable": true, "enhanced-mode": "fake-ip",
                                  "nameserver": ["127.0.0.1:\(dnsPort)"]]
        // macOS may already have an address cached when TUN starts. Preserve the
        // requested host in the SOCKS handoff for public TLS/QUIC connections that
        // arrived with only an IP. Do not reinterpret LAN or link-local endpoints.
        let securePorts = ["ports": [443, 8443]]
        let sniffer: [String: Any] = [
            "enable": true, "parse-pure-ip": true, "force-dns-mapping": false, "override-destination": true,
            "sniff": ["TLS": securePorts, "QUIC": securePorts],
            "skip-dst-address": ["0.0.0.0/8", "10.0.0.0/8", "100.64.0.0/10", "127.0.0.0/8",
                                 "169.254.0.0/16", "172.16.0.0/12", "192.168.0.0/16", "224.0.0.0/4",
                                 "::/128", "::1/128", "fc00::/7", "fe80::/10", "ff00::/8"]
        ]
        let config: [String: Any] = ["mode": "rule", "tun": tun, "ipv6": true, "dns": dns, "log-level": "silent",
                                     "sniffer": sniffer,
                                     "proxies": [peer], "rules": ["MATCH,Local"], "allow-lan": false]
        return try JSONSerialization.data(withJSONObject: config, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    static func quoted(_ literal: String) -> String {
        "'" + literal.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Copy into a root-owned directory *before* verifying the digest, and never
    /// execute a path writable by a client. No launch daemon or sudoers changes.
    func command(binary: URL, enginePID: Int32) throws -> String {
        let config = try configuration().base64EncodedString()
        let allowed = MihomoFiles.allowed.joined(separator: "|")
        guard enginePID > 1 else { throw ProxyFailure.tunnel }
        let setup = """
        set -eu
        umask 077
        dir=$(/usr/bin/mktemp -d /private/var/run/concertino.XXXXXXXX)
        trap '/bin/rm -rf "$dir"' EXIT
        cd "$dir"
        export HOME="$dir" TMPDIR="$dir"
        /bin/cat \(Self.quoted(binary.path)) > core
        hash=$(/usr/bin/shasum -a 256 core | /usr/bin/awk '{print $1}')
        case "$hash" in \(allowed)) ;; *) exit 1 ;; esac
        /bin/chmod 700 core
        /bin/echo \(config) | /usr/bin/base64 -D > bridge.json
        ./core -d "$dir" -f "$dir/bridge.json" -t >/dev/null 2>&1
        test -f \(Self.quoted(lease.path))
        kill -0 \(getpid()) \(enginePID)
        (
          trap '' HUP
          pid=''
          cleanup() {
            if test -n "$pid"; then kill "$pid" 2>/dev/null || true; wait "$pid" || true; fi
            cd /; /bin/rm -rf "$dir"
          }
          trap cleanup EXIT
          trap 'exit 0' TERM INT
          ./core -d "$dir" -f "$dir/bridge.json" &
          pid=$!
          while test -f \(Self.quoted(lease.path)) && kill -0 \(getpid()) \(enginePID) "$pid" 2>/dev/null; do
            /bin/sleep 1
          done
        ) </dev/null >/dev/null 2>&1 &
        trap - EXIT
        """
        return "/usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/sh -c " + Self.quoted(setup)
    }

    func start(files: MihomoFiles, enginePID: Int32) async throws {
        guard SystemProxy.primary()?.interface == interface, if_nametoindex(device) == 0,
              !MihomoRuntime.portFree(dnsPort), !MihomoRuntime.portFree(port)
        else { throw ProxyFailure.tunnel }
        let cmd = try command(binary: files.binary, enginePID: enginePID)
        let literal = cmd.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
        let source = "do shell script \"\(literal)\" with administrator privileges"
        try files.write(Data(), to: lease)
        let result = await VPSDiagnostics.run("/usr/bin/osascript", ["-e", source], timeout: 120, capture: false)
        guard result?.0 == 0 else { unlink(lease.path); throw ProxyFailure.authorization }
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
