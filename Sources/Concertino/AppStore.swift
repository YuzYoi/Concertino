import SwiftUI
import ConcertinoCore

enum Route: Hashable {
    case profile(Agent)
    case project(String)
}

@MainActor
final class AppStore: ObservableObject {
    @Published var library = Library()
    @Published var route: Route? = .profile(.codex)
    @Published private(set) var trail: [String] = []
    @Published private(set) var loading = false
    @Published private(set) var ready = false
    @Published var alert: String?
    @Published var toast: String?
    @Published var settingsPresented = false
    @Published private(set) var pairs: Set<SessionPair>
    @Published private(set) var notes: [Quota]
    let index: LocalIndex
    private var pendingID: String?
    private var toastTask: Task<Void, Never>?
    private let defaults = UserDefaults.standard

    init() {
        let home = ProcessInfo.processInfo.environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) }
        index = LocalIndex(codexHome: home)
        pairs = defaults.data(forKey: "sessionPairs").flatMap { try? JSONDecoder().decode(Set<SessionPair>.self, from: $0) } ?? []
        notes = defaults.data(forKey: "antigravityQuota").flatMap { try? JSONDecoder().decode([Quota].self, from: $0) } ?? []
    }

    func refresh(ifOlderThan age: TimeInterval = 0) {
        guard !loading, !ready || Date().timeIntervalSince(library.refreshed) >= age else { return }
        loading = true
        Task {
            library = await index.scan()
            if case .project(let path) = route, !library.projects.contains(where: { $0.path == path }) {
                select(.profile(.codex))
            }
            ready = true
            loading = false
            if let id = pendingID { pendingID = nil; openIncoming(id) }
        }
    }
    func select(_ new: Route?) {
        route = new
        trail.removeAll()
    }
    func show(_ session: Session) {
        if trail.last != session.id { trail.append(session.id) }
    }
    func back() { if !trail.isEmpty { trail.removeLast() } }
    func receive(_ link: URL) {
        guard let id = Session.id(from: link) else { alert = "This Concertino session link is invalid."; return }
        if ready && library.sessions.contains(where: { $0.id == id }) { openIncoming(id) }
        else { pendingID = id; refresh() }
    }
    private func openIncoming(_ id: String) {
        guard let session = library.sessions.first(where: { $0.id == id }) else {
            alert = "This session could not be found on this Mac."
            return
        }
        if let project = library.projects.first(where: { $0.sessions.contains(session) }) {
            select(.project(project.path))
        } else { select(.profile(session.agent)) }
        show(session)
    }
    func copy(_ text: String, feedback: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        toastTask?.cancel()
        toast = feedback
        toastTask = Task {
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            if !Task.isCancelled { toast = nil }
        }
    }
    func openOriginal(_ session: Session) {
        guard let link = session.originalLink, NSWorkspace.shared.open(link) else {
            alert = "macOS could not find an agent to open this link."
            return
        }
    }
    func toggle(_ a: Session, _ b: Session) {
        guard a.agent != b.agent, !Set(a.roots).isDisjoint(with: b.roots) else { return }
        let pair = SessionPair(a.id, b.id)
        if !pairs.insert(pair).inserted { pairs.remove(pair) }
        defaults.set(try? JSONEncoder().encode(pairs), forKey: "sessionPairs")
    }
    func linked(to session: Session) -> [Session] {
        let ids = Set(pairs.compactMap { $0.partner(of: session.id) })
        return library.sessions.filter { ids.contains($0.id) }
    }
    func record(_ quota: Quota) {
        notes.append(quota)
        defaults.set(try? JSONEncoder().encode(notes), forKey: "antigravityQuota")
    }
    func readings(for agent: Agent) -> [Quota] {
        var latest: [String: Quota] = [:]
        let recorded = (library.profiles[agent]?.quotas ?? []) + (agent == .antigravity ? notes : [])
        for item in recorded {
            let key = "\(item.minutes)/\(item.group.lowercased())"
            if let existing = latest[key], existing.observed > item.observed { continue }
            latest[key] = item
        }
        return latest.values.sorted { ($0.group, $0.minutes) < ($1.group, $1.minutes) }
    }
}

extension Agent {
    var tint: Color { .primary.opacity(0.8) }
    var icon: String { self == .codex ? "terminal" : "triangle" }
    var shortName: String { self == .codex ? "Codex" : "Antigravity" }
}

func displayPath(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }

struct AgentIcon: View {
    let agent: Agent
    var size: CGFloat = 24
    var body: some View {
        Image(systemName: agent.icon)
            .font(.system(size: size * 0.65, weight: .medium))
            .foregroundStyle(.primary)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
