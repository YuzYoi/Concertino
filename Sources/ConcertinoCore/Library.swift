import Foundation

public enum Agent: String, CaseIterable, Codable, Sendable {
    case codex, antigravity

    public var name: String { self == .codex ? "Codex" : "Antigravity" }
}

public struct Session: Identifiable, Hashable, Sendable {
    public static let untitledTitle = "Untitled session"
    public let agent: Agent
    public let uuid: String
    public internal(set) var title: String
    public let roots: [String]
    public internal(set) var created: Date?
    public let updated: Date
    public internal(set) var archived: Bool
    public internal(set) var isChild: Bool
    public let isSideChat: Bool
    public let projectID: String?
    public internal(set) var sourceFile: URL
    public internal(set) var isProjectless = false
    public var isHeadlessExec = false
    public var isCodexCLI = false
    var antigravityOrigin: AntigravitySource.Origin? = nil
    var antigravityMeteringFile: URL? = nil
    // Native identity, independent of the display folder or session title.
    public internal(set) var parentSessionID: String? = nil
    public internal(set) var agentNickname: String? = nil
    public internal(set) var recordedReply = RecordedReplySettings()
    public internal(set) var codexDirectory: String? = nil
    public internal(set) var codexProjectID: String? = nil
    var meteringFile: URL { antigravityMeteringFile ?? sourceFile }
    public var isAntigravityCLI: Bool { antigravityOrigin == .cli }
    public var isAntigravityDesktop: Bool { antigravityOrigin == .desktop }
    public var clientName: String {
        if isHeadlessExec { return "Codex exec" }
        if isCodexCLI || isAntigravityCLI { return agent.name + " CLI" }
        if isAntigravityDesktop { return "Antigravity Desktop" }
        return agent.name
    }
    public var id: String { "\(agent.rawValue)/\(uuid)" }
    public var link: URL { URL(string: "concertino://session/\(id)")! }
    public var canLink: Bool { !roots.isEmpty && !isCodexCLI && SessionFilter().matches(self) }
    /// Stored handoff links may reference active Antigravity CLI sessions even though
    /// CLI transcripts stay excluded from manual link-picker candidates (`canLink`).
    public var allowsStoredLink: Bool { !roots.isEmpty && !invalidatesStoredLink }
    // A missing project index can leave an active chat without roots for one scan.
    // Only definitive changes to its kind or status should erase the user's pairing.
    var invalidatesStoredLink: Bool {
        isProjectless || isCodexCLI || !SessionFilter(includesAntigravityCLI: true).matches(self)
    }

    public var originalLink: URL? {
        if agent == .codex { return URL(string: "codex://threads/\(uuid)") }
        guard !isAntigravityCLI, let projectID, !projectID.isEmpty else { return nil }
        var link = URLComponents()
        link.scheme = "antigravity"
        link.host = "open"
        link.queryItems = [URLQueryItem(name: "project", value: projectID)]
        return link.url
    }

    public static func id(from link: URL) -> String? {
        let parts = link.pathComponents.filter { $0 != "/" }
        guard link.scheme?.lowercased() == "concertino", link.host?.lowercased() == "session",
              link.user == nil, link.password == nil, link.port == nil,
              link.query == nil, link.fragment == nil, parts.count == 2,
              let agent = Agent(rawValue: parts[0]), let uuid = UUID(uuidString: parts[1])
        else { return nil }
        return "\(agent.rawValue)/\(uuid.uuidString.lowercased())"
    }
}

/// Resolve the translated fallback once per query, before a search moves off the UI thread.
public struct SessionQuery: Equatable, Sendable {
    let text: String
    private let matchesUntitled: Bool

    public init(_ text: String, localizedUntitled: String? = nil) {
        self.text = text
        matchesUntitled = localizedUntitled?.localizedCaseInsensitiveContains(text) == true
    }

    public func matches(_ session: Session) -> Bool {
        text.isEmpty || (matchesUntitled && session.title == Session.untitledTitle)
            || session.title.localizedCaseInsensitiveContains(text) || session.uuid.localizedCaseInsensitiveContains(text)
    }
}

public struct SessionFilter: Equatable, Sendable {
    public enum Status: String, CaseIterable, Sendable {
        case active = "Active"
        case archived = "Archived"
        case all = "All sessions"
    }
    public var agent: Agent?
    public var status: Status = .active
    public var includesSubagents = false
    public var includesAntigravityCLI: Bool
    public init(includesAntigravityCLI: Bool = false) { self.includesAntigravityCLI = includesAntigravityCLI }

