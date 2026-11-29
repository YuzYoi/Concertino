import SwiftUI
import ConcertinoCore

enum Route: Hashable {
    case profile(Agent)
    case project(String)
    case chats
    case ip, vps
}

@MainActor
final class AppStore: ObservableObject {
    @Published var library = Library()
    @Published var route: Route? = .profile(.codex)
    @Published var sessionFilters: [Route: SessionFilter] = [:]
    @Published var sessionSearches: [Route: String] = [:]
    @Published private(set) var trail: [String] = []
    private var openedFromProfile = false
    @Published private(set) var loading = false
    @Published private(set) var ready = false
    @Published var alert: String?
    @Published var toast: String?
    @Published var appearance: AppAppearance {
        didSet { defaults.set(appearance.rawValue, forKey: "interfaceAppearance") }
    }
    @Published var libraryVisible = false
    @Published var settingsPresented = false
    @Published var language: AppLanguage {
        didSet { defaults.set(language.rawValue, forKey: "interfaceLanguage") }
    }
    @Published private(set) var pairs: Set<SessionPair>
    private let savedManualQuotas: [Quota]
    @Published private var liveDesktopQuotas: [Quota]?
    private var lastAntigravityQuotas: [Quota]
    @Published private var profileAccents: [Agent: ProfileAccent]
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
        appearance = defaults.string(forKey: "interfaceAppearance").flatMap(AppAppearance.init(rawValue:)) ?? .system
        language = defaults.string(forKey: "interfaceLanguage").flatMap(AppLanguage.init(rawValue:)) ?? .english
        let home = ProcessInfo.processInfo.environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) }
        let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("io.github.idealstarry.concertino/activity-v1", isDirectory: true)
        index = LocalIndex(codexHome: home, activityCacheDirectory: cache)
        profileAccents = Dictionary(uniqueKeysWithValues: Agent.allCases.map {
            ($0, ProfileAccent.load(for: $0, from: defaults))
        })
        pairs = SessionLinks.pairs(in: defaults)
        savedManualQuotas = defaults.data(forKey: "antigravityQuota").flatMap { try? JSONDecoder().decode([Quota].self, from: $0) } ?? []
        lastAntigravityQuotas = ["antigravityDesktopQuota", "antigravityCLIQuota"].lazy.compactMap { key in
            defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([Quota].self, from: $0) }
        }.first ?? []
    }
    func profileAccent(for agent: Agent) -> ProfileAccent {
        profileAccents[agent] ?? ProfileAccent()
    }
    func profileColor(for agent: Agent) -> Color {
        Color(profileRGB: profileAccent(for: agent).rgb)
    }
    func setProfileAccent(_ accent: ProfileAccent, for agent: Agent) {
        guard profileAccents[agent] != accent else { return }
        profileAccents[agent] = accent
        accent.save(for: agent, in: defaults)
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
            SessionLinks.updateTitles(for: pairs, sessions: library.sessions, in: defaults)
            if !trail.isEmpty {
                let known = Set(library.sessions.map(\.id))
                let surviving = trail.filter { known.contains($0) }
                if trail != surviving { trail = surviving }
                followOpenSession()
            }
            if trail.isEmpty, case .project(let path) = route, !library.projects.contains(where: { $0.path == path }) {
                select(.profile(.codex))
            }
            ready = true
            loading = false
            if let id = pendingID { pendingID = nil; openInLibrary(id) }
        }
    }
    private func refreshAntigravityQuota(force: Bool) {
        guard !quotaRefreshInFlight,
              force || lastQuotaAttempt.map({ Date().timeIntervalSince($0) >= 300 }) != false else { return }
        quotaRefreshInFlight = true
        lastQuotaAttempt = Date()
        Task {
            let readings = await Task.detached(priority: .utility) { await AntigravityDesktop.fetch() }.value
            if let readings {
                lastAntigravityQuotas = readings
                defaults.set(try? JSONEncoder().encode(readings), forKey: "antigravityDesktopQuota")
            }
            liveDesktopQuotas = readings
            quotaRefreshInFlight = false
        }
    }
    func select(_ new: Route?) {
        route = new
        trail.removeAll()
    }
    func show(_ session: Session, fromProfile: Bool = false) {
        if trail.isEmpty { openedFromProfile = fromProfile }
        if trail.last != session.id { trail.append(session.id) }
    }
    func back() {
        guard !trail.isEmpty else { return }
        trail.removeLast()
        followOpenSession()
    }
    private func followOpenSession() {
        guard !openedFromProfile, let id = trail.last, let session = library.sessions.first(where: { $0.id == id }) else { return }
        let owner = location(of: session)
        if route != owner { route = owner }
    }
    private func location(of session: Session) -> Route {
        if session.isProjectless { return .chats }
        let owners = library.projects.filter { $0.sessions.contains(where: { $0.id == session.id }) }
        if case .project(let path) = route, owners.contains(where: { $0.path == path }) { return .project(path) }
        return owners.first.map { .project($0.path) } ?? .profile(session.agent)
    }
    func receive(_ link: URL) {
        guard let id = Session.id(from: link) else { alert = "This Concertino session link is invalid."; return }
        if ready && library.sessions.contains(where: { $0.id == id }) { openInLibrary(id) }
        else { pendingID = id; refresh() }
    }
    func openInLibrary(_ id: String) {
        guard let session = library.sessions.first(where: { $0.id == id }) else {
            alert = "This session could not be found on this Mac."
            return
        }
        select(location(of: session))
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
    func setLinked(_ linked: Bool, between a: Session, and b: Session) {
        let pair = SessionPair(a.id, b.id)
        if linked {
            guard library.linkCandidates(for: a.id).contains(where: { $0.id == b.id }),
                  pairs.insert(pair).inserted else { return }
        } else {
            guard pairs.remove(pair) != nil else { return }
        }
        SessionLinks.updateTitles(for: pairs, sessions: library.sessions, in: defaults)
        SessionLinks.save(pairs, in: defaults)
    }
    func linked(to session: Session) -> [Session] {
        let ids = Set(pairs.compactMap { $0.partner(of: session.id) })
        return library.sessions.filter { ids.contains($0.id) }
    }
    func readings(for agent: Agent, at date: Date) -> [Quota] {
        var latest: [String: Quota] = [:]
        var recorded = library.profiles[agent]?.quotas ?? []
        if agent == .antigravity {
            recorded = liveDesktopQuotas ?? (recorded + savedManualQuotas + lastAntigravityQuotas)
        }
        for item in recorded {
            let key = "\(item.minutes)/\(item.displayGroup.lowercased())"
            if let existing = latest[key], existing.observed > item.observed { continue }
            latest[key] = item
        }
        return latest.values.filter { quota in
            agent != .codex || quota.minutes != 300 || !quota.hasEnded(at: date)
        }.sorted { ($0.group, $0.minutes) < ($1.group, $1.minutes) }
    }

    func isCachedObservation(_ quota: Quota) -> Bool {
        liveDesktopQuotas == nil && (quota.source == AntigravityDesktop.source || quota.source == "Antigravity CLI")
    }
}

