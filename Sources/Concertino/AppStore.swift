import Combine
import SwiftUI
import ConcertinoCore

enum Route: Hashable {
    case insights
    case ensemble(String)
    case groups(UUID?)
    case profile(Agent)
    case project(String)
    case chats
    case network

    var sectionTitle: String {
        switch self {
        case .insights: "Insights"
        case .ensemble: "Ensemble"
        case .groups: "Groups"
        case .profile: "Usage"
        case .project: "Projects"
        case .chats: "Standalone"
        case .network: "Network"
        }
    }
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
    let networkJournal: NetworkJournal
    @Published var library = Library() {
        didSet { rebuildLibraryCaches() }
    }
    private(set) var sessionsByID: [String: Session] = [:]
    private(set) var childrenBySession: [String: [Session]] = [:]
    let groups: GroupShelf
    @Published var groupEditor: GroupEditor?
    let conversationOutbox = ConversationOutbox()
    let ensemble: EnsembleStore
    private var calibration: EnsembleCalibration
    private var cachedEnsembleProject: EnsembleProject?
    @Published private var designerMetadata: (session: Session, settings: RecordedReplySettings?)?
    @Published private(set) var organization: ProjectOrganization
    private(set) var tree = ProjectTreeIndex()
    @Published var libraryEditor: LibraryEditor?
    @Published var expandedFolders: Set<String> {
        didSet {
            if expandedFolders != oldValue { defaults.set(Array(expandedFolders), forKey: "library.expanded.v1") }
        }
    }
    @Published var treeFilter = SessionFilter()
    @Published private(set) var previousOrganization: ProjectOrganization?
    @Published private(set) var movingCodexID: String?
    private(set) var projectsByPath: [String: Project] = [:]
    private(set) var projectsByAgent: [Agent: [Project]] = [:]
    private(set) var recentSessionsByAgent: [Agent: [Session]] = [:]
    private(set) var duplicateProjectNames: Set<String> = []
    private(set) var linkedSessionsByID: [String: [IndexedSessionPair]] = [:]
    private(set) var resolvedPairs: [IndexedSessionPair] = []
    private struct ListKey: Hashable {
        let route: Route
        let tree: Bool
    }
    private struct CachedList {
        let criteria: SessionFilter
        let query: SessionQuery
        let locale: Locale
        let list: SessionList
    }
    private var lists: [ListKey: CachedList] = [:]
    struct SessionSearch: Equatable, Sendable {
        let query: SessionQuery
        let revision: Int
        let locale: Locale
    }
    private var lastSearch: (request: SessionSearch, rows: [Session]?)?
    // Only an explicit selection should pin the page while sources are discovered.
    @Published private var selectedRoute: Route?
    var usesHomeRoute: Bool { selectedRoute == nil }
    var homeRoute: Route { detectedAgents.first.map(Route.profile) ?? .insights }
    var route: Route? {
        get { selectedRoute ?? homeRoute }
        set {
            guard permitsEnsemble(newValue) else { return }
            selectedRoute = newValue
            if case .ensemble(let path) = newValue { ensemble.chooseProject(path) }
        }
    }

    private func permitsEnsemble(_ route: Route?) -> Bool {
        guard case .ensemble(let path) = route else { return true }
        return ensembleDraftProject(at: path) != nil
    }
    @Published var networkTab: NetworkTab = .proxy
    @Published private var selectedInsightTab: InsightTab?
    var insightTabs: [InsightTab] {
        var tabs: [InsightTab] = []
        if recordsAppTime { tabs.append(.statistics) }
        tabs.append(.timeline)
        if !detectedAgents.isEmpty { tabs.append(.weekly) }
        return tabs
    }
    var insightTab: InsightTab {
        get {
            if let selectedInsightTab, insightTabs.contains(selectedInsightTab) { return selectedInsightTab }
            return recordsAppTime ? .statistics : .timeline
        }
        set { selectedInsightTab = newValue }
    }
    @Published var insightDay: Date?
    @Published var insightProject: UsageProject?
    @Published var insightFilter: TimelineFilter = .all
    private(set) var libraryRevision = 0
    private(set) var historyReader = SessionHistory()
    var recentInsights: Insights?
    @Published private(set) var lastWorkSummary = Date.distantPast
    var insightsAsOf: Date { max(library.refreshed, lastWorkSummary) }
    var pendingInsightReply: SessionReply?
    private(set) var messageIndex = MessageIndex()
    @Published var messageSearch: MessageSearchRequest?
    let sessionCommands = PassthroughSubject<SessionCommand, Never>()
    @Published private(set) var messageVisitID = 0
    var pendingMessage: (address: MessageAddress, terms: [String])?
    @Published var sessionFilters: [Route: SessionFilter] = [:]
    @Published var sessionSearches: [Route: String] = [:]
    @Published var selectedSessions: [Route: String] = [:]
    @Published private(set) var trail: [String] = []
    private var trailOwners: [String: Route] = [:]
    @Published private(set) var routeHistory: [Route] = []
    private var returnToRouteAfterTrail = false
    var canGoBack: Bool { !trail.isEmpty || !routeHistory.isEmpty }
    func isShowing(_ page: Route) -> Bool { contentVisible && route == page && trail.isEmpty }
    @Published private(set) var agentLoops: [AgentLoopRecord] = []
    var hasActiveAgentLoop: Bool { agentLoops.contains(where: \.phase.isActive) }
    private var profileSessionID: String?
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
    @Published var pageIvory: Bool {
        didSet { defaults.set(pageIvory, forKey: "pageIvory") }
    }
    @Published var colorAgentIcons: Bool {
        didSet { defaults.set(colorAgentIcons, forKey: WorkspaceSymbol.colorKey) }
    }
    private static let avatarColorKey = "concertino.colorGroupAvatars"
    @Published var colorGroupAvatars: Bool {
        didSet { defaults.set(colorGroupAvatars, forKey: Self.avatarColorKey) }
    }
    @Published var activityChartStyle: ActivityChartStyle {
        didSet { defaults.set(activityChartStyle.rawValue, forKey: "activityChartStyle") }
    }
    @Published var sessionListWidth: CGFloat? {
        didSet {
            if let sessionListWidth { defaults.set(Double(sessionListWidth), forKey: "sessionListWidth") }
            else { defaults.removeObject(forKey: "sessionListWidth") }
        }
    }
    @Published var libraryVisible = false
    @Published var isFullScreen = false
    @Published private(set) var desktopConnections: [String: DesktopProjectConnection] = [:]
    @Published private(set) var projectLinks: [String: ProjectLinkStatus] = [:]
    @Published private(set) var autoHandoffs: AutoHandoffs
    private var reviewDefaults: ProjectReviewDefaults
    @Published private(set) var pendingConnections: [String: ProjectConnectionAction] = [:]
    @Published private(set) var connectionErrors: [String: String] = [:]
    private var connectionRead = 0
    private static let desktopHelper = AppResources.bundle.url(forResource: "DesktopSidecar", withExtension: "py", subdirectory: "Probe")
    private static let helperRevision = DesktopProjectConnection.revision(of: desktopHelper)
    @Published private(set) var productPage: ProductInfo?
    var makeProxySettings: (() -> ProxySettingsDraft)?
    private(set) var proxySettings: ProxySettingsDraft?
    private(set) var updateRequest = 0
    let updateChecks: DailyUpdateCheck
    let priceUpdates: APIPriceUpdates
    @Published private(set) var installation: AppUpdate?
    var contentVisible: Bool { libraryVisible && productPage == nil }
    @Published private(set) var settingsTab: SettingsTab = .general
    let appActivity: AppActivityMonitor
    @Published private(set) var appInstallations: [PersonalApp: URL]
    var recordingApps: Set<PersonalApp> { workspace.recordedApps.intersection(appInstallations.keys) }
    var recordsAppTime: Bool { workspace.recordAllApps || !recordingApps.isEmpty }
    @Published var workspace: WorkspacePreferences {
        didSet {
            guard workspace != oldValue else { return }
            workspace.save(in: defaults)
            if workspace.recordedApps != oldValue.recordedApps || workspace.recordAllApps != oldValue.recordAllApps {
                updateRecording()
            }
            if workspace.disabledAgents != oldValue.disabledAgents { changeSources() }
            if oldValue.networkEnabled && !workspace.networkEnabled {
                keepRoutes { $0 != .network }
            }
        }
    }
    private(set) var sourceGeneration = 0
    @Published var language: AppLanguage
    @Published private(set) var pairs: Set<SessionPair> = []
    private let savedAntigravityQuotas: [Quota]
    private static let geminiReportKey = "antigravityGeminiCLIQuota"
    @Published private var geminiReport: [Quota]?
    @Published private(set) var geminiReportIsLive = false
    @Published private(set) var claudeMenuQuotas: [Quota] = []
    @Published private(set) var antigravityMenuPlan: String?
    private var planLookup: Task<String?, Never>?
    private var lastPlanLookup: ContinuousClock.Instant?
    // Opening the menu can trigger a background check. A click joins that
    // request and refreshes the other visible sources without starting it twice.
    enum QuotaRequest {
        case idle, checking, menu

        mutating func begin(fromMenu: Bool) -> Bool {
            let start = self == .idle
            if fromMenu { self = .menu }
            else if start { self = .checking }
            return start
        }
    }
    @Published private(set) var geminiRequest = QuotaRequest.idle
    @Published private(set) var codexRequest = QuotaRequest.idle
    var refreshingGeminiQuota: Bool { geminiRequest != .idle }
    var refreshingCodexQuota: Bool { codexRequest != .idle }
    @Published private(set) var codexQuotaRefreshFailed = false
    private var codexQuotaFailedAt: Date?
    @Published private(set) var codexReport: CodexQuotaReport?
    private var quotaTrends = QuotaTrends()
    private let fetchAntigravityQuota: @Sendable () -> AntigravityCLI.QuotaReport?
    private let fetchCodexQuota: @Sendable () -> CodexQuotaReport?
    // Only the last completed lookup governs automatic retries. An older
    // success must never delay recovery, or carry over a window reset.
    struct QuotaRefresh {
        private var completed: ContinuousClock.Instant?
        private var nextReset: Date?
        private var failed = false

