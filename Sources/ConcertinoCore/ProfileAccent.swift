import Foundation

public struct ProfileAccent: Codable, Equatable, Sendable {
    public enum Preset: String, CaseIterable, Codable, Sendable {
        case agentDefault = "Default", blue = "Blue", green = "Green", yellow = "Yellow"
        case pink = "Pink", orange = "Orange", purple = "Purple", black = "Black", custom = "Custom"

        public func rgb(for agent: Agent) -> Int? {
            switch self {
            case .agentDefault: return ProfileAccent.defaultRGB(for: agent)
            case .blue: return 0x3566F0
            case .green: return 0x03BB9F
            case .yellow: return 0xFFCC39
            case .pink: return 0xFA70AB
            case .orange: return 0xFF8066
            case .purple: return 0xA25BFF
            case .black: return 0x000000
            case .custom: return nil
            }
        }
    }

    public private(set) var preset: Preset = .agentDefault
    private var customRGB: Int?

    public init() {}

    public func rgb(for agent: Agent) -> Int {
        preset.rgb(for: agent) ?? customRGB ?? Self.defaultRGB(for: agent)
    }

    public mutating func select(_ next: Preset, for agent: Agent) {
        if next == .custom, customRGB == nil { customRGB = rgb(for: agent) }
        preset = next
    }

    public mutating func setCustom(_ rgb: Int) {
        guard (0...0xFFFFFF).contains(rgb) else { return }
        customRGB = rgb
        preset = .custom
    }

    public static func hex(_ rgb: Int) -> String { String(format: "#%06X", rgb) }

    public static func parseHex(_ text: String) -> Int? {
        var digits = text.trimmingCharacters(in: .whitespacesAndNewlines)[...]
        if digits.first == "#" { digits = digits.dropFirst() }
        guard digits.utf8.count == 6, digits.allSatisfy(\.isHexDigit) else { return nil }
        return Int(digits, radix: 16)
    }

    public static func load(for agent: Agent, from defaults: UserDefaults) -> Self {
        if let data = defaults.data(forKey: "profileAccent." + agent.rawValue),
           let stored = try? JSONDecoder().decode(Self.self, from: data) {
            return stored
        }
        var accent = Self()
        if let old = defaults.dictionary(forKey: "profileColors")?[agent.rawValue] as? Int,
           old != Self.defaultRGB(for: agent) {
            accent.setCustom(old)
        }
        return accent
    }

    public func save(for agent: Agent, in defaults: UserDefaults) {
        defaults.set(try? JSONEncoder().encode(self), forKey: "profileAccent." + agent.rawValue)
    }

    private static func defaultRGB(for agent: Agent) -> Int { agent == .codex ? 0x3A83F7 : 0x34A853 }
}
