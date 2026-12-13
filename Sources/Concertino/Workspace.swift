import Foundation
import ConcertinoCore

enum SettingsTab: String, CaseIterable {
    case general = "General", layout = "Layout", sources = "Data sources"
}

enum WorkspaceSurface: String { case sidebar, overview }

/// Preferences contain explicit choices only. Unchanged rows follow the local setup.
enum WorkspaceItem: Hashable {
    case agent(Agent), projects, chats, handoffs, linked, activity, appActivity, accountLimits
    case network(NetworkDestination)

    var key: String {
        switch self {
        case .agent(let agent): "agent." + agent.rawValue
        case .network(let area): "network." + area.rawValue
        case .projects: "projects"
        case .chats: "chats"
        case .activity: "activity"
        case .appActivity: "appActivity"
        case .accountLimits: "accountLimits"
        case .handoffs: "handoffs"
        case .linked: "linked"
        }
    }

    func title(in lang: AppLanguage) -> String {
        switch self {
        case .agent(let agent): agent.name
        case .network(let area): area.rawValue
        case .projects: lang.text("Projects")
        case .chats: lang.text("Chats")
        case .activity: lang.text("Token activity")
        case .appActivity: lang.text("Time")
        case .accountLimits: lang.text("Account limits")
        case .handoffs: lang.text("Handoffs")
        case .linked: lang.text("Linked sessions")
        }
    }

    func supports(_ surface: WorkspaceSurface) -> Bool {
        switch self {
        case .chats: surface == .sidebar
        case .handoffs, .activity, .linked, .accountLimits: surface == .overview
        default: true
        }
    }
}

enum VPNSource: String, CaseIterable, Codable {
    case automatic = "Automatic", system = "System only", mihomo = "Mihomo"
}

struct VPNPreferences: Equatable, Codable {
    var source: VPNSource = .automatic
    var socket = ""

    var customPath: String? {
        let path = socket.trimmingCharacters(in: .whitespaces)
        guard path.hasPrefix("/") || path.hasPrefix("~/"), !path.hasPrefix("//"),
              path.rangeOfCharacter(from: .controlCharacters) == nil,
              !path.contains("://") else { return nil }
        return (path as NSString).expandingTildeInPath
    }
}

struct WorkspacePreferences: Equatable, Codable {
    private static let key = "workspace.v1"
    private var visibility: [String: Bool] = [:]
    var disabledAgents: Set<Agent> = []
    var recordedApps: Set<PersonalApp> = []
    // Absent in older workspace files. Only an explicit opt-in enables the reader.
    var readGeminiLimits: Bool?
    var vpn = VPNPreferences()

    var enabledAgents: Set<Agent> { Set(Agent.allCases).subtracting(disabledAgents) }

    static func load(from defaults: UserDefaults) -> Self {
        guard let data = defaults.data(forKey: key),
              let prefs = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return prefs
    }

    func save(in defaults: UserDefaults) {
        // Text editing may temporarily contain a pasted URL or access token.
        var saved = self
        if vpn.customPath == nil { saved.vpn.socket = "" }
        if let data = try? JSONEncoder().encode(saved) { defaults.set(data, forKey: Self.key) }
    }

    mutating func set(_ item: WorkspaceItem, on surface: WorkspaceSurface, visible: Bool) {
        visibility[surface.rawValue + "." + item.key] = visible
    }

    mutating func resetLayout() { visibility.removeAll() }

    var isAutomaticLayout: Bool { visibility.isEmpty }

    func choice(_ item: WorkspaceItem, on surface: WorkspaceSurface) -> Bool? {
        visibility[surface.rawValue + "." + item.key]
    }
}

/// One model drives both sidebar widths, the Overview cards, and the settings preview.
struct WorkspaceLayout {
    let preferences: WorkspacePreferences
    let agents: [Agent]
    let hasProjects: Bool
    let hasServers: Bool

    var items: [WorkspaceItem] {
        var result = agents.map(WorkspaceItem.agent)
        if !preferences.recordedApps.isEmpty { result.append(.appActivity) }
        if preferences.readGeminiLimits == true { result.append(.accountLimits) }
        if !agents.isEmpty { result += [.projects, .chats, .activity] }
        if agents.count > 1 { result += [.handoffs, .linked] }
        return result + NetworkDestination.allCases.map(WorkspaceItem.network)
    }

    func shows(_ item: WorkspaceItem, on surface: WorkspaceSurface) -> Bool {
        guard item.supports(surface) else { return false }
        switch item {
        case .agent(let agent): guard agents.contains(agent) else { return false }
        case .appActivity: guard !preferences.recordedApps.isEmpty else { return false }
        case .accountLimits: guard preferences.readGeminiLimits == true else { return false }
        case .projects, .chats, .activity: guard !agents.isEmpty else { return false }
        case .handoffs, .linked: guard agents.count > 1 else { return false }
        case .network: break
        }
        if let explicit = preferences.choice(item, on: surface) { return explicit }
        switch item {
        case .projects: return hasProjects
        case .network(.vps): return hasServers
        case .network(.vpn): return surface == .sidebar || (agents.isEmpty && !hasServers)
        default: return true
        }
    }

    func agents(on surface: WorkspaceSurface) -> [Agent] { agents.filter { shows(.agent($0), on: surface) } }
    func networks(on surface: WorkspaceSurface) -> [NetworkDestination] {
        NetworkDestination.allCases.filter { shows(.network($0), on: surface) }
    }

    func hasEntry(for route: Route?) -> Bool {
        let item: WorkspaceItem
        switch route {
        case .overview, nil: return true
        case .profile(let agent): item = .agent(agent)
        case .appActivity: item = .appActivity
        case .project: item = .projects
        case .chats: item = .chats
        case .ip: item = .network(.ip)
        case .vpn: item = .network(.vpn)
        case .vps: item = .network(.vps)
        }
        return shows(item, on: .sidebar) || shows(item, on: .overview)
    }
}
