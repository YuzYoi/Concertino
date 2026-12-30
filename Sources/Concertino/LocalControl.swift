import AppKit
import ConcertinoCore

/// The window owns the mutable stores. The server only hands over typed
/// requests after verifying both the user and the peer executable.
@MainActor final class LocalControl {
    typealias Failure = LocalCommand.Failure
    typealias Object = LocalCommand.Object
    typealias Approval = @MainActor (AppLanguage, String, LocalCommand, [String]) async -> Bool
    let store: AppStore
    let vps: VPSStore
    private let reveal: () -> Void
    private let available: () -> Bool
    private let approve: Approval
    private var listener: LocalControlListener?
    private var changing = false
    private var stopped = false
    private var recent: [UUID] = []

    init(store: AppStore, vps: VPSStore, reveal: @escaping () -> Void,
         available: @escaping () -> Bool, approve: @escaping Approval) {
        self.store = store
        self.vps = vps
        self.reveal = reveal
        self.available = available
        self.approve = approve
    }

    func listen(directory: String = LocalTransport.directory) throws {
        guard !stopped, listener == nil else { throw LocalTransport.unavailable }
        listener = try LocalControlListener(directory: directory) { [weak self] command, origin, connected in
            guard let self else { throw LocalTransport.unavailable }
            return try await self.handle(command, origin: origin, connected: connected)
        }
    }

    func stop() {
        stopped = true
        listener?.stop()
        listener = nil
    }

    func handle(_ command: LocalCommand, origin: String, connected: @escaping @Sendable () -> Bool) async throws -> Data {
        guard !stopped, connected(), origin == "cli" || Agent(rawValue: origin).map(store.workspace.enabledAgents.contains) == true
        else { throw LocalTransport.unavailable }
        let action = command.action
        let busy = Failure("Concertino is busy. Finish the current operation first.")
        switch action.scope {
        case .local:
            let now = Date(), snapshot = store.library
            guard action == .usage, store.ready, (0...90).contains(now.timeIntervalSince(snapshot.refreshed)),
                  Calendar.current.isDate(snapshot.refreshed, inSameDayAs: now),
                  store.workspace.enabledAgents.allSatisfy({ snapshot.profiles[$0] != nil }) else {
                throw LocalTransport.unavailable
            }
            return try await command.local(now: now, usageSnapshot: snapshot)
        case .live: return try await read(command)
        case .navigate, .change, .network:
            guard !changing, available(), store.installation == nil, store.proxySettings == nil else { throw busy }
        }
        if action == .refresh {
            store.refreshLocalRecords(ifOlderThan: 0)
            return try LocalCommand.encode(["action": action.rawValue, "refreshing": store.loading])
        }
        if action == .open {
            try open(command)
            reveal()
            return try LocalCommand.encode(["opened": command.target])
        }
        guard action.needsApproval, let id = command.request, !recent.contains(id) else {
            throw Failure("This request was already handled. Read the current state. Do not retry.")
        }
        changing = true
        defer { changing = false }
        let proposal = try prepare(command)
        recent.append(id)
        if recent.count > 128 { recent.removeFirst() }
        guard connected(), await approve(store.language, origin, command, proposal.details) else {
            throw Failure("The change was not approved. Do not retry.")
        }
        // Confirmation is valid for exactly the displayed action on the same
        // resource. A refresh, disconnected caller or cancelled sheet cannot
        // redirect it to the current selection.
        guard connected(), !stopped, available(), store.installation == nil, store.proxySettings == nil,
              origin == "cli" || Agent(rawValue: origin).map(store.workspace.enabledAgents.contains) == true,
              !Task.isCancelled, try prepare(command).identity == proposal.identity else {
            throw Failure("Selection or connection changed before approval. No action taken.")
        }
        try await proposal.apply()
        return try LocalCommand.encode(["action": action.rawValue, "applied": true, "request_id": id.uuidString.lowercased()])
    }

    struct Proposal {
        let details: [String]
        let identity: [String]
        let apply: @MainActor () async throws -> Void

