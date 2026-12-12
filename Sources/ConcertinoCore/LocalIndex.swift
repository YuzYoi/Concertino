import Foundation

struct UsageFileStamp: Codable, Equatable, Sendable {
    let file: Date
    let size: Int
    let wal: Date?
    let walSize: Int?
    var lastWrite: Date { max(file, wal ?? .distantPast) }

    init?(_ url: URL) {
        let url = url.resolvingSymlinksInPath()
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        var fileURL = url
        fileURL.removeAllCachedResourceValues()
        guard let values = try? fileURL.resourceValues(forKeys: keys),
              let date = values.contentModificationDate, let bytes = values.fileSize else { return nil }
        file = date
        size = bytes
        let sidecar = URL(fileURLWithPath: url.path + "-wal")
        let walValues = url.pathExtension == "db" ? try? sidecar.resourceValues(forKeys: keys) : nil
        wal = walValues?.contentModificationDate
        walSize = walValues?.fileSize
    }
}

public actor LocalIndex {
    private struct Entry {
        let stamp: UsageFileStamp
        let meter: Metering?
        let created: Date?
        var activityOnly = false

        func matches(_ stamp: UsageFileStamp, for session: Session) -> Bool {
            self.stamp == stamp && (session.agent != .codex || created == session.created)
        }
    }
    private var cache: [URL: Entry] = [:]
    private let codex: URL
    private let antigravity: URL
    private let quotaHistory: URL
    private let activityFiles: ActivityFileCache

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser, codexHome: URL? = nil,
                activityCacheDirectory: URL? = nil) {
        codex = codexHome ?? home.appendingPathComponent(".codex")
        antigravity = home.appendingPathComponent(".gemini/antigravity")
        quotaHistory = home.appendingPathComponent("Library/Application Support/com.steipete.codexbar/history/antigravity.json")
        activityFiles = ActivityFileCache(directory: activityCacheDirectory)
    }

    public func scan(now: Date = Date()) async -> Library {
        let since = now.addingTimeInterval(-7 * 86400)
        let historyStart = now.addingTimeInterval(-183 * 86400)
        let cacheRetention = now.addingTimeInterval(-TimeInterval(TokenActivity.historyWeeks) * 7 * 86400)
        let codexDir = codex, antigravityDir = antigravity, quotaFile = quotaHistory
        async let codexScan = Task.detached(priority: .utility) { CodexSource.index(at: codexDir) }.value
        async let antigravityScan = Task.detached(priority: .utility) { AntigravitySource.index(at: antigravityDir) }.value
        async let antigravityQuotas = Task.detached(priority: .utility) { QuotaHistory.read(quotaFile, through: now) }.value
        let indexes: [Agent: SourceIndex] = [.codex: await codexScan, .antigravity: await antigravityScan]
        let loadedAGQuotas = await antigravityQuotas

        var library = Library(refreshed: now), registered: [String: Set<Agent>] = [:]
        var retained: Set<URL> = []
        for agent in Agent.allCases {
            guard let index = indexes[agent] else { continue }
            for path in index.registered { registered[path, default: []].insert(agent) }
            var profile = Profile(), seen: Set<String> = []
            profile.available = index.available
            profile.usageIndexIncomplete = index.usageIndexIncomplete
            profile.issues = index.issues
            var combined = Metering()
            var missingRecent = 0
            var sessionSummaries: [SessionUsageSummary] = []
            var breakdown = TokenBreakdown()
            var modelTokens: [String: Int] = [:]
            var hourlyTokens = Array(repeating: 0, count: 24)
            let calendar = Calendar.current
            for var session in index.sessions {
                let file = session.meteringFile
                guard let stamp = UsageFileStamp(file) else {
                    if session.updated >= since {
                        missingRecent += 1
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
                let recent = lastEvidence >= since
                if session.updated >= cacheRetention, cache[file] != nil { retained.insert(file) }
                if recent || (agent == .antigravity && session.updated >= historyStart) {
                    retained.insert(file)
                    do {
                        let entry: Entry
                        if let old = cache[file], old.matches(stamp, for: session),
                           !recent || (old.meter != nil && !old.activityOnly) { entry = old }
                        else {
                            // A cold scan may decode many large logs before this
                            // task yields. Release Foundation temporaries per file.
                            entry = try autoreleasepool {
                                switch agent {
                                case .codex:
                                    let meter = try activityFiles.read(session, stamp: stamp)
                                    return Entry(stamp: stamp, meter: meter, created: session.created)
                                case .antigravity:
                                    let db = try ReadDatabase(file)
                                    let meter = recent ? try AntigravitySource.usage(in: db, includingModels: true) : nil
                                    return Entry(stamp: stamp, meter: meter, created: try AntigravitySource.created(in: db))
                                }
                            }
                            if UsageFileStamp(file) == stamp { cache[file] = entry }
                        }
                        session.created = entry.created
                        if recent, let meter = entry.meter {
                            var sessionTotal = 0, sessionTurns = 0
                            for event in meter.events where event.date > since && event.date <= now {
                                if let key = event.requestID, !seen.insert(key).inserted { continue }
                                combined.events.append(event)
                                profile.apiEstimate.add(event)
                                sessionTotal += event.tokens
                                sessionTurns += 1
                                let hour = calendar.component(.hour, from: event.date)
                                if hourlyTokens.indices.contains(hour) { hourlyTokens[hour] += event.tokens }
                                if let i = event.inputTokens, let c = event.cachedTokens, let o = event.outputTokens {
                                    breakdown.input += i
                                    breakdown.cached += c
                                    breakdown.output += o
                                }
                                if let model = event.model, !model.isEmpty {
                                    modelTokens[model, default: 0] += event.tokens
                                }
                            }
                            if sessionTotal > 0 {
                                sessionSummaries.append(SessionUsageSummary(sessionID: session.id, tokens: sessionTotal, turns: sessionTurns))
                                profile.projectTokens[UsageProject(session), default: 0] += sessionTotal
                            }
                            if let observed = meter.latestQuotaReport, observed <= now, session.updated >= since || observed >= since {
                                combined.recordQuotas(meter.quotas.values.filter { $0.observed == observed }, observed: observed)
                            }
                            combined.unattributed += meter.unattributed
                            if meter.unattributed > 0 { profile.markIncompleteUsage(from: session.created, through: lastEvidence) }
                        }
                    } catch {
                        if recent {
                            missingRecent += 1
                            profile.markIncompleteUsage(from: session.created ?? session.updated, through: lastEvidence)
                        }
                    }
                }
                library.sessions.append(session)
            }
            if missingRecent > 0 { profile.issues.append("Missing local usage files for \(missingRecent) recent sessions.") }
            profile.issues = Array(Set(profile.issues)).sorted()
            profile.events = combined.events.sorted { $0.date < $1.date }
            profile.quotas = agent == .codex ? Array(combined.quotas.values) : loadedAGQuotas
            if agent == .codex { profile.quotaReportDate = combined.latestQuotaReport }
            profile.unattributed = combined.unattributed
            profile.sessions = library.sessions.lazy.filter { $0.agent == agent && !$0.isChild }.count
            profile.topSessions = Array(sessionSummaries.sorted { $0.tokens > $1.tokens }.prefix(5))
            profile.breakdown = breakdown
            profile.modelTokens = modelTokens
            profile.hourlyTokens = hourlyTokens
            library.profiles[agent] = profile
        }
        cache = cache.filter { retained.contains($0.key) }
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
        for (i, session) in sessions.enumerated() {
            if Task.isCancelled { return result }
            let file = session.meteringFile
            let stamp = UsageFileStamp(file)
            let lastEvidence = min(library.refreshed, max(session.updated, stamp?.lastWrite ?? .distantPast))
            var hitDisk = false
            do {
                guard let stamp else { throw CocoaError(.fileNoSuchFile) }
                let meter: Metering
                let previous = cache[file]
                if let previous, previous.matches(stamp, for: session), let readings = previous.meter {
                    meter = readings
                } else {
                    hitDisk = true
                    let files = activityFiles
                    meter = try await Task.detached(priority: .utility) {
                        try files.read(session, stamp: stamp, activityOnly: true)
                    }.value
                    if UsageFileStamp(file) == stamp, cache[file]?.stamp == previous?.stamp, cache[file]?.created == previous?.created {
                        let created = session.agent == .antigravity ? (previous?.created ?? session.created) : session.created
                        // The calendar can reuse old totals even if the model metadata
                        // for recent estimates needs to be read again.
                        cache[file] = Entry(stamp: stamp, meter: meter, created: created, activityOnly: true)
                    }
                }
                result.add(meter.events, seen: &seen)
                if meter.unattributed > 0 { result.markIncomplete(from: session.created, through: lastEvidence) }
            } catch {
                result.markIncomplete(from: session.created ?? session.updated, through: lastEvidence)
            }
            if hitDisk, i + 1 < sessions.count, lastReport.duration(to: .now) >= .milliseconds(400) {
                result.remaining(through: sessions[i + 1].updated)
                await progress(result)
                lastReport = .now
            }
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
