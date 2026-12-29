import ConcertinoCore
import CryptoKit
import Darwin
import Foundation

/// A projection with no paths, prompts, replies, conversation or credential IDs.
/// The widget also receives a bounded task card for each visible role.
struct EnsembleFlow: Equatable, Codable, Sendable {
    enum Stage: String, Codable, Sendable {
        case designing, confirming, working, summarizing, done, stopped, failed, notSent, unavailable
        var terminal: Bool { [.done, .stopped, .failed, .notSent, .unavailable].contains(self) }
        var title: String {
            switch self {
            case .designing: "Planning"
            case .confirming: "Review tasks"
            case .working: "In progress"
            case .summarizing: "Summarizing"
            case .done: "Completed"
            case .stopped: "Stopped"
            case .notSent: "Message not sent"
            case .failed: "Check delivery"
            case .unavailable: "Progress unavailable"
            }
        }
    }
    // Preserve only a display reason, never the client's raw form response.
    enum ConfirmationIssue: String, Codable, Sendable {
        case unconfirmed, approvalExpired, formUnavailable, callerChanged
        var title: String {
            switch self {
            case .unconfirmed: "Plan not confirmed"
            case .approvalExpired: "Confirmation expired"
            case .formUnavailable: "Confirmation unavailable"
            case .callerChanged: "Conversation changed"
            }
        }
    }
    struct Step: Equatable, Codable, Identifiable, Sendable {
        enum State: String, Codable, Sendable {
            case waiting, running, done, stopped
            var title: String {
                switch self {
                case .done: "Completed"
                case .waiting: "Pending"
                case .running: "In progress"
                case .stopped: "Stopped"
                }
            }
        }
        let role: EnsembleRole
        var client: Agent
        let after: [EnsembleRole]
        var state: State
        var relayed: Bool
        var id: EnsembleRole { role }
    }
    var stage: Stage
    var confirmationIssue: ConfirmationIssue?
    var writerBusy: Bool?
    var title: String { writerBusy == true ? "Codex conversation in use" : confirmationIssue?.title ?? stage.title }
    var designer: Agent?
    var steps: [Step] = []

    /// Only delivered results count as complete. Stopped and unconfirmed
    /// assignments stay visible without implying that work was performed.
    var completedCount: Int { steps.filter { $0.state == .done }.count }

    init(stage: Stage, designer: Agent? = nil, steps: [Step] = []) {
        self.stage = stage
        self.designer = designer
        self.steps = steps
    }

    init(_ run: EnsembleStore.Run, phase: EnsembleStore.Phase) {
        let stage: Stage = switch phase {
        case .idle, .designing: .designing
        case .confirming: .confirming
        case .working: .working
        case .summarizing: .summarizing
        case .done: .done
        case .stopped: .stopped
        case .notSent: .notSent
        case .failed: .failed
        }
        self.stage = stage
        if case .failed(let message) = phase, message == CodexWorkflow.ReplyBlock.activeWriter.rawValue {
            writerBusy = true
        }
        designer = run.assignments[.designer]
        steps = (run.plan?.steps ?? []).map {
            let role = $0.role
            let state: Step.State = if run.results[role] != nil { .done }
                else if stage.terminal { .stopped }
                else if run.active.contains(role) { .running }
                else { .waiting }
            return Step(role: role, client: run.assignments[role] ?? role.fallback,
                        after: $0.after, state: state, relayed: run.relayed.contains(role))
        }
    }
}

/// Local display data only. Never store a resumable turn, approval or a client's
/// transcript. A historical row has no way to start or repeat a task.
struct EnsembleRecord: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let started: Date
    let flow: EnsembleFlow
    let goal: String
    let summary: String
    let steps: [EnsembleRole: String]
    let results: [EnsembleRole: String]
    let final: String

    func matchesRequest(_ query: String) -> Bool {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty || goal.localizedCaseInsensitiveContains(text)
    }

    init(id: UUID, started: Date, flow: EnsembleFlow, goal: String, plan: EnsemblePlan,
         results: [EnsembleRole: String], final: String) {
        self.id = id
        self.started = started
        self.flow = flow
        self.goal = goal
        summary = plan.summary
        steps = Dictionary(uniqueKeysWithValues: plan.steps.map { ($0.role, $0.task) })
        self.results = results
        self.final = final
    }

    init(_ run: EnsembleStore.Run, phase: EnsembleStore.Phase) {
        id = run.id
        started = run.started
        flow = EnsembleFlow(run, phase: phase)
        goal = run.request.goal
        summary = run.plan?.summary ?? ""
        steps = Dictionary(uniqueKeysWithValues: (run.plan?.steps ?? []).map { ($0.role, $0.task) })
        results = run.results
        final = run.final
    }
}

