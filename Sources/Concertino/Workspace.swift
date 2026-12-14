import Foundation
import ConcertinoCore

enum SettingsTab: String, CaseIterable {
    case general = "General", layout = "Layout", sources = "Data sources"
}

enum WorkspaceSurface: String { case sidebar, overview }

enum MenuShortcut: String, Codable, CaseIterable {
    case timeline, time, weekly, ip, vpn, vps, settings

    var title: String {
        switch self {
        case .timeline: "Timeline"
        case .time: "Time"
        case .weekly: "Weekly review"
        case .ip: "IP"
        case .vpn: "VPN"
        case .vps: "VPS"
        case .settings: "Settings"
        }
    }
}

/// Preferences contain explicit choices only. Unchanged rows follow the local setup.
enum WorkspaceItem: Hashable {
    case agent(Agent), projects, chats, handoffs, linked, activity, appActivity, insights
    case network(NetworkDestination)

    var key: String {
        switch self {
        case .agent(let agent): "agent." + agent.rawValue
        case .network(let area): "network." + area.rawValue
        case .projects: "projects"
        case .chats: "chats"
        case .activity: "activity"
        case .appActivity: "appActivity"
        case .insights: "insights"
        case .handoffs: "handoffs"
        case .linked: "linked"
        }
    }

    func title(in lang: AppLanguage) -> String {
        switch self {
        case .agent(let agent): agent.name
        case .network(let area): area.rawValue
        case .projects: lang.text("Projects")
        case .chats: lang.text("Standalone")
        case .activity: lang.text("Token activity")
        case .appActivity: lang.text("Time")
        case .insights: lang.text("Insights")
        case .handoffs: lang.text("Handoffs")
        case .linked: lang.text("Linked sessions")
        }
    }

    func supports(_ surface: WorkspaceSurface) -> Bool {
        switch self {
        case .chats, .insights: surface == .sidebar
        case .handoffs, .activity, .appActivity, .linked: surface == .overview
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
    private static let defaultShortcuts: [MenuShortcut?] = [.timeline, .time, .settings]
    private var visibility: [String: Bool] = [:]
    private(set) var menuShortcuts = defaultShortcuts
    var disabledAgents: Set<Agent> = []
    var recordedApps: Set<PersonalApp> = []
    var vpn = VPNPreferences()

    var enabledAgents: Set<Agent> { Set(Agent.allCases).subtracting(disabledAgents) }

    init() {}

    // Decode each choice independently. A newer source or a damaged layout must
    // never turn a disabled scanner back on or opt an app into time tracking.
    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        visibility = (try? fields.decode([String: Bool].self, forKey: .visibility)) ?? [:]
        // Retired placements must not override the surviving sidebar and card choices.
        visibility.removeValue(forKey: "overview.insights")
        visibility.removeValue(forKey: "sidebar.appActivity")
        // A missing key belongs to an older layout. Empty slots are deliberate.
        if let saved = try? fields.decode([String?].self, forKey: .menuShortcuts) {
            var seen = Set<MenuShortcut>()
            menuShortcuts = Self.defaultShortcuts.indices.map { index in
                guard saved.indices.contains(index), let key = saved[index],
                      let item = MenuShortcut(rawValue: key), seen.insert(item).inserted else { return nil }
                return item
            }
        }
        if let disabled = try? fields.decode([String].self, forKey: .disabledAgents) {
            disabledAgents = Set(disabled.compactMap(Agent.init(rawValue:)))
        } else {
            disabledAgents = Set(Agent.allCases)
        }
        let apps = (try? fields.decode([String].self, forKey: .recordedApps)) ?? []
        recordedApps = Set(apps.compactMap(PersonalApp.init(rawValue:)))
        vpn = (try? fields.decode(VPNPreferences.self, forKey: .vpn)) ?? VPNPreferences(source: .system)
    }

    static func load(from defaults: UserDefaults) -> Self {
        guard let value = defaults.object(forKey: key) else { return Self() }
        if let data = value as? Data, let prefs = try? JSONDecoder().decode(Self.self, from: data) { return prefs }
        var paused = Self()
        paused.disabledAgents = Set(Agent.allCases)
        paused.vpn.source = .system
        return paused
    }

    func save(in defaults: UserDefaults) {
        // Text editing may temporarily contain a pasted URL or access token.
        var saved = self
        if vpn.customPath == nil { saved.vpn.socket = "" }
        if let data = try? JSONEncoder().encode(saved) { defaults.set(data, forKey: Self.key) }
    }

    mutating func set(_ item: WorkspaceItem, on surface: WorkspaceSurface, visible: Bool) {
        guard item.supports(surface) else { return }
        visibility[surface.rawValue + "." + item.key] = visible
    }

    mutating func setMenuShortcut(_ shortcut: MenuShortcut?, at index: Int) {
        guard menuShortcuts.indices.contains(index) else { return }
        if let shortcut, let from = menuShortcuts.firstIndex(of: shortcut) {
            menuShortcuts.swapAt(from, index)
        } else {
            menuShortcuts[index] = shortcut
        }
    }

    mutating func resetLayout() {
        visibility.removeAll()
        menuShortcuts = Self.defaultShortcuts
    }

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
        if !agents.isEmpty || !preferences.recordedApps.isEmpty { result.append(.insights) }
        if !preferences.recordedApps.isEmpty { result.append(.appActivity) }
        if !agents.isEmpty { result += [.projects, .chats, .activity] }
        if agents.count > 1 { result += [.handoffs, .linked] }
        return result + NetworkDestination.allCases.map(WorkspaceItem.network)
    }

    func shows(_ item: WorkspaceItem, on surface: WorkspaceSurface) -> Bool {
        guard item.supports(surface) else { return false }
        switch item {
        case .agent(let agent): guard agents.contains(agent) else { return false }
        case .appActivity: guard !preferences.recordedApps.isEmpty else { return false }
        case .insights: guard !agents.isEmpty || !preferences.recordedApps.isEmpty else { return false }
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

    func hasEntry(for route: Route?, insightTab: InsightTab? = nil) -> Bool {
        let item: WorkspaceItem
        switch route {
        case .overview, nil: return true
        case .profile(let agent): item = .agent(agent)
        case .insights:
            if shows(.insights, on: .sidebar) || shows(.appActivity, on: .overview) { return true }
            // Only a known tab can be reached via a specific menu shortcut.
            switch insightTab {
            case .statistics: return preferences.menuShortcuts.contains(.time)
            case .timeline: return preferences.menuShortcuts.contains(.timeline)
            case .weekly: return preferences.menuShortcuts.contains(.weekly)
            case nil: return false
            }
        case .project: item = .projects
        case .chats: item = .chats
        case .ip:
            if preferences.menuShortcuts.contains(.ip) { return true }
            item = .network(.ip)
        case .vpn:
            if preferences.menuShortcuts.contains(.vpn) { return true }
            item = .network(.vpn)
        case .vps:
            if preferences.menuShortcuts.contains(.vps) { return true }
            item = .network(.vps)
        }
        return shows(item, on: .sidebar) || shows(item, on: .overview)
    }
}
