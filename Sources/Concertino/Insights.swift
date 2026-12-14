import Foundation
import ConcertinoCore

enum InsightTab: String, CaseIterable { case timeline = "Timeline", weekly = "Weekly review" }

/// This preview uses the session index and short, assistant-written notes.
/// It never opens transcripts or looks up handoffs.
struct RecentWork: Identifiable, Sendable {
    let id: String
    let project: UsageProject
    let agent: Agent
    let date: Date
    let text: String

    static func latest(in sessions: [Session], agents: Set<Agent>, notes: [WorkSummary],
                       during period: ClosedRange<Date>) -> [Self] {
        let latestNotes = Dictionary(notes.lazy.filter { period.contains($0.date) }.map { ($0.sessionID, $0) },
                                     uniquingKeysWith: { $0.date >= $1.date ? $0 : $1 })
        let filter = SessionFilter()
        let candidates = sessions.compactMap { session -> (session: Session, date: Date)? in
            guard agents.contains(session.agent), filter.matches(session) else { return nil }
            let date = latestNotes[session.id]?.date ?? session.updated
            return period.contains(date) ? (session, date) : nil
        }.sorted { $0.date == $1.date ? $0.session.id < $1.session.id : $0.date > $1.date }
        // Check titles only until the two visible rows are filled.
        var rows: [Self] = []
        for (session, date) in candidates {
            guard let text = latestNotes[session.id]?.summary ?? SessionReply.meaningfulTitle(session.title) else { continue }
            let project = UsageProject(session)
            if let first = rows.first, first.id == session.id || (first.project == project && first.text == text) { continue }
            rows.append(Self(id: session.id, project: project, agent: session.agent, date: date, text: text))
            if rows.count == 2 { break }
        }
        return rows
    }
}

struct InsightEvent: Identifiable, Sendable {
    struct Activity: Sendable {
        let sessionID: String
        let agent: Agent
        let start: Date
        var reply: SessionReply?
        var handedOffBy: Agent?
    }

    enum Detail: Sendable {
        case session(Activity)
        case handoff(from: Agent, to: Agent, phase: AgentLoopRecord.Phase, session: String?)
        case network(NetworkMoment.Kind)
    }
    let id: String
    let time: Date
    let project: UsageProject?
    var detail: Detail
}

struct WeeklyResult: Identifiable, Sendable {
    let reply: SessionReply
    let project: UsageProject
    let agent: Agent
    var id: String { reply.id }
}

struct WeeklyProject: Identifiable, Sendable {
    let project: UsageProject
    let results: [WeeklyResult]
    var id: UsageProject { project }
}

enum TimelineFilter: String, CaseIterable {
    case all = "All events", sessions = "Sessions", handoffs = "Handoffs", network = "Network"

    func includes(_ event: InsightEvent) -> Bool {
        switch event.detail {
        case .session(let entry): self == .all || self == .sessions || (self == .handoffs && entry.handedOffBy != nil)
        case .handoff: self == .all || self == .handoffs
        case .network: self == .all || self == .network
        }
    }
}

/// A continuous stretch of work is one entry. Only the timestamps of activity
/// samples are needed to reconstruct stretches when there is no written reply.
struct Insights: Sendable {
    static let historyLimit = 500
    static let activityGap: TimeInterval = 20 * 60
    // Frequent usage samples shouldn't turn an entire workday into one entry.
    static let maximumStretch: TimeInterval = 90 * 60
    let asOf: Date
    let agents: Set<Agent>
    let dates: [Date]
    let limitedHistory: Bool
    private(set) var byDay: [Date: [InsightEvent]] = [:]
    private(set) var projects: [UsageProject] = []
    private(set) var week: [WeeklyProject] = []
    var outcomes: [WeeklyResult] { week.flatMap(\.results) }

    func weeklyProjects(matching selection: UsageProject?) -> [WeeklyProject] {
        guard let selection else { return week }
        return week.filter { $0.project == selection }
    }