extension Agent {
    func usageWindowMinutes(for readings: [Quota]) -> [Int] {
        if self == .codex && !readings.contains(where: { $0.minutes == 300 }) { return [10080] }
        return [300, 10080]
    }
}

extension Quota {
    func observationLabel(in lang: AppLanguage) -> String {
        let name = source == AntigravityDesktop.source ? Agent.antigravity.name : lang.text(source)
        return "\(name) · \(lang.timestamp(observed))"
    }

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

func displayPath(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }

struct AgentIcon: View {
    let agent: Agent
    var size: CGFloat = 24

    private static func markURL(_ name: String, _ ext: String) -> URL? {
        Bundle.main.url(forResource: name, withExtension: ext, subdirectory: "Marks")
            ?? Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Marks")
    }

    private static let codex = markURL("ChatGPT", "pdf").flatMap { NSImage(contentsOf: $0) } ?? NSImage()
    private static let antigravity: NSImage = {
        let image = NSImage(size: NSSize(width: 22, height: 22))
        for suffix in ["", "@2x"] {
            if let url = markURL("Antigravity" + suffix, "png"),
               let data = try? Data(contentsOf: url), let rep = NSBitmapImageRep(data: data) {
                rep.size = image.size
                image.addRepresentation(rep)
            }
        }
        return image
    }()

    var body: some View {
        Image(nsImage: agent == .codex ? Self.codex : Self.antigravity).renderingMode(.template)
            .resizable().interpolation(.high).scaledToFit().foregroundStyle(.primary)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
