import Foundation
import ConcertinoCore

enum SettingsTab: String, CaseIterable {
    case general = "General", appearance = "Appearance", sources = "Data sources", network = "Network"

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .appearance: "swatchpalette"
        case .sources: "externaldrive"
        case .network: NetworkTab.symbol
        }
    }
}

enum WorkspaceSurface { case sidebar, menu }

enum WorkspaceItem: Hashable {
    case agent(Agent), groups, projects, chats, insights, network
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
        // Preserve an explicit choice to hide Network, including the old
        // per-tool keys. Other placements now follow the fixed sidebar.
        if visibility["sidebar.network"] == nil {
            let legacy = ["IP", "VPN", "VPS"].map { visibility["sidebar.network." + $0] }
            if legacy.contains(where: { $0 != nil }) {
                visibility["sidebar.network"] = legacy[0] != false || legacy[1] != false || legacy[2] == true
            }
        }
        let enabled = visibility["sidebar.network"] ?? visibility["menu.network"] ?? true
        networkEnabled = enabled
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

    // One switch controls the tool in both locations. Keep the persisted
    // keys compatible with installations using the previous workspace format.
    var networkEnabled: Bool {
        get { visibility["sidebar.network"] ?? true }
        set {
            visibility = newValue ? [:] : ["sidebar.network": false, "menu.network": false, "overview.network": false]
        }
    }

    var showNetworkMenu: Bool { networkEnabled }
}

struct WorkspaceLayout {
    let preferences: WorkspacePreferences
    let agents: [Agent]
    let hasProjects: Bool
    let hasServers: Bool

    func shows(_ item: WorkspaceItem, on surface: WorkspaceSurface) -> Bool {
        if surface == .menu { return item == .network && preferences.networkEnabled }
        switch item {
        case .agent(let agent): return agents.contains(agent)
        case .projects: return hasProjects && !agents.isEmpty
        case .groups, .chats: return !agents.isEmpty
        case .insights: return true
        case .network: return preferences.networkEnabled
        }
    }

    func agents(on surface: WorkspaceSurface) -> [Agent] { agents.filter { shows(.agent($0), on: surface) } }

    func hasEntry(for route: Route?) -> Bool {
        switch route {
        case nil, .insights: true
        case .profile(let agent): shows(.agent(agent), on: .sidebar)
        case .groups: shows(.groups, on: .sidebar)
        case .project, .ensemble: shows(.projects, on: .sidebar)
        case .chats: shows(.chats, on: .sidebar)
        case .network: preferences.networkEnabled
        }
    }
}
