import Darwin
import Foundation

struct UsageFileStamp: Codable, Equatable, Sendable {
    // A SQLite file can be replaced, or its WAL recycled, without changing
    // size or mtime. Optional fields keep older non-SQLite caches readable.
    private struct SQLiteIdentity: Codable, Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
        let changed, nanos: Int

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
            changed = info.st_ctimespec.tv_sec
            nanos = info.st_ctimespec.tv_nsec
        }
    }
    private let databaseID, walID: SQLiteIdentity?
    let file: Date
    let size: Int
    let wal: Date?
    let walSize: Int?
    var lastWrite: Date { max(file, wal ?? .distantPast) }

    init?(_ url: URL) {
        let database = url.pathExtension == "db"
        func stamp(_ path: String) -> (date: Date, size: Int, identity: SQLiteIdentity?)? {
            var info = stat()
            // A cache hit must still respect a later change in read access.
            guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, access(path, R_OK) == 0 else {
                return nil
            }
            // Match URLResourceValues' precision so existing caches stay valid.
            let t = info.st_mtimespec
            let seconds = Double(t.tv_sec) - Date.timeIntervalBetween1970AndReferenceDate
            return (Date(timeIntervalSinceReferenceDate: seconds + Double(t.tv_nsec) / 1e9),
                    Int(info.st_size), database ? SQLiteIdentity(info) : nil)
        }
        // stat follows links. SQLite keeps its WAL beside the resolved database.
        let path = database ? url.resolvingSymlinksInPath().path : url.path
        guard let main = stamp(path) else { return nil }
        (file, size, databaseID) = main
        let sidecar = database ? stamp(path + "-wal") : nil
        if database, sidecar == nil, access(path + "-wal", F_OK) == 0 { return nil }
        wal = sidecar?.date
        walSize = sidecar?.size
        walID = sidecar?.identity
    }
}

