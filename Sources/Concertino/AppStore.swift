import SwiftUI
import ConcertinoCore

enum Route: Hashable {
    case profile(Agent)
    case project(String)
}

@MainActor
final class AppStore: ObservableObject {
    @Published var library = Library()
    @Published var route: Route? = .profile(.codex)
    @Published var projectFilters: [String: SessionFilter] = [:]
    @Published private(set) var trail: [String] = []
    @Published private(set) var loading = false
    @Published private(set) var ready = false
    @Published var alert: String?
    @Published var toast: String?
    @Published var settingsPresented = false
    @Published private(set) var pairs: Set<SessionPair>
    @Published private(set) var notes: [Quota]
    @Published private var cliQuotas: [Quota]
    @Published private var profileColors: [String: Int]
    @Published private(set) var activity: [Agent: TokenActivity] = [:]
    private var readingActivity: Set<Agent> = []
    private var quotaRefreshInFlight = false
    private var lastQuotaAttempt: Date?
    let index: LocalIndex
    private var pendingID: String?
    private var toastTask: Task<Void, Never>?
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let home = ProcessInfo.processInfo.environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) }
        let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("io.github.idealstarry.concertino/activity-v1", isDirectory: true)
        index = LocalIndex(codexHome: home, activityCacheDirectory: cache)
        profileColors = defaults.dictionary(forKey: "profileColors") as? [String: Int] ?? [:]
        pairs = defaults.data(forKey: "sessionPairs").flatMap { try? JSONDecoder().decode(Set<SessionPair>.self, from: $0) } ?? []
        notes = defaults.data(forKey: "antigravityQuota").flatMap { try? JSONDecoder().decode([Quota].self, from: $0) } ?? []
        cliQuotas = defaults.data(forKey: "antigravityCLIQuota").flatMap { try? JSONDecoder().decode([Quota].self, from: $0) } ?? []
    }
    func profileColor(for agent: Agent) -> Color {
        let rgb = profileColors[agent.rawValue] ?? (agent == .codex ? 0x15846C : 0x7261C4)
        return Color(.sRGB, red: Double((rgb >> 16) & 255) / 255,
                     green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
    }
    func setProfileColor(_ color: Color, for agent: Agent) {
        guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return }
        func byte(_ component: CGFloat) -> Int { Int((min(1, max(0, component)) * 255).rounded()) }
        let value = byte(rgb.redComponent) << 16 | byte(rgb.greenComponent) << 8 | byte(rgb.blueComponent)
        guard profileColors[agent.rawValue] != value else { return }
        profileColors[agent.rawValue] = value
        defaults.set(profileColors, forKey: "profileColors")
    }

    func loadActivity(for agent: Agent) {
        let snapshot = library
        guard ready, activity[agent]?.asOf != snapshot.refreshed, readingActivity.insert(agent).inserted else { return }
        let progressive = activity[agent]?.today != Calendar.current.startOfDay(for: snapshot.refreshed)
        Task {
            let result = await index.tokenActivity(for: agent, in: snapshot) { [weak self] partial in
                if progressive { await self?.showActivity(partial, for: agent) }
            }
            showActivity(result, for: agent)
            readingActivity.remove(agent)
            if snapshot.refreshed != library.refreshed, route == .profile(agent), trail.isEmpty { loadActivity(for: agent) }
        }
    }
    private func showActivity(_ result: TokenActivity, for agent: Agent) { activity[agent] = result }

    func refresh(ifOlderThan age: TimeInterval = 0) {
        refreshAntigravityQuota(force: age == 0)
        guard !loading, !ready || Date().timeIntervalSince(library.refreshed) >= age else { return }
        loading = true
        Task {
            library = await index.scan()
            if case .project(let path) = route, !library.projects.contains(where: { $0.path == path }) {
                select(.profile(.codex))
            }
            ready = true
            loading = false
            if let id = pendingID { pendingID = nil; openIncoming(id) }
        }
    }
    private func refreshAntigravityQuota(force: Bool) {
        guard !quotaRefreshInFlight,
              force || lastQuotaAttempt.map({ Date().timeIntervalSince($0) >= 300 }) != false else { return }
        quotaRefreshInFlight = true
        lastQuotaAttempt = Date()
        Task {
            let readings = await Task.detached(priority: .utility) { AntigravityCLI.fetch() }.value
            if let readings {
                cliQuotas = readings
                defaults.set(try? JSONEncoder().encode(readings), forKey: "antigravityCLIQuota")
            }
            quotaRefreshInFlight = false
        }
    }
    func select(_ new: Route?) {
        route = new
        trail.removeAll()
    }
    func show(_ session: Session) {
        if trail.last != session.id { trail.append(session.id) }
    }
    func back() { if !trail.isEmpty { trail.removeLast() } }
    func receive(_ link: URL) {
        guard let id = Session.id(from: link) else { alert = "This Concertino session link is invalid."; return }
        if ready && library.sessions.contains(where: { $0.id == id }) { openIncoming(id) }
        else { pendingID = id; refresh() }
    }
    private func openIncoming(_ id: String) {
        guard let session = library.sessions.first(where: { $0.id == id }) else {
            alert = "This session could not be found on this Mac."
            return
        }
        if let project = library.projects.first(where: { $0.sessions.contains(session) }) {
            select(.project(project.path))
        } else { select(.profile(session.agent)) }
        show(session)
    }
    func copy(_ text: String, feedback: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        toastTask?.cancel()
        toast = feedback
        toastTask = Task {
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            if !Task.isCancelled { toast = nil }
        }
    }
    func openOriginal(_ session: Session) {
        guard let link = session.originalLink, NSWorkspace.shared.open(link) else {
            alert = "macOS could not find an agent to open this link."
            return
        }
    }
    func toggle(_ a: Session, _ b: Session) {
        guard a.agent != b.agent, !Set(a.roots).isDisjoint(with: b.roots) else { return }
        let pair = SessionPair(a.id, b.id)
        if !pairs.insert(pair).inserted { pairs.remove(pair) }
        defaults.set(try? JSONEncoder().encode(pairs), forKey: "sessionPairs")
    }
    func linked(to session: Session) -> [Session] {
        let ids = Set(pairs.compactMap { $0.partner(of: session.id) })
        return library.sessions.filter { ids.contains($0.id) }
    }
    func record(_ quota: Quota) {
        notes.append(quota)
        defaults.set(try? JSONEncoder().encode(notes), forKey: "antigravityQuota")
    }
    func readings(for agent: Agent) -> [Quota] {
        var latest: [String: Quota] = [:]
        let recorded = (library.profiles[agent]?.quotas ?? []) + (agent == .antigravity ? notes + cliQuotas : [])
        for item in recorded {
            let key = "\(item.minutes)/\(item.displayGroup.lowercased())"
            if let existing = latest[key], existing.observed > item.observed { continue }
            latest[key] = item
        }
        return latest.values.sorted { ($0.group, $0.minutes) < ($1.group, $1.minutes) }
    }
}

