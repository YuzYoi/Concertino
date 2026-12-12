import Combine
import SwiftUI
import ConcertinoCore

enum Route: Hashable {
    case overview
    case profile(Agent)
    case project(String)
    case chats
    case ip, vps
}

enum ProjectConnectionAction: String {
    case connect = "Connecting…"
    case disconnect = "Disconnecting…"
}

private final class SessionLinkPreferences: @unchecked Sendable {
    private let defaults: UserDefaults
    private let queue = DispatchQueue(label: "io.github.idealstarry.concertino.sessionLinks", qos: .utility)

    init(defaults: UserDefaults) { self.defaults = defaults }

    func perform<Result: Sendable>(
        _ work: @escaping @Sendable (UserDefaults) -> Result,
        completion: @escaping @MainActor @Sendable (Result) -> Void = { _ in }
    ) {
        // UserDefaults is thread-safe. Serialize these operations so older snapshots
        // cannot finish after a newer change, and keep cross-process locks off the UI thread.
        queue.async {
            let result = work(self.defaults)
            DispatchQueue.main.async { completion(result) }
        }
    }
}

@MainActor
final class AppStore: ObservableObject {
    @Published var library = Library() {
        didSet { rebuildLibraryCaches() }
    }
    private(set) var sessionsByID: [String: Session] = [:]
    private(set) var projectsByPath: [String: Project] = [:]
    private(set) var projectsByAgent: [Agent: [Project]] = [:]
    private(set) var recentSessionsByAgent: [Agent: [Session]] = [:]
    private(set) var duplicateProjectNames: Set<String> = []
    private(set) var activeProjectSessionCounts: [String: Int] = [:]
    private(set) var activeAgentProjectSessionCounts: [String: [Agent: Int]] = [:]
    private(set) var linkedSessionsByID: [String: [IndexedSessionPair]] = [:]
    private(set) var resolvedPairs: [IndexedSessionPair] = []
    @Published var route: Route? = .overview
    @Published var sessionFilters: [Route: SessionFilter] = [:]
    @Published var sessionSearches: [Route: String] = [:]
    @Published var selectedSessions: [Route: String] = [:]
    @Published private(set) var trail: [String] = []
    @Published private(set) var routeHistory: [Route] = []
    private var returnToRouteAfterTrail = false
    var canGoBack: Bool { !trail.isEmpty || !routeHistory.isEmpty }
    @Published private(set) var agentLoops: [AgentLoopRecord] = []
    var hasActiveAgentLoop: Bool { agentLoops.contains(where: \.phase.isActive) }
    private var openedFromProfile = false
    private var splitLayout = false
    enum NavigationDirection { case forward, back, lateral }
    private(set) var navigationDirection = NavigationDirection.lateral
    @Published private(set) var loading = false
    @Published private(set) var ready = false
    @Published var alert: String?
    @Published var toast: String?
    @Published var appearance: AppAppearance {
        didSet { defaults.set(appearance.rawValue, forKey: "interfaceAppearance") }
    }
    @Published var libraryVisible = false
    @Published var isFullScreen = false
    @Published private(set) var desktopConnections: [String: DesktopProjectConnection] = [:]
    @Published private(set) var projectLinks: [String: ProjectLinkStatus] = [:]
    @Published private(set) var autoHandoffs: AutoHandoffs
    @Published private(set) var pendingConnections: [String: ProjectConnectionAction] = [:]
    @Published private(set) var connectionErrors: [String: String] = [:]
    private var connectionRead = 0
    private static let desktopHelper = AppResources.bundle.url(forResource: "DesktopSidecar", withExtension: "py", subdirectory: "Probe")
    private static let helperRevision = DesktopProjectConnection.revision(of: desktopHelper)
    @Published var settingsPresented = false
    @Published var language: AppLanguage
    @Published private(set) var pairs: Set<SessionPair> = []
    private let savedAntigravityQuotas: [Quota]
    private static let geminiReportKey = "antigravityGeminiCLIQuota"
    @Published private var geminiReport: [Quota]?
    @Published private(set) var geminiReportIsLive = false
    @Published private(set) var refreshingGeminiQuota = false
    @Published private(set) var refreshingCodexQuota = false
    @Published private(set) var codexQuotaRefreshFailed = false
    private var codexQuotaFailedAt: Date?
    private var codexReport: CodexQuotaReport?
    private let codexHome: URL
    private var lastQuotaAttempt: ContinuousClock.Instant?
    private var lastQuotaSuccess: ContinuousClock.Instant?
    @Published private var profileAccents: [ProfileAccent.Target: ProfileAccent]
    @Published private(set) var activity: [Agent: TokenActivity] = [:]
    private(set) var combinedActivity: TokenActivity?
    private(set) var combinedUsage = CombinedUsage(Library())
    private var readingActivity: Set<Agent> = []
    let index: LocalIndex
    private var pendingID: String?
    private static let missingSession = "This session could not be found on this Mac."
    private static let invalidLink = "This Concertino session link is invalid."
    private var toastTask: Task<Void, Never>?
    private var linkRefreshPending = false
    private var linkObserver: AnyCancellable?
    private let defaults: UserDefaults
    private let linkPreferences: SessionLinkPreferences