        mutating func record(_ windows: [Quota]?, at now: Date = Date(), clock: ContinuousClock.Instant = .now) {
            completed = clock
            failed = windows == nil
            nextReset = windows?.compactMap { quota -> Date? in
                let end = quota.resets ?? quota.observed.addingTimeInterval(Double(quota.minutes) * 60)
                return end > now ? end : nil
            }.min()
        }

        func crossedReset(at now: Date) -> Bool { nextReset.map { now >= $0 } ?? false }

        func due(maxAge: TimeInterval, retryAfterFailure: TimeInterval = 10,
                 at now: Date = Date(), clock: ContinuousClock.Instant = .now) -> Bool {
            guard let completed else { return true }
            if crossedReset(at: now) { return true }
            return completed.duration(to: clock) >= .seconds(failed ? retryAfterFailure : maxAge)
        }
    }
    private var geminiRefresh = QuotaRefresh()
    private var codexRefresh = QuotaRefresh()
    private var geminiGeneration = 0
    private var codexGeneration = 0
    @Published private var profileAccents: [ProfileAccent.Target: ProfileAccent]
    @Published private(set) var activity: [Agent: TokenActivity] = [:]
    private(set) var combinedActivity: TokenActivity?
    private(set) var combinedUsage = CombinedUsage(Library())
    @Published private(set) var startupUsage: CombinedUsage?
    private let usageCache: URL?
    private var activityTasks: [Agent: Task<Void, Never>] = [:]
    let index: LocalIndex
    private var pendingID: String?
    private static let missingSession = "This session could not be found on this Mac."
    private static let invalidLink = "This Concertino session link is invalid."
    private var toastTask: Task<Void, Never>?
    private var rescanPending = false
    private var linkObserver: AnyCancellable?
    private var summaryObserver: AnyCancellable?
    private let defaults: UserDefaults
    private let linkPreferences: SessionLinkPreferences

    init(defaults: UserDefaults = SessionLinks.preferences, localIndex: LocalIndex? = nil,
         priceUpdates: APIPriceUpdates? = nil, groupShelf: GroupShelf? = nil,
         ensembleDelivery: EnsembleDelivery = EnsembleDelivery(),
         appInstallations: [PersonalApp: URL] = [:],
         fetchAntigravityQuota: (@Sendable () -> AntigravityCLI.QuotaReport?)? = nil,
         fetchCodexQuota: (@Sendable () -> CodexQuotaReport?)? = nil) {
        self.defaults = defaults
        calibration = EnsembleCalibration(defaults: defaults)
        organization = ProjectOrganization.load(defaults)
        expandedFolders = Set(defaults.stringArray(forKey: "library.expanded.v1") ?? [])
        ensemble = EnsembleStore(defaults: defaults, delivery: ensembleDelivery)
        updateChecks = DailyUpdateCheck(defaults: defaults)
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("io.github.idealstarry.concertino", isDirectory: true)
        let local = localIndex == nil && defaults === UserDefaults.standard ? support : nil
        groups = groupShelf ?? GroupShelf(file: local?.appendingPathComponent("Groups/archive.sqlite3"))
        let priceFile = support?.appendingPathComponent("pricing/api-prices.json")
        self.priceUpdates = priceUpdates ?? APIPriceUpdates(defaults: defaults,
            store: APIPriceStore(file: localIndex == nil ? priceFile : nil))
        networkJournal = NetworkJournal(defaults: defaults)
        workspace = WorkspacePreferences.load(from: defaults)
        appActivity = AppActivityMonitor(defaults: defaults)
        self.appInstallations = appInstallations
        linkPreferences = SessionLinkPreferences(defaults: defaults)
        autoHandoffs = AutoHandoffs(in: defaults)
        reviewDefaults = ProjectReviewDefaults(defaults: defaults)
        appearance = defaults.string(forKey: "interfaceAppearance").flatMap(AppAppearance.init(rawValue:)) ?? .system
        pageIvory = defaults.bool(forKey: "pageIvory")
        let iconColor = defaults.bool(forKey: WorkspaceSymbol.colorKey)
        colorAgentIcons = iconColor
        // These settings used to share a switch. Copy its value only once.
        if defaults.object(forKey: Self.avatarColorKey) == nil {
            defaults.set(iconColor, forKey: Self.avatarColorKey)
        }
        colorGroupAvatars = defaults.bool(forKey: Self.avatarColorKey)
        activityChartStyle = defaults.string(forKey: "activityChartStyle").flatMap(ActivityChartStyle.init(rawValue:)) ?? .score
        let width = defaults.double(forKey: "sessionListWidth")
        sessionListWidth = width.isFinite && width > 0 ? CGFloat(width) : nil
        language = defaults.string(forKey: "interfaceLanguage").flatMap(AppLanguage.init(rawValue:)) ?? .english
        let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("io.github.idealstarry.concertino/activity-v1", isDirectory: true)
        let root = LocalIndex.codexDirectory()
        let live = localIndex == nil
        self.fetchAntigravityQuota = fetchAntigravityQuota ?? {
            live ? AntigravityCLI.fetchReport(localProxyPort: SystemProxy.quotaPort()) : nil
        }
        self.fetchCodexQuota = fetchCodexQuota ?? { CodexQuotaReport.fetch(codexHome: root) }
        usageCache = localIndex == nil ? cache.map { CombinedUsage.cacheURL(in: $0, codexHome: root) } : nil
        index = localIndex ?? LocalIndex(codexHome: root, activityCacheDirectory: cache,
            usageHistoryDirectory: support?.appendingPathComponent("usage-v1", isDirectory: true))
        profileAccents = Dictionary(uniqueKeysWithValues: ProfileAccent.Target.allCases.map {
            ($0, ProfileAccent.load(for: $0, from: defaults))
        })
        savedAntigravityQuotas = Quota.savedAntigravityReadings(in: defaults)
        geminiReport = defaults.data(forKey: Self.geminiReportKey).flatMap { try? JSONDecoder().decode([Quota].self, from: $0) }
        summaryObserver = DistributedNotificationCenter.default().publisher(for: WorkSummary.didChange)
            .receive(on: RunLoop.main).sink { [weak self] _ in
                self?.recentInsights = nil
                self?.lastWorkSummary = Date()
            }
        linkObserver = DistributedNotificationCenter.default().publisher(for: SessionLinks.didChange)
            .receive(on: RunLoop.main).sink { [weak self] _ in
                self?.readSessionLinks()
            }
        ensemble.recheckConfirmation = { [weak self] in self?.reconcileEnsembleConfirmation() ?? false }
        rebuildLibraryCaches()
        readSessionLinks()
    }

    // Keep the reader and its history in place while a menu page is open.
    func openProductPage(_ page: ProductInfo) {
        if page == .settings { return openSettings(settingsTab) }
        finishProxySettings { [weak self] in
            guard let self else { return }
            if page == .updates {
                if installation?.status != .preparing { installation = nil }
                updateRequest += 1
            }
            productPage = page
        }
    }

    func checkForUpdatesIfDue() {
        guard installation?.status != .preparing, productPage != .updates else { return }
        updateChecks.checkIfDue()
        if updateChecks.enabled { checkAPIPrices(automatic: true) }
    }

    func checkAPIPrices(automatic: Bool = false) {
        priceUpdates.check(automatic: automatic) { [weak self] in
            self?.startupUsage = nil
            self?.reloadLibrary()
        }
    }

    func checkForUpdates() async -> AppUpdate {
        await updateChecks.check()
    }

    func installUpdate(_ update: AppUpdate, allowReconnect: Bool = false) {
        guard update.status == .available, let commit = update.commit, installation == nil else { return }
        installation = AppUpdate(status: .preparing, version: update.version)
        Task {
            installation = await AppUpdate.install(commit: commit, allowReconnect: allowReconnect)
        }
    }

    /// Tab changes, panel changes, Escape, outside click and Cmd-W all
    /// validate the same draft before changing the visible destination.
    private func finishProxySettings(then next: @escaping @MainActor () -> Void) {
        guard let draft = proxySettings else { return next() }
        draft.finish { [weak self, weak draft] in
            guard let self, let draft, proxySettings === draft else { return }
            proxySettings = nil
            next()
        }
    }

    func closeProductPage() {
        guard productPage != nil else { return }
        navigate { _ in }
    }

    // Closing Mihomo settings can fail or complete asynchronously. Keep the
    // underlying tab, reader and back stack intact until the save succeeds.
    private func navigate(_ action: @escaping @MainActor (AppStore) -> Void) {
        finishProxySettings { [weak self] in
            guard let self else { return }
            if productPage != nil { productPage = nil }
            action(self)
        }
    }

    func openSettings(_ tab: SettingsTab) {
        guard productPage != .settings || settingsTab != tab else { return }
        finishProxySettings { [weak self] in
            guard let self else { return }
            if tab == .network && workspace.networkEnabled {
                guard let makeProxySettings else { return }
                proxySettings = makeProxySettings()
            }
            settingsTab = tab
            if productPage != .settings { productPage = .settings }
        }
    }

    func setNetworkEnabled(_ enabled: Bool) {
        guard productPage == .settings, settingsTab == .network,
              enabled != workspace.networkEnabled else { return }
        if enabled {
            guard let makeProxySettings else { return }
            proxySettings = makeProxySettings()
            workspace.networkEnabled = true
        } else {
            // Resolve edits while the controls are still visible. Only an
            // accepted draft may disappear. The running proxy stays intact.
            finishProxySettings { [weak self] in self?.workspace.networkEnabled = false }
        }
    }

    var detectedAgents: [Agent] {
        Agent.allCases.filter { agent in
            guard !workspace.disabledAgents.contains(agent) else { return false }
            if let profile = library.profiles[agent] {
                if profile.available || profile.sessions > 0 || !profile.quotas.isEmpty || !profile.issues.isEmpty { return true }
            }
            return startupUsage?.entries.contains { $0.id == agent } == true
                || (agent == .antigravity && geminiReportIsLive && geminiReport?.isEmpty == false)
        }
    }

    var canCollaborate: Bool { detectedAgents.count == Agent.allCases.count }

    func refreshAppInstallations() {
        updateAppInstallations(PersonalApp.installations(including: workspace.recordedApps))
    }