        init(_ details: [String], binding: [String] = [], apply: @escaping @MainActor () async throws -> Void) {
            self.details = details
            self.identity = details + binding
            self.apply = apply
        }
    }

    private func session(_ uri: String) throws -> Session {
        let id = try LocalCommand.sessionID(uri)
        guard let session = store.sessionsByID[id], store.workspace.enabledAgents.contains(session.agent)
        else { throw Failure("Session unavailable. Refresh the list first.") }
        return session
    }

    private func open(_ command: LocalCommand) throws {
        if let tab = NetworkTab.sections.first(where: { $0.rawValue.lowercased() == command.target }) {
            guard store.workspace.networkEnabled else { throw Failure("Network is hidden.") }
            store.openNetwork(tab)
            return
        }
        switch command.target {
        case "overview": store.openHome()
        case "insights": store.select(.insights)
        case "settings": store.openSettings(.general)
        case "codex", "antigravity":
            guard let agent = Agent(rawValue: command.target), store.workspace.enabledAgents.contains(agent) else {
                throw Failure("This data source is disabled.")
            }
            guard !store.ready || store.detectedAgents.contains(agent) else {
                throw Failure("This data source is unavailable.")
            }
            store.select(.profile(agent))
        case "standalone": store.select(.chats)
        case "session": store.openInLibrary(try session(command.session).id)
        case "project", "ensemble":
            guard let path = command.project, store.tree.group[path] != nil else { throw Failure("Unknown project.") }
            if store.ensembleDraftProject(at: path) != nil {
                store.select(.ensemble(path))
            } else if command.target == "project" {
                store.select(.project(path))
            } else {
                throw Failure("This data source is unavailable.")
            }
        default: throw Failure(command.action.hint)
        }
    }

    private func read(_ command: LocalCommand) async throws -> Data {
        switch command.action {
        case .status:
            let release = AppRelease.current
            return try LocalCommand.encode([
                "version": release?.version ?? "", "build": release?.buildNumber ?? 0,
                "ready": store.ready, "refreshing": store.loading, "visible": store.libraryVisible,
                "view": store.productPage == .settings ? "Settings" : store.route?.sectionTitle ?? "",
                "projects": store.tree.projects.count, "sessions": store.sessionsByID.count,
                "standalone": store.tree.standalone.count, "review_pending": changing
            ])
        case .progress:
            guard let path = command.project, store.tree.group[path] != nil else { throw Failure("Unknown project.") }
            let ensemble = store.ensemble
            guard let run = ensemble.run, run.request.project.path == path else {
                return try LocalCommand.encode(["stage": "idle"])
            }
            return try LocalCommand.encode(LocalCommand.record(EnsembleRecord(run, phase: ensemble.phase)))
        default: return try await networkReport(command)
        }
    }