/// Per original directory *and* Desktop project. Local groups and aliases
/// cannot accidentally combine records or expose results to a replacement.
struct EnsembleHistory: Sendable {
    static let didChange = Notification.Name("io.github.idealstarry.concertino.ensembleHistory")
    static let limit = 20
    static var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "io.github.idealstarry.concertino")
            .appendingPathComponent("Ensemble", isDirectory: true)
    }
    static let io = DispatchQueue(label: "io.github.idealstarry.concertino.ensemble.storage", qos: .utility)
    private let rootURL: URL
    let folder: URL

    init?(project: EnsembleProject, root: URL) {
        guard let id = project.reference(for: .antigravity)?.projectID, project.ready else { return nil }
        self.init(path: project.path, projectID: id, root: root)
    }

    /// History is scoped to the original project, independent of whether
    /// either client's first reply is currently eligible for continuation.
    init?(path: String, connection: DesktopProjectConnection?, root: URL) {
        switch connection {
        case .available(let id), .offline(let id), .update(let id), .connected(let id):
            self.init(path: path, projectID: id, root: root)
        case .missing, .conflict, .recoverable, nil: return nil
        }
    }

    init(path: String, projectID: String, root: URL) {
        rootURL = root
        let key = SHA256.hash(data: Data((path + "\0" + projectID).utf8)).map { String(format: "%02x", $0) }.joined()
        folder = root.appendingPathComponent("History").appendingPathComponent(key, isDirectory: true)
    }

    private var file: URL { folder.appendingPathComponent("runs.json") }

    func read() throws -> [EnsembleRecord] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        let values = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size <= 6 * 1024 * 1024 else { throw CocoaError(.fileReadCorruptFile) }
        let items = try JSONDecoder().decode([EnsembleRecord].self, from: Data(contentsOf: file))
        guard items.count <= Self.limit, Set(items.map(\.id)).count == items.count,
              items.allSatisfy({ $0.flow.stage.terminal && $0.flow.steps.count <= 4 &&
                  Set($0.flow.steps.map(\.role)).count == $0.flow.steps.count }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return items
    }

    func save(_ item: EnsembleRecord) throws {
        guard item.flow.stage.terminal, item.flow.stage != .notSent else { return }
        try withEnsembleLock(folder) {
            var items = try read()
            items.removeAll { $0.id == item.id }
            items.insert(item, at: 0)
            if items.count > Self.limit { items.removeLast(items.count - Self.limit) }
            try write(items)
        }
    }

    func remove(_ id: UUID) throws {
        // Never acquire a request lock while holding the project history lock.
        guard let item = try read().first(where: { $0.id == id }) else { return }
        try EnsembleBridge(root: rootURL).forget(item)
        try withEnsembleLock(folder) {
            let remaining = try read().filter { $0.id != id }
            if remaining.isEmpty {
                if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
            } else { try write(remaining) }
        }
    }

    private func write(_ records: [EnsembleRecord]) throws {
        let encoder = JSONEncoder()
        var records = records
        var bytes = try encoder.encode(records)
        while bytes.count > 5 * 1024 * 1024 && records.count > 1 {
            records.removeLast()
            bytes = try encoder.encode(records)
        }
        guard bytes.count <= 5 * 1024 * 1024 else { throw CocoaError(.fileWriteOutOfSpace) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try bytes.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}

/// Serialize the menu app and both stdio clients for the same record.
/// Flow reads use atomic replacements and never wait on a client answer.
func withEnsembleLock<T>(_ folder: URL, wait: Bool = true, _ body: () throws -> T) throws -> T {
    // FileManager can apply attributes *after* creating the directory. A
    // simultaneous first writer could then see 0755 and reject a valid lock.
    // Create the lock directory with its private mode in the same system call.
    try FileManager.default.createDirectory(at: folder.deletingLastPathComponent(),
                                            withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    if mkdir(folder.path, S_IRWXU) != 0, errno != EEXIST {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    let fd = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
    defer { close(fd) }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o077 == 0 else {
        throw CocoaError(.fileReadNoPermission)
    }
    while flock(fd, wait ? LOCK_EX : LOCK_EX | LOCK_NB) != 0 {
        if errno != EINTR { throw EnsembleIssue("Another request is in progress. Check its status.") }
    }
    defer { flock(fd, LOCK_UN) }
    return try body()
}
