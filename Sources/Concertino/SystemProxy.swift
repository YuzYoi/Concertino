import Foundation
import SystemConfiguration
import Security

/// Change only the current network service. Store exactly the fields we touch,
/// leaving exceptions, VPN services and concurrent edits alone on restore.
struct SystemProxy {
    struct Service: Equatable, Sendable {
        let id: String
        let interface: String
    }

    struct Receipt: Codable, Equatable, Sendable {
        let service: String
        let port: Int
        let previous: Data
        let enabled: Bool
        var localPort: Int?
        var standby: ProxyStandby?

        func sameSettings(as other: Receipt) -> Bool {
            guard service == other.service, port == other.port, enabled == other.enabled,
                  localPort == other.localPort, standby == other.standby,
                  let original = try? PropertyListSerialization.propertyList(from: previous, format: nil) as? NSDictionary,
                  let current = try? PropertyListSerialization.propertyList(from: other.previous, format: nil) as? NSDictionary
            else { return false }
            return original.isEqual(current)
        }
    }

    static func primary() -> Service? {
        for family in ["IPv4", "IPv6"] {
            let key = "State:/Network/Global/" + family
            if let state = SCDynamicStoreCopyValue(nil, key as CFString) as? [String: Any],
               let id = state["PrimaryService"] as? String, let device = state["PrimaryInterface"] as? String {
                return Service(id: id, interface: device)
            }
        }
        return nil
    }

    static let protocols = ["HTTP", "HTTPS", "SOCKS"]
    static let automatic = ["ProxyAutoConfigEnable", "ProxyAutoDiscoveryEnable"]
    static let keys = protocols.flatMap { kind in ["Enable", "Port", "Proxy"].map { kind + $0 } } + automatic

    static func applying(to config: [String: Any], port: Int) -> [String: Any] {
        var changed = config
        for prefix in protocols {
            changed[prefix + "Enable"] = 1
            changed[prefix + "Proxy"] = "127.0.0.1"
            changed[prefix + "Port"] = port
        }
        for key in automatic { changed[key] = 0 }
        return changed
    }

    static func matches(_ settings: [String: Any], port: Int) -> Bool {
        protocols.allSatisfy { prefix in
            (settings[prefix + "Enable"] as? NSNumber)?.boolValue == true &&
                settings[prefix + "Proxy"] as? String == "127.0.0.1" &&
                settings[prefix + "Port"] as? Int == port
        } && !automatic.contains { (settings[$0] as? NSNumber)?.boolValue == true }
    }

    static func capture(_ config: [String: Any], service: String, enabled: Bool, port: Int) throws -> Receipt {
        let data = try PropertyListSerialization.data(fromPropertyList: config.filter { keys.contains($0.key) },
                                                      format: .binary, options: 0)
        return Receipt(service: service, port: port, previous: data, enabled: enabled)
    }

    static func restored(_ settings: [String: Any], receipt: Receipt) throws -> [String: Any]? {
        guard let original = try PropertyListSerialization.propertyList(from: receipt.previous, format: nil) as? [String: Any]
        else { throw ProxyFailure.restore }
        // Another client may have taken over one protocol. Never overwrite its
        // new endpoint, but don't strand the other two on a stopped listener.
        var result = settings
        var changed = false
        for kind in protocols where (settings[kind + "Enable"] as? NSNumber)?.boolValue == true
            && settings[kind + "Proxy"] as? String == "127.0.0.1" && settings[kind + "Port"] as? Int == receipt.port {
            for key in ["Enable", "Proxy", "Port"] { result[kind + key] = original[kind + key] }
            changed = true
        }
        if matches(settings, port: receipt.port) {
            for key in automatic { result[key] = original[key] }
        }
        return changed ? result : nil
    }

    static func receipt(_ files: MihomoFiles) throws -> Receipt? {
        guard FileManager.default.fileExists(atPath: files.receipt.path) else { return nil }
        do { return try PropertyListDecoder().decode(Receipt.self, from: Data(contentsOf: files.receipt)) }
        catch { throw ProxyFailure.restore }
    }

    private static func transaction(_ id: String, didCommit: () -> Void = {},
                                    edit: (SCNetworkProtocol, [String: Any]) throws -> Bool) throws {
        var auth: AuthorizationRef?
        guard AuthorizationCreate(nil, nil, [.interactionAllowed], &auth) == errAuthorizationSuccess, let auth
        else { throw ProxyFailure.authorization }
        defer { AuthorizationFree(auth, []) }
        guard let prefs = SCPreferencesCreateWithAuthorization(nil, "Concertino" as CFString, nil, auth),
              SCPreferencesLock(prefs, false) else { throw ProxyFailure.authorization }
        defer { SCPreferencesUnlock(prefs) }
        guard let service = SCNetworkServiceCopy(prefs, id as CFString),
              let proto = SCNetworkServiceCopyProtocol(service, kSCNetworkProtocolTypeProxies)
        else { throw ProxyFailure.authorization }
        let config = SCNetworkProtocolGetConfiguration(proto) as? [String: Any] ?? [:]
        if try edit(proto, config) {
            guard SCPreferencesCommitChanges(prefs) else { throw ProxyFailure.authorization }
            didCommit()
            guard SCPreferencesApplyChanges(prefs) else { throw ProxyFailure.authorization }
        }
    }