    public func matches(_ session: Session) -> Bool {
        guard (agent == nil || agent == session.agent), (includesSubagents || !session.isChild),
              (includesAntigravityCLI || !session.isAntigravityCLI) else { return false }
        switch status {
        case .active: return !session.archived && !session.isSideChat && !session.isHeadlessExec
        case .archived: return session.archived
        case .all: return true
        }
    }
}

public struct Project: Identifiable, Hashable, Sendable {
    public init(path: String, agents: Set<Agent>, sessions: [Session]) {
        self.path = path
        self.agents = agents
        self.sessions = sessions
    }
    public let path: String
    public let agents: Set<Agent>
    public let sessions: [Session]
    public var id: String { path }
    public var name: String { path.isEmpty ? "No project" : (path as NSString).lastPathComponent }
}

public struct UsageEvent: Codable, Hashable, Sendable {
    public let date: Date
    public let tokens: Int
    var requestID: String?
    public let inputTokens: Int?
    public let cachedTokens: Int?
    public let outputTokens: Int?
    // Included in inputTokens. Some sources separately identify cache creation.
    let cacheWriteTokens: Int?
    public let model: String?

    var validCounters: Bool {
        let range = Metering.counterRange
        return date.timeIntervalSince1970.isFinite && range.contains(tokens) &&
            range.contains(inputTokens ?? 0) && range.contains(cachedTokens ?? 0) &&
            range.contains(outputTokens ?? 0) && range.contains(cacheWriteTokens ?? 0)
    }

    init(date: Date, tokens: Int, requestID: String?,
         inputTokens: Int? = nil, cachedTokens: Int? = nil, outputTokens: Int? = nil,
         cacheWriteTokens: Int? = nil, model: String? = nil) {
        self.date = date
        self.tokens = tokens
        self.requestID = requestID
        self.inputTokens = inputTokens
        self.cachedTokens = cachedTokens
        self.outputTokens = outputTokens
        self.cacheWriteTokens = cacheWriteTokens
        self.model = model
    }
}

public struct SessionUsageSummary: Identifiable, Hashable, Sendable {
    public let sessionID: String
    public let tokens: Int
    public let turns: Int
    public var id: String { sessionID }
}

public struct TokenBreakdown: Hashable, Sendable {
    public var input = 0
    public var cached = 0
    public var output = 0
    public var total: Int { input + cached + output }
    public var cacheHitRate: Double? {
        let prompt = input + cached
        return prompt > 0 ? Double(cached) / Double(prompt) : nil
    }
}

public struct Quota: Codable, Hashable, Sendable {
    /// A provider period must be positive and representable in whole seconds.
    public static let validMinutes = 1...(Int.max / 60)
    public let minutes: Int
    public let usedPercent: Double
    public var remainingPercent: Double { 100 - usedPercent }
    public let resets: Date?
    public let observed: Date
    public let group: String
    public let source: String
    // Only a provider-supplied tier may label the current reading. Don't write
    // it to usage history or restore an old account's plan on the next launch.
    public internal(set) var planName: String? = nil
    private enum CodingKeys: CodingKey { case minutes, usedPercent, resets, observed, group, source }

    public init(minutes: Int, usedPercent: Double, resets: Date?, observed: Date, group: String = "", source: String = "Codex") {
        self.minutes = minutes
        self.usedPercent = usedPercent
        self.resets = resets
        self.observed = observed
        self.group = group
        self.source = source
    }
}

struct Metering: Codable, Sendable {
    // Reject damaged counters before they enter sums used across sessions.
    // This is a per-record limit, not a cap on an account's usage.
    static let counterRange = 0..<(1 << 40)
    var invalidUsage: Bool?
    var cursor: CodexSource.Cursor?
    var events: [UsageEvent] = []
    var quotas: [Int: Quota] = [:]
    private var quotaReportDate: Date?
    var unattributed = 0
    // A cold start can learn from changes already in the local Codex log.
    // Never serialize the sequence or use it as the current provider report.
    private(set) var quotaChanges: [Quota] = []
    private enum CodingKeys: CodingKey {
        case invalidUsage, cursor, events, quotas, quotaReportDate, unattributed
    }

    // Older activity caches stored individual windows without a report timestamp.
    var latestQuotaReport: Date? { quotaReportDate ?? quotas.values.map(\.observed).max() }

