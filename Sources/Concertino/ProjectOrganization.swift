import Foundation
import ConcertinoCore

/// Only presentation preferences belong here. Never rewrite Session.roots,
/// Project.agents, client registrations or the MCP link database to file a chat.
struct ProjectOrganization: Codable, Equatable, Sendable {
    static let key = "library.organization.v1"
    var aliases: [String: String] = [:]
    var mergedInto: [String: String] = [:]
    // Keys include the client. An empty destination represents Standalone.
    var placement: [String: String] = [:]
    var readingLinks: Set<SessionPair> = []
    // A cleared Codex project can still have a cwd inside its former project.
    // Respect a later explicit reassignment made outside Concertino.
    var detachedCodex: Set<String>?

    var valid: Bool {
        mergedInto.allSatisfy { !$0.key.isEmpty && !$0.value.isEmpty && mergedInto[$0.value] == nil }
    }

    static func load(_ defaults: UserDefaults) -> Self {
        for key in [key, key + ".backup"] {
            if let data = defaults.data(forKey: key),
               let value = try? JSONDecoder().decode(Self.self, from: data), value.valid { return value }
        }
        return Self()
    }

    func save(to defaults: UserDefaults, previous: Self) throws {
        let encoder = JSONEncoder()
        let data = try encoder.encode(self)
        let old = try encoder.encode(previous)
        defaults.set(old, forKey: Self.key + ".backup")
        defaults.set(data, forKey: Self.key)
    }

    mutating func merge(_ source: String, into destination: String) {
        let from = mergedInto[source] ?? source
        let to = mergedInto[destination] ?? destination
        guard !from.isEmpty, !to.isEmpty, from != to else { return }
        for (path, parent) in mergedInto where parent == from { mergedInto[path] = to }
        mergedInto[from] = to
    }
}

/// An index over the original chats, shared by navigation, counts and scoped search.
/// When a source disappears temporarily, keep user preferences but show its chats
/// at their native location until the destination is available again.
struct ProjectTreeIndex: Sendable {
    var projects: [Project] = []
    var byPath: [String: Project] = [:]
    var sources: [String: [String]] = [:]
    var group: [String: String] = [:]
    var standalone: [Session] = []
    // Raw indexing also finds orphaned transcripts. Only offer conversations
    // represented by a project or the standalone section in this library.
    private(set) var listedSessionIDs = Set<String>()
    var placed: [String: String] = [:]
    var names: [String: String] = [:]
    var duplicateNames = Set<String>()

    init(_ library: Library = Library(), organization: ProjectOrganization = .init()) {
        var leaders: [String: String] = [:]
        var members = library.projects
        let listed = Set(members.map(\.path))
        for path in library.codexProjectIDs.keys.sorted() where !listed.contains(path) && !path.isEmpty {
            members.append(Project(path: path, agents: [.codex], sessions: []))
        }
        let native = Dictionary(members.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        var order: [String] = []
        for project in members {
            let path = project.path
            guard group[path] == nil else { continue }
            let anchor = organization.mergedInto[path] ?? path
            let id = native[anchor] == nil ? (leaders[anchor] ?? path) : anchor
            leaders[anchor] = id
            if sources[id] == nil {
                order.append(id)
                names[id] = organization.aliases[anchor] ?? native[id]?.name ?? project.name
            }
            group[path] = id
            sources[id, default: []].append(path)
        }
        var distinct = Set<String>()
        for name in names.values where !distinct.insert(name).inserted { duplicateNames.insert(name) }
        var additions: [String: [Session]] = [:]
        for session in library.sessions {
            if !organization.placement.isEmpty, let target = organization.placement[session.id],
               target.isEmpty || group[target] != nil {
                let id = group[target] ?? ""
                placed[session.id] = id
                if id.isEmpty { standalone.append(session) }
                else { additions[id, default: []].append(session) }
            } else if session.agent == .codex, session.codexProjectID == nil,
                      organization.detachedCodex?.contains(session.id) == true {
                placed[session.id] = ""
                standalone.append(session)
            } else if session.isProjectless { standalone.append(session) }
        }
        for id in order {
            guard let original = native[id], let paths = sources[id] else { continue }
            let project: Project
            if paths.count == 1, placed.isEmpty {
                project = original
            } else {
                var owners = Set<Agent>(), seen = Set<String>(), rows: [Session] = []
                for path in paths {
                    guard let source = native[path] else { continue }
                    owners.formUnion(source.agents)
                    for session in source.sessions where placed[session.id] == nil && seen.insert(session.id).inserted {
                        rows.append(session)
                    }
                }
                for session in additions[id] ?? [] where seen.insert(session.id).inserted {
                    rows.append(session)
                    owners.insert(session.agent)
                }
                if paths.count > 1 || additions[id] != nil {
                    rows.sort { $0.updated == $1.updated ? $0.id < $1.id : $0.updated > $1.updated }
                }
                project = Project(path: id, agents: owners, sessions: rows)
            }
            projects.append(project)
            byPath[id] = project
            listedSessionIDs.formUnion(project.sessions.lazy.map(\.id))
        }
        listedSessionIDs.formUnion(standalone.lazy.map(\.id))
    }

    func list(_ path: String) -> [Session] {
        path.isEmpty ? standalone : byPath[group[path] ?? path]?.sessions ?? []
    }

    func label(_ path: String) -> String {
        names[group[path] ?? path] ?? (path as NSString).lastPathComponent
    }
}

enum LibraryEditor: Identifiable {
    case project(String), move(String), link(String)
    var id: String {
        switch self {
        case .project(let path): "project/" + path
        case .move(let id): "move/" + id
        case .link(let id): "link/" + id
        }
    }
}

extension Route {
    var ensemblePath: String? {
        if case .ensemble(let path) = self { return path }
        return nil
    }
    var folderPath: String? {
        switch self {
        case .project(let path): path
        case .chats: ""
        default: nil
        }
    }
    static func folder(_ path: String) -> Route { path.isEmpty ? .chats : .project(path) }
}

extension Session {
    var canPairForReading: Bool {
        (isProjectless || !roots.isEmpty) && !isCodexCLI && SessionFilter().matches(self)
    }
}