    private static func confirm(_ service: Service, port: Int) throws {
        for _ in 0..<30 {
            if primary() == service, let live = SCDynamicStoreCopyProxies(nil) as? [String: Any],
               matches(live, port: port) { return }
            Thread.sleep(forTimeInterval: 0.1)
        }
        throw ProxyFailure.authorization
    }

    /// Ask an already approved, same-user agent first. On login we require
    /// the inactive endpoint saved by a clean shutdown, not just a matching
    /// adapter. Never display Authorization Services dialogs in that path.
    static func enableInBackground(_ files: MihomoFiles, port: Int, resuming: String? = nil) throws -> Bool {
        guard files.root.standardizedFileURL == MihomoFiles.shared.root.standardizedFileURL,
              let service = primary(), resuming == nil || service.id == resuming,
              let current = try? LocalProxyHandoff().read(service.id),
              BackgroundProxyChange.inactive(current.settings, port: port, requireEndpoint: resuming != nil),
              try receipt(files) == nil else { return false }
        let record = try capture(current.settings, service: service.id, enabled: true, port: port)
        if resuming != nil {
            guard let saved = try? Data(contentsOf: files.resume),
                  let prior = try? PropertyListDecoder().decode(Receipt.self, from: saved),
                  prior.sameSettings(as: record) else { return false }
        }
        guard BackgroundProxyChange.eligible(record), ProxyBackground.request(.ping) == .success else { return false }
        guard primary() == service, try receipt(files) == nil else { throw ProxyFailure.changed }
        try files.write(PropertyListEncoder().encode(record), to: files.receipt)
        switch ProxyBackground.request(.enable, record: record) {
        case .success:
            do { try confirm(service, port: port) }
            catch {
                if ProxyBackground.request(.disable, record: record) == .success { try remove(record, from: files) }
                throw ProxyFailure.changed
            }
            try? FileManager.default.removeItem(at: files.resume)
            return true
        case .changed:
            try remove(record, from: files)
            throw ProxyFailure.changed
        case .unavailable:
            try remove(record, from: files)
            // Never let a race or cancellation authorize a different network.
            guard primary() == service, let latest = try? LocalProxyHandoff().read(service.id),
                  try capture(latest.settings, service: service.id, enabled: true, port: port).sameSettings(as: record)
            else { throw ProxyFailure.changed }
            return false
        case .uncertain:
            throw ProxyFailure.restore
        }
    }

    private static func remove(_ record: Receipt, from files: MihomoFiles) throws {
        guard try receipt(files) == record else { throw ProxyFailure.changed }
        try FileManager.default.removeItem(at: files.receipt)
    }

    static func rememberRelease(_ files: MihomoFiles, record: Receipt) {
        guard BackgroundProxyChange.eligible(record), primary()?.id == record.service,
              let current = try? LocalProxyHandoff().read(record.service),
              BackgroundProxyChange.inactive(current.settings, port: record.port, requireEndpoint: true),
              let saved = try? capture(current.settings, service: record.service, enabled: true, port: record.port) else {
            return
        }
        try? files.write(PropertyListEncoder().encode(saved), to: files.resume)
    }

    /// A worker that outlives a crashed GUI must never open an authorization
    /// dialog or consult any third-party process to restore the primary port.
    static func releaseOnOwnerExit(_ files: MihomoFiles, record: Receipt) {
        guard files.root.standardizedFileURL == MihomoFiles.shared.root.standardizedFileURL,
              BackgroundProxyChange.eligible(record), ProxyBackground.request(.ping) == .success,
              ProxyBackground.request(.disable, record: record) == .success else { return }
        do {
            try remove(record, from: files)
            let library = try files.load()
            if library.startOnLaunch, library.port == record.port, library.resumeService == record.service {
                rememberRelease(files, record: record)
            }
        } catch { return }
    }