    mutating func restoreQuotaChanges(_ recent: Metering) {
        // Only rehydrate an exact match to the indexed report. A tail from
        // a newer, replaced or truncated log cannot supply this snapshot.
        guard let date = latestQuotaReport, recent.latestQuotaReport == date,
              quotas.count == recent.quotas.count, quotas.allSatisfy({ minutes, q in
                  guard var fresh = recent.quotas[minutes] else { return false }
                  fresh.planName = nil
                  return q == fresh
              }) else { return }
        quotaChanges = recent.quotaChanges
        quotas = recent.quotas
    }

    mutating func recordQuotas(_ windows: [Quota], observed: Date, keepChanges: Bool = false) {
        if let previous = latestQuotaReport, previous > observed { return }
        if keepChanges {
            for window in windows where window.minutes == 300 || window.minutes == 10_080 {
                let prior = quotas[window.minutes]
                if prior?.usedPercent != window.usedPercent || prior?.resets != window.resets ||
                    prior?.planName != window.planName {
                    quotaChanges.append(window)
                }
            }
            if quotaChanges.count > 512 { quotaChanges.removeFirst(256) }
        }
        quotaReportDate = observed
        quotas.removeAll(keepingCapacity: true)
        for window in windows { quotas[window.minutes] = window }
    }
}

public enum UsageProject: Hashable, Sendable {
    case project(String), chats, unidentified

    public init(_ session: Session) {
        if session.isProjectless { self = .chats }
        else if let path = session.roots.first { self = .project(path) }
        else { self = .unidentified }
    }

    public var path: String? {
        guard case .project(let path) = self else { return nil }
        return path
    }
}

/// In-memory attribution for the same 30 calendar days already read for pricing.
/// Contains neither request identifiers nor message bodies. Never saved in the startup cache.
public struct SessionTokenReading: Sendable {
    public let sessionID: String
    public let date: Date
    public let tokens: Int
    public internal(set) var dollars: Double? = nil
}

public struct Profile: Sendable {
    public internal(set) var readings: [SessionTokenReading] = []
    // Detached usage never becomes a selectable session or a quota reading.
    var retainedEvents: [UsageEvent] = []
    public internal(set) var historySaveFailed = false
    public var events: [UsageEvent] = []
    // A rolling week can begin before the seven calendar days in the charts.
    public internal(set) var quotaLeadIn: [UsageEvent] = []
    public var quotas: [Quota] = []
    public internal(set) var quotaChanges: [Quota] = []
    var quotaReportDate: Date?
    public var sessions = 0
    public var issues: [String] = []
    public var available = false
    public var unattributed = 0
    public var topSessions: [SessionUsageSummary] = []
    public var projectTokens: [UsageProject: Int] = [:]
    // Each metered session contributes to one bucket even if its model is unknown.
    public var recordedWeekTokens: Int { projectTokens.values.reduce(0, +) }
    public var breakdown = TokenBreakdown()
    public internal(set) var apiEstimate = APIEstimate()
    public internal(set) var usageSchedule: UsageSchedule?
    public var modelTokens: [String: Int] = [:]
    /// Seven local calendar days, aggregated by hour of day.
    public var hourlyTokens: [Int] = Array(repeating: 0, count: 24)
    /// A local civil day can contain 23 or 25 hours. Both occurrences of a
    /// repeated hour belong to one column. A skipped hour remains empty.
    public internal(set) var todayHourlyTokens: [Int] = Array(repeating: 0, count: 24)

    var usageIndexIncomplete = false
    var missingTranscriptDates: [Date] = []
    private var incompleteUsage: [ClosedRange<Date>] = []

    mutating func markIncompleteUsage(from start: Date?, through end: Date) {
        incompleteUsage.append(min(start ?? .distantPast, end)...end)
    }

    public func hasIncompleteUsage(since start: Date, through end: Date, includingStart: Bool = false) -> Bool {
        if !available || usageIndexIncomplete { return true }
        return incompleteUsage.contains {
            $0.lowerBound <= end && (includingStart ? $0.upperBound >= start : $0.upperBound > start)
        }
    }

    public func tokens(since start: Date, through end: Date, includingStart: Bool = false) -> Int {
        events.lazy.filter { event in
            event.date <= end && (includingStart ? event.date >= start : event.date > start)
        }.reduce(0) { $0 + $1.tokens }
    }

}