extension Quota {
    var displayGroup: String {
        switch group.lowercased() {
        case "gemini models": return "Gemini"
        case "claude and gpt models", "claude and gpt": return "Claude & GPT"
        default: return group
        }
    }
    func hasEnded(at date: Date) -> Bool {
        (resets ?? observed.addingTimeInterval(Double(minutes) * 60)) <= date
    }
}

extension Agent {
    var shortName: String { self == .codex ? "Codex" : "Antigravity" }
}

func displayPath(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }

struct AgentIcon: View {
    let agent: Agent
    var size: CGFloat = 24
    private static let marks: [Agent: NSImage] = Dictionary(uniqueKeysWithValues: Agent.allCases.map { agent in
        let name = agent == .codex ? "ChatGPT" : "Antigravity"
        // Preserve the official clients' menu glyphs, including their native optical margins.
        let side: CGFloat = agent == .codex ? 18 : 22
        let image = NSImage(size: NSSize(width: side, height: side))
        for suffix in ["", "@2x"] {
            let filename = name + suffix
            let url = Bundle.main.url(forResource: filename, withExtension: "png", subdirectory: "Marks")
                ?? Bundle.module.url(forResource: filename, withExtension: "png", subdirectory: "Marks")
            if let url, let data = try? Data(contentsOf: url), let rep = NSBitmapImageRep(data: data) {
                rep.size = image.size
                image.addRepresentation(rep)
            }
        }
        image.isTemplate = true
        return (agent, image)
    })
    var body: some View {
        Image(nsImage: Self.marks[agent]!).renderingMode(.template)
            .resizable().interpolation(.high).scaledToFit().foregroundStyle(.primary)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