    static func enable(_ files: MihomoFiles, port: Int) throws {
        if try enableInBackground(files, port: port) { return }
        guard let service = primary(), try receipt(files) == nil else { throw ProxyFailure.restore }
        let local = LocalProxyHandoff()
        if let current = try? local.read(service.id), let old = current.commonPort, old != port,
           let live = SCDynamicStoreCopyProxies(nil) as? [String: Any], matches(live, port: old) {
            guard local.listening(old), local.listening(port) else { throw ProxyFailure.changed }
            var record = try capture(current.settings, service: service.id, enabled: true, port: port)
            record.localPort = old
            try files.write(PropertyListEncoder().encode(record), to: files.receipt)
            do {
                try local.transfer(record, restoring: false)
                try confirm(service, port: port)
                return
            } catch {
                try restore(files)
                throw error
            }
        }
        var saved = false
        var committed = false
        do {
            try transaction(service.id, didCommit: { committed = true }) { proto, original in
                guard primary() == service, !MihomoRuntime.portFree(port) else { throw ProxyFailure.changed }
                let original = try capture(original, service: service.id, enabled: SCNetworkProtocolGetEnabled(proto), port: port)
                try files.write(PropertyListEncoder().encode(original), to: files.receipt)
                saved = true
                let config = SCNetworkProtocolGetConfiguration(proto) as? [String: Any] ?? [:]
                guard SCNetworkProtocolSetConfiguration(proto, applying(to: config, port: port) as CFDictionary),
                      SCNetworkProtocolSetEnabled(proto, true) else { throw ProxyFailure.authorization }
                return true
            }
            try confirm(service, port: port)
        } catch {
            // Cancelling before commit did not change the network. Do not
            // ask for authorization a second time to undo an unapplied edit.
            if committed { try restore(files) }
            else if saved { try FileManager.default.removeItem(at: files.receipt) }
            throw error
        }
    }

    /// Called only after the new worker has proved it owns both ports.
    /// Recheck under the preferences lock after any authorization prompt.
    static func resumeStandalone(_ files: MihomoFiles, preference: ExistingProxy) throws {
        guard let service = primary(), service.id == preference.service,
              let record = try receipt(files), let standby = record.standby, standby.port == nil,
              record.service == preference.service, record.port == preference.port else { throw ProxyFailure.changed }
        try transaction(service.id) { proto, config in
            guard primary() == service, preference.canResume(config, on: service.id),
                  SCNetworkProtocolGetEnabled(proto), LocalProxyHandoff().listening(preference.port),
                  try receipt(files) == record else { throw ProxyFailure.changed }
            var updated = config
            for kind in protocols { updated[kind + "Enable"] = 1 }
            guard SCNetworkProtocolSetConfiguration(proto, updated as CFDictionary) else { throw ProxyFailure.authorization }
            return true
        }
        try confirm(service, port: preference.port)
    }

    static func disablingOwned(_ config: [String: Any], port: Int) -> [String: Any]? {
        var updated = config
        let snapshot = LocalProxyHandoff.Snapshot(name: "", settings: config)
        for kind in protocols where snapshot.port(kind) == port {
            updated[kind + "Enable"] = 0
        }
        return NSDictionary(dictionary: updated).isEqual(to: config) ? nil : updated
    }

    /// A user can uninstall the old client after migration. Only on an explicit
    /// disconnect, turn off endpoints that still point to the managed listener
    /// before dropping it. Cancellation leaves the running core intact.
    static func releaseStandalone(_ files: MihomoFiles, record: Receipt) throws {
        guard record.standby != nil, try receipt(files) == record else { throw ProxyFailure.restore }
        let snapshot = try LocalProxyHandoff().read(record.service)
        if disablingOwned(snapshot.settings, port: record.port) != nil {
            try transaction(record.service) { proto, config in
                guard let updated = disablingOwned(config, port: record.port) else { return false }
                guard SCNetworkProtocolSetConfiguration(proto, updated as CFDictionary)
                else { throw ProxyFailure.authorization }
                return true
            }
            guard try disablingOwned(LocalProxyHandoff().read(record.service).settings, port: record.port) == nil
            else { throw ProxyFailure.restore }
        }
        try FileManager.default.removeItem(at: files.receipt)
    }

    static func restore(_ files: MihomoFiles) throws {
        guard let record = try receipt(files) else { return }
        do {
            if let peer = record.standby {
                try peer.restore(port: record.port)
                try FileManager.default.removeItem(at: files.receipt)
                return
            }
            if let port = record.localPort {
                let original = try PropertyListSerialization.propertyList(from: record.previous, format: nil)
                guard let settings = original as? [String: Any], matches(settings, port: port) else {
                    throw ProxyFailure.restore
                }
                try LocalProxyHandoff().transfer(record, restoring: true)
                try FileManager.default.removeItem(at: files.receipt)
                return
            }
            if files.root.standardizedFileURL == MihomoFiles.shared.root.standardizedFileURL,
               BackgroundProxyChange.eligible(record), ProxyBackground.request(.ping) == .success {
                switch ProxyBackground.request(.disable, record: record) {
                case .success:
                    try remove(record, from: files)
                    return
                case .unavailable: break
                case .changed, .uncertain: throw ProxyFailure.restore
                }
            }
            try transaction(record.service) { proto, config in
                guard let previous = try restored(config, receipt: record) else { return false }
                guard SCNetworkProtocolSetConfiguration(proto, previous as CFDictionary),
                      record.enabled || !matches(config, port: record.port) || SCNetworkProtocolSetEnabled(proto, false)
                else { throw ProxyFailure.restore }
                return true
            }
            try FileManager.default.removeItem(at: files.receipt)
        } catch { throw ProxyFailure.restore }
    }
}
