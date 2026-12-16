import Foundation
import SystemConfiguration

/// Only ordinary, unauthenticated, previously inactive proxy settings are
/// eligible. A PAC, custom host or other active proxy uses the interactive path.
struct BackgroundProxyChange {
    typealias Snapshot = LocalProxyHandoff.Snapshot
    typealias Receipt = SystemProxy.Receipt
    enum Action: Int { case ping, enable, disable, verify }
    enum Result: Int { case success, unavailable, changed, uncertain }

    var read = LocalProxyHandoff().read
    var primary: () -> String? = { SystemProxy.primary()?.id }
    var tool: ([String]) throws -> String = { try LocalProxyHandoff.run("/usr/sbin/networksetup", $0) }
    var owns: (Int) -> Bool

    static func inactive(_ config: [String: Any], port: Int, requireEndpoint: Bool = false) -> Bool {
        guard (1024...65535).contains(port),
              SystemProxy.automatic.allSatisfy({ config[$0] == nil || config[$0] as? Int == 0 }) else { return false }
        return SystemProxy.protocols.allSatisfy { prefix in
            let enabled = config[prefix + "Enable"]
            guard enabled == nil || enabled as? Int == 0 else { return false }
            let host = config[prefix + "Proxy"], value = config[prefix + "Port"]
            if host as? String == "127.0.0.1", value as? Int == port { return true }
            return !requireEndpoint && (host == nil || host as? String == "") && (value == nil || value as? Int == 0)
        }
    }

    static func eligible(_ record: Receipt) -> Bool {
        guard record.enabled, record.localPort == nil, record.standby == nil, UUID(uuidString: record.service) != nil,
              record.previous.count <= 4096,
              let prior = try? PropertyListSerialization.propertyList(from: record.previous, format: nil) as? [String: Any],
              prior.keys.allSatisfy(SystemProxy.keys.contains) else { return false }
        return inactive(prior, port: record.port)
    }

    private static let kinds = [("HTTP", "webproxy"), ("HTTPS", "securewebproxy"), ("SOCKS", "socksfirewallproxy")]

    /// Read the service ID and endpoint again before every write. Never pass a
    /// path, address, password, or arbitrary command supplied by an XPC peer.
    func perform(_ action: Action, record: Receipt) -> Result {
        guard Self.eligible(record), action != .ping else { return .changed }
        let id = record.service, port = record.port
        var touched = false
        do {
            let initial = try read(id), name = initial.name
            guard !name.isEmpty, !name.hasPrefix("-"), !name.contains("\0") else { return .changed }
            if action != .disable {
                guard primary() == id, owns(port) else { return .changed }
                if action == .enable {
                    let snapshot = try SystemProxy.capture(initial.settings, service: id, enabled: true, port: port)
                    guard Self.inactive(initial.settings, port: port), snapshot.sameSettings(as: record) else { return .changed }
                } else if initial.commonPort != port { return .changed }
            }
            var expected = initial.settings
            for (kind, option) in Self.kinds {
                if action == .disable && initial.port(kind) != port { continue }
                let fields = try tool(["-get" + option, name]).split(separator: "\n")
                guard fields.last == "Authenticated Proxy Enabled: 0" else { throw ProxyFailure.authorization }
                let snapshot = try read(id)
                guard snapshot.name == name else { throw ProxyFailure.changed }
                if action != .disable {
                    guard primary() == id, NSDictionary(dictionary: expected).isEqual(to: snapshot.settings) else {
                        throw ProxyFailure.changed
                    }
                } else if snapshot.port(kind) != port { continue }
                let useState = snapshot.settings[kind + "Proxy"] as? String == "127.0.0.1" &&
                    snapshot.settings[kind + "Port"] as? Int == port
                guard action == .enable || useState else { throw ProxyFailure.changed }
                let arguments = useState ? ["-set" + option + "state", name, action == .disable ? "off" : "on"] :
                    ["-set" + option, name, "127.0.0.1", String(port), "off"]
                touched = true
                // networksetup sometimes reports a denied change with exit code zero.
                let message = try tool(arguments).trimmingCharacters(in: .whitespacesAndNewlines)
                guard message.isEmpty else { throw ProxyFailure.authorization }
                let updated = try read(id)
                guard updated.name == name, action == .disable ? updated.port(kind) != port : updated.port(kind) == port
                else { throw ProxyFailure.authorization }
                if action != .disable {
                    expected[kind + "Proxy"] = "127.0.0.1"
                    expected[kind + "Port"] = port
                    expected[kind + "Enable"] = 1
                    guard NSDictionary(dictionary: expected).isEqual(to: updated.settings) else { throw ProxyFailure.changed }
                }
            }
            let last = try read(id)
            if action == .disable {
                return SystemProxy.protocols.allSatisfy { last.port($0) != port } ? .success : .uncertain
            }
            guard primary() == id, last.commonPort == port, owns(port) else { throw ProxyFailure.changed }
            return .success
        } catch {
            let reason: Result = (error as? ProxyFailure) == .changed ? .changed : .unavailable
            guard touched, action != .verify else { return reason }
            // Roll back only our own endpoints. Keep the receipt and running
            // listener if any protocol still points at this port.
            if action == .enable { _ = perform(.disable, record: record) }
            guard let remaining = try? read(id) else { return .uncertain }
            if action == .disable && remaining.commonPort == port { return reason }
            return SystemProxy.protocols.contains { remaining.port($0) == port } ? .uncertain : reason
        }
    }
}