public actor LocalIndex {
    private struct Entry {
        let stamp: UsageFileStamp
        let meter: Metering?
        let created: Date?
        var activityOnly = false
        var historySaveFailed = false
        var retained: [UsageEvent] = []

        func matches(_ stamp: UsageFileStamp, for session: Session) -> Bool {
            self.stamp == stamp && (session.agent != .codex || created == session.created)
        }
    }
    private var cache: [URL: Entry] = [:]
    private var mirrorChoices: [String: AntigravitySource.MirrorChoice] = [:]
    private let codex: URL
    private let antigravity: URL
    private let quotaHistory: URL
    private let activityFiles: ActivityFileCache
    private var histories: [Agent: UsageHistory] = [:]

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser, codexHome: URL? = nil,
                activityCacheDirectory: URL? = nil, usageHistoryDirectory: URL? = nil) {
        codex = codexHome ?? home.appendingPathComponent(".codex")
        antigravity = home.appendingPathComponent(".gemini/antigravity")
        quotaHistory = home.appendingPathComponent("Library/Application Support/com.steipete.codexbar/history/antigravity.json")
        activityFiles = ActivityFileCache(directory: activityCacheDirectory)
        if let directory = usageHistoryDirectory {
            histories[.codex] = UsageHistory(agent: .codex, root: codex, directory: directory)
            histories[.antigravity] = UsageHistory(agent: .antigravity, root: antigravity, directory: directory)
        }
    }

    private enum Detail { case creation, usage, activity }
    private struct Reading {
        var stamp: UsageFileStamp?
        var entry: Entry?
        var read = false
    }

    /// Use the same process-level override for the app, MCP and handoffs.
    /// An explicit test home must never expand '~' to the signed-in user.
    public static func codexDirectory(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                                      override: String? = ProcessInfo.processInfo.environment["CODEX_HOME"]) -> URL {
        guard let override, !override.isEmpty else { return home.appendingPathComponent(".codex") }
        if override.hasPrefix("~/") { return home.appendingPathComponent(String(override.dropFirst(2))) }
        // Preserve the caller's explicit spelling, including symlink aliases.
        // This path also becomes CODEX_HOME in the spawned app server.
        return URL(fileURLWithPath: override, isDirectory: true)
    }

    // Limit simultaneous decoders. Fold the results back in
    // source order so duplicate requests always belong to the same session.
    private func readings(_ sessions: ArraySlice<Session>, quotaSince: Date? = nil, reconcileHistory: Bool = false,
                          detail: (Session, Date) -> Detail?) async -> [Reading] {
        var results = Array(repeating: Reading(), count: sessions.count)
        let files = activityFiles
        await withTaskGroup(of: (Int, Entry?).self) { group in
            var pending = 0
            for (i, session) in sessions.enumerated() {
                let file = session.meteringFile
                guard let stamp = UsageFileStamp(file) else { continue }
                results[i].stamp = stamp
                guard let kind = detail(session, max(session.updated, stamp.lastWrite)) else { continue }
                let old = cache[file]
                if let old, !old.historySaveFailed, old.matches(stamp, for: session),
                   kind == .creation || (old.meter != nil && (kind == .activity || !old.activityOnly)) {
                    results[i].entry = old
                    continue
                }
                if pending == 4, let (slot, entry) = await group.next() {
                    results[slot].entry = entry
                    pending -= 1
                }
                results[i].read = true
                let history = histories[session.agent]
                pending += 1
                group.addTask(priority: .utility) {
                    let entry = try? autoreleasepool { () -> Entry in
                        var meter: Metering
                        let created: Date?
                        if session.agent == .antigravity && kind != .activity {
                            let db = try ReadDatabase(file)
                            created = try AntigravitySource.created(in: db)
                            if kind == .creation { return Entry(stamp: stamp, meter: nil, created: created) }
                            meter = try AntigravitySource.usage(in: db, includingModels: true)
                        } else {
                            meter = try files.read(session, stamp: stamp, activityOnly: kind == .activity,
                                                   quotaSince: quotaSince)
                            created = session.agent == .antigravity ? (old?.created ?? session.created) : session.created
                        }
                        var saveFailed = false
                        var retained: [UsageEvent] = []
                        if let history {
                            let sourceEvents = session.agent == .codex && (kind != .activity || reconcileHistory) ? meter.events : []
                            UsageHistory.deidentify(&meter.events)
                            if meter.invalidUsage != true, UsageFileStamp(file) == stamp {
                                do {
                                    let saved = try history.remember(meter.events, for: session.uuid, onlyIfNew: kind == .activity,
                                                                     created: created, sourceEvents: sourceEvents)
                                    meter.events = saved.live
                                    retained = saved.retained
                                } catch { saveFailed = true }
                            }
                        }
                        return Entry(stamp: stamp, meter: meter, created: created, activityOnly: kind == .activity,
                                     historySaveFailed: saveFailed, retained: retained)
                    }
                    return (i, entry)
                }
            }
            for await (i, entry) in group { results[i].entry = entry }
        }
        for (session, result) in zip(sessions, results) where result.read {
            let file = session.meteringFile
            guard let entry = result.entry, UsageFileStamp(file) == entry.stamp else { continue }
            // A concurrent refresh may have filled in pricing while the calendar was reading.
            if entry.activityOnly, let current = cache[file], current.matches(entry.stamp, for: session),
               current.meter != nil, !current.activityOnly { continue }
            cache[file] = entry
        }
        return results
    }

    /// Limit disk access at the source, before reading either agent's index or quota history.
    public func scan(now: Date = Date(), agents: Set<Agent> = Set(Agent.allCases),
                     prices: APIPriceCatalog = .bundled) async -> Library {
        await load(now: now, agents: agents, prices: prices)
    }

    /// The command-line index only needs registered folders, placements and
    /// session metadata. Leave the metering cache intact for the next scan.
    public func catalog(now: Date = Date(), agents: Set<Agent> = Set(Agent.allCases)) async -> Library {
        await load(now: now, agents: agents, prices: nil)
    }

    private func load(now: Date, agents: Set<Agent>, prices: APIPriceCatalog?) async -> Library {
        let includeUsage = prices != nil
        let calendar = Calendar.current
        let since = TokenActivity.lastSevenDays(through: now, calendar: calendar)[0]
        let priceWindow = APIEstimate.period(through: now, calendar: calendar)
        // A provider's weekly quota can still be active before our first local midnight.
        let quotaSince = now.addingTimeInterval(-7 * 86400)
        // A live weekly report can predate the index by up to an hour.
        let coverageStart = quotaSince.addingTimeInterval(-3600)
        let historyStart = now.addingTimeInterval(-183 * 86400)
        let cacheRetention = now.addingTimeInterval(-TimeInterval(TokenActivity.historyWeeks) * 7 * 86400)
        let codexDir = codex, antigravityDir = antigravity, quotaFile = quotaHistory
        async let codexScan = Task.detached(priority: .utility) {
            agents.contains(.codex) ? CodexSource.index(at: codexDir) : SourceIndex()
        }.value
        async let antigravityScan = Task.detached(priority: .utility) { [mirrorChoices] in
            agents.contains(.antigravity)
                ? AntigravitySource.index(at: antigravityDir, reusing: mirrorChoices) : (SourceIndex(), [:])
        }.value
        async let antigravityQuotas = Task.detached(priority: .utility) {
            includeUsage && agents.contains(.antigravity) ? QuotaHistory.read(quotaFile, through: now) : []
        }.value
        let (antigravityIndex, choices) = await antigravityScan
        mirrorChoices = choices
        let indexes: [Agent: SourceIndex] = [.codex: await codexScan, .antigravity: antigravityIndex]
        let loadedAGQuotas = await antigravityQuotas

        var library = Library(refreshed: now), registered: [String: Set<Agent>] = [:]
        library.priceEdition = prices?.edition
        var retained: Set<URL> = []
        for agent in Agent.allCases where agents.contains(agent) {
            guard let index = indexes[agent] else { continue }
            library.originalNames[agent] = index.projectNames
            if agent == .codex { library.codexProjectIDs = index.projectIDs }
            for path in index.registered { registered[path, default: []].insert(agent) }
            guard let prices else {
                library.sessions += index.sessions.filter {
                    agent != .antigravity || FileManager.default.fileExists(atPath: $0.sourceFile.path)
                        || FileManager.default.fileExists(atPath: $0.meteringFile.path)
                }
                continue
            }
            var profile = Profile(), seen: Set<String> = [], priced: [String: Int] = [:]
            profile.available = index.available
            profile.usageIndexIncomplete = index.usageIndexIncomplete
            profile.issues = index.issues
            var combined = Metering()
            var missingRecent = 0
            var sessionSummaries: [SessionUsageSummary] = []
            var breakdown = TokenBreakdown()
            var modelTokens: [String: Int] = [:]
            var hours = HourlyTokens(through: now, calendar: calendar)
            func addWeek(_ event: UsageEvent) {
                combined.events.append(event)
                hours.add(event)
                if let i = event.inputTokens, let c = event.cachedTokens, let o = event.outputTokens,
                   i + c + o == event.tokens {
                    breakdown.input += i
                    breakdown.cached += c
                    breakdown.output += o
                }
                if let model = event.model, !model.isEmpty {
                    modelTokens[model, default: 0] += event.tokens
                }
            }
            var active = Set<String>()
            var leadIn: [UsageEvent] = []
            let records = await readings(index.sessions[...], quotaSince: quotaSince) { session, lastWrite in
                if lastWrite >= priceWindow.lowerBound { return .usage }
                return agent == .antigravity && session.updated >= historyStart ? .creation : nil
            }
            for (original, record) in zip(index.sessions, records) {
                var session = original
                let file = session.meteringFile
                guard let stamp = record.stamp else {
                    if session.updated >= priceWindow.lowerBound {
                        if session.updated >= since { missingRecent += 1 }
                        profile.markIncompleteUsage(from: session.created ?? session.updated, through: session.updated)
                    }
                    // Desktop and CLI summaries can outlive both copies of the transcript.
                    // Body selection already checked the mirror. Keep only the gap for the calendar.
                    if agent == .antigravity, !FileManager.default.fileExists(atPath: session.sourceFile.path) {
                        profile.missingTranscriptDates.append(session.updated)
                        continue
                    }
                    library.sessions.append(session)
                    continue
                }
                // The rollout or SQLite WAL can receive new usage before the session index catches up.
                let lastEvidence = min(now, max(session.updated, stamp.lastWrite))
                let inPriceWindow = lastEvidence >= priceWindow.lowerBound
                if !inPriceWindow || record.entry?.meter?.events.isEmpty == false { active.insert(session.uuid) }
                if session.updated >= cacheRetention, cache[file] != nil { retained.insert(file) }
                if let entry = record.entry {
                    if entry.historySaveFailed { profile.historySaveFailed = true }
                    profile.retainedEvents.append(contentsOf: entry.retained)
                    retained.insert(file)
                    session.created = entry.created
                    // The seven-day sample interval only governs calibration.
                    // Keep the latest complete report already read, including
                    // explicit clears, with its original observation time.
                    if agent == .codex, let meter = entry.meter, let observed = meter.latestQuotaReport, observed <= now {
                        combined.recordQuotas(meter.quotas.values.filter { $0.observed == observed }, observed: observed)
                    }
                    if inPriceWindow, let meter = entry.meter {
                        if agent == .codex {
                            profile.quotaChanges.append(contentsOf: meter.quotaChanges.lazy.filter {
                                $0.observed >= quotaSince && $0.observed <= now
                            })
                        }
                        if meter.invalidUsage == true {
                            profile.markIncompleteUsage(from: session.created, through: lastEvidence)
                            profile.issues.append("Some session files could not be read.")
                        }
                        var sessionTotal = 0, sessionTurns = 0
                        let sessionID = session.id
                        for event in meter.events where priceWindow.contains(event.date) {
                            // Copies can straddle the weekly cutoff. Deduplicate each window independently.
                            var reading = SessionTokenReading(sessionID: sessionID, date: event.date, tokens: event.tokens)
                            if let key = event.requestID, let slot = priced[key] {
                                // If a duplicate spans the seven-day boundary, show the same
                                // session as the weekly usage view without counting both copies.
                                if event.date >= since && profile.readings[slot].date < since {
                                    reading.dollars = profile.readings[slot].dollars
                                    profile.readings[slot] = reading
                                }
                            } else {
                                if let key = event.requestID { priced[key] = profile.readings.count }
                                reading.dollars = profile.apiEstimate.add(event, prices: prices)
                                profile.readings.append(reading)
                                if event.date >= coverageStart && event.date < since { leadIn.append(event) }
                            }
                            guard event.date >= since else { continue }
                            if let key = event.requestID, !seen.insert(key).inserted { continue }
                            addWeek(event)
                            sessionTotal += event.tokens
                            sessionTurns += 1
                        }
                        if sessionTotal > 0 {
                            sessionSummaries.append(SessionUsageSummary(sessionID: session.id, tokens: sessionTotal, turns: sessionTurns))
                            profile.projectTokens[UsageProject(session), default: 0] += sessionTotal
                        }
                        if lastEvidence >= since { combined.unattributed += meter.unattributed }
                        if meter.unattributed > 0 { profile.markIncompleteUsage(from: session.created, through: lastEvidence) }
                    }
                } else if inPriceWindow {
                    if lastEvidence >= since { missingRecent += 1 }
                    profile.markIncompleteUsage(from: session.created ?? session.updated, through: lastEvidence)
                }
                library.sessions.append(session)
            }
            if let history = histories[agent]?.retained(excluding: active, cache: activityFiles) {
                if history.incomplete { profile.usageIndexIncomplete = true }
                profile.retainedEvents.append(contentsOf: history.events)
                // Native rows win. A copied request can still occur under a
                // different UUID, or in two formerly independent mirrors.
                var added = Set<String>()
                for event in profile.retainedEvents where priceWindow.contains(event.date) {
                    if let id = event.requestID, priced[id] != nil || !added.insert(id).inserted { continue }
                    profile.apiEstimate.addRetained(event, prices: prices)
                    if event.date >= coverageStart && event.date < since { leadIn.append(event) }
                    guard event.date >= since else { continue }
                    addWeek(event)
                    profile.projectTokens[.unidentified, default: 0] += event.tokens
                }
            }
            if missingRecent > 0 { profile.issues.append("Missing local usage files for \(missingRecent) recent sessions.") }
            profile.issues = Array(Set(profile.issues)).sorted()
            profile.quotaLeadIn = leadIn.filter { event in
                event.requestID.map { !seen.contains($0) } ?? true
            }.sorted { $0.date < $1.date }
            profile.events = combined.events.sorted { $0.date < $1.date }
            profile.quotas = agent == .codex ? Array(combined.quotas.values) : loadedAGQuotas
            if agent == .codex { profile.quotaReportDate = combined.latestQuotaReport }
            profile.unattributed = combined.unattributed
            profile.sessions = library.sessions.lazy.filter { $0.agent == agent && !$0.isChild }.count
            profile.topSessions = Array(sessionSummaries.sorted { $0.tokens > $1.tokens }.prefix(5))
            profile.breakdown = breakdown
            profile.modelTokens = modelTokens
            profile.hourlyTokens = hours.week
            profile.todayHourlyTokens = hours.today
            profile.usageSchedule = UsageSchedule(profile: profile, through: now, calendar: calendar)
            library.profiles[agent] = profile
        }
        if includeUsage { cache = cache.filter { retained.contains($0.key) } }
        library.sessions.sort { $0.updated == $1.updated ? $0.id < $1.id : $0.updated > $1.updated }
        library.projects = groupProjects(library.sessions, registered: registered)
        return library
    }

    public func tokenActivity(for agent: Agent, in library: Library, calendar: Calendar = .current,
                              progress: @Sendable (TokenActivity) async -> Void = { _ in }) async -> TokenActivity {
        let sessions = library.sessions.filter { $0.agent == agent }
        let missingDates = library.profiles[agent]?.missingTranscriptDates ?? []
        let earliest = (sessions.map { $0.created ?? $0.updated } + missingDates).lazy
            .filter { $0.timeIntervalSince1970 > 0 }.min()
        var result = TokenActivity(asOf: library.refreshed, calendar: calendar, earliestRecord: earliest)
        for date in missingDates { result.markIncomplete(from: date, through: date) }
        if library.profiles[agent]?.available != true || library.profiles[agent]?.usageIndexIncomplete == true {
            result.markIncomplete(from: nil, through: result.today)
        }
        var seen: Set<String> = []
        var lastReport = ContinuousClock.now
        // Small batches keep progress and cancellation responsive for large archives.
        for start in stride(from: 0, to: sessions.count, by: 16) {
            if Task.isCancelled { return result }
            let end = min(start + 16, sessions.count)
            let batch = sessions[start..<end]
            let records = await readings(batch, reconcileHistory: library.profiles[agent]?.retainedEvents.isEmpty == false) {
                _, _ in .activity
            }
            for (session, record) in zip(batch, records) {
                let lastWrite = max(session.updated, record.stamp?.lastWrite ?? .distantPast)
                let lastEvidence = min(library.refreshed, lastWrite)
                if let meter = record.entry?.meter {
                    result.add(meter.events, seen: &seen)
                    if meter.unattributed > 0 || meter.invalidUsage == true {
                        result.markIncomplete(from: session.created, through: lastEvidence)
                    }
                } else {
                    result.markIncomplete(from: session.created ?? session.updated, through: lastEvidence)
                }
            }
            if end < sessions.count, records.contains(where: \.read), lastReport.duration(to: .now) >= .milliseconds(400) {
                result.remaining(through: sessions[end].updated)
                await progress(result)
                lastReport = .now
            }
        }
        if let retained = library.profiles[agent]?.retainedEvents {
            result.add(retained, seen: &seen)
        }
        result.remaining(through: nil)
        return result
    }

    public static func messages(for session: Session) throws -> [Message] {
        switch session.agent {
        case .codex: return try CodexSource.messages(in: session)
        case .antigravity: return try AntigravitySource.messages(in: session)
        }
    }
}


/// Both views use the same deduplicated stream and the same local calendar
/// as the overview. Midnight is inclusive, even when the UTC date differs.
struct HourlyTokens {
    private let calendar: Calendar
    private let start: Date
    private let end: Date
    private var cached: (range: DateInterval, hour: Int)?
    private(set) var week = Array(repeating: 0, count: 24)
    private(set) var today = Array(repeating: 0, count: 24)

    init(through now: Date, calendar: Calendar) {
        self.calendar = calendar
        start = calendar.startOfDay(for: now)
        end = now
    }

    /// LocalIndex already restricts the input to the seven-day reporting window.
    mutating func add(_ event: UsageEvent) {
        guard event.date <= end else { return }
        let hour: Int
        if let cached, event.date >= cached.range.start, event.date < cached.range.end {
            hour = cached.hour
        } else {
            hour = calendar.component(.hour, from: event.date)
            cached = calendar.dateInterval(of: .hour, for: event.date).map { ($0, hour) }
        }
        guard week.indices.contains(hour) else { return }
        week[hour] += event.tokens
        if event.date >= start { today[hour] += event.tokens }
    }
}
