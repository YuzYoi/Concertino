import Foundation

public actor LocalIndex {
    private struct Stamp: Equatable {
        let file: Date
        let size: Int
        let wal: Date?
        let walSize: Int?

        init?(_ url: URL) {
            let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
            guard let values = try? url.resourceValues(forKeys: keys),
                  let date = values.contentModificationDate, let bytes = values.fileSize else { return nil }
            file = date
            size = bytes
            let sidecar = URL(fileURLWithPath: url.path + "-wal")
            let walValues = url.pathExtension == "db" ? try? sidecar.resourceValues(forKeys: keys) : nil
            wal = walValues?.contentModificationDate
            walSize = walValues?.fileSize
        }
    }
    private struct Entry {
        let stamp: Stamp
        let meter: Metering?
        let created: Date?
    }
    private var cache: [URL: Entry] = [:]
    private let codex: URL
    private let antigravity: URL
    private let quotaHistory: URL

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser, codexHome: URL? = nil) {
        codex = codexHome ?? home.appendingPathComponent(".codex")
        antigravity = home.appendingPathComponent(".gemini/antigravity")
        quotaHistory = home.appendingPathComponent("Library/Application Support/com.steipete.codexbar/history/antigravity.json")
    }

    public func scan(now: Date = Date()) -> Library {
        let since = now.addingTimeInterval(-7 * 86400)
        var library = Library(refreshed: now), registered: [String: Set<Agent>] = [:]
        var retained: Set<URL> = []
        for agent in Agent.allCases {
            let index = agent == .codex ? CodexSource.index(at: codex) : AntigravitySource.index(at: antigravity)
            for path in index.registered { registered[path, default: []].insert(agent) }
            var profile = Profile(), seen: Set<String> = [], missing = 0
            profile.available = index.available
            profile.issues = index.issues
            var combined = Metering()
            for var session in index.sessions {
                let recent = session.updated >= since
                // Older Antigravity conversations need only their first step for the activity calendar.
                if recent || (agent == .antigravity && session.updated >= now.addingTimeInterval(-183 * 86400)) {
                    let file = session.sourceFile
                    if let stamp = Stamp(file) {
                        retained.insert(file)
                        do {
                            let entry: Entry
                            if let old = cache[file], old.stamp == stamp, !recent || old.meter != nil { entry = old }
                            else {
                                switch agent {
                                case .codex:
                                    entry = Entry(stamp: stamp, meter: try CodexSource.usage(in: session), created: session.created)
                                case .antigravity:
                                    let db = try ReadDatabase(file)
                                    entry = Entry(stamp: stamp, meter: recent ? try AntigravitySource.usage(in: db) : nil,
                                                  created: try AntigravitySource.created(in: db))
                                }
                                cache[file] = entry
                            }
                            session.created = entry.created
                            if recent, let meter = entry.meter {
                                for event in meter.events where event.date > since && event.date <= now {
                                    if let key = event.requestID, !seen.insert(key).inserted { continue }
                                    combined.events.append(event)
                                }
                                for quota in meter.quotas.values where quota.observed <= now { combined.record(quota) }
                                combined.unattributed += meter.unattributed
                            }
                        } catch { profile.issues.append(error.localizedDescription) }
                    } else if recent { missing += 1 }
                }
                library.sessions.append(session)
            }
            if missing > 0 { profile.issues.append("Missing local usage files for \(missing) recent sessions.") }
            profile.issues = Array(Set(profile.issues)).sorted()
            profile.events = combined.events.sorted { $0.date < $1.date }
            profile.quotas = agent == .codex ? Array(combined.quotas.values) : QuotaHistory.read(quotaHistory, through: now)
            profile.unattributed = combined.unattributed
            profile.sessions = index.sessions.filter { !$0.isChild }.count
            library.profiles[agent] = profile
        }
        cache = cache.filter { retained.contains($0.key) }
        library.sessions.sort { $0.updated == $1.updated ? $0.id < $1.id : $0.updated > $1.updated }
        library.projects = groupProjects(library.sessions, registered: registered)
        return library
    }

    public static func messages(for session: Session) throws -> [Message] {
        switch session.agent {
        case .codex: return try CodexSource.messages(in: session)
        case .antigravity: return try AntigravitySource.messages(in: session)
        }
    }
}