    func addTimeSources(_ urls: [URL]) -> Bool {
        var apps = appInstallations
        var enabled = workspace.recordedApps
        var skipped = false
        for url in urls {
            guard url.isFileURL, url.pathExtension.lowercased() == "app",
                  let bundle = Bundle(url: url),
                  bundle.object(forInfoDictionaryKey: "LSBackgroundOnly") as? Bool != true,
                  bundle.object(forInfoDictionaryKey: "LSUIElement") as? Bool != true,
                  let app = PersonalApp.foreground(bundle.bundleIdentifier, regular: true) else {
                skipped = true
                continue
            }
            apps[app] = url
            enabled.insert(app)
        }
        updateAppInstallations(apps)
        if enabled != workspace.recordedApps { workspace.recordedApps = enabled }
        return !skipped
    }

    func timeSource(_ app: PersonalApp) -> (name: String, url: URL?) {
        appActivity.label(for: app, installedAt: appInstallations[app])
    }

    // Installation is transient. Never rewrite opt-ins or erase history on removal.
    func updateAppInstallations(_ apps: [PersonalApp: URL]) {
        guard apps != appInstallations || appActivity.observing != recordsAppTime else { return }
        appInstallations = apps
        updateRecording()
    }

    private func updateRecording() {
        appActivity.configure(recordingApps, allApps: workspace.recordAllApps)
        guard !recordsAppTime else { return }
        if selectedInsightTab == .statistics { selectedInsightTab = nil }
    }

    func layout(hasServers: Bool) -> WorkspaceLayout {
        var visible = workspace
        visible.recordedApps = recordingApps
        return WorkspaceLayout(preferences: visible, agents: detectedAgents,
                               hasProjects: !tree.projects.isEmpty, hasServers: hasServers)
    }

    #if DEBUG || CONCERTINO_PORTABLE_TEST
    func loadTestLibrary(_ snapshot: Library) {
        library = snapshot
        ready = true
    }
    #endif

    private func changeSources() {
        sourceGeneration += 1
        treeFilter = SessionFilter()
        libraryEditor = nil
        conversationOutbox.reset()
        clearEnsemble()
        insightProject = nil
        insightFilter = .all
        insightDay = nil
        pendingInsightReply = nil
        pendingMessage = nil
        messageSearch = nil
        messageIndex = MessageIndex()
        historyReader = SessionHistory()
        quotaTrends = QuotaTrends()
        activityTasks.values.forEach { $0.cancel() }
        activityTasks.removeAll()
        activity.removeAll()
        combinedActivity = nil
        startupUsage = nil
        agentLoops = []
        connectionRead += 1
        desktopConnections = [:]
        projectLinks = [:]
        if workspace.disabledAgents.contains(.codex) {
            codexReport = nil
            codexQuotaRefreshFailed = false
            codexQuotaFailedAt = nil
            codexGeneration &+= 1
            codexRequest = .idle
            codexRefresh = QuotaRefresh()
        }
        if workspace.disabledAgents.contains(.antigravity) {
            clearMenuPlan()
            claudeMenuQuotas = []
            geminiReportIsLive = false
            geminiGeneration &+= 1
            geminiRequest = .idle
            geminiRefresh = QuotaRefresh()
        }
        if !trail.isEmpty || route == .chats || route?.folderPath != nil || route?.ensemblePath != nil {
            setRoute(nil)
        }
        routeHistory.removeAll()
        ready = false
        library = Library()
        reloadLibrary()
    }