    private func prepare(_ command: LocalCommand) throws -> Proposal {
        let store = store, target = command.target, value = command.value, path = command.project ?? ""
        let invalid = Failure("Invalid or unavailable selection. " + command.action.hint)
        let failed = Failure("The change could not be verified. Refresh before making another change.")
        let binding = [String(store.libraryRevision)]
        let lang = store.language
        switch command.action {
        case .rename:
            guard let group = store.tree.byPath[path], value.count <= 100 else { throw invalid }
            let title = value.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = title.isEmpty ? group.name : title
            return Proposal([path, store.tree.label(path) + " → " + name], binding: binding) {
                store.renameProject(path, name: title)
                guard store.tree.label(path) == name else { throw failed }
            }
        case .merge:
            guard target != path, store.tree.byPath[path] != nil, store.tree.byPath[target] != nil else { throw invalid }
            return Proposal([path, "→ " + target], binding: binding) {
                store.mergeProject(path, into: target)
                guard store.tree.group[path] == target else { throw failed }
            }
        case .separate:
            guard let parent = store.organization.mergedInto[path], store.tree.group[path] != nil else { throw invalid }
            return Proposal([parent, "→ " + path], binding: binding) {
                store.separateProject(path)
                guard store.organization.mergedInto[path] == nil else { throw failed }
            }
        case .move:
            let chat = try session(command.session)
            let destination = target == "standalone" ? "" : target
            guard store.movingCodexID != chat.id, destination.isEmpty || store.tree.byPath[destination] != nil else { throw invalid }
            return Proposal([chat.title, command.session, "→ " + (destination.isEmpty ? lang.text("Standalone") : target)],
                            binding: binding) {
                store.moveSession(chat.id, to: destination)
                guard store.tree.placed[chat.id] == destination else { throw failed }
            }
        case .link, .unlink:
            let a = try session(command.session), b = try session(target)
            let link = command.action == .link
            guard a.agent != b.agent, store.isLinked(a, b) != link,
                  !link || a.canPairForReading && b.canPairForReading else { throw invalid }
            return Proposal([a.title, command.session, b.title, target], binding: binding) {
                guard await store.changeLink(link, between: a, and: b) else { throw failed }
            }
        case .review:
            let enable = value == "on"
            guard let id = store.autoHandoffs.switchTarget(path: path, connection: store.desktopConnections[path]),
                  !enable || store.isProjectConnected(path) else { throw invalid }
            let old = store.autoHandoffs.isEnabled(path: path, project: id)
            return Proposal([path, lang.text(enable ? "On" : "Off")], binding: [id, String(old)]) {
                store.setAutoHandoffs(enable, path: path, project: id)
                guard store.autoHandoffs.isEnabled(path: path, project: id) == enable else { throw failed }
            }
        case .role:
            guard !store.ensemble.phase.locked, let role = EnsembleRole(rawValue: target),
                  let choice = EnsembleRules.Choice(rawValue: value), role.choices.contains(choice) else { throw invalid }
            return Proposal([target, store.ensemble.rules[role].rawValue + " → " + value]) {
                store.ensemble.prefer(choice, for: role)
                guard store.ensemble.rules[role] == choice else { throw failed }
            }
        case .strategy:
            guard !store.ensemble.phase.locked, ["roles", "capacity"].contains(value) else { throw invalid }
            return Proposal([value], binding: [String(store.ensemble.rules.useCapacity)]) {
                store.ensemble.rules.useCapacity = value == "capacity"
            }
        case .language:
            guard let next = AppLanguage(rawValue: value) else { throw invalid }
            return Proposal([lang.name + " → " + next.name]) { store.selectLanguage(next) }
        case .appearance:
            guard let next = AppAppearance.controlValue(value) else { throw invalid }
            return Proposal([lang.text(store.appearance.rawValue) + " → " + lang.text(next.rawValue)]) { store.appearance = next }
        case .chart:
            guard ["score", "heatmap"].contains(value) else { throw invalid }
            let next: ActivityChartStyle = value == "score" ? .score : .grid
            return Proposal([lang.text(store.activityChartStyle.rawValue) + " → " + lang.text(next.rawValue)]) {
                store.activityChartStyle = next
            }
        case .color:
            guard let key = Agent(rawValue: target).map(ProfileAccent.Target.agent) ?? (target == "combined" ? .combinedActivity : nil),
                  value.first == "#", value.utf8.count == 7, value.dropFirst().allSatisfy(\.isHexDigit),
                  let hex = Int(value.dropFirst(), radix: 16) else { throw invalid }
            let current = store.profileAccent(for: key)
            return Proposal([target, ProfileAccent.hex(current.rgb) + " → " + value]) {
                var next = current
                next.setCustom(hex)
                store.setProfileAccent(next, for: key)
                guard store.profileAccent(for: key).rgb == hex else { throw failed }
            }
        default: return try networkChange(command)
        }
    }
}

extension AppAppearance {
    static func controlValue(_ value: String) -> Self? {
        ["light": Self.light, "dark": .dark, "system": .system][value]
    }
    var setting: String {
        switch self { case .light: "light"; case .dark: "dark"; case .system: "system" }
    }
}