public struct Library: Sendable {
    public var profiles: [Agent: Profile] = [:]
    public var sessions: [Session] = []
    public var projects: [Project] = []
    public internal(set) var originalNames: [Agent: [String: Set<String>]] = [:]
    public internal(set) var codexProjectIDs: [String: Set<String>] = [:]
    public internal(set) var priceEdition: APIPriceCatalog.Edition?
    public var refreshed: Date
    public init(refreshed: Date = Date()) { self.refreshed = refreshed }

    public func searchSessions(_ query: String) -> [Session] {
        searchSessions(SessionQuery(query)) ?? []
    }

    /// Cancellation never returns a partial list of matches.
    public func searchSessions(_ query: SessionQuery, isCancelled: () -> Bool = { false }) -> [Session]? {
        guard !query.text.isEmpty else { return [] }
        return searchableSessions(isCancelled: isCancelled, matches: query.matches)
    }

    /// Nil searches the whole visible library, an empty path denotes Standalone.
    /// An empty *title* query deliberately returns no rows in the sidebar.
    public func messageSessions(project: String?, agent: Agent?, enabled: Set<Agent>) throws -> [Session] {
        func matches(_ session: Session) -> Bool {
            enabled.contains(session.agent) && (agent == nil || session.agent == agent)
        }
        if let project {
            try Task.checkCancellation()
            if project.isEmpty { return sessions.filter { $0.isProjectless && matches($0) } }
            return projects.first { $0.path == project }?.sessions.filter(matches) ?? []
        }
        guard let rows = searchableSessions(isCancelled: { Task.isCancelled }, matches: matches) else {
            throw CancellationError()
        }
        return rows
    }

    private func searchableSessions(isCancelled: () -> Bool, matches: (Session) -> Bool) -> [Session]? {
        // Keep each agent's UUIDs separate without formatting an ID for each lookup.
        var projectUUIDs = [Agent: Set<String>]()
        for project in projects {
            for session in project.sessions {
                guard !isCancelled() else { return nil }
                projectUUIDs[session.agent, default: []].insert(session.uuid)
            }
        }
        var rows: [Session] = []
        for session in sessions {
            guard !isCancelled() else { return nil }
            guard session.isProjectless || projectUUIDs[session.agent]?.contains(session.uuid) == true else { continue }
            if matches(session) { rows.append(session) }
        }
        return rows
    }

    public func recentSessions(for agent: Agent) -> [Session] {
        var projectUUIDs = Set<String>()
        for project in projects where project.agents.contains(agent) {
            for session in project.sessions where session.agent == agent { projectUUIDs.insert(session.uuid) }
        }
        let active = SessionFilter()
        return Array(sessions.lazy.filter {
            $0.agent == agent && active.matches($0) && ($0.isProjectless || projectUUIDs.contains($0.uuid))
        }.prefix(4))
    }

    public func linkCandidates(for sessionID: String) -> [Session] {
        guard let source = sessions.first(where: { $0.id == sessionID }), source.canLink else { return [] }
        let roots = Set(source.roots)
        return sessions.filter { $0.agent != source.agent && $0.canLink && !roots.isDisjoint(with: $0.roots) }
    }
}

public struct Message: Identifiable, Sendable {
    public let id: Int
    public let isUser: Bool
    public let text: String
    public internal(set) var isDelegatedTask = false
    public internal(set) var timestamp: Date? = nil
    public internal(set) var annotations: ResponseAnnotations? = nil

    public var displayText: String { annotations?.plainText ?? text }
    public var bodyText: String { annotations?.body ?? text }
    var storageBytes: Int { text.utf8.count + (annotations?.storageBytes ?? 0) }
}

/// Project registrations are names supplied by the two clients. A background
/// scan must not turn each occurrence into a request to open its folder (or
/// mount a disconnected volume). Keep real-path validation for active work.
enum IndexedPath {
    private static let home = FileManager.default.homeDirectoryForCurrentUser.path

    static func absolute(_ value: String) -> String? {
        let path: String
        if value.hasPrefix("file:") {
            guard let url = URL(string: value), url.isFileURL,
                  url.host == nil || url.host == "" || url.host == "localhost",
                  !url.path(percentEncoded: true).localizedCaseInsensitiveContains("%2f"),
                  !url.path(percentEncoded: false).utf8.contains(0) else { return nil }
            path = url.path
        } else if value == "~" || value.hasPrefix("~/") {
            path = home + value.dropFirst()
        } else { path = value }
        guard path.hasPrefix("/"), !path.utf8.contains(0) else { return nil }
        return path
    }

