import Foundation

extension ProfileAccent {
    public enum Target: Hashable, CaseIterable, Sendable {
        case agent(Agent)
        case combinedActivity

        public static let allCases: [Self] = [.combinedActivity] + Agent.allCases.map(Self.agent)

        fileprivate var key: String {
            switch self {
            case .agent(let agent): return "profileAccent." + agent.rawValue
            case .combinedActivity: return "profileAccent.combinedActivity"
            }
        }
    }

    public static func load(for agent: Agent, from defaults: UserDefaults) -> Self {
        load(for: .agent(agent), from: defaults)
    }

    public static func load(for target: Target, from defaults: UserDefaults) -> Self {
        if let data = defaults.data(forKey: target.key),
           let stored = try? JSONDecoder().decode(Self.self, from: data) {
            return stored
        }
        var accent = Self()
        guard case let .agent(agent) = target else {
            accent.select(.indigo)
            return accent
        }
        let oldDefault = agent == .codex ? 0x3A83F7 : 0x34A853
        if let old = defaults.dictionary(forKey: "profileColors")?[agent.rawValue] as? Int, old != oldDefault {
            accent.setCustom(old)
        }
        return accent
    }

    public func save(for agent: Agent, in defaults: UserDefaults) {
        save(for: .agent(agent), in: defaults)
    }

    public func save(for target: Target, in defaults: UserDefaults) {
        defaults.set(try? JSONEncoder().encode(self), forKey: target.key)
    }
}