    // The page title, date range and filters don't depend on disk reads.
    init(loadingAt date: Date, agents: Set<Agent>) {
        self.agents = agents
        asOf = date
        dates = TokenActivity.lastSevenDays(through: date)
        limitedHistory = false
    }

    init(library: Library, agents: Set<Agent>, loops: [AgentLoopRecord],
         replies: [SessionReply] = [], asOf snapshot: Date? = nil, calendar: Calendar = .current) {
        let now = snapshot ?? library.refreshed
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
            enum Source { case activity, reply(Int) }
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
                    Moment(date: reading.date, source: .activity))
            }
        }
        for (index, reply) in replies.enumerated() {
            guard period.contains(reply.date), let session = sessions[reply.sessionID] else { continue }
            groups[key(session.id, reply.date), default: []].append(Moment(date: reply.date, source: .reply(index)))
        }
        var candidates = [UsageProject: [Int]]()
        for session in sessions.values where period.contains(session.updated) {
            let bucket = key(session.id, session.updated)
            if groups[bucket] == nil {
                groups[bucket] = [Moment(date: session.updated, source: .activity)]
            }
        }

        // Group independently so interleaving another session cannot split a
        // run. Split a clock change too, to avoid displaying reversed times.
        let transition = calendar.timeZone.nextDaylightSavingTimeTransition(after: days[0])
        for (bucket, moments) in groups {
            guard let session = sessions[bucket.id] else { continue }
            let project = UsageProject(session)
            let sorted = moments.sorted { $0.date < $1.date }
            var index = 0
            while index < sorted.count {
                var latest = sorted[index].date
                var activity = InsightEvent.Activity(sessionID: session.id, agent: session.agent, start: latest)
                var results = [Int]()
                var chosen: Int?
                while index < sorted.count {
                    let moment = sorted[index]
                    if moment.date.timeIntervalSince(latest) > Self.activityGap ||
                        moment.date.timeIntervalSince(activity.start) > Self.maximumStretch { break }
                    if let transition, latest < transition && moment.date >= transition { break }
                    if let chosen, replies[chosen].isSummary, moment.date > replies[chosen].date {
                        let last = replies[chosen]
                        // Keep trailing usage receipts with their milestone, but
                        // don't let another turn take over its description.
                        if moment.date.timeIntervalSince(last.date) > 120 { break }
                        if case .reply(let slot) = moment.source, replies[slot].isSummary,
                           replies[slot].topic != last.topic || !last.isProgress { break }
                    }
                    switch moment.source {
                    case .reply(let slot):
                        let reply = replies[slot]
                        if reply.isWeeklyResult { results.append(slot) }
                        if let old = chosen {
                            // Routine receipts should not hide the work they verified.
                            if reply.isOutcome && !reply.isWeeklyResult && replies[old].isWeeklyResult { break }
                            if reply.isSummary || (replies[old].isProgress && reply.isWeeklyResult) ||
                                (!replies[old].isSummary &&
                                (reply.date != replies[old].date || !reply.isProgress)) { chosen = slot }
                        } else { chosen = slot }
                    case .activity: break
                    }
                    latest = moment.date
                    index += 1
                }
                activity.reply = chosen.map { replies[$0] }
                // A written milestone and the assistant's closing message
                // often describe the same action. Prefer the authored text.
                if let summary = activity.reply, summary.isSummary, summary.isWeeklyResult {
                    results.removeAll { !replies[$0].isSummary && abs(summary.date.timeIntervalSince(replies[$0].date)) <= 120 }
                }
                if !results.isEmpty { candidates[project, default: []].append(contentsOf: results) }
                byDay[bucket.day, default: []].append(InsightEvent(id: "\(session.id)/\(activity.start.timeIntervalSince1970)",
                    time: latest, project: project, detail: .session(activity)))
            }
        }

        week = Self.weeklyResults(candidates, replies: replies, sessions: sessions)
        if agents.count > 1 {
            var receipts = Set<String>()
            for record in loops.prefix(Self.historyLimit) where period.contains(record.startedAt) {
                guard receipts.insert(record.id).inserted else { continue }
                let target = record.targetURI.flatMap(URL.init(string:)).flatMap(Session.id(from:))
                let caller = URL(string: record.callerURI).flatMap(Session.id(from:))
                let session = [target, caller].compactMap { $0.flatMap { sessions[$0] } }.first
                let project = record.projectPath.map(UsageProject.project) ?? session.map(UsageProject.init)
                let day = calendar.startOfDay(for: record.startedAt)
                if record.phase == .completed, let target, let project,
                   mergeReceipt(record, target: target, project: project, calendar: calendar) { continue }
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

    /// Attach a successful handoff only to the matching recipient's activity.
    /// Matching on a name, or falling back to the caller, can conflate projects.
    private mutating func mergeReceipt(_ record: AgentLoopRecord, target: String,
                                       project: UsageProject, calendar: Calendar) -> Bool {
        guard record.updatedAt >= record.startedAt else { return false }
        let first = calendar.startOfDay(for: record.startedAt)
        let last = calendar.startOfDay(for: record.updatedAt.addingTimeInterval(120))
        var nearest: (day: Date, index: Int, activity: InsightEvent.Activity, distance: TimeInterval)?
        for day in dates where day >= first && day <= last {
            guard let entries = byDay[day] else { continue }
            for (index, entry) in entries.enumerated() where entry.project == project {
                guard case .session(let activity) = entry.detail, activity.sessionID == target,
                      activity.agent == record.direction.targetAgent, activity.handedOffBy == nil,
                      activity.start <= record.updatedAt.addingTimeInterval(120),
                      entry.time >= record.startedAt else { continue }
                let distance = abs(entry.time.timeIntervalSince(record.updatedAt))
                if distance < (nearest?.distance ?? .infinity) { nearest = (day, index, activity, distance) }
            }
        }
        guard var nearest else { return false }
        nearest.activity.handedOffBy = record.direction.sourceAgent
        byDay[nearest.day]?[nearest.index].detail = .session(nearest.activity)
        return true
    }

    /// Sort indexes for each project, keeping authored milestones ahead
    /// of local excerpts. A later revision of a topic supersedes its draft.
    private static func weeklyResults(_ candidates: [UsageProject: [Int]], replies: [SessionReply],
                                      sessions: [String: Session]) -> [WeeklyProject] {
        func newer(_ a: Int, _ b: Int) -> Bool {
            if replies[a].isSummary != replies[b].isSummary { return replies[a].isSummary }
            if replies[a].date != replies[b].date { return replies[a].date > replies[b].date }
            return replies[a].id < replies[b].id
        }
        func key(_ text: String) -> String {
            // Ignore typography on retries, but preserve numbers, identifiers
            // and symbols that can change the meaning of a result.
            text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                .trimmingCharacters(in: CharacterSet(charactersIn: ".。!！"))
                .folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        }
        return candidates.compactMap { project, indices -> WeeklyProject? in
            var topics = Set<String>(), sentences = Set<String>()
            sentences.reserveCapacity(indices.count)
            let results = indices.sorted(by: newer).compactMap { slot -> WeeklyResult? in
                let reply = replies[slot]
                // A revised topic stays superseded even if its latest sentence
                // was already shown for another topic.
                if let topic = reply.topic, !topics.insert(key(topic)).inserted { return nil }
                guard sentences.insert(key(reply.preview)).inserted, let agent = sessions[reply.sessionID]?.agent else { return nil }
                return WeeklyResult(reply: reply, project: project, agent: agent)
            }
            return results.isEmpty ? nil : WeeklyProject(project: project, results: results)
        }.sorted {
            let a = $0.results[0], b = $1.results[0]
            return a.reply.date == b.reply.date ? a.id < b.id : a.reply.date > b.reply.date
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
