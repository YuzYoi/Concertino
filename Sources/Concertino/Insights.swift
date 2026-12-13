import Foundation
import ConcertinoCore

enum InsightTab: String, CaseIterable { case timeline = "Timeline", projects = "Projects", weekly = "Weekly review" }

/// Only summaries from checks that were actually run are shown. Website, load and
/// routing results live in this process. VPS results use the existing server history.
struct NetworkMoment: Identifiable, Sendable {
    enum Kind: Sendable {
        case sites(failed: Int, slow: Int)
        case load(down: Bool, up: Bool)
        case switched, restored
        case server(name: String, loss: Double?)
    }
    let date: Date
    let kind: Kind
    let id: String

    init(_ kind: Kind, at date: Date, id: String = UUID().uuidString) {
        self.kind = kind
        self.date = date
        self.id = id
    }
}

struct NetworkJournal {
    private(set) var entries: [NetworkMoment] = []

    mutating func add(_ kind: NetworkMoment.Kind, at date: Date = Date()) {
        entries = Array(entries.suffix(47))
        entries.append(NetworkMoment(kind, at: date))
    }

    mutating func record(_ reports: [String: SiteReport], at date: Date) {
        let failed = reports.values.filter { $0.finding == .failed }.count
        let slow = reports.values.filter { ![.failed, .normal].contains($0.finding) }.count
        if failed + slow > 0 { add(.sites(failed: failed, slow: slow), at: date) }
    }
}

struct ProjectInsight: Identifiable, Sendable {
    let id: UsageProject
    var tokens = 0
    var byAgent: [Agent: Int] = [:]
    var sessions = Set<String>()
    var days = Set<Date>()
    var handoffs = 0
    var lastActivity = Date.distantPast
}

struct InsightPeriod: Sendable {
    let dates: [Date]
    var incomplete = false
    var tokens = 0
    var daily: [Date: Int] = [:]
    var sessions = Set<String>()
    var groups: [UsageProject: ProjectInsight] = [:]
    var projects: [ProjectInsight] {
        groups.values.sorted {
            if $0.tokens != $1.tokens { return $0.tokens > $1.tokens }
            if $0.lastActivity != $1.lastActivity { return $0.lastActivity > $1.lastActivity }
            return ($0.id.path ?? "") < ($1.id.path ?? "")
        }
    }
    var peak: Date? { dates.filter { daily[$0] != nil }.max { daily[$0, default: 0] < daily[$1, default: 0] } }

    mutating func record(_ entry: SessionTokenReading, project: UsageProject, agent: Agent, day: Date) {
        tokens += entry.tokens
        daily[day, default: 0] += entry.tokens
        sessions.insert(entry.sessionID)
        groups[project, default: ProjectInsight(id: project)].tokens += entry.tokens
        groups[project]?.byAgent[agent, default: 0] += entry.tokens
        groups[project]?.sessions.insert(entry.sessionID)
        groups[project]?.days.insert(day)
        if let last = groups[project]?.lastActivity, entry.date > last { groups[project]?.lastActivity = entry.date }
    }
}

struct InsightEvent: Identifiable, Sendable {
    enum Detail: Sendable {
        case usage(id: String, agent: Agent, tokens: Int)
        case updated(id: String, agent: Agent)
        case handoff(from: Agent, to: Agent, phase: AgentLoopRecord.Phase, session: String?)
        case network(NetworkMoment.Kind)
    }
    let id: String
    let time: Date
    let project: UsageProject?
    let detail: Detail
}

/// Group activity once per library revision, away from SwiftUI's layout passes.
struct Insights: Sendable {
    static let historyLimit = 500
    let asOf: Date
    var week, month: InsightPeriod
    let previous: ClosedRange<Date>
    private(set) var previousTokens: Int?
    private(set) var byDay: [Date: [InsightEvent]] = [:]
    private(set) var handoffs = 0
    private(set) var completed = 0
    let limitedHistory: Bool

