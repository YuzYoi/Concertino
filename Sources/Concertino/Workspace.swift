import Foundation
import ConcertinoCore

enum SettingsTab: String, CaseIterable {
    case general = "General", appearance = "Appearance", layout = "Layout", sources = "Data sources", network = "Network"

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .appearance: "swatchpalette"
        case .layout: "rectangle.3.group"
        case .sources: "externaldrive"
        case .network: NetworkTab.symbol
        }
    }
}

enum WorkspaceSurface: String, CaseIterable {
    case sidebar, overview, menu

    var title: String {
        switch self {
        case .sidebar: "Sidebar"
        case .overview: "Overview"
        case .menu: "Menu bar"
        }
    }
}

/// Preferences contain explicit choices only. Unchanged rows follow the local setup.
enum WorkspaceItem: Hashable {
    case agent(Agent), groups, projects, chats, activity, insights
    case network

    var key: String {
        switch self {
        case .agent(let agent): "agent." + agent.rawValue
        case .network: "network"
        case .groups: "groups"
        case .projects: "projects"
        case .chats: "chats"
        case .activity: "activity"
        case .insights: "insights"
        }
    }

    func title(in lang: AppLanguage) -> String {
        switch self {
        case .agent(let agent): agent.name
        case .network: lang.text("Network")
        case .groups: lang.text("Groups")
        case .projects: lang.text("Projects")
        case .chats: lang.text("Standalone")
        case .activity: lang.text("Token activity calendar")
        case .insights: lang.text("Insights")
        }
    }

    func surfaces(in preferences: WorkspacePreferences) -> [WorkspaceSurface] {
        switch self {
        case .network: WorkspaceSurface.allCases
        case .groups, .chats: [.sidebar]
        case .insights: preferences.hasTimeSources ? [.sidebar, .overview] : [.sidebar]
        case .activity: [.overview]
        case .agent, .projects: [.sidebar, .overview]
        }
    }

    func visibilityKey(on surface: WorkspaceSurface) -> String {
        // The Overview placement still controls the existing Time card. Keep
        // its saved choice independent of the sidebar and retired Insights card.
        if self == .insights && surface == .overview { return "overview.appActivity" }
        return surface.rawValue + "." + key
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
    var recordAllApps = false
    var hasTimeSources: Bool { recordAllApps || !recordedApps.isEmpty }
    var vpn = VPNPreferences()
    var keepTrafficHistory = true

    var enabledAgents: Set<Agent> { Set(Agent.allCases).subtracting(disabledAgents) }

    init() {}

    // Decode each choice independently. A newer source or a damaged layout must
    // never turn a disabled scanner back on or opt an app into time tracking.
    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        visibility = (try? fields.decode([String: Bool].self, forKey: .visibility)) ?? [:]
        // Retired placements must not override the surviving sidebar and card choices.
        visibility.removeValue(forKey: "overview.handoffs")
        visibility.removeValue(forKey: "overview.linked")
        visibility.removeValue(forKey: "overview.insights")
        visibility.removeValue(forKey: "sidebar.appActivity")
        // A visible legacy card keeps Network available. Never resume a hidden IP lookup.
        for surface in ["sidebar", "overview"] {
            let key = surface + ".network"
            let ip = visibility.removeValue(forKey: key + ".IP")
            let vpn = visibility.removeValue(forKey: key + ".VPN")
            let vps = visibility.removeValue(forKey: key + ".VPS")
            if visibility[key] == nil, ip != nil || vpn != nil || vps != nil {
                visibility[key] = ip != false || (vpn ?? (surface == "sidebar")) || vps == true
            }
            if surface == "overview", ip == false { visibility["overview.lookupIP"] = false }
        }
        if let disabled = try? fields.decode([String].self, forKey: .disabledAgents) {
            disabledAgents = Set(disabled.compactMap(Agent.init(rawValue:)))
        } else {
            disabledAgents = Set(Agent.allCases)
        }
        let apps = (try? fields.decode([String].self, forKey: .recordedApps)) ?? []
        recordedApps = Set(apps.compactMap(PersonalApp.init(rawValue:)))
        recordAllApps = (try? fields.decode(Bool.self, forKey: .recordAllApps)) ?? false
        vpn = (try? fields.decode(VPNPreferences.self, forKey: .vpn)) ?? VPNPreferences(source: .system)
        if fields.contains(.keepTrafficHistory) {
            keepTrafficHistory = (try? fields.decode(Bool.self, forKey: .keepTrafficHistory)) ?? false
        }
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
        guard item.surfaces(in: self).contains(surface) else { return }
        if surface == .menu {
            // Keep using menu.network, including its default-on encoding.
            showNetworkMenu = visible
            return
        }
        visibility[item.visibilityKey(on: surface)] = visible
    }

    mutating func hideNetwork() {
        for surface in WorkspaceSurface.allCases { set(.network, on: surface, visible: false) }
    }

    var showNetworkMenu: Bool {
        get { visibility["menu.network"] ?? true }
        set { visibility["menu.network"] = newValue ? nil : false }
    }

    var lookupOverviewIP: Bool {
        get { visibility["overview.lookupIP"] ?? true }
        set { visibility["overview.lookupIP"] = newValue ? nil : false }
    }

    mutating func resetLayout() {
        visibility.removeAll()
    }

    var isAutomaticLayout: Bool { visibility.isEmpty }

    func choice(_ item: WorkspaceItem, on surface: WorkspaceSurface) -> Bool? {
        visibility[item.visibilityKey(on: surface)]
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
        if !agents.isEmpty || preferences.hasTimeSources { result.append(.insights) }
        result.append(.network)
        if !agents.isEmpty { result += [.groups, .projects, .chats, .activity] }
        return result
    }

    func shows(_ item: WorkspaceItem, on surface: WorkspaceSurface) -> Bool {
        guard item.surfaces(in: preferences).contains(surface) else { return false }
        switch item {
        case .agent(let agent): guard agents.contains(agent) else { return false }
        case .insights: guard !agents.isEmpty || preferences.hasTimeSources else { return false }
        case .groups, .projects, .chats, .activity: guard !agents.isEmpty else { return false }
        case .network: break
        }
        if let explicit = preferences.choice(item, on: surface) { return explicit }
        switch item {
        case .projects: return hasProjects
        default: return true
        }
    }

    func agents(on surface: WorkspaceSurface) -> [Agent] { agents.filter { shows(.agent($0), on: surface) } }
    func hasEntry(for route: Route?) -> Bool {
        let item: WorkspaceItem
        switch route {
        case .overview, nil: return true
        case .profile(let agent): item = .agent(agent)
        case .insights: item = .insights
        case .groups: item = .groups
        case .project, .ensemble: item = .projects
        case .chats: item = .chats
        case .network:
            if preferences.showNetworkMenu { return true }
            item = .network
        }
        return shows(item, on: .sidebar) || shows(item, on: .overview)
    }
}
