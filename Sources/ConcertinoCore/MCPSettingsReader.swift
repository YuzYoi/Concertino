import Darwin
import Foundation

struct FileStamp: Equatable, Sendable {
    let path: String
    let device: dev_t
    let inode: ino_t
    let size: off_t
    let changedSeconds: Int
    let changedNanoseconds: Int

    init?(_ url: URL) {
        path = url.resolvingSymlinksInPath().standardizedFileURL.path
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        device = info.st_dev
        inode = info.st_ino
        size = info.st_size
        changedSeconds = info.st_ctimespec.tv_sec
        changedNanoseconds = info.st_ctimespec.tv_nsec
    }
}

private struct CachedRead<Value> {
    let files: [FileStamp?]
    let value: Value
    let retryAt: ContinuousClock.Instant?

    init(files: [FileStamp?], value: Value, failed: Bool, at now: ContinuousClock.Instant) {
        self.files = files
        self.value = value
        retryAt = failed ? now.advanced(by: .seconds(10)) : nil
    }

    func isCurrent(for files: [FileStamp?], at now: ContinuousClock.Instant) -> Bool {
        self.files == files && (retryAt.map { now < $0 } ?? true)
    }
}

/// Share effective Codex verdicts across Settings and project rows. Ordinary UI polls
/// reuse confirmed results while the files are unchanged. Reopening Settings also checks managed policy.
public actor CodexHookReader {
    public static let shared: CodexHookReader = {
        let registration = MCPRegistration(executable: Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]))
        return CodexHookReader(config: registration.configFile(.codex), asyncQuery: { folders in
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(returning: registration.codexHookStatuses(in: folders))
                }
            }
        })
    }()
    private let config: URL
    private let query: ([String]) async -> [String: CodexHookStatus]
    private let now: () -> ContinuousClock.Instant
    private var cache: [String: CachedRead<CodexHookStatus>] = [:]
    private var latestQuery: [String: UUID] = [:]

    init(config: URL, now: @escaping () -> ContinuousClock.Instant = { .now },
         query: @escaping ([String]) -> [String: CodexHookStatus]) {
        self.config = config
        self.now = now
        self.query = { query($0) }
    }

    init(config: URL, now: @escaping () -> ContinuousClock.Instant = { .now },
         asyncQuery: @escaping ([String]) async -> [String: CodexHookStatus]) {
        self.config = config
        self.now = now
        self.query = asyncQuery
    }

    public func statuses(for folders: [String], recheck: Bool = false) async -> [String: CodexHookStatus] {
        guard !folders.isEmpty else { return [:] }
        let globalFiles = [config, config.deletingLastPathComponent().appendingPathComponent("hooks.json")]
        let checkedAt = now()
        var changed: [String: [FileStamp?]] = [:]
        for folder in folders {
            var files = globalFiles
            // Do not walk a protected workspace and all its ancestors every
            // five seconds. Effective hook trust is still obtained from Codex
            // for connected projects and rechecked when opening Settings.
            if !IndexedPath.metadataOnly(folder) {
                var dir = URL(fileURLWithPath: folder, isDirectory: true).standardizedFileURL
                while dir.path != "/" && !dir.path.isEmpty {
                    let local = dir.appendingPathComponent(".codex", isDirectory: true)
                    files += [local.appendingPathComponent("hooks.json", isDirectory: false),
                              local.appendingPathComponent("config.toml", isDirectory: false)]
                    dir.deleteLastPathComponent()
                }
            }
            let stamps = files.map(FileStamp.init)
            if recheck || cache[folder]?.isCurrent(for: stamps, at: checkedAt) != true { changed[folder] = stamps }
        }
        if !changed.isEmpty {
            // The actor can service another request during the query. A newer
            // Settings recheck supersedes only the folders it actually checked.
            let id = UUID()
            for folder in changed.keys { latestQuery[folder] = id }
            let results = await query(Array(changed.keys))
            let completedAt = now()
            for (folder, files) in changed {
                guard latestQuery[folder] == id else { continue }
                latestQuery[folder] = nil
                let status = results[folder] ?? .unavailable
                cache[folder] = CachedRead(files: files, value: status, failed: status == .unavailable, at: completedAt)
            }
        }
        return Dictionary(uniqueKeysWithValues: Set(folders).map { ($0, cache[$0]?.value ?? .unavailable) })
    }
}

public actor MCPSettingsReader {
    public static let shared = MCPSettingsReader()
    private let registration = MCPRegistration(executable: Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]))
    private var cached: [Agent: CachedRead<Result<MCPRegistrationState, Error>>] = [:]
    private var cachedHook: CachedRead<AntigravityHookStatus>?

    public func antigravityHook(recheck: Bool) -> AntigravityHookStatus {
        let files = [FileStamp(registration.antigravityHookFile)]
        if !recheck, let cachedHook, cachedHook.isCurrent(for: files, at: .now) { return cachedHook.value }
        let result = registration.antigravityHookStatus()
        cachedHook = CachedRead(files: files, value: result, failed: result != .ready, at: .now)
        return result
    }

    public init() {}

    public func configure(_ agent: Agent) throws {
        cached[agent] = nil
        _ = try registration.registration(agent, connect: true)
    }

    public func snapshot(for agent: Agent, recheck: Bool)
        -> (registration: Result<MCPRegistrationState, Error>, activity: MCPConnection.Activity,
            projectActivity: MCPConnection.Activity) {
        let current = FileStamp(registration.configFile(agent))
        let result: Result<MCPRegistrationState, Error>
        if !recheck, let entry = cached[agent], entry.isCurrent(for: [current], at: .now) {
            result = entry.value
        } else {
            result = Result { try registration.registration(agent) }
            let failed: Bool
            switch result {
            case .success: failed = false
            case .failure: failed = true
            }
            cached[agent] = CachedRead(files: [current], value: result, failed: failed, at: .now)
        }
        let activity = MCPConnection.activity(agent)
        let projects = activity == .otherBuild || activity == .mixed
            ? MCPConnection.activity(agent, projectToolsOnly: true) : activity
        return (result, activity, projects)
    }
}
