import Foundation
import SystemConfiguration

/// A local, explicitly enabled migration preference. This information never
/// comes from a subscription. A different macOS service cannot inherit it.
struct ExistingProxy: Codable, Equatable, Sendable {
    let service: String
    let port: Int
    var resume: Bool
    // One-time migration of a peer that has already vacated the address.
    // Cleared as soon as the live receipt is committed.
    var parked: ProxyStandby? = nil
    /// Only set when Concertino itself turned off its standalone endpoints.
    /// A user or another application disabling the proxy does not set this.
    var released: Bool? = nil
    /// An independently selected loopback listener for apps which still
    /// use this address. It never grants permission to edit system settings.
    var keepLocal: Bool? = nil

    func canResume(_ settings: [String: Any], on current: String?) -> Bool {
        guard released == true, parked == nil, service == current, (1024...65535).contains(port),
              !SystemProxy.automatic.contains(where: { (settings[$0] as? NSNumber)?.boolValue == true }) else {
            return false
        }
        return SystemProxy.protocols.allSatisfy { key in
            settings[key + "Enable"] as? Int == 0 && settings[key + "Proxy"] as? String == "127.0.0.1" &&
                settings[key + "Port"] as? Int == port
        }
    }

    var suspended: Bool {
        guard released == true, let config = try? LocalProxyHandoff().read(service) else { return false }
        return canResume(config.settings, on: SystemProxy.primary()?.id) && MihomoRuntime.portFree(port)
    }

    var matches: Bool {
        guard (1024...65535).contains(port), service == SystemProxy.primary()?.id,
              let current = SCDynamicStoreCopyProxies(nil) as? [String: Any] else { return false }
        return SystemProxy.matches(current, port: port)
    }
}

/// Keep the same loopback address for the OS and clients with explicit
/// proxy variables. Only the original core's in-memory port is changed, and
/// only while its private control socket still has the recorded identity.
struct ProxyStandby: Codable, Equatable, Sendable {
    let port: Int?
    private let inode: ino_t
    private let device: dev_t

    func isValid(original: Int, main: Int) -> Bool {
        guard let port else { return inode == 0 && device == 0 }
        return (1024...65535).contains(port) && port != original && port != main && inode != 0
    }

    private static var path: String {
        "/var/run/clash-verge-service/users/\(getuid())/verge-mihomo.sock"
    }

    private static func socketInfo() throws -> stat {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFSOCK, info.st_uid == getuid(),
              info.st_mode & 0o077 == 0 else { throw ProxyFailure.changed }
        return info
    }

    private func request(_ newPort: Int? = nil) throws -> String {
        let info = try Self.socketInfo()
        guard inode == info.st_ino, device == info.st_dev else { throw ProxyFailure.changed }
        var args = ["--disable", "--silent", "--fail", "--noproxy", "*", "--max-time", "3",
                    "--max-filesize", "12000", "--unix-socket", Self.path]
        if let newPort {
            guard (1024...65535).contains(newPort) else { throw ProxyFailure.port }
            args += ["-X", "PATCH", "-H", "Content-Type: application/json", "--data", "{\"mixed-port\":\(newPort)}"]
        }
        return try LocalProxyHandoff.run("/usr/bin/curl", args + ["http://localhost/configs"])
    }

    private func current() throws -> Int {
        guard let object = try JSONSerialization.jsonObject(with: Data(request().utf8)) as? [String: Any],
              object["allow-lan"] as? Bool == false, (object["tun"] as? [String: Any])?["enable"] as? Bool == false,
              (object["authentication"] as? [Any] ?? []).isEmpty, let value = object["mixed-port"] as? Int
        else { throw ProxyFailure.changed }
        return value
    }

    static func prepare(_ preference: ExistingProxy, files: MihomoFiles, main: Int) throws -> Bool {
        guard files.root.standardizedFileURL == MihomoFiles.shared.root.standardizedFileURL,
              main != preference.port, try SystemProxy.receipt(files) == nil else {
            throw ProxyFailure.changed
        }
        let access = LocalProxyHandoff()
        let original = try access.read(preference.service)
        let suspended = preference.canResume(original.settings, on: SystemProxy.primary()?.id)
        guard suspended || (preference.matches && original.commonPort == preference.port),
              access.listening(main) else { throw ProxyFailure.changed }
        let standby: Self
        if suspended {
            guard MihomoRuntime.portFree(preference.port) else { throw ProxyFailure.port }
            standby = Self(port: nil, inode: 0, device: 0)
        } else if let parked = preference.parked {
            guard let backup = parked.port, parked.isValid(original: preference.port, main: main),
                  try parked.current() == backup, access.listening(backup),
                  MihomoRuntime.portFree(preference.port) else { throw ProxyFailure.changed }
            standby = parked
        } else if access.listening(preference.port) {
            let socket = try socketInfo()
            guard let backup = (27897...27997).first(where: { $0 != main && $0 != preference.port && MihomoRuntime.portFree($0) })
            else { throw ProxyFailure.port }
            standby = Self(port: backup, inode: socket.st_ino, device: socket.st_dev)
            guard try standby.current() == preference.port else { throw ProxyFailure.changed }
        } else {
            // A later launch can use the saved address with no other app installed.
            guard MihomoRuntime.portFree(preference.port) else { throw ProxyFailure.port }
            standby = Self(port: nil, inode: 0, device: 0)
        }
        var record = try SystemProxy.capture(original.settings, service: preference.service, enabled: true,
                                             port: preference.port)
        record.standby = standby
        try files.write(PropertyListEncoder().encode(record), to: files.receipt)
        if preference.parked == nil, let backup = standby.port {
            do {
                guard preference.matches, try standby.current() == preference.port else { throw ProxyFailure.changed }
                _ = try standby.request(backup)
                guard try standby.current() == backup, access.listening(backup),
                      MihomoRuntime.portFree(preference.port) else { throw ProxyFailure.port }
            } catch {
                // Put the live listener back before any other validation or reload.
                try SystemProxy.restore(files)
                throw error
            }
        }
        return suspended
    }

    /// Verify the recorded standby before releasing a working listener.
    /// A restarted or uninstalled client must never receive a control request.
    var available: Bool {
        guard let port, let actual = try? current(), actual == port else { return false }
        return LocalProxyHandoff().listening(port)
    }

    static func canReturn(_ original: Int, actual: Int, backup: Int, listening: Bool) -> Bool {
        // An accepted connection or TIME_WAIT owned by another user can prevent
        // an unprivileged bind even when the old owner can resume immediately.
        (1024...65535).contains(original) && original != backup && !listening &&
            (actual == backup || actual == 0)
    }

    func restore(port original: Int) throws {
        guard let port else { return }
        let actual = try current()
        let access = LocalProxyHandoff()
        if actual == original && access.listening(original) { return }
        guard Self.canReturn(original, actual: actual, backup: port, listening: access.listening(original))
        else { throw ProxyFailure.restore }
        _ = try request(original)
        guard try current() == original, access.listening(original) else { throw ProxyFailure.restore }
    }
}
