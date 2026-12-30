import Foundation

/// A point-in-time view of one Mihomo stream. Never persisted in an activity
/// sample or a network journal. There is no request URL, client IP or local path.
public struct MihomoConnection: Identifiable, Equatable, Sendable {
    public enum Kind: Sendable { case proxy, direct, other }

    public let id: String
    public let destination: String?
    public let address: String?
    public let port: UInt16?
    public let network: String?
    public let application: String?
    public let route: String?
    public let rule: String?
    public let ruleValue: String?
    public let startedAt: Date?
    public let upload: UInt64
    public let download: UInt64

    public let kind: Kind

    // A user-defined name alone says nothing about the outbound. Keep an
    // unclassified connection visible in All without billing it as a proxy.
    static func kind(of route: String?, in kinds: [String: Kind] = [:]) -> Kind {
        guard let route else { return .other }
        return kinds[route] ?? (route == "DIRECT" ? .direct : .other)
    }

    public var transport: String? {
        let parts = [network, port.map(String.init)].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    public func matches(_ query: String) -> Bool {
        query.isEmpty || [destination, address, application, transport, route, rule, ruleValue]
            .contains { $0?.localizedCaseInsensitiveContains(query) == true }
    }

    static func text(_ input: String?) -> String? {
        guard let value = input?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty, value.utf8.count <= 1024,
              value.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return value
    }

    static func routeName(_ name: String?) -> String? {
        // Preserve exactly what the user or subscription named the outbound.
        guard let name, text(name) != nil, name.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return name
    }

    static func host(_ raw: String?) -> String? {
        guard let value = text(raw), value.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              !value.contains(where: { "/\\@?#".contains($0) }) else { return nil }
        return value
    }

    static func process(bundle: String?, path: String, name: String?) -> String? {
        if let bundle {
            let component = (bundle as NSString).lastPathComponent
            return text((component as NSString).deletingPathExtension)
        }
        guard let value = text(name) ?? text(path) else { return nil }
        return text((value as NSString).lastPathComponent)
    }

    static func payload(_ input: String?) -> String? {
        guard let value = text(input), !value.contains("://"), !value.contains("@"), !value.contains("?") else {
            return nil
        }
        return value.hasPrefix("/") ? text((value as NSString).lastPathComponent) : value
    }
}