    init(library: Library, agents: Set<Agent>, loops: [AgentLoopRecord], calendar: Calendar = .current) {
        let now = library.refreshed
        asOf = now
        let today = calendar.startOfDay(for: now)
        let days = (-29...0).map { offset in
            calendar.startOfDay(for: calendar.date(byAdding: .day, value: offset, to: today) ?? today)
        }
        let weekDays = Array(days.suffix(7))
        let start = weekDays[0]
        let priorEnd = calendar.date(byAdding: .day, value: -7, to: now) ?? start
        let priorStart = calendar.date(byAdding: .day, value: -13, to: today) ?? priorEnd
        previous = calendar.startOfDay(for: priorStart)...priorEnd
        week = InsightPeriod(dates: weekDays)
        month = InsightPeriod(dates: days)
        limitedHistory = agents.count > 1 && loops.count > Self.historyLimit
        let sessions = Dictionary(library.sessions.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var priorTotal = 0, priorIncomplete = false
        struct Block: Hashable { let session: String, hour: Date }
        struct Activity { let project: UsageProject, agent: Agent; var time: Date, tokens: Int }
        var blocks: [Block: Activity] = [:]
        var lastHour: DateInterval?, day = today
        for agent in agents {
            guard let profile = library.profiles[agent] else {
                week.incomplete = true
                month.incomplete = true
                priorIncomplete = true
                continue
            }
            if profile.hasIncompleteUsage(since: days[0], through: now, includingStart: true) { month.incomplete = true }
            if profile.hasIncompleteUsage(since: start, through: now, includingStart: true) { week.incomplete = true }
            if profile.hasIncompleteUsage(since: previous.lowerBound, through: priorEnd, includingStart: true) { priorIncomplete = true }
            for entry in profile.readings where entry.tokens > 0 && entry.date >= days[0] && entry.date <= now {
                // Cache the current hour without folding together repeated hours at a DST change.
                if lastHour.map({ entry.date < $0.start || entry.date >= $0.end }) ?? true {
                    lastHour = calendar.dateInterval(of: .hour, for: entry.date)
                    day = calendar.startOfDay(for: entry.date)
                }
                let project = sessions[entry.sessionID].map(UsageProject.init) ?? .unidentified
                month.record(entry, project: project, agent: agent, day: day)
                if previous.contains(entry.date) { priorTotal += entry.tokens }
                guard day >= start else { continue }
                week.record(entry, project: project, agent: agent, day: day)
                let key = Block(session: entry.sessionID, hour: lastHour?.start ?? entry.date)
                var value = blocks[key] ?? Activity(project: project, agent: agent, time: entry.date, tokens: 0)
                value.time = max(value.time, entry.date)
                value.tokens += entry.tokens
                blocks[key] = value
            }
        }
        previousTokens = !priorIncomplete && !week.incomplete && priorTotal > 0 ? priorTotal : nil
        var covered: [String: Set<Date>] = [:]
        for (key, value) in blocks {
            let day = calendar.startOfDay(for: value.time)
            covered[key.session, default: []].insert(day)
            byDay[day, default: []].append(InsightEvent(
                id: "\(key.session)-\(key.hour.timeIntervalSince1970)", time: value.time, project: value.project,
                detail: .usage(id: key.session, agent: value.agent, tokens: value.tokens)))
        }
        // An updated transcript without usage is a navigation cue, never a zero-token measurement.
        for session in sessions.values where agents.contains(session.agent) && session.updated >= start &&
            session.updated <= now && !session.archived && !session.isChild {
            let day = calendar.startOfDay(for: session.updated)
            if covered[session.id]?.contains(day) != true {
                byDay[day, default: []].append(InsightEvent(id: session.id, time: session.updated, project: UsageProject(session),
                                                         detail: .updated(id: session.id, agent: session.agent)))
            }
        }
        guard agents.count > 1 else { return }
        var seen = Set<String>()
        for record in loops.prefix(Self.historyLimit) where record.startedAt >= days[0] && record.startedAt <= now {
            guard seen.insert(record.id).inserted else { continue }
            let target = record.targetURI.flatMap(URL.init(string:)).flatMap(Session.id(from:))
            let caller = URL(string: record.callerURI).flatMap(Session.id(from:))
            let session = [target, caller].compactMap { $0.flatMap { sessions[$0] } }.first
            let project = record.projectPath.map(UsageProject.project) ?? session.map(UsageProject.init)
            if let project { month.groups[project]?.handoffs += 1 }
            guard record.startedAt >= start else { continue }
            handoffs += 1
            if record.phase == .completed { completed += 1 }
            if let project { week.groups[project]?.handoffs += 1 }
            let day = calendar.startOfDay(for: record.startedAt)
            byDay[day, default: []].append(InsightEvent(
                id: "handoff-" + record.id, time: record.startedAt, project: project,
                detail: .handoff(from: record.direction.sourceAgent, to: record.direction.targetAgent,
                                 phase: record.phase, session: session?.id)))
        }
    }

    func events(on day: Date, network: [NetworkMoment], calendar: Calendar = .current) -> [InsightEvent] {
        let checks = network.filter { calendar.isDate($0.date, inSameDayAs: day) }.map {
            InsightEvent(id: "test-" + $0.id, time: $0.date, project: nil, detail: .network($0.kind))
        }
        return ((byDay[day] ?? []) + checks).sorted {
            $0.time == $1.time ? $0.id < $1.id : $0.time > $1.time
        }
    }
}