    init(defaults: UserDefaults = SessionLinks.preferences) {
        self.defaults = defaults
        linkPreferences = SessionLinkPreferences(defaults: defaults)
        autoHandoffs = AutoHandoffs(in: defaults)
        appearance = defaults.string(forKey: "interfaceAppearance").flatMap(AppAppearance.init(rawValue:)) ?? .system
        language = defaults.string(forKey: "interfaceLanguage").flatMap(AppLanguage.init(rawValue:)) ?? .english
        let home = ProcessInfo.processInfo.environment["CODEX_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
        let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("io.github.idealstarry.concertino/activity-v1", isDirectory: true)
        codexHome = home ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        index = LocalIndex(codexHome: codexHome, activityCacheDirectory: cache)
        profileAccents = Dictionary(uniqueKeysWithValues: ProfileAccent.Target.allCases.map {
            ($0, ProfileAccent.load(for: $0, from: defaults))
        })
        savedAntigravityQuotas = Quota.savedAntigravityReadings(in: defaults)
        geminiReport = defaults.data(forKey: Self.geminiReportKey).flatMap { try? JSONDecoder().decode([Quota].self, from: $0) }
        linkObserver = DistributedNotificationCenter.default().publisher(for: SessionLinks.didChange)
            .receive(on: RunLoop.main).sink { [weak self] _ in
                self?.readSessionLinks()
            }
        rebuildLibraryCaches()
        readSessionLinks()
    }

    private func rebuildLibraryCaches() {
        combinedUsage = CombinedUsage(library)
        sessionsByID = Dictionary(library.sessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        projectsByPath = Dictionary(library.projects.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        var byAgent: [Agent: [Project]] = [:]
        var recent: [Agent: [Session]] = [:]
        for agent in Agent.allCases {
            byAgent[agent] = library.projects.filter { $0.agents.contains(agent) }
            recent[agent] = library.recentSessions(for: agent)
        }
        projectsByAgent = byAgent
        recentSessionsByAgent = recent
        let activeFilter = SessionFilter()
        var counts: [String: Int] = [:]
        var activeAll: [String: Int] = [:]
        var activePerAgent: [String: [Agent: Int]] = [:]
        for project in library.projects {
            counts[project.name, default: 0] += 1
            var total = 0
            var perAgent: [Agent: Int] = [:]
            for session in project.sessions where activeFilter.matches(session) {
                total += 1
                perAgent[session.agent, default: 0] += 1
            }
            activeAll[project.path] = total
            activePerAgent[project.path] = perAgent
        }
        duplicateProjectNames = Set(counts.compactMap { $0.value > 1 ? $0.key : nil })
        activeProjectSessionCounts = activeAll
        activeAgentProjectSessionCounts = activePerAgent
        rebuildPairCaches()
    }

    private func rebuildPairCaches() {
        let indexed = pairs.compactMap { IndexedSessionPair($0, sessionsByID: sessionsByID) }
        resolvedPairs = indexed.sorted {
            let a = $0.updated ?? .distantPast, b = $1.updated ?? .distantPast
            if a != b { return a > b }
            return ($0.codexID, $0.antigravityID) < ($1.codexID, $1.antigravityID)
        }
        var linkedMap: [String: [IndexedSessionPair]] = [:]
        for pair in resolvedPairs {
            linkedMap[pair.codexID, default: []].append(pair)
            linkedMap[pair.antigravityID, default: []].append(pair)
        }
        linkedSessionsByID = linkedMap
    }

    func activeSessionCount(in project: Project, agent: Agent? = nil) -> Int {
        if let agent { return activeAgentProjectSessionCounts[project.path]?[agent] ?? 0 }
        return activeProjectSessionCounts[project.path] ?? 0
    }

    var connectedProjectCount: Int {
        library.projects.filter { projectLinks[$0.path] == .connected && desktopConnections[$0.path]?.isConnected == true }.count
    }

    private func readSessionLinks() {
        linkPreferences.perform({ SessionLinks.pairs(in: $0) }) { [weak self] in self?.applySessionLinks($0) }
    }

    private func applySessionLinks(_ current: Set<SessionPair>) {
        guard current != pairs else { return }
        let added = current.subtracting(pairs)
        pairs = current
        rebuildPairCaches()
        guard ready || loading, !added.isEmpty else { return }
        if added.contains(where: { sessionsByID[$0.first] == nil || sessionsByID[$0.second] == nil }) {
            if loading { linkRefreshPending = true } else { reloadLibrary() }
        }
    }
    // Only an explicit selection in Settings should change the saved preference.
    func selectLanguage(_ selection: AppLanguage) {
        language = selection
        defaults.set(selection.rawValue, forKey: "interfaceLanguage")
    }

    func profileAccent(for target: ProfileAccent.Target) -> ProfileAccent {
        profileAccents[target] ?? ProfileAccent.load(for: target, from: defaults)
    }
    func profileColor(for agent: Agent) -> Color {
        Color(profileRGB: profileAccent(for: .agent(agent)).rgb)
    }
    var combinedActivityColor: Color {
        let accent = profileAccent(for: .combinedActivity)
        // Preserve the original light and dark variants of the combined grid.
        return accent.preset == .indigo ? AppPalette.iris : Color(profileRGB: accent.rgb)
    }
    func setProfileAccent(_ accent: ProfileAccent, for target: ProfileAccent.Target) {
        guard profileAccents[target] != accent else { return }
        profileAccents[target] = accent
        accent.save(for: target, in: defaults)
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
            if snapshot.refreshed != library.refreshed, route == .profile(agent) || route == .overview, trail.isEmpty {
                loadActivity(for: agent)
            }
        }
    }
    private func showActivity(_ result: TokenActivity, for agent: Agent) {
        activity[agent] = result
        if let codex = activity[.codex], let gemini = activity[.antigravity],
           let combined = codex.combined(with: gemini) {
            combinedActivity = combined
        }
    }

    func refreshLocalRecords(ifOlderThan age: TimeInterval = 0) {
        guard !ready || Date().timeIntervalSince(library.refreshed) >= age else { return }
        reloadLibrary()
    }

    func refreshInBackground(ifOlderThan age: TimeInterval = 0) {
        refreshLocalRecords(ifOlderThan: age)
        refreshGeminiQuotaIfStale(maxAge: 300, retryAfterFailure: 60)
    }

    func refreshGeminiQuotaIfStale(maxAge: TimeInterval = 90, retryAfterFailure: TimeInterval = 30) {
        guard !refreshingGeminiQuota else { return }
        let now = ContinuousClock.now
        if let lastQuotaSuccess, lastQuotaSuccess.duration(to: now) < .seconds(maxAge) { return }
        if let lastQuotaAttempt, lastQuotaAttempt.duration(to: now) < .seconds(retryAfterFailure) { return }
        refreshGeminiQuota()
    }

    private func reloadLibrary() {
        guard !loading else { return }
        loading = true
        Task {
            var snapshot = await index.scan()
            codexReport?.apply(to: &snapshot)
            if codexQuotaRefreshFailed, let failedAt = codexQuotaFailedAt,
               let reportDate = snapshot.profiles[.codex]?.quotas.map(\.observed).max(), reportDate > failedAt {
                codexQuotaRefreshFailed = false
                codexQuotaFailedAt = nil
            }
            library = snapshot
            let sessions = snapshot.sessions
            linkPreferences.perform({ SessionLinks.reconcile(sessions: sessions, in: $0) }) { [weak self = self] current in
                self?.applySessionLinks(current)
            }
            if !trail.isEmpty {
                let known = Set(library.sessions.map(\.id))
                let surviving = trail.filter { known.contains($0) }
                if trail != surviving { trail = surviving }
                followOpenSession()
            }
            if trail.isEmpty, case .project(let path) = route, !library.projects.contains(where: { $0.path == path }) {
                route = .profile(.codex)
            }
            ready = true
            loading = false
            let rescan = linkRefreshPending
            linkRefreshPending = false
            if let id = pendingID, !rescan || library.sessions.contains(where: { $0.id == id }) {
                pendingID = nil
                openInLibrary(id)
            }
            if rescan { reloadLibrary() }
        }
    }
    func refreshFromUserAction(includeCodexQuota: Bool = true) {
        refreshLocalRecords()
        refreshGeminiQuota()
        guard includeCodexQuota, !refreshingCodexQuota else { return }
        refreshingCodexQuota = true
        Task {
            let report = await Task.detached(priority: .utility) { [codexHome] in
                CodexQuotaReport.fetch(codexHome: codexHome)
            }.value
            if let report {
                codexReport = report
                report.apply(to: &library)
            }
            codexQuotaRefreshFailed = report == nil
            codexQuotaFailedAt = report == nil ? Date() : nil
            refreshingCodexQuota = false
        }
    }

    private func refreshGeminiQuota() {
        guard !refreshingGeminiQuota else { return }
        refreshingGeminiQuota = true
        lastQuotaAttempt = .now
        Task {
            let report = await Task.detached(priority: .utility) { AntigravityCLI.fetch() }.value
            if let report {
                geminiReport = report
                lastQuotaSuccess = .now
                if let data = try? JSONEncoder().encode(report) { defaults.set(data, forKey: Self.geminiReportKey) }
            }
            geminiReportIsLive = report != nil
            refreshingGeminiQuota = false
        }
    }
    func select(_ new: Route?, recordHistory: Bool = false) {
        pendingID = nil
        navigationDirection = .lateral
        if recordHistory, let current = route, current != new {
            navigationDirection = .forward
            if routeHistory.last != current { routeHistory.append(current) }
            if routeHistory.count > 12 { routeHistory.removeFirst() }
        } else {
            routeHistory.removeAll()
        }
        returnToRouteAfterTrail = false
        route = new
        trail.removeAll()
    }

    func refreshAgentLoops() async {
        let snapshot = await Task.detached(priority: .utility) { AgentTurnMonitor.snapshot() }.value
        guard !Task.isCancelled else { return }
        if agentLoops != snapshot { agentLoops = snapshot }
    }

    func refreshDesktopConnections(recheckHooks: Bool = false) async {
        connectionRead += 1
        let generation = connectionRead, paths = library.projects.map(\.path), revision = Self.helperRevision
        let snapshot = await Task.detached(priority: .utility) {
            DesktopProjectConnection.statuses(paths: paths, revision: revision)
        }.value
        guard !Task.isCancelled, generation == connectionRead else { return }
        var registeredClients: [Agent: MCPConnection.Activity] = [:]
        if snapshot.values.contains(where: { $0.isConnected }) {
            for agent in Agent.allCases {
                let status = await MCPSettingsReader.shared.snapshot(for: agent, recheck: recheckHooks)
                if case .success(.ready) = status.registration { registeredClients[agent] = status.activity }
            }
        }
        guard !Task.isCancelled, generation == connectionRead else { return }
        let enabled = snapshot.compactMap { $0.value.isConnected ? $0.key : nil }
        let hooks = await CodexHookReader.shared.statuses(for: enabled, recheck: recheckHooks)
        let links = hooks.mapValues { ProjectLinkStatus(hook: $0, registeredClients: registeredClients) }
        guard !Task.isCancelled, generation == connectionRead else { return }
        let errors = connectionErrors.filter { path, _ in snapshot[path] != nil && snapshot[path] == desktopConnections[path] }
        if projectLinks != links { projectLinks = links }
        if desktopConnections != snapshot { desktopConnections = snapshot }
        if errors != connectionErrors { connectionErrors = errors }
    }

    func setAutoHandoffs(_ enabled: Bool, path: String, project: String) {
        if enabled {
            guard desktopConnections[path] == .connected(project), projectLinks[path] == .connected,
                  pendingConnections[path] == nil else { return }
        }
        do {
            try autoHandoffs.set(enabled, path: path, project: project, in: defaults)
        } catch {
            alert = language.text("Could not save the handoff setting.")
        }
    }

    func setDesktopConnection(_ enabled: Bool, path: String, id: String?) async {
        guard pendingConnections[path] == nil else { return }
        pendingConnections[path] = enabled ? .connect : .disconnect
        defer { pendingConnections.removeValue(forKey: path) }
        connectionErrors.removeValue(forKey: path)
        do {
            guard let helper = Self.desktopHelper else { throw CocoaError(.fileNoSuchFile) }
            try await Task.detached(priority: .userInitiated) {
                try DesktopProjectConnection.setEnabled(enabled, path: path, id: id, helper: helper)
            }.value
            if !enabled, let id { setAutoHandoffs(false, path: path, project: id) }
        } catch {
            let summary = language.text(enabled ? "Could not connect %@." : "Could not disconnect %@.", displayPath(path))
            connectionErrors[path] = error.localizedDescription
            alert = summary + "\n\n" + language.text(error.localizedDescription)
        }
        await refreshDesktopConnections()
    }
    func showLinked(_ target: Session, from source: Session) {
        // A split pane selection is not normally in the navigation stack.
        // Push its actual identity, including a default selection or a filtered row.
        if trail.isEmpty { show(source) }
        show(target)
    }

    func show(_ session: Session, fromProfile: Bool = false) {
        pendingID = nil
        if trail.isEmpty { openedFromProfile = fromProfile }
        if let existing = trail.lastIndex(of: session.id) {
            if existing < trail.count - 1 {
                trail.removeSubrange((existing + 1)...)
                restorePreviousSession()
            }
            return
        }
        navigationDirection = .forward
        trail.append(session.id)
    }
    func back() {
        navigationDirection = .back
        pendingID = nil
        if !trail.isEmpty {
            trail.removeLast()
            if trail.isEmpty {
                if returnToRouteAfterTrail, let previous = routeHistory.popLast() {
                    returnToRouteAfterTrail = false
                    route = previous
                } else {
                    if let route { selectedSessions[route] = nil }
                    followOpenSession()
                }
            } else {
                restorePreviousSession()
            }
            return
        }
        if let previous = routeHistory.popLast() {
            route = previous
        }
    }

    func splitSelection(for route: Route, in rows: [Session]) -> Session? {
        let id = selectedSessions[route]
        return rows.first(where: { $0.id == id }) ?? rows.first
    }

    func visibleSessions(for route: Route) -> [Session] {
        let project: Project?
        switch route {
        case .project(let path):
            guard let found = projectsByPath[path] else { return [] }
            project = found
        case .chats:
            project = nil
        default:
            return []
        }
        var criteria = sessionFilters[route] ?? SessionFilter()
        let agents = Agent.allCases.filter { project?.agents.contains($0) ?? true }
        if let agent = criteria.agent, !agents.contains(agent) { criteria.agent = nil }
        let query = sessionSearches[route] ?? ""
        return (project?.sessions ?? library.sessions).filter { s in
            (project != nil || s.isProjectless) && criteria.matches(s)
                && (query.isEmpty || s.title.localizedCaseInsensitiveContains(query) || s.uuid.localizedCaseInsensitiveContains(query))
        }
    }

    private func restorePreviousSession() {
        navigationDirection = .back
        followOpenSession()
        if splitLayout { syncSplitSelection(isSplit: true) }
    }

    func syncSplitSelection(isSplit: Bool) {
        splitLayout = isSplit
        guard let route else { return }
        switch route {
        case .project, .chats: break
        default: return
        }
        if isSplit {
            if trail.count == 1, let id = trail.first, !openedFromProfile, !returnToRouteAfterTrail,
               visibleSessions(for: route).contains(where: { $0.id == id }) {
                selectedSessions[route] = id
                trail.removeAll()
            }
        } else if trail.isEmpty, let id = selectedSessions[route],
                  let session = visibleSessions(for: route).first(where: { $0.id == id }) {
            show(session)
        }
    }
    private func followOpenSession() {
        guard !openedFromProfile, let id = trail.last, let session = sessionsByID[id] else { return }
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
        pendingID = nil
        if alert == Self.missingSession || alert == Self.invalidLink {
            alert = nil
        }
        guard let id = Session.id(from: link) else { alert = Self.invalidLink; return }
        if ready && sessionsByID[id] != nil { openInLibrary(id) }
        else {
            pendingID = id
            if loading { linkRefreshPending = true } else { reloadLibrary() }
        }
    }
    func openInLibrary(_ id: String) {
        guard let session = sessionsByID[id] else {
            alert = Self.missingSession
            return
        }
        let fromOverview = route == .overview && trail.isEmpty
        select(location(of: session), recordHistory: fromOverview)
        returnToRouteAfterTrail = fromOverview
        show(session)
    }
    func copy(_ text: String, feedback: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        toastTask?.cancel()
        toast = feedback
        if let app = NSApp {
            NSAccessibility.post(element: app, notification: .announcementRequested,
                                 userInfo: [.announcement: language.text(feedback),
                                            .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
        toastTask = Task {
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            if !Task.isCancelled { toast = nil }
        }
    }
    func setLinked(_ linked: Bool, between a: Session, and b: Session) {
        let pair = SessionPair(a.id, b.id)
        if linked && !library.linkCandidates(for: a.id).contains(where: { $0.id == b.id }) { return }
        persistLink(linked, pair: pair)
    }

    func unlink(_ pair: SessionPair) {
        persistLink(false, pair: pair)
    }

    private func persistLink(_ linked: Bool, pair: SessionPair) {
        let sessions = library.sessions
        linkPreferences.perform({ defaults in Result { try SessionLinks.set(linked, pair: pair, sessions: sessions, in: defaults) } }) { [weak self] result in
            switch result {
            case .success(let current): self?.applySessionLinks(current)
            case .failure(let error): self?.alert = error.localizedDescription
            }
        }
    }
    func linked(to session: Session) -> [IndexedSessionPair] {
        guard session.allowsStoredLink else { return [] }
        return linkedSessionsByID[session.id] ?? []
    }
    func usesCachedQuota(for agent: Agent) -> Bool {
        agent == .antigravity ? !geminiReportIsLive : codexQuotaRefreshFailed
    }

    func readings(for agent: Agent, at date: Date, in snapshot: Library? = nil) -> [Quota] {
        var latest: [String: Quota] = [:]
        var recorded = (snapshot ?? library).profiles[agent]?.quotas ?? []
        if agent == .antigravity {
            recorded = (geminiReport ?? (recorded + savedAntigravityQuotas)).filter {
                Quota.isGeminiGroup($0.group) && [300, 10080].contains($0.minutes)
            }
        }
        for item in recorded where item.observed <= date && (0...100).contains(item.usedPercent) {
            let key = "\(item.minutes)/\(item.displayGroup.lowercased())"
            if let existing = latest[key], existing.observed > item.observed { continue }
            latest[key] = item
        }
        return latest.values.filter { quota in
            agent != .codex || quota.minutes != 300 || !quota.hasEnded(at: date)
        }.sorted { ($0.group, $0.minutes) < ($1.group, $1.minutes) }
    }

}

extension Agent {
    func usageWindowMinutes(for readings: [Quota]) -> [Int] {
        if self == .codex && !readings.contains(where: { $0.minutes == 300 }) { return [10080] }
        return [300, 10080]
    }
}

extension Quota {
    func remainingLabel(in lang: AppLanguage, at date: Date, cached: Bool) -> String {
        let format = hasEnded(at: date) ? "%@ left (previous window)" : (cached ? "%@ left (last recorded)" : "%@ left")
        return lang.text(format, lang.percent(remainingPercent))
    }

    func observationLabel(in lang: AppLanguage) -> String {
        let name = source == "Antigravity.app" ? Agent.antigravity.name : lang.text(source)
        return "\(name) · \(lang.timestamp(observed))"
    }

    var displayGroup: String {
        Quota.isGeminiGroup(group) ? "Gemini" : group
    }
}

func displayPath(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }

struct AgentIcon: View {
    let agent: Agent
    var size: CGFloat = 24

    private static func mark(_ name: String) -> NSImage {
        let url = AppResources.bundle.url(forResource: name, withExtension: "pdf", subdirectory: "Marks")
        return url.flatMap { NSImage(contentsOf: $0) } ?? NSImage()
    }

    private static let codex = mark("ChatGPT")
    private static let antigravity = mark("Antigravity")

    static func image(for agent: Agent) -> Image {
        Image(nsImage: agent == .codex ? codex : antigravity).renderingMode(.template)
    }

    var body: some View {
        Self.image(for: agent)
            .resizable().interpolation(.high).scaledToFit().foregroundStyle(.primary)
            .padding(agent == .antigravity ? size * 0.06 : 0)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