    static func metadataOnly(_ path: String) -> Bool {
        let components = path.split(separator: "/").filter { $0 != "." }
        guard let first = components.first?.lowercased() else { return false }
        if first == "volumes" || first == "network" || components.contains("..") { return true }
        if first == "system", components.count >= 3,
           components[1].lowercased() == "volumes", components[2].lowercased() == "data" {
            return metadataOnly("/" + components.dropFirst(3).joined(separator: "/"))
        }
        let relative: ArraySlice<Substring>
        if first == "users", components.count >= 2 { relative = components.dropFirst(2) }
        else if path.hasPrefix(home + "/") { relative = path.dropFirst(home.count).split(separator: "/")[...] }
        else { return false }
        switch relative.first?.lowercased() {
        case "desktop", "documents", "downloads", ".trash": return true
        case "library":
            guard let folder = relative.dropFirst().first?.lowercased() else { return false }
            return ["mobile documents", "cloudstorage", "containers", "group containers"].contains(folder)
        default: return false
        }
    }

    static func root(_ value: String) -> String? {
        guard let path = absolute(value) else { return nil }
        guard metadataOnly(path) else { return canonicalRoot(path) }
        // A parent traversal could cross a symlink. Never guess its target.
        let parts = path.split(separator: "/").filter { $0 != "." }
        guard !parts.contains("..") else { return nil }
        return "/" + parts.joined(separator: "/")
    }
}

func canonicalRoot(_ value: String) -> String? {
    guard let path = IndexedPath.absolute(value) else { return nil }
    return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath().path
}

func groupProjects(_ sessions: [Session], registered: [String: Set<Agent>]) -> [Project] {
    var byPath: [String: [Session]] = [:]
    for session in sessions {
        for path in Set(session.roots) where registered[path]?.contains(session.agent) == true {
            byPath[path, default: []].append(session)
        }
    }
    // A folder registration can outlive its chats. Keep both registered agents for
    // handoffs, but only list folders with a matching session before UI filtering.
    return byPath.compactMap { path, assigned -> Project? in
        guard let registeredAgents = registered[path] else { return nil }
        if !IndexedPath.metadataOnly(path) {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else { return nil }
        }
        return Project(path: path, agents: registeredAgents, sessions: assigned)
    }.sorted { lhs, rhs in
        if lhs.agents.count != rhs.agents.count { return lhs.agents.count > rhs.agents.count }
        let a = lhs.sessions.first?.updated ?? .distantPast, b = rhs.sessions.first?.updated ?? .distantPast
        return a == b ? lhs.path < rhs.path : a > b
    }
}

public struct SessionPair: Codable, Hashable, Sendable {
    public let first: String
    public let second: String
    public init(_ a: String, _ b: String) {
        first = min(a, b)
        second = max(a, b)
    }
    public func partner(of id: String) -> String? {
        if id == first { return second }
        return id == second ? first : nil
    }
}

/// A saved link remains manageable while either client's local index is unavailable.
public struct IndexedSessionPair: Identifiable, Sendable {
    public let id: SessionPair
    public let readingOnly: Bool
    public let codexID, antigravityID: String
    public let codex, antigravity: Session?
    public var updated: Date? { [codex?.updated, antigravity?.updated].compactMap { $0 }.max() }
    public var project: String? {
        let a = codex?.roots ?? [], b = antigravity?.roots ?? []
        return (a.first(where: b.contains) ?? a.first ?? b.first).map { ($0 as NSString).lastPathComponent }
    }

    public init?(_ pair: SessionPair, sessionsByID: [String: Session], readingOnly: Bool = false) {
        let codexFirst = pair.first.hasPrefix("codex/")
        codexID = codexFirst ? pair.first : pair.second
        antigravityID = codexFirst ? pair.second : pair.first
        guard codexID.hasPrefix("codex/"), antigravityID.hasPrefix("antigravity/") else { return nil }
        id = pair
        self.readingOnly = readingOnly
        let a = sessionsByID[codexID], b = sessionsByID[antigravityID]
        if readingOnly {
            // A navigation link is never passed to SessionLinks or a dispatch hook.
            codex = a
            antigravity = b
            return
        }
        guard a?.invalidatesStoredLink != true, b?.invalidatesStoredLink != true else { return nil }
        codex = a?.allowsStoredLink == true ? a : nil
        antigravity = b?.allowsStoredLink == true ? b : nil
    }
}
