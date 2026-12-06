import Foundation

public struct ProfileAccent: Codable, Equatable, Sendable {
    private static let blueRGB = 0x3566F0

    public enum Preset: String, CaseIterable, Codable, Sendable {
        case blue = "Blue", green = "Green", yellow = "Yellow"
        case pink = "Pink", orange = "Orange", purple = "Purple", black = "Black", custom = "Custom"

        public var rgb: Int? {
            switch self {
            case .blue: return ProfileAccent.blueRGB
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

    public private(set) var preset: Preset = .blue
    private var customRGB: Int?

    public init() {}

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let saved = try values.decode(String.self, forKey: .preset)
        let custom = try values.decodeIfPresent(Int.self, forKey: .customRGB)
        customRGB = custom.flatMap { (0...0xFFFFFF).contains($0) ? $0 : nil }
        if saved == "Default" {
            preset = .blue
        } else if let decoded = Preset(rawValue: saved) {
            preset = decoded
        } else {
            throw DecodingError.dataCorruptedError(forKey: .preset, in: values, debugDescription: "Invalid profile accent preset")
        }
        if preset == .custom { setCustom(customRGB ?? Self.blueRGB) }
    }

    public var rgb: Int { preset.rgb ?? customRGB ?? Self.blueRGB }

    public mutating func select(_ next: Preset) {
        if next == .custom { setCustom(customRGB ?? rgb) }
        else { preset = next }
    }

    public mutating func setCustom(_ rgb: Int) {
        guard (0...0xFFFFFF).contains(rgb) else { return }
        customRGB = rgb
        preset = Preset.allCases.first { $0.rgb == rgb } ?? .custom
    }

    public static func hex(_ rgb: Int) -> String { String(format: "#%06X", rgb & 0xFFFFFF) }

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
        let oldDefault = agent == .codex ? 0x3A83F7 : 0x34A853
        if let old = defaults.dictionary(forKey: "profileColors")?[agent.rawValue] as? Int, old != oldDefault {
            accent.setCustom(old)
        }
        return accent
    }

    public func save(for agent: Agent, in defaults: UserDefaults) {
        defaults.set(try? JSONEncoder().encode(self), forKey: "profileAccent." + agent.rawValue)
    }

}
