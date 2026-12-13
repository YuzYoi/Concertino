import Foundation
import ConcertinoCore

enum InsightTab: String, CaseIterable { case timeline = "Timeline", weekly = "Weekly review" }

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

/// The optional Overview card needs only today's session counts. It never reads a transcript or the handoff log.
struct SessionRhythm: Sendable {
    let day: Date
    let hours: [Int]
    let count: Int

    init(_ library: Library, agents: Set<Agent>, calendar: Calendar = .current) {
        let now = library.refreshed
        let start = calendar.startOfDay(for: now)
        day = start
        var buckets = Array(repeating: Set<String>(), count: 24)
        var sessions = Set<String>()
        for agent in agents {
            guard let profile = library.profiles[agent] else { continue }
            for entry in profile.readings where entry.tokens > 0 && entry.date >= start && entry.date <= now {
                buckets[calendar.component(.hour, from: entry.date)].insert(entry.sessionID)
                sessions.insert(entry.sessionID)
            }
        }
        hours = buckets.map(\.count)
        count = sessions.count
    }
}

struct InsightEvent: Identifiable, Sendable {
    struct Activity: Sendable {
        let sessionID: String
        let agent: Agent
        let start: Date
        var reply: SessionReply?
        var tokens = 0
        var dollars: Double?
        var unpriced = false
        mutating func add(_ reading: SessionTokenReading) {
            tokens += reading.tokens
            if let cost = reading.dollars { dollars = (dollars ?? 0) + cost }
            else { unpriced = true }
        }
    }

    enum Detail: Sendable {
        case session(Activity)
        case handoff(from: Agent, to: Agent, phase: AgentLoopRecord.Phase, session: String?)
        case network(NetworkMoment.Kind)
    }
    let id: String
    let time: Date
    let project: UsageProject?
    let detail: Detail
}

struct WeeklyResult: Identifiable, Sendable {
    let reply: SessionReply
    let project: UsageProject
    let agent: Agent
    var id: String { reply.id }
}

enum TimelineFilter: String, CaseIterable {
    case all = "All events", sessions = "Sessions", handoffs = "Handoffs", network = "Network"

    func includes(_ event: InsightEvent) -> Bool {
        switch event.detail {
        case .session: self == .all || self == .sessions
        case .handoff: self == .all || self == .handoffs
        case .network: self == .all || self == .network
        }
    }
}

/// A continuous stretch of work is one entry. The amounts belong to all
/// readings in the stretch, independently of which message is shown.
struct Insights: Sendable {
    static let historyLimit = 500
    static let activityGap: TimeInterval = 20 * 60
    let asOf: Date
    let agents: Set<Agent>
    let dates: [Date]
    let limitedHistory: Bool
    private(set) var byDay: [Date: [InsightEvent]] = [:]
    private(set) var projects: [UsageProject] = []
    private(set) var outcomes: [WeeklyResult] = []