    private func rebuildLibraryCaches() {
        // A rescan can replace transcripts without changing session IDs or timestamps.
        libraryRevision &+= 1
        cachedEnsembleProject = nil
        recordCapacity()
        recentInsights = nil
        lists.removeAll(keepingCapacity: true)
        lastSearch = nil
        if let profile = library.profiles[.codex], !workspace.disabledAgents.contains(.codex) {
            quotaTrends.record(profile.quotas, for: .codex)
        }
        combinedUsage = CombinedUsage(library, agents: detectedAgents)
        sessionsByID = Dictionary(library.sessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var children: [String: [Session]] = [:]
        for child in library.sessions where child.isChild {
            guard let parent = child.parentSessionID, let source = sessionsByID[parent],
                  source.agent == child.agent, parent != child.id else { continue }
            children[parent, default: []].append(child)
        }
        childrenBySession = children.mapValues { $0.sorted {
            $0.updated == $1.updated ? $0.id < $1.id : $0.updated > $1.updated
        } }
        SessionTranscriptState.retain(sessions: sessionsByID)
        projectsByPath = Dictionary(library.projects.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        tree = ProjectTreeIndex(library, organization: organization)
        groups.libraryDidChange(self)
        if defaults.object(forKey: "library.expanded.v1") == nil, let first = tree.projects.first {
            expandedFolders.insert(first.path)
        }
        var byAgent: [Agent: [Project]] = [:]
        var recent: [Agent: [Session]] = [:]
        for agent in Agent.allCases {
            byAgent[agent] = library.projects.filter { $0.agents.contains(agent) }
            recent[agent] = library.recentSessions(for: agent)
        }
        projectsByAgent = byAgent
        recentSessionsByAgent = recent
        var counts: [String: Int] = [:]
        for project in library.projects {
            counts[project.name, default: 0] += 1
        }
        duplicateProjectNames = Set(counts.compactMap { $0.value > 1 ? $0.key : nil })
        rebuildPairCaches()
        reconcileUsageRoutes()
    }

    func groupCandidate(_ id: String) -> Session? {
        guard tree.listedSessionIDs.contains(id), let session = sessionsByID[id],
              workspace.enabledAgents.contains(session.agent), GroupTurnDriver.canSend(session) else { return nil }
        return session
    }

    private func rebuildPairCaches() {
        let indexed = pairs.union(organization.readingLinks).compactMap {
            IndexedSessionPair($0, sessionsByID: sessionsByID, readingOnly: !pairs.contains($0))
        }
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

    func isProjectConnected(_ path: String) -> Bool {
        projectLinks[path] == .connected && desktopConnections[path]?.isConnected == true && pendingConnections[path] == nil
    }

    private func clearEnsemble() {
        ensemble.reset()
        designerMetadata = nil
        cachedEnsembleProject = nil
        defaults.removeObject(forKey: EnsembleCalibration.historyKey)
        calibration = EnsembleCalibration(defaults: defaults)
    }

    // Eligibility involves validating desktop IDs and working directories.
    // Keep only this project and discard it on every library replacement.
    func ensembleProject(at path: String) -> EnsembleProject? {
        if let cachedEnsembleProject, cachedEnsembleProject.path == path { return cachedEnsembleProject }
        cachedEnsembleProject = projectsByPath[path].map(EnsembleProject.init)
        return cachedEnsembleProject
    }

    private func recordCapacity() {
        let now = Date()
        for agent in workspace.enabledAgents where !usesCachedQuota(for: agent) {
            var readings = readings(for: agent, at: now)
            if agent == .antigravity { readings += claudeMenuQuotas }
            calibration.record(readings, for: agent, in: library, at: now)
        }
        for agent in Agent.allCases {
            for claude in (agent == .antigravity ? [false, true] : [false]) {
                let live = workspace.enabledAgents.contains(agent) && !usesCachedQuota(for: agent)
                let values = live ? (claude ? claudeMenuQuotas : readings(for: agent, at: now)) : []
                let budget = ensembleBudget(values, for: agent, at: now)
                EnsembleBalance.store(budget, agent: agent, claude: claude, readings: values, defaults: defaults)
            }
        }
    }

    func ensembleBudgets(at now: Date = Date()) -> EnsembleStore.Budgets {
        return Dictionary(uniqueKeysWithValues: workspace.enabledAgents.map { agent in
            if agent == .antigravity, ensemble.rules.models?[agent] == nil,
               ensemble.resumedAntigravity == nil || ensembleAntigravityFamily == nil {
                let primary = ensembleBudget(readings(for: agent, at: now), for: agent, at: now)
                let other = claudeMenuQuotas.contains { !$0.hasEnded(at: now) }
                    ? ensembleBudget(claudeMenuQuotas, for: agent, at: now) : nil
                let model = EnsembleBudget.automaticAntigravity(gemini: primary, other: other,
                                                                selectsGemini: ensembleAntigravityFamily == .gemini)
                return (agent, model ?? .init(reason: .unavailable))
            }
            return (agent, ensembleBudget(ensembleReadings(for: agent, at: now), for: agent, at: now))
        })
    }

    private func ensembleBudget(_ readings: [Quota], for agent: Agent, at now: Date,
                                pairedWith peers: [Quota] = []) -> EnsembleBudget {
        var value = calibration.budget(readings, for: agent, cached: usesCachedQuota(for: agent), at: now,
                                       pairedWith: peers)
        if ready, library.profiles[agent]?.available != true, let percent = value.percent, percent > 0 {
            value = .init(percent: percent, windowMinutes: value.windowMinutes, reason: .missingUsage)
        }
        return value
    }

    // Usage follows the displayed pool, even when Ensemble is set to Claude.
    func usageBudget(for quota: Quota, agent: Agent, at now: Date) -> EnsembleBudget {
        guard workspace.enabledAgents.contains(agent) else { return .init(reason: .unavailable) }
        let peers = agent == .antigravity && !Quota.isGeminiGroup(quota.group)
            ? claudeMenuQuotas : readings(for: agent, at: now)
        var value = ensembleBudget([quota], for: agent, at: now, pairedWith: peers)
        value.windowMinutes = quota.minutes
        return value
    }

    var ensembleMetadataSource: Session? {
        guard workspace.enabledAgents.contains(.antigravity),
              ensemble.rules.models?[.antigravity] == nil, let saved = ensemble.resumedAntigravity else { return nil }
        let current = sessionsByID[saved.id] ?? saved
        guard current.isAntigravityDesktop, saved.projectID == current.projectID,
              saved.sourceFile == current.sourceFile else { return nil }
        return current
    }

    var resolvingEnsembleModel: Bool {
        guard let source = ensembleMetadataSource else { return false }
        return designerMetadata?.session != source && source.recordedReply.model == nil && source.recordedReply.title == nil
    }

    // The Antigravity index has no model column. Read only the selected
    // conversation's completed reply metadata and drop obsolete results.
    func refreshEnsembleModel() async {
        guard let source = ensembleMetadataSource else {
            if designerMetadata != nil { designerMetadata = nil }
            return
        }
        let generation = sourceGeneration
        let settings = await Task.detached(priority: .userInitiated) {
            source.lastAntigravityReplySettings()
        }.value
        guard !Task.isCancelled, generation == sourceGeneration, source == ensembleMetadataSource else { return }
        if designerMetadata?.session != source || designerMetadata?.settings != settings {
            designerMetadata = (source, settings)
        }
    }

    func ensembleSettings(for session: Session?) -> RecordedReplySettings? {
        guard let session, let metadata = designerMetadata, metadata.session == session,
              session == ensembleMetadataSource else { return nil }
        return metadata.settings
    }

    var ensembleAntigravityFamily: AntigravityModelFamily? {
        if ensemble.rules.models?[.antigravity] != nil || ensemble.resumedAntigravity == nil {
            return ensemble.rules.antigravityFamily()
        }
        guard let source = ensembleMetadataSource else { return nil }
        return ensemble.rules.antigravityFamily(resuming: ensembleSettings(for: source) ?? source.recordedReply)
    }

    private func ensembleReadings(for agent: Agent, at now: Date) -> [Quota] {
        guard agent == .antigravity else { return readings(for: agent, at: now) }
        switch ensembleAntigravityFamily {
        case .gemini: return readings(for: agent, at: now)
        case .claude: return claudeMenuQuotas
        case .gpt: return claudeMenuQuotas.filter { $0.group == "Claude + GPT" }
        case nil: return []
        }
    }

    func ensembleWindows(for agent: Agent, at now: Date = Date()) -> [EnsembleBudget] {
        guard workspace.enabledAgents.contains(agent) else { return [] }
        return ensembleReadings(for: agent, at: now).filter {
            [300, 10_080].contains($0.minutes) && !$0.hasEnded(at: now)
        }.map { usageBudget(for: $0, agent: agent, at: now) }
    }

    func ensembleAccess() -> EnsembleStore.Access {
        let generation = sourceGeneration
        return EnsembleStore.Access(refresh: { [weak self] in
            guard let self, generation == sourceGeneration else { throw CancellationError() }
            await refreshEnsembleModel()
            try Task.checkCancellation()
            guard generation == sourceGeneration else { throw CancellationError() }
            // The periodic read may supersede a send-time check. Never use
            // the previous connection snapshot to authorize a new wave.
            for _ in 0..<2 {
                try Task.checkCancellation()
                if await refreshDesktopConnections(recheckHooks: true) { return }
            }
            throw EnsembleIssue("Connect both desktop clients before handing off.")
        }, validate: { [weak self] project, session in
            guard let self, generation == sourceGeneration,
                  canCollaborate, isProjectConnected(project.path),
                  let indexed = projectsByPath[project.path],
                  case .connected(let id) = desktopConnections[project.path],
                  project.reference(for: .antigravity)?.projectID == id else {
                throw EnsembleIssue("Connect both desktop clients before handing off.")
            }
            for agent in Agent.allCases {
                guard let original = project.reference(for: agent),
                      let source = indexed.sessions.first(where: { $0.id == original.id }),
                      source.hasSameDesktopSource(as: original, in: project.path) else {
                    throw EnsembleIssue("The calling project or session link has changed.")
                }
            }
            if let session, let latest = sessionsByID[session.id],
               !latest.hasSameDesktopSource(as: session, in: project.path) {
                throw EnsembleIssue("The calling project or session link has changed.")
            }
            if let session, movingCodexID == session.id || conversationOutbox.busy(session.id) ||
                conversationOutbox.deliveries[session.id]?.phase.retryable == true || agentLoops.contains(where: {
                $0.phase.isActive && $0.targetURI == session.link.absoluteString
            }) { throw EnsembleIssue("Check the previous delivery first.") }
            return ensembleBudgets()
        }, received: { [weak self] in self?.refreshLocalRecords() })
    }

    // Short names are sufficient unless several current projects share one.
    func projectLabel(for path: String) -> String {
        let name = (path as NSString).lastPathComponent
        guard duplicateProjectNames.contains(name) else { return name }
        let parts = path.split(separator: "/")
        for index in parts.indices.dropFirst() {
            let suffix = parts.suffix(index + 1).joined(separator: "/")
            if !library.projects.contains(where: { $0.path != path && $0.path.hasSuffix("/" + suffix) }) {
                return suffix
            }
        }
        return displayPath(path)
    }

    private func readSessionLinks() {
        linkPreferences.perform({ SessionLinks.pairs(in: $0) }) { [weak self] in self?.applySessionLinks($0) }
    }

    private func applySessionLinks(_ current: Set<SessionPair>) {
        guard current != pairs else { return }
        let added = current.subtracting(pairs)
        pairs = current
        rebuildPairCaches()
        guard canCollaborate, ready || loading, !added.isEmpty else { return }
        if added.contains(where: { sessionsByID[$0.first] == nil || sessionsByID[$0.second] == nil }) {
            reloadLibrary()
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
    func profileMark(for target: ProfileAccent.Target, in scheme: ColorScheme) -> Color {
        Color(profileRGB: ProfileAccent.markRGB(profileAccent(for: target).rgb, dark: scheme == .dark))
    }
    var combinedActivityColor: Color {
        Color(profileRGB: profileAccent(for: .combinedActivity).rgb)
    }
    func setProfileAccent(_ accent: ProfileAccent, for target: ProfileAccent.Target) {
        guard profileAccents[target] != accent else { return }
        profileAccents[target] = accent
        accent.save(for: target, in: defaults)
    }

    // AppStorage may write the same domain through another defaults instance.
    // Always sample our own design values and coalesce continuous color drags.
    var designChanges: AnyPublisher<RemoteDesign, Never> {
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: DispatchQueue.main)
            .compactMap { [weak self] _ in self?.remoteDesign }
            .prepend(remoteDesign)
            .removeDuplicates()
            .dropFirst()
            .debounce(for: .milliseconds(90), scheduler: DispatchQueue.main)
            .eraseToAnyPublisher()
    }

    var remoteDesign: RemoteDesign {
        let mode: RemoteDesign.Appearance = switch appearance {
        case .light: .light
        case .dark: .dark
        case .system: .system
        }
        let theme = defaults.string(forKey: ScoreTheme.preferenceKey)
        return RemoteDesign(appearance: mode, theme: theme == ScoreTheme.mystery.rawValue ? .mystery : .music,
                            colored: colorAgentIcons, chart: activityChartStyle == .score ? .score : .grid,
                            combined: profileAccent(for: .combinedActivity).rgb,
                            codex: profileAccent(for: .agent(.codex)).rgb,
                            antigravity: profileAccent(for: .agent(.antigravity)).rgb,
                            ivory: pageIvory, coloredAvatars: colorGroupAvatars)
    }

    func applyDesign(_ proposal: RemoteDesign, from base: RemoteDesign) throws -> RemoteDesign {
        let current = remoteDesign
        let next = try current.merging(proposal, from: base)
        if current.appearance != next.appearance {
            appearance = switch next.appearance {
            case .light: .light
            case .dark: .dark
            case .system: .system
            }
        }
        if current.theme != next.theme {
            defaults.set(next.theme.rawValue, forKey: ScoreTheme.preferenceKey)
        }
        if let ivory = next.ivory, pageIvory != ivory { pageIvory = ivory }
        if current.colored != next.colored { colorAgentIcons = next.colored }
        if let avatars = next.coloredAvatars, colorGroupAvatars != avatars { colorGroupAvatars = avatars }
        if current.chart != next.chart { activityChartStyle = next.chart == .score ? .score : .grid }
        func update(_ target: ProfileAccent.Target, _ rgb: Int) {
            var accent = profileAccent(for: target)
            guard accent.rgb != rgb else { return }
            if let preset = ProfileAccent.Preset.allCases.first(where: { $0.rgb == rgb }) {
                accent.select(preset)
            } else {
                accent.setCustom(rgb)
            }
            setProfileAccent(accent, for: target)
        }
        update(.combinedActivity, next.combined)
        update(.agent(.codex), next.codex)
        update(.agent(.antigravity), next.antigravity)
        return remoteDesign
    }

    func loadActivity(for agent: Agent) {
        let snapshot = library
        guard ready, detectedAgents.contains(agent), activity[agent]?.asOf != snapshot.refreshed,
              activityTasks[agent] == nil else { return }
        let progressive = activity[agent]?.today != Calendar.current.startOfDay(for: snapshot.refreshed)
        activityTasks[agent] = Task {
            let result = await index.tokenActivity(for: agent, in: snapshot) { [weak self] partial in
                if progressive { await self?.showActivity(partial, for: agent) }
            }
            guard !Task.isCancelled else { return }
            showActivity(result, for: agent)
            activityTasks[agent] = nil
            if snapshot.refreshed != library.refreshed, route == .profile(agent), trail.isEmpty {
                loadActivity(for: agent)
            }
        }
    }
    private func showActivity(_ result: TokenActivity, for agent: Agent) {
        guard !Task.isCancelled, detectedAgents.contains(agent) else { return }
        activity[agent] = result
        if detectedAgents.count == 1 {
            combinedActivity = result
        } else if let codex = activity[.codex], let gemini = activity[.antigravity],
           let combined = codex.combined(with: gemini) {
            combinedActivity = combined
        }
    }

    func refreshLocalRecords(ifOlderThan age: TimeInterval = 0) {
        if age > 0, loading || (ready && (0..<age).contains(Date().timeIntervalSince(library.refreshed))) { return }
        reloadLibrary()
    }

    func refreshInBackground(ifOlderThan age: TimeInterval = 0) {
        refreshLocalRecords(ifOlderThan: age)
        if contentVisible && route?.ensemblePath != nil {
            // Reuse the coalesced quota check while viewing Ensemble. A timer
            // repaint alone can't recover an expired or failed Codex reading.
            refreshMenuIfNeeded()
        } else if contentVisible && route == .profile(.codex) {
            refreshCodexQuotaIfStale()
        }
        refreshGeminiQuotaIfStale(maxAge: contentVisible && route == .profile(.antigravity) ? 60 : 300)
    }

    func refreshGeminiQuotaIfStale(maxAge: TimeInterval = 60, retryAfterFailure: TimeInterval = 10) {
        guard !refreshingGeminiQuota,
              geminiRefresh.due(maxAge: maxAge, retryAfterFailure: retryAfterFailure) else { return }
        refreshGeminiQuota()
    }

    private func reloadLibrary() {
        // Coalesce explicit refreshes, new links and changes of source during a scan.
        guard !loading else { rescanPending = true; return }
        rescanPending = false
        loading = true
        let generation = sourceGeneration
        let enabled = workspace.enabledAgents
        Task {
            let priceGeneration = priceUpdates.generation
            let prices = await priceUpdates.store.snapshot()
            if !ready, !enabled.isEmpty, let usageCache {
                let preview = await Task.detached {
                    CombinedUsage.saved(at: usageCache, allowed: enabled, prices: prices.edition)
                }.value
                if generation == sourceGeneration, priceGeneration == priceUpdates.generation { startupUsage = preview }
            }
            var snapshot = await index.scan(agents: enabled, prices: prices)
            guard generation == sourceGeneration, priceGeneration == priceUpdates.generation else {
                loading = false
                reloadLibrary()
                return
            }
            if enabled.contains(.codex) { codexReport?.apply(to: &snapshot) }
            if codexQuotaRefreshFailed, let failedAt = codexQuotaFailedAt,
               let reportDate = snapshot.profiles[.codex]?.quotas.map(\.observed).max(), reportDate > failedAt {
                codexQuotaRefreshFailed = false
                codexQuotaFailedAt = nil
            }
            if startupUsage != nil { startupUsage = nil }
            applyScannedLibrary(snapshot)
            if let usageCache {
                Task.detached(priority: .utility) { [combinedUsage] in combinedUsage.save(at: usageCache) }
            }
            if canCollaborate {
                let sessions = snapshot.sessions
                linkPreferences.perform({ SessionLinks.reconcile(sessions: sessions, in: $0) }) { [weak self = self] current in
                    self?.applySessionLinks(current)
                }
            }
            ready = true
            loading = false
            if !rescanPending { reconcileEnsembleConfirmation() }
            if let id = pendingID, !rescanPending || library.sessions.contains(where: { $0.id == id }) {
                pendingID = nil
                openInLibrary(id)
            }
            if rescanPending { reloadLibrary() }
        }
    }
    func applyScannedLibrary(_ snapshot: Library) {
        // The first row may be on screen without the user ever clicking it.
        let reading = splitLayout && trail.isEmpty ? currentSplitSession : nil
        library = snapshot
        if let reading, let fresh = sessionsByID[reading.id], let current = route, current.folderPath != nil {
            let next = location(of: fresh, preferred: current)
            if next != current, next.folderPath != nil { route = next }
        }
        if let route, let reading, sessionsByID[reading.id] != nil,
           visibleSessions(for: route).contains(where: { $0.id == reading.id }),
           selectedSessions[route] != reading.id {
            selectedSessions[route] = reading.id
        }
        let history = routeHistory.filter {
            if let path = $0.ensemblePath ?? $0.folderPath, !path.isEmpty { return tree.group[path] != nil }
            return true
        }
        if history != routeHistory { routeHistory = history }
        if !trail.isEmpty {
            let surviving = trail.filter { sessionsByID[$0] != nil }
            if trail != surviving { trail = surviving }
            if trail.isEmpty && returnToRouteAfterTrail {
                returnToRouteAfterTrail = false
                route = routeHistory.popLast()
            }
            followOpenSession()
        }
        if trail.isEmpty, let path = route?.folderPath ?? route?.ensemblePath, !path.isEmpty, tree.group[path] == nil, !ensemble.phase.locked {
            route = routeHistory.popLast()
        }
    }

    func refreshFromUserAction(quotas: Set<Agent>) {
        refreshLocalRecords()
        refreshQuotas(quotas)
    }

    // The status item shares live quota readings with the window. It never
    // invalidates the session index, navigation state or the history cache.
    var menuAgents: [Agent] {
        var agents = detectedAgents
        let now = Date()
        if !agents.contains(.antigravity), workspace.enabledAgents.contains(.antigravity),
           (claudeMenuQuotas + (geminiReport ?? [])).contains(where: { !$0.hasEnded(at: now) && $0.isReported(at: now) }) {
            agents.append(.antigravity)
        }
        return agents
    }

    func refreshMenuQuotas(_ visible: [Agent]) {
        refreshQuotas(Set(visible).intersection(menuAgents), fromMenu: true)
    }

    func refreshMenuIfNeeded() {
        let agents = menuAgents
        if agents.contains(.antigravity) { refreshGeminiQuotaIfStale(maxAge: 60) }
        if agents.contains(.codex) { refreshCodexQuotaIfStale() }
    }

    func refreshCodexQuotaIfStale() {
        guard workspace.enabledAgents.contains(.codex) else { return }
        // Don't launch an app server for each open or each countdown tick.
        guard !refreshingCodexQuota, codexRefresh.due(maxAge: 60) else { return }
        let now = Date()
        let current = readings(for: .codex, at: now).filter { !$0.hasEnded(at: now) }
        if codexRefresh.crossedReset(at: now) || current.isEmpty || !current.contains(where: { $0.planName != nil }) ||
            current.contains(where: { $0.isLastKnown(at: now, cached: usesCachedQuota(for: .codex)) }) {
            refreshQuotas([.codex])
        }
    }

    private func refreshQuotas(_ agents: Set<Agent>, fromMenu: Bool = false) {
        let quotas = agents.intersection(workspace.enabledAgents)
        if quotas.contains(.antigravity) { refreshGeminiQuota(manual: true, fromMenu: fromMenu) }
        guard quotas.contains(.codex), codexRequest.begin(fromMenu: fromMenu) else { return }
        let generation = codexGeneration
        Task {
            let report = await Task.detached(priority: .utility, operation: fetchCodexQuota).value
            guard generation == codexGeneration else { return }
            defer { codexRequest = .idle }
            codexRefresh.record(report?.readings(over: nil))
            codexQuotaRefreshFailed = report == nil
            codexQuotaFailedAt = report == nil ? Date() : nil
            if let report {
                acceptQuotaReport(report)
            } else {
                recordCapacity()
            }
        }
    }

    func acceptQuotaReport(_ report: CodexQuotaReport) {
        guard workspace.enabledAgents.contains(.codex),
              let readings = report.readings(over: library.profiles[.codex]) else { return }
        codexReport = report
        quotaTrends.record(readings, for: .codex)
        recordCapacity()
    }

    private func refreshGeminiQuota(manual: Bool = false, fromMenu: Bool = false) {
        guard !workspace.disabledAgents.contains(.antigravity), geminiRequest.begin(fromMenu: fromMenu) else { return }
        let generation = geminiGeneration
        Task {
            let report = await Task.detached(priority: .utility, operation: fetchAntigravityQuota).value
            guard generation == geminiGeneration else { return }
            defer { geminiRequest = .idle }
            acceptAntigravityReport(report, manual: manual || geminiRequest == .menu)
        }
    }

    private func clearMenuPlan() {
        planLookup?.cancel()
        planLookup = nil
        lastPlanLookup = nil
        antigravityMenuPlan = nil
    }

    func acceptAntigravityReport(_ report: AntigravityCLI.QuotaReport?, manual: Bool,
                                 lookup: @escaping @Sendable () -> String? = {
                                     AntigravityCLI.fetchPlan(localProxyPort: SystemProxy.quotaPort())
                                 }) {
        guard workspace.enabledAgents.contains(.antigravity) else { return }
        let previous = (geminiReport ?? []) + claudeMenuQuotas
        geminiRefresh.record(report.map { $0.gemini + $0.claude })
        geminiReportIsLive = report != nil
        if let report {
            // The extra pool lives only in the menu for this app session.
            claudeMenuQuotas = report.claude
            geminiReport = report.gemini
            quotaTrends.record(report.gemini, for: .antigravity)
            if let data = try? JSONEncoder().encode(report.gemini) { defaults.set(data, forKey: Self.geminiReportKey) }
        }
        recordCapacity()
        if combinedUsage.entries.map(\.id) != detectedAgents {
            combinedUsage = CombinedUsage(library, agents: detectedAgents)
            reconcileUsageRoutes()
        }
        // The startup header is only a fallback for a live Antigravity reading.
        // Keep it out of history and never hold up quota updates to read it.
        let live = report.map { $0.gemini + $0.claude } ?? []
        guard live.contains(where: { !$0.hasEnded(at: Date()) }), live.allSatisfy({ $0.planName == nil }) else {
            clearMenuPlan()
            return
        }
        // Reuse only an unchanged live snapshot for a short time. A manual
        // refresh always checks the currently signed-in CLI again.
        if !manual, let lastPlanLookup, lastPlanLookup.duration(to: .now) < .seconds(antigravityMenuPlan == nil ? 60 : 900),
           live.contains(where: { $0.resets != nil }),
           previous.elementsEqual(live, by: { lhs, rhs in
               lhs.group == rhs.group && lhs.minutes == rhs.minutes && lhs.resets == rhs.resets && lhs.usedPercent == rhs.usedPercent
           }) { return }
        clearMenuPlan()
        lastPlanLookup = .now
        let task = Task.detached(priority: .utility, operation: lookup)
        planLookup = task
        Task { [weak self] in
            let plan = await task.value
            guard let self, planLookup == task, !task.isCancelled else { return }
            antigravityMenuPlan = plan
            planLookup = nil
        }
    }

    private func reconcileUsageRoutes() {
        let agents = detectedAgents
        keepRoutes { route in
            guard case .profile(let agent) = route else { return true }
            return agents.contains(agent)
        }
    }

    func applyLayout(_ layout: WorkspaceLayout) {
        keepRoutes(layout.hasEntry(for:))
    }

    @discardableResult
    private func reconcileEnsembleConfirmation() -> Bool {
        guard ensemble.phase == .confirming, let owner = ensemble.run?.request.project.path else { return false }
        if ensembleDraftProject(at: owner) != nil {
            return selectedRoute == .ensemble(owner) && trail.isEmpty && productPage == nil
        }
        // Only a settled scan can invalidate the plan. Never stop an already
        // approved run or let this project's pending request follow the reader.
        guard !loading, !rescanPending else { return false }
        ensemble.stop()
        if let current = selectedRoute?.ensemblePath, current != owner, ensembleDraftProject(at: current) != nil {
            ensemble.chooseProject(current)
        }
        return false
    }

    private func keepRoutes(_ hasEntry: (Route?) -> Bool) {
        reconcileEnsembleConfirmation()
        if let path = selectedRoute?.ensemblePath, !permitsEnsemble(selectedRoute) {
            route = tree.group[path].map(Route.project)
            if routeHistory.last == route, !routeHistory.isEmpty { routeHistory.removeLast() }
        }
        let visibleHistory = routeHistory.filter { hasEntry($0) && permitsEnsemble($0) }
        if visibleHistory != routeHistory { routeHistory = visibleHistory }
        if let first = trail.first {
            // Let the reader finish the current conversation before leaving its hidden origin.
            let origin = trailOwners[first] ?? route
            if !hasEntry(origin) || !permitsEnsemble(origin) { returnToRouteAfterTrail = true }
        } else if !hasEntry(route) {
            // A pending session URL still needs to resolve when the scan completes.
            routeHistory.removeAll()
            returnToRouteAfterTrail = false
            route = nil
        }
    }

    func openDetail(_ destination: Route, prepare: @escaping @MainActor (AppStore) -> Void = { _ in }) {
        navigate { store in
            guard destination != .network || store.workspace.networkEnabled, store.permitsEnsemble(destination) else { return }
            prepare(store)
            if store.usesHomeRoute || store.route != destination || !store.trail.isEmpty {
                store.setRoute(destination, recordHistory: true)
            }
        }
    }

    func openNetwork(_ tab: NetworkTab) {
        openDetail(.network) { $0.networkTab = tab }
    }

    func openHome() { select(nil) }

    func select(_ new: Route?, recordHistory: Bool = false) {
        navigate { $0.setRoute(new, recordHistory: recordHistory) }
    }

    private func setRoute(_ requested: Route?, recordHistory: Bool = false, revealInSidebar: Bool = true) {
        guard requested != .network || workspace.networkEnabled, permitsEnsemble(requested) else { return }
        let new = requested.map(treeRoute)
        if revealInSidebar, let path = new?.folderPath { revealFolder(path) }
        pendingInsightReply = nil
        pendingMessage = nil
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
        guard canCollaborate else { return }
        let snapshot = await Task.detached(priority: .utility) { AgentTurnMonitor.snapshot() }.value
        guard !Task.isCancelled, canCollaborate else { return }
        if agentLoops != snapshot { agentLoops = snapshot }
    }

    /// Refresh only the selected project without applying review defaults
    /// or changing the window's selection during a remote turn.
    func refreshRemoteDesktop(_ path: String) async {
        guard projectsByPath[path] != nil, pendingConnections[path] == nil else { return }
        let read = connectionRead, source = sourceGeneration
        let value = await Task.detached(priority: .utility) {
            DesktopProjectConnection.status(path: path, revision: nil)
        }.value
        guard !Task.isCancelled, read == connectionRead, source == sourceGeneration,
              projectsByPath[path] != nil, pendingConnections[path] == nil else { return }
        if desktopConnections[path] != value { desktopConnections[path] = value }
    }

    @discardableResult
    func refreshDesktopConnections(recheckHooks: Bool = false) async -> Bool {
        connectionRead += 1
        let generation = connectionRead, paths = library.projects.map(\.path), revision = Self.helperRevision
        let snapshot = await Task.detached(priority: .utility) {
            DesktopProjectConnection.statuses(paths: paths, revision: revision)
        }.value
        guard !Task.isCancelled, generation == connectionRead else { return false }
        var registeredClients: [Agent: MCPConnection.Activity] = [:]
        if snapshot.values.contains(where: { $0.isConnected }) {
            for agent in Agent.allCases {
                let status = await MCPSettingsReader.shared.snapshot(for: agent, recheck: recheckHooks)
                if case .success(.ready) = status.registration { registeredClients[agent] = status.projectActivity }
            }
        }
        guard !Task.isCancelled, generation == connectionRead else { return false }
        let enabled = snapshot.compactMap { $0.value.isConnected ? $0.key : nil }
        let hooks = await CodexHookReader.shared.statuses(for: enabled, recheck: recheckHooks)
        let antigravityHook = enabled.isEmpty ? .unavailable : await MCPSettingsReader.shared.antigravityHook(recheck: recheckHooks)
        let links = hooks.mapValues {
            ProjectLinkStatus(hook: $0, registeredClients: registeredClients, antigravityHook: antigravityHook)
        }
        guard !Task.isCancelled, generation == connectionRead else { return false }
        let errors = connectionErrors.filter { path, _ in snapshot[path] != nil && snapshot[path] == desktopConnections[path] }
        if projectLinks != links { projectLinks = links }
        if desktopConnections != snapshot { desktopConnections = snapshot }
        if errors != connectionErrors { connectionErrors = errors }
        applyReviewDefaults()
        return true
    }

    private func applyReviewDefaults() {
        guard canCollaborate else { return }
        for (path, id) in reviewDefaults.pending where pendingConnections[path] == nil {
            if reviewDefaults.consume(path: path, connection: desktopConnections[path], link: projectLinks[path]) {
                setAutoHandoffs(true, path: path, project: id)
            }
        }
    }

    func setAutoHandoffs(_ enabled: Bool, path: String, project: String) {
        if enabled {
            guard desktopConnections[path] == .connected(project), isProjectConnected(path) else { return }
        }
        do {
            try autoHandoffs.set(enabled, path: path, project: project, in: defaults)
            reviewDefaults.cancel(path: path, project: project)
        } catch {
            alert = language.text("Could not save the review preference.")
        }
    }

    func setDesktopConnection(_ enabled: Bool, path: String, id: String?, automatic: Bool = false) async {
        if automatic {
            guard enabled, let id, isShowing(.ensemble(path)), !ensemble.phase.locked,
                  !ensemble.quitting, desktopConnections[path]?.automaticTarget == id,
                  let project = ensembleDraftProject(at: path),
                  project.reference(for: .antigravity)?.projectID == id else { return }
        }
        guard pendingConnections[path] == nil else { return }
        pendingConnections[path] = enabled ? .connect : .disconnect
        connectionErrors.removeValue(forKey: path)
        do {
            guard let helper = Self.desktopHelper else { throw CocoaError(.fileNoSuchFile) }
            let newProject = try await Task.detached(priority: .userInitiated) {
                try DesktopProjectConnection.changeAuthorization(enabled, path: path, id: id, helper: helper, automatic: automatic)
            }.value
            if let newProject { reviewDefaults.register(path: path, project: newProject) }
            if !enabled, let id { setAutoHandoffs(false, path: path, project: id) }
        } catch {
            let summary = language.text(enabled ? "Could not connect %@." : "Could not disconnect %@.", displayPath(path))
            connectionErrors[path] = error.localizedDescription
            if !automatic { alert = summary + "\n\n" + language.text(error.localizedDescription) }
        }
        // Keep the project unavailable through the read-back. A stale status
        // must never authorize a task while a grant is being changed.
        let refreshed = await refreshDesktopConnections(recheckHooks: true)
        pendingConnections.removeValue(forKey: path)
        if refreshed { applyReviewDefaults() }
    }

    func showLinked(_ target: Session, from source: Session) {
        // A split pane selection is not normally in the navigation stack.
        // Push its actual identity, including a default selection or a filtered row.
        if trail.isEmpty { show(source) }
        show(target)
    }

    func show(_ session: Session, fromProfile: Bool = false) {
        pendingInsightReply = nil
        pendingMessage = nil
        pendingID = nil
        if trail.isEmpty {
            profileSessionID = fromProfile ? session.id : nil
            trailOwners.removeAll(keepingCapacity: true)
        }
        if let existing = trail.lastIndex(of: session.id) {
            if existing < trail.count - 1 {
                trail.removeSubrange((existing + 1)...)
                restorePreviousSession()
            }
            return
        }
        navigationDirection = .forward
        trail.append(session.id)
        trailOwners[session.id] = route
        followOpenSession()
    }
    func back() {
        if productPage != nil { closeProductPage(); return }
        pendingMessage = nil
        navigationDirection = .back
        pendingID = nil
        if !trail.isEmpty {
            trail.removeLast()
            if trail.isEmpty {
                if returnToRouteAfterTrail {
                    returnToRouteAfterTrail = false
                    route = routeHistory.popLast()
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
        guard let id = selectedSessions[route] else { return rows.first }
        return rows.first(where: { $0.id == id }) ?? rows.first
    }

    private var currentSplitSession: Session? {
        guard let route else { return nil }
        return splitSelection(for: route, in: visibleSessions(for: route))
    }

    func sessionFilter(for route: Route) -> SessionFilter {
        var filter = sessionFilters[route] ?? SessionFilter()
        if let agent = filter.agent, workspace.disabledAgents.contains(agent) { filter.agent = nil }
        if workspace.disabledAgents.contains(.antigravity) { filter.includesAntigravityCLI = false }
        if case .project(let path) = route, let project = tree.byPath[tree.group[path] ?? path] {
            if let agent = filter.agent, !project.agents.contains(agent) { filter.agent = nil }
            if !project.agents.contains(.antigravity) { filter.includesAntigravityCLI = false }
        }
        return filter
    }

    private func listQuery(for route: Route) -> String {
        (sessionSearches[route] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func openListSearch(for route: Route) {
        let path: String
        switch route {
        case .project(let projectPath): path = projectPath
        case .chats: path = "" // nil would also include the project conversations.
        default: return
        }
        messageSearch = MessageSearchRequest(text: listQuery(for: route), project: path)
    }

    struct SessionList {
        enum EmptyReason { case filtered, noMatches, empty }
        var rows: [Session] = []
        var total = 0
        var matching = 0
        var emptyReason: EmptyReason {
            if matching > 0 { return .filtered }
            return total > 0 ? .noMatches : .empty
        }

        func summary(in language: AppLanguage) -> String {
            guard rows.isEmpty else { return language.sessionCount(rows.count) }
            switch emptyReason {
            case .filtered: return language.text("Hidden by filters")
            case .noMatches: return language.text("No matching results")
            case .empty: return language.text("No sessions yet")
            }
        }

        func filterHint(in language: AppLanguage) -> String {
            guard total > rows.count else { return language.text("Filter") }
            return language.text("%@ shown of %@ total, including archived sessions and subagents",
                                 language.number(rows.count), language.number(total))
        }
    }

    func searchSessions(_ query: String) -> (rows: [Session], pending: SessionSearch?) {
        guard !query.isEmpty else {
            lastSearch = nil
            return ([], nil)
        }
        let request = SessionSearch(query: SessionQuery(query, in: language), revision: libraryRevision, locale: .current)
        if lastSearch?.request != request {
            // Small libraries can answer in the same frame. Leave larger scans to the sidebar's task.
            lastSearch = (request, library.sessions.count <= 1_000 ? library.searchSessions(request.query) : nil)
        }
        if let rows = lastSearch?.rows { return (rows, nil) }
        return ([], request)
    }

    func loadSessionSearch(_ request: SessionSearch) async {
        guard lastSearch?.request == request, !Task.isCancelled else { return }
        let worker = Task.detached(priority: .userInitiated) { [library] in
            library.searchSessions(request.query, isCancelled: { Task.isCancelled })
        }
        let rows = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        guard !Task.isCancelled, let rows else { return }
        finishSessionSearch(request, rows: rows)
    }

    func finishSessionSearch(_ request: SessionSearch, rows: [Session]) {
        guard lastSearch?.request == request, lastSearch?.rows == nil else { return }
        objectWillChange.send()
        lastSearch?.rows = rows
    }

    func sessionList(for route: Route, treeFilter: SessionFilter? = nil) -> SessionList {
        var list = SessionList()
        let project: Project?
        switch route {
        case .project(let path):
            guard let found = tree.byPath[tree.group[path] ?? path] else { return list }
            project = found
        case .chats:
            project = nil
        default:
            return list
        }
        let criteria = treeFilter ?? sessionFilter(for: route)
        let query = SessionQuery(treeFilter != nil ? "" : listQuery(for: route), in: language)
        let key = ListKey(route: route, tree: treeFilter != nil)
        let locale = Locale.current
        if let hit = lists[key], hit.query == query, hit.criteria == criteria, hit.locale == locale { return hit.list }
        for s in project?.sessions ?? tree.standalone {
            list.total += 1
            guard query.matches(s) else { continue }
            list.matching += 1
            if criteria.matches(s) { list.rows.append(s) }
        }
        // One result per list and mode, replaced on edits and invalidated on every library refresh.
        if lists.count >= 32, lists[key] == nil, let evicted = lists.keys.first { lists.removeValue(forKey: evicted) }
        lists[key] = CachedList(criteria: criteria, query: query, locale: locale, list: list)
        return list
    }

    func visibleSessions(for route: Route) -> [Session] { sessionList(for: route).rows }

    func showAllSessions(for route: Route) {
        var all = SessionFilter(includesAntigravityCLI: true)
        all.status = .all
        all.includesSubagents = true
        sessionFilters[route] = all
    }

    func resetSessionFilter(for route: Route) {
        sessionFilters[route] = nil
    }

    private func restorePreviousSession() {
        navigationDirection = .back
        followOpenSession()
        if splitLayout { syncSplitSelection(isSplit: true) }
    }

    func syncSplitSelection(isSplit: Bool) {
        let wasSplit = splitLayout
        splitLayout = isSplit
        guard let route else { return }
        switch route {
        case .project, .chats: break
        default: return
        }
        if isSplit {
            if trail.count == 1, let id = trail.first, id != profileSessionID, !returnToRouteAfterTrail,
               visibleSessions(for: route).contains(where: { $0.id == id }) {
                selectedSessions[route] = id
                trail.removeAll()
            }
        } else if wasSplit, trail.isEmpty, let session = currentSplitSession {
            show(session)
        }
    }
    private func followOpenSession() {
        guard let id = trail.last, let session = sessionsByID[id] else { return }
        if id == profileSessionID, let profile = trailOwners[id] {
            if route != profile { route = profile }
            return
        }
        // A multi-folder chat can belong to both sides of a search jump.
        // Back should restore the folder from which this chat was opened.
        let owner = location(of: session, preferred: trailOwners[id])
        trailOwners[id] = owner
        if route != owner { route = owner }
        if let path = owner.folderPath { revealFolder(path) }
    }
    /// An explicit project wins. From an agent's Usage page only an
    /// unambiguous project can be used for replies and handoffs.
    func sessionProject(for session: Session, route: Route?) -> String? {
        if case .project(let path) = route, !path.isEmpty, session.roots.contains(path),
           projectsByPath[path]?.agents.contains(session.agent) == true { return path }
        guard session.roots.count == 1, let path = session.roots.first, !path.isEmpty,
              projectsByPath[path]?.agents.contains(session.agent) == true else { return nil }
        return path
    }

    private func location(of session: Session, preferred: Route? = nil) -> Route {
        if let path = tree.placed[session.id] { return .folder(path) }
        if session.isProjectless { return .chats }
        // Use the registered roots, as in groupProjects. Search results can
        // otherwise rescan every session in the library for each visible row.
        let paths = session.roots.filter { projectsByPath[$0]?.agents.contains(session.agent) == true }
        if case .project(let path) = preferred ?? route, paths.contains(where: { tree.group[$0] == path }) {
            return .project(path)
        }
        if paths.count == 1 { return treeRoute(.project(paths[0])) }
        return library.projects.first(where: { paths.contains($0.path) }).map { treeRoute(.project($0.path)) } ?? .profile(session.agent)
    }

    func searchResultContext(for session: Session, in language: AppLanguage) -> String {
        let origin: String
        switch location(of: session) {
        case .project(let path): origin = treeLabel(path)
        case .chats: origin = language.text("Standalone")
        default: origin = session.agent.name
        }
        return [origin, session.isAntigravityCLI || session.isCodexCLI ? "CLI" : nil,
                session.isChild ? language.text("Subagent") : nil, session.archived ? language.text("Archived") : nil]
            .compactMap { $0 }.joined(separator: " · ")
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
            reloadLibrary()
        }
    }
    func openMessage(_ address: MessageAddress, terms: [String] = []) {
        navigate { store in
            guard store.sessionsByID[address.sessionID] != nil else { store.alert = Self.missingSession; return }
            store.showInLibrary(address.sessionID, rememberRoute: true, reply: nil)
            store.pendingMessage = (address, terms)
            store.messageVisitID &+= 1
        }
    }

    func openSearchResult(_ session: Session) {
        navigate { store in
            if !store.trail.isEmpty {
                store.show(session)
            } else if store.splitLayout, let current = store.currentSplitSession {
                if session.id != current.id { store.showLinked(session, from: current) }
            } else {
                store.showInLibrary(session.id, rememberRoute: true, reply: nil)
            }
        }
    }

    func openInLibrary(_ id: String, rememberRoute: Bool = false, reply: SessionReply? = nil) {
        navigate { $0.showInLibrary(id, rememberRoute: rememberRoute, reply: reply) }
    }

    private func showInLibrary(_ id: String, rememberRoute: Bool, reply: SessionReply?) {
        guard let session = sessionsByID[id] else {
            alert = Self.missingSession
            return
        }
        let owner = location(of: session)
        let remember = rememberRoute && trail.isEmpty && route != owner && route != nil
        if owner != route || !rememberRoute { setRoute(owner, recordHistory: remember) }
        returnToRouteAfterTrail = remember
        show(session)
        pendingInsightReply = reply?.sessionID == session.id ? reply : nil
    }
    func copy(_ text: String, feedback: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        notifyUser(feedback)
    }
    private func notifyUser(_ feedback: String) {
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
        guard a.agent != b.agent else { return }
        if !linked { unlink(pair); return }
        guard sessionsByID[a.id] == a, sessionsByID[b.id] == b,
              a.canPairForReading, b.canPairForReading else { return }
        if !library.linkCandidates(for: a.id).contains(where: { $0.id == b.id }) {
            updateOrganization(remember: false) { $0.readingLinks.insert(pair) }
            return
        }
        persistLink(linked, pair: pair)
    }

    /// A remote caller must not receive a success response before the
    /// existing serial link writer and its main-thread callback finish.
    func changeLink(_ linked: Bool, between a: Session, and b: Session) async -> Bool {
        setLinked(linked, between: a, and: b)
        await withCheckedContinuation { continuation in
            linkPreferences.perform({ _ in () }) { _ in continuation.resume() }
        }
        return isLinked(a, b) == linked
    }

    func unlink(_ pair: SessionPair) {
        if organization.readingLinks.contains(pair) {
            updateOrganization(remember: false) { $0.readingLinks.remove(pair) }
            if !pairs.contains(pair) { return }
        }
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
        guard session.allowsStoredLink || session.canPairForReading else { return [] }
        return linkedSessionsByID[session.id] ?? []
    }
    func usesCachedQuota(for agent: Agent) -> Bool {
        agent == .antigravity ? !geminiReportIsLive : codexQuotaRefreshFailed || startupUsage != nil
    }

    func forecast(_ quota: Quota, for agent: Agent, at date: Date) -> QuotaForecast {
        guard workspace.enabledAgents.contains(agent) else { return .refresh }
        let pattern = library.profiles[agent]?.usageSchedule
        return QuotaForecast(quota, at: date, cached: usesCachedQuota(for: agent),
                             baseline: quotaTrends.baseline(for: quota, agent: agent),
                             schedule: pattern?.timeZone == TimeZone.current ? pattern : nil)
    }

    func readings(for agent: Agent, at date: Date, in snapshot: (Library, CodexQuotaReport?)? = nil) -> [Quota] {
        guard !workspace.disabledAgents.contains(agent) else { return [] }
        var latest: [String: Quota] = [:]
        let (source, report) = snapshot ?? (library, codexReport)
        let profile = source.profiles[agent]
        var recorded = profile?.quotas ?? startupUsage?.entries.first(where: { $0.id == agent })?.quotas ?? []
        if agent == .codex, let current = report?.readings(over: profile) {
            recorded = current
        } else if agent == .antigravity {
            recorded = (geminiReport ?? (recorded + savedAntigravityQuotas)).filter {
                Quota.isGeminiGroup($0.group)
            }
        }
        for item in recorded where item.isReported(at: date) {
            let key = "\(item.minutes)/\(item.displayGroup.lowercased())"
            if let existing = latest[key], existing.observed > item.observed { continue }
            latest[key] = item
        }
        return latest.values.filter { quota in
            agent != .codex || quota.minutes != 300 || !quota.hasEnded(at: date)
        }.sorted { ($0.group, $0.minutes) < ($1.group, $1.minutes) }
    }

}

extension Quota {
    func isReported(at date: Date) -> Bool {
        Self.validMinutes.contains(minutes) && observed <= date && (0...100).contains(usedPercent)
    }

    // The caller selects a single pool. Keep the latest reading per period
    // before checking expiry so an older balance can never reappear.
    static func currentWindows(_ readings: [Quota], at now: Date) -> [Quota] {
        var latest: [Int: Quota] = [:]
        for reading in readings where reading.isReported(at: now) {
            if let previous = latest[reading.minutes], previous.observed > reading.observed { continue }
            latest[reading.minutes] = reading
        }
        return latest.values.filter { !$0.hasEnded(at: now) }.sorted { $0.minutes < $1.minutes }
    }
}

extension AppLanguage {
    // Reserve 0% and 100% for truly exhausted and untouched allowances.
    func quotaPercent(_ remaining: Double) -> String {
        guard (0...100).contains(remaining) else { return "–" }
        if remaining > 0 && remaining < 1 { return "<" + percent(1) }
        if remaining > 99 && remaining < 100 { return ">" + percent(99) }
        return percent(remaining)
    }
}

extension Quota {
    func remainingLabel(in lang: AppLanguage, at date: Date, cached: Bool) -> String {
        let format = hasEnded(at: date) ? "%@ left (previous window)" : (cached ? "%@ left (last recorded)" : "%@ left")
        return lang.text(format, lang.quotaPercent(remainingPercent))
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
    enum Size: CGFloat, CaseIterable {
        case inline = 14, standard = 16, rail = 18, title = 22
    }

    let agent: Agent
    var size: Size = .standard
    @Environment(\.colorAgentIcons) private var colored

    private static let codex = marks(named: "Codex")
    private static let antigravity = marks(named: "Antigravity")
    private static let colorCodex = marks(named: "CodexColor")
    private static let colorAntigravity = marks(named: "AntigravityColor")

    private static func marks(named name: String) -> [Size: NSImage] {
        guard let url = AppResources.bundle.url(forResource: name, withExtension: "svg", subdirectory: "Marks"),
              let vector = NSImage(contentsOf: url)?.representations.first else { return [:] }

        // Draw the SVG into the final backing scale. Resizing a 16 pt template
        // after rasterization blurs the outline. The official Antigravity SVG
        // has more padding, so its solid mark stays lighter in the same frame.
        return Dictionary(uniqueKeysWithValues: Size.allCases.map { size in
            let frame = NSSize(width: size.rawValue, height: size.rawValue)
            let image = NSImage(size: frame, flipped: false) { bounds in
                vector.draw(in: bounds.insetBy(dx: -0.5, dy: -0.5))
            }
            return (size, image)
        })
    }

    var body: some View {
        let color = colored ? (agent == .codex ? Self.colorCodex : Self.colorAntigravity)[size] : nil
        Image(nsImage: color ?? (agent == .codex ? Self.codex : Self.antigravity)[size] ?? NSImage())
            .renderingMode(color == nil ? .template : .original)
            .foregroundStyle(.primary)
            .frame(width: size.rawValue, height: size.rawValue)
            .accessibilityHidden(true)
    }
}

extension AppStore {
    func treeRoute(_ route: Route) -> Route {
        guard case .project(let path) = route else { return route }
        return .project(tree.group[path] ?? path)
    }

    func treeLabel(_ path: String) -> String {
        if path.isEmpty { return language.text("Standalone") }
        let id = tree.group[path] ?? path
        let name = tree.label(id)
        guard tree.duplicateNames.contains(name) else { return name }
        if name == (id as NSString).lastPathComponent, duplicateProjectNames.contains(name) {
            return projectLabel(for: id)
        }
        return name + " · " + displayPath((id as NSString).deletingLastPathComponent)
    }

    func revealFolder(_ path: String) {
        let id = tree.group[path] ?? path
        if !expandedFolders.contains(id) { expandedFolders.insert(id) }
    }

    /// Folder disclosure is independent of the reader and the Ensemble workspace.
    func toggleFolder(_ path: String) {
        let id = tree.group[path] ?? path
        expandedFolders.formSymmetricDifference([id])
    }

    /// Only the Projects popover has folders. Standalone opens directly to its sessions.
    func initialProjectPopoverFolders() -> Set<String> {
        guard let path = route?.folderPath ?? route?.ensemblePath, !path.isEmpty else { return [] }
        return [tree.group[path] ?? path]
    }

    var activeReaderID: String? {
        if let id = trail.last { return id }
        return currentSplitSession?.id
    }

    func openProject(_ path: String, designer: Session? = nil) {
        // A merged sidebar row never borrows the last open project's path.
        guard ensembleDraftProject(at: path, designer: designer) != nil else { return }
        navigate { store in
            guard store.ensembleDraftProject(at: path, designer: designer) != nil else { return }
            if designer != nil, store.ensemble.phase.locked || store.ensemble.quitting { return }
            store.setRoute(.ensemble(path))
            if let designer, store.ensemble.path == path, store.ensemble.run == nil {
                store.ensemble.chooseDesigner(designer.agent, session: designer)
            }
        }
    }

    func readFromTree(_ session: Session, in route: Route, revealInSidebar: Bool = true) {
        guard sessionsByID[session.id] != nil else { return }
        let destination = treeRoute(route)
        if !visibleSessions(for: destination).contains(where: { $0.id == session.id }) {
            sessionSearches[destination] = nil
            sessionFilters[destination] = treeFilter
        }
        selectedSessions[destination] = session.id
        navigate { $0.setRoute(destination, revealInSidebar: revealInSidebar) }
    }

    func readingCandidates(for session: Session) -> [Session] {
        guard session.canPairForReading else { return [] }
        let route = location(of: session)
        var existing: [Session] = [], nearby: [Session] = [], others: [Session] = []
        for other in library.sessions where other.agent != session.agent && other.canPairForReading {
            let owner = location(of: other)
            guard owner.folderPath != nil else { continue }
            if isLinked(session, other) { existing.append(other) }
            else if route == owner { nearby.append(other) }
            else { others.append(other) }
        }
        return existing + nearby + others
    }

    func isLinked(_ a: Session, _ b: Session) -> Bool {
        let pair = SessionPair(a.id, b.id)
        return pairs.contains(pair) || organization.readingLinks.contains(pair)
    }

    private func updateOrganization(remember: Bool = true, _ edit: (inout ProjectOrganization) -> Void) {
        var next = organization
        edit(&next)
        guard next != organization, next.valid else { return }
        do { try next.save(to: defaults, previous: organization) }
        catch { alert = "Could not save project changes."; return }
        if remember { previousOrganization = organization }
        let reading = activeReaderID.flatMap { sessionsByID[$0] }
        organization = next
        rebuildPairCaches()
        guard remember else { return }
        tree = ProjectTreeIndex(library, organization: next)
        lists.removeAll()
        libraryRevision &+= 1
        lastSearch = nil
        routeHistory = routeHistory.map(treeRoute)
        if !trail.isEmpty { followOpenSession() }
        else if let route, route.folderPath != nil {
            let next = reading.map { location(of: $0, preferred: route) } ?? treeRoute(route)
            if let reading {
                if !visibleSessions(for: next).contains(where: { $0.id == reading.id }) {
                    sessionSearches[next] = nil
                    if !sessionFilter(for: next).matches(reading) { showAllSessions(for: next) }
                }
                selectedSessions[next] = reading.id
            }
            if route != next { self.route = next }
            if let path = next.folderPath { revealFolder(path) }
        }
    }

    func renameProject(_ path: String, name: String) {
        guard tree.byPath[path] != nil else { return }
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = organization.mergedInto[path] ?? path
        updateOrganization { $0.aliases[key] = title.isEmpty ? nil : String(title.prefix(100)) }
    }

    func mergeProject(_ source: String, into target: String) {
        guard source != target, tree.byPath[source] != nil, tree.byPath[target] != nil else { return }
        updateOrganization { $0.merge(source, into: target) }
        revealFolder(target)
    }

    func separateProject(_ path: String) {
        guard organization.mergedInto[path] != nil else { return }
        updateOrganization { $0.mergedInto[path] = nil }
        revealFolder(path)
    }

    func moveSession(_ id: String, to target: String?) {
        guard sessionsByID[id] != nil, movingCodexID != id else { return }
        if let target, !target.isEmpty, tree.byPath[target] == nil { return }
        updateOrganization { $0.placement[id] = target }
        if let target { revealFolder(target) }
    }

    func codexMove(_ session: Session, to destination: String) -> CodexProjectMove? {
        guard movingCodexID == nil, sessionsByID[session.id] == session,
              workspace.enabledAgents.contains(.codex), !ensemble.owns(session.id),
              !conversationOutbox.busy(session.id),
              conversationOutbox.deliveries[session.id]?.phase.retryable != true,
              !agentLoops.contains(where: { $0.phase.isActive && $0.targetURI == session.link.absoluteString }),
              destination.isEmpty || tree.sources[destination] == [destination] else { return nil }
        return CodexProjectMove(session: session, destination: destination, library: library)
    }

    // This path is only entered after a separate, explicit choice in the move sheet.
    func moveInCodex(_ session: Session, using change: CodexProjectMove) async -> Bool {
        guard codexMove(session, to: change.destination) == change else { return false }
        movingCodexID = session.id
        defer { movingCodexID = nil; reloadLibrary() }
        do {
            try await Task.detached(priority: .userInitiated) { try change.apply() }.value
        } catch {
            return false
        }
        updateOrganization {
            $0.placement.removeValue(forKey: session.id)
            var detached = $0.detachedCodex ?? []
            if change.destination.isEmpty { detached.insert(session.id) }
            else { detached.remove(session.id) }
            $0.detachedCodex = detached.isEmpty ? nil : detached
        }
        previousOrganization = nil
        revealFolder(change.destination)
        notifyUser("Codex project updated")
        return true
    }

    func undoOrganization() {
        guard let previousOrganization else { return }
        let links = organization.readingLinks
        updateOrganization {
            $0 = previousOrganization
            $0.readingLinks = links
        }
        self.previousOrganization = nil
    }
}
