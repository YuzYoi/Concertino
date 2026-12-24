import ConcertinoCore
import Foundation

/// The CLI and the MCP server read the same sources as the native views.
/// No window, quota request, network probe or tracking observer is started.
extension LocalCommand {
    static func timestamp(_ date: Date) -> String { date.ISO8601Format() }

    func local(now: Date = Date(), index: LocalIndex? = nil, defaults: UserDefaults = SessionLinks.preferences,
               archiveRoot: URL = EnsembleHistory.root, usageSnapshot: Library? = nil) async throws -> Data {
        defaults.synchronize()
        let workspace = WorkspacePreferences.load(from: defaults)
        let enabled = workspace.enabledAgents
        if let agent, !enabled.contains(agent) { throw Failure("This data source is disabled.") }
        let sources = agent.map { Set([$0]) } ?? enabled
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let week = TokenActivity.lastSevenDays(through: now, calendar: calendar)[0]
        let base = Self.timestamp(now)
        let zone = calendar.timeZone.identifier
        func reply(_ value: Object) throws -> Data {
            try Self.encode(value.merging(["as_of": base, "time_zone": zone]) { old, _ in old })
        }
        switch action {
        case .help: return try Self.encode(Self.help)
        case .history:
            // A chat-initiated run can end before the peer has created its
            // first transcript. Resolve the original binding independently of
            // the GUI's eligible reply list, never by a merged display name.
            guard let project, project.hasPrefix("/"), enabled == Set(Agent.allCases) else {
                throw Failure("Use an original directory with both clients enabled.")
            }
            guard let original = DesktopProjectConnection.original(for: project) else {
                throw Failure("Select a shared original project directory.")
            }
            let archive = EnsembleHistory(path: original.path, projectID: original.id, root: archiveRoot)
            return try reply(page(try archive.read()) { Self.record($0) })
        case .settings:
            let saved = defaults.data(forKey: EnsembleStore.rulesKey).flatMap {
                try? JSONDecoder().decode(EnsembleRules.self, from: $0)
            } ?? EnsembleRules()
            var colors = Dictionary(uniqueKeysWithValues: Agent.allCases.map {
                ($0.rawValue, ProfileAccent.hex(ProfileAccent.load(for: $0, from: defaults).rgb))
            })
            colors["combined"] = ProfileAccent.hex(ProfileAccent.load(for: .combinedActivity, from: defaults).rgb)
            let roles = Dictionary(uniqueKeysWithValues: EnsembleRole.allCases.map { ($0.rawValue, saved[$0].rawValue) })
            let appearance = defaults.string(forKey: "interfaceAppearance").flatMap(AppAppearance.init(rawValue:)) ?? .system
            let style = defaults.string(forKey: "activityChartStyle").flatMap(ActivityChartStyle.init(rawValue:)) ?? .score
            return try reply(["language": defaults.string(forKey: "interfaceLanguage") ?? "en",
                              "appearance": appearance.setting, "chart": style == .score ? "score" : "heatmap",
                              "enabled_agents": enabled.map(\.rawValue).sorted(), "record_all_apps": workspace.recordAllApps,
                              "selected_app_count": workspace.recordedApps.count, "colors": colors,
                              "role_preferences": roles, "prefer_capacity": saved.useCapacity])
        case .read, .links:
            let id = try Self.sessionID(session)
            guard enabled.contains(where: { id.hasPrefix($0.rawValue + "/") }) else { throw Failure("This data source is disabled.") }
            if action == .links {
                let rows = try SessionLinks.references(for: session, in: defaults).filter { enabled.contains($0.agent) }
                var items: [Object] = rows.map {
                    ["agent": $0.agent.rawValue, "session": $0.uri, "title": $0.title ?? "", "reading_only": false]
                }
                let known = Set(rows.map(\.uri))
                for other in ProjectOrganization.load(defaults).readingLinks.compactMap({ $0.partner(of: id) }).sorted() {
                    let uri = "concertino://session/" + other
                    guard !known.contains(uri), let client = enabled.first(where: { other.hasPrefix($0.rawValue + "/") }) else { continue }
                    items.append(["agent": client.rawValue, "session": uri, "reading_only": true])
                }
                return try reply(["items": items])
            }
            let transcript = try SessionLinkReader.read(session, offset: offset, limit: limit, codexHome: LocalIndex.codexDirectory())
            let encoder = JSONEncoder()
            encoder.keyEncodingStrategy = .convertToSnakeCase
            return try reply(["transcript": JSONSerialization.jsonObject(with: encoder.encode(transcript))])
        case .insights:
            let rows = WorkSummary.read(agents: sources, during: week...now).sorted { $0.date > $1.date }
            var results = page(rows) { entry in
                ["session": "concertino://session/" + entry.sessionID, "date": Self.timestamp(entry.date),
                 "topic": entry.topic, "summary": entry.summary, "status": entry.status.rawValue]
            }
            results["from"] = Self.timestamp(week)
            return try reply(results)
        case .logs:
            let data = defaults.data(forKey: NetworkJournal.key)
            let events = data.flatMap { bytes -> [NetworkJournal.Saved]? in
                guard bytes.count <= 32_768 else { return nil }
                return try? JSONDecoder().decode([NetworkJournal.Saved].self, from: bytes)
            }
            var results = page((events ?? []).sorted { $0.date > $1.date }) { event in
                var item: Object = ["date": Self.timestamp(event.date)]
                switch event.change {
                case .sites(let focus, let count):
                    item["event"] = "sites"
                    item["affected"] = focus.affected
                    item["total"] = focus.total
                    item["checks"] = count
                case .load(let down, let up):
                    item["event"] = "load"
                    item["download"] = down
                    item["upload"] = up
                case .switched: item["event"] = "switched"
                case .restored: item["event"] = "restored"
                case .rolledBack: item["event"] = "rolled_back"
                }
                return item
            }
            results["saved_history"] = events != nil
            return try reply(results)
        case .activity:
            let day = AppActivityDay.key(today, calendar: calendar)
            let history = workspace.hasTimeSources ? AppActivityMonitor.recorded(in: defaults) : [:]
            let rows = history.compactMap { app, days -> (PersonalApp, AppActivityDay)? in
                guard workspace.recordAllApps || workspace.recordedApps.contains(app), let value = days[day] else { return nil }
                return (app, value)
            }.sorted { a, b in a.1.seconds == b.1.seconds ? a.0.bundleID < b.0.bundleID : a.1.seconds > b.1.seconds }
            var results = page(rows) { pair in
                ["app": pair.0.bundleID, "seconds": Int(pair.1.seconds), "switches": pair.1.switches]
            }
            results["from"] = Self.timestamp(today)
            results["total_seconds"] = Int(rows.reduce(0) { $0 + $1.1.seconds })
            results["recording_enabled"] = workspace.hasTimeSources
            return try reply(results)
        default: break
        }
        guard action.scope == .local else { throw Failure("This action needs the running app.") }
        let source = index ?? LocalIndex(codexHome: LocalIndex.codexDirectory())
        if action == .usage {
            let library: Library
            if let usageSnapshot { library = usageSnapshot }
            else { library = await source.scan(now: now, agents: sources) }
            try Task.checkCancellation()
            let counts: [Object] = sources.sorted { $0.rawValue < $1.rawValue }.map { agent in
                guard let profile = library.profiles[agent] else { return ["agent": agent.rawValue, "available": false] }
                let readings: [Object] = profile.quotas.map { quota in
                    var row: Object = ["window_minutes": quota.minutes, "group": quota.group,
                                       "remaining_percent": quota.remainingPercent, "observed": Self.timestamp(quota.observed)]
                    if let date = quota.resets { row["reset"] = Self.timestamp(date) }
                    return row
                }
                return ["agent": agent.rawValue, "available": profile.available,
                        "today_tokens": profile.tokens(since: today, through: now, includingStart: true),
                        "today_hourly_tokens": profile.todayHourlyTokens,
                        "seven_day_tokens": profile.tokens(since: week, through: now, includingStart: true),
                        "incomplete": profile.hasIncompleteUsage(since: week, through: now, includingStart: true),
                        "recorded_quotas": readings]
            }
            return try reply(["items": counts, "today_start": Self.timestamp(today), "week_start": Self.timestamp(week),
                              "source": usageSnapshot == nil ? "local" : "running_app",
                              "as_of": Self.timestamp(library.refreshed)])
        }
        // Resolve merges and placements before filtering by client, just like
        // the sidebar. A group's anchor may only exist on the other client.
        let library = await source.catalog(now: now, agents: enabled)
        try Task.checkCancellation()
        let tree = ProjectTreeIndex(library, organization: ProjectOrganization.load(defaults))
        if action == .projects {
            let rows = tree.projects.filter { project in
                !project.agents.isDisjoint(with: sources) &&
                    (query.isEmpty || tree.label(project.path).localizedCaseInsensitiveContains(query) ||
                     project.path.localizedCaseInsensitiveContains(query))
            }
            var result = page(rows) { project in
                ["project": project.path, "title": tree.label(project.path),
                 "sessions": project.sessions.filter { sources.contains($0.agent) }.count,
                 "folders": tree.sources[project.path] ?? [project.path], "agents": project.agents.map(\.rawValue).sorted()]
            }
            result["standalone_count"] = tree.standalone.filter { sources.contains($0.agent) }.count
            return try reply(result)
        }
        var rows: [Session]
        if let project {
            let path = project == "standalone" ? "" : project
            guard path.isEmpty || tree.group[path] != nil else { throw Failure("Unknown project directory.") }
            rows = tree.list(path)
        } else { rows = library.sessions }
        var filter = SessionFilter()
        filter.status = fields["filter"] == "archived" ? .archived : fields["filter"] == "all" ? .all : .active
        rows = rows.filter { sources.contains($0.agent) && filter.matches($0) }
            .sorted { $0.updated == $1.updated ? $0.id < $1.id : $0.updated > $1.updated }
        if action == .search {
            let results = try await MessageIndex().search(MessageQuery(query), sessions: rows, limit: limit)
            let matches: [Object] = results.matches.map { match in
                var item: Object = ["session": "concertino://session/" + match.address.sessionID, "excerpt": match.excerpt,
                                    "step": match.address.step, "author": match.address.isUser ? "user" : "assistant"]
                if let date = match.date { item["date"] = Self.timestamp(date) }
                return item
            }
            return try reply(["items": matches, "scanned": results.scanned, "more": results.more,
                              "unavailable": results.unavailable])
        }
        var placements = tree.placed
        for project in tree.projects {
            for row in project.sessions where placements[row.id] == nil { placements[row.id] = project.path }
        }
        let terms = SessionQuery(query)
        return try reply(page(rows.filter { terms.matches($0) }) { chat in
            ["session": chat.link.absoluteString, "agent": chat.agent.rawValue, "title": String(chat.title.prefix(256)),
             "updated": Self.timestamp(chat.updated), "archived": chat.archived, "folders": chat.roots,
             "project": placements[chat.id].flatMap { $0.isEmpty ? nil : $0 } ?? "standalone"]
        })
    }

    static func record(_ value: EnsembleRecord) -> Object {
        let steps: [Object] = value.flow.steps.map { step in
            ["role": step.role.rawValue, "agent": step.client.rawValue, "state": step.state.rawValue,
             "task": String((value.steps[step.role] ?? "").prefix(256)),
             "result": String((value.results[step.role] ?? "").prefix(256)), "after": step.after.map(\.rawValue)]
        }
        var item: Object = ["started": timestamp(value.started), "stage": value.flow.stage.rawValue, "tasks": steps,
                            "designer": value.flow.designer?.rawValue ?? "", "result": String(value.final.prefix(512))]
        if let issue = value.flow.confirmationIssue { item["confirmation_issue"] = issue.rawValue }
        if value.flow.writerBusy == true { item["delivery_issue"] = "codex_writer_busy" }
        return item
    }
}