    init(library: Library, agents: Set<Agent>, loops: [AgentLoopRecord],
         replies: [SessionReply] = [], calendar: Calendar = .current) {
        let now = library.refreshed
        self.agents = agents
        asOf = now
        let days = TokenActivity.lastSevenDays(through: now, calendar: calendar)
        dates = days
        let period = days[0]...now
        limitedHistory = agents.count > 1 && loops.count > Self.historyLimit
        let sessions = Dictionary(library.sessions.lazy.filter { agents.contains($0.agent) && SessionFilter().matches($0) }
            .map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        struct SessionDay: Hashable { let id: String, day: Date }
        struct Moment {
            let date: Date
            enum Source {
                case reading(SessionTokenReading)
                case reply(Int)
                case updated
            }
            let source: Source
        }
        var groups = [SessionDay: [Moment]]()
        func key(_ id: String, _ date: Date) -> SessionDay {
            // Callers have already excluded anything outside the seven local days.
            SessionDay(id: id, day: days.last(where: { $0 <= date }) ?? days[0])
        }
        for agent in agents {
            guard let profile = library.profiles[agent] else { continue }
            for reading in profile.readings where reading.tokens > 0 && period.contains(reading.date) {
                guard sessions[reading.sessionID]?.agent == agent else { continue }
                groups[key(reading.sessionID, reading.date), default: []].append(
                    Moment(date: reading.date, source: .reading(reading)))
            }
        }
        struct ResultKey: Hashable { let project: UsageProject, text: String }
        var seen = Set<ResultKey>()
        // Keep every distinct completed result in the review, even when the
        // timeline only needs one excerpt for a session's whole stretch.
        for index in replies.indices.sorted(by: {
            let a = replies[$0], b = replies[$1]
            return a.date == b.date ? a.id < b.id : a.date > b.date
        }) {
            let reply = replies[index]
            guard period.contains(reply.date), let session = sessions[reply.sessionID] else { continue }
            groups[key(session.id, reply.date), default: []].append(Moment(date: reply.date, source: .reply(index)))
            if reply.isOutcome {
                let project = UsageProject(session)
                let key = ResultKey(project: project, text: reply.preview.lowercased())
                if seen.insert(key).inserted { outcomes.append(WeeklyResult(reply: reply, project: project, agent: session.agent)) }
            }
        }
        for session in sessions.values where period.contains(session.updated) {
            let bucket = key(session.id, session.updated)
            if groups[bucket] == nil {
                groups[bucket] = [Moment(date: session.updated, source: .updated)]
            }
        }

        // Group independently so interleaving another session cannot split a
        // run. Split a clock change too, to avoid displaying reversed times.
        let transition = calendar.timeZone.nextDaylightSavingTimeTransition(after: days[0])
        for (bucket, moments) in groups {
            guard let session = sessions[bucket.id] else { continue }
            let sorted = moments.sorted { $0.date < $1.date }
            var index = 0
            while index < sorted.count {
                var latest = sorted[index].date
                var activity = InsightEvent.Activity(sessionID: session.id, agent: session.agent, start: latest)
                while index < sorted.count {
                    let moment = sorted[index]
                    if moment.date.timeIntervalSince(latest) > Self.activityGap { break }
                    if let transition, latest < transition && moment.date >= transition { break }
                    switch moment.source {
                    case .reading(let reading): activity.add(reading)
                    case .reply(let slot):
                        let reply = replies[slot]
                        // New work can follow a completed turn in the same
                        // session. Prefer the final if the timestamps tie.
                        if reply.date != activity.reply?.date || !reply.isProgress { activity.reply = reply }
                    case .updated: break
                    }
                    latest = moment.date
                    index += 1
                }
                byDay[bucket.day, default: []].append(InsightEvent(id: "\(session.id)/\(activity.start.timeIntervalSince1970)",
                    time: latest, project: UsageProject(session), detail: .session(activity)))
            }
        }

        if agents.count > 1 {
            var receipts = Set<String>()
            for record in loops.prefix(Self.historyLimit) where period.contains(record.startedAt) {
                guard receipts.insert(record.id).inserted else { continue }
                let target = record.targetURI.flatMap(URL.init(string:)).flatMap(Session.id(from:))
                let caller = URL(string: record.callerURI).flatMap(Session.id(from:))
                let session = [target, caller].compactMap { $0.flatMap { sessions[$0] } }.first
                let project = record.projectPath.map(UsageProject.project) ?? session.map(UsageProject.init)
                let day = calendar.startOfDay(for: record.startedAt)
                byDay[day, default: []].append(InsightEvent(id: "handoff-" + record.id, time: record.startedAt, project: project,
                    detail: .handoff(from: record.direction.sourceAgent, to: record.direction.targetAgent,
                                     phase: record.phase, session: session?.id)))
            }
        }
        var known = Set<UsageProject>()
        for day in days.reversed() {
            byDay[day]?.sort(by: Self.newer)
            for event in byDay[day] ?? [] {
                if let project = event.project, known.insert(project).inserted { projects.append(project) }
            }
        }
    }

    private static func newer(_ a: InsightEvent, _ b: InsightEvent) -> Bool {
        a.time == b.time ? a.id < b.id : a.time > b.time
    }

    func events(on day: Date, network: [NetworkMoment], project: UsageProject? = nil,
                filter: TimelineFilter = .all, calendar: Calendar = .current) -> [InsightEvent] {
        var entries = (byDay[day] ?? []).filter { (project == nil || project == $0.project) && filter.includes($0) }
        if project == nil && (filter == .all || filter == .network) {
            for check in network where calendar.isDate(check.date, inSameDayAs: day) {
                entries.append(InsightEvent(id: "test-" + check.id, time: check.date, project: nil, detail: .network(check.kind)))
            }
            if !network.isEmpty { entries.sort(by: Self.newer) }
        }
        return entries
    }
}
