import SwiftUI
import ConcertinoCore

struct MCPSettingsSection: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: "Concertino MCP").font(.headline)
            ForEach(Agent.allCases, id: \.self) { agent in
                MCPClientRow(agent: agent)
            }
        }
    }
}

private struct FileStamp: Equatable {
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

/// Share effective Codex verdicts across Settings and project rows. Ordinary UI polls
/// only inspect file metadata. A new Settings visit also picks up changes in managed policy.
actor CodexHookReader {
    static let shared = CodexHookReader()
    private let registration = MCPRegistration(executable: Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]))
    private struct Entry {
        let files: [FileStamp?]
        let status: CodexHookStatus
    }
    private var cache: [String: Entry] = [:]

    func statuses(for folders: [String], recheck: Bool = false) -> [String: CodexHookStatus] {
        guard !folders.isEmpty else { return [:] }
        let config = registration.configFile(.codex)
        let globalFiles = [config, config.deletingLastPathComponent().appendingPathComponent("hooks.json")]
        var changed: [String: [FileStamp?]] = [:]
        for folder in folders {
            var files = globalFiles
            var dir = URL(fileURLWithPath: folder).standardizedFileURL
            while dir.path != "/" && !dir.path.isEmpty {
                let local = dir.appendingPathComponent(".codex")
                files += [local.appendingPathComponent("hooks.json"), local.appendingPathComponent("config.toml")]
                dir.deleteLastPathComponent()
            }
            let stamps = files.map(FileStamp.init)
            if recheck || cache[folder]?.files != stamps { changed[folder] = stamps }
        }
        if !changed.isEmpty {
            let results = registration.codexHookStatuses(in: Array(changed.keys))
            for (folder, files) in changed {
                cache[folder] = Entry(files: files, status: results[folder] ?? .unavailable)
            }
        }
        return Dictionary(uniqueKeysWithValues: Set(folders).map { ($0, cache[$0]?.status ?? .unavailable) })
    }
}

extension CodexHookStatus {
    var issue: (title: String, detail: String)? {
        switch self {
        case .trusted: nil
        case .needsTrust: ("Trust required", "In Codex Settings → Hooks, trust “Check Concertino session links” under UserPromptSubmit. Then send a new prompt in the project chat.")
        case .disabled: ("Hook disabled", "Enable “Check Concertino session links” under UserPromptSubmit in Codex Settings → Hooks. Then send a new prompt in the project chat.")
        case .missing: ("Hook missing", "Check that hooks are enabled in Codex. If the Concertino prompt hook is missing, install it for this copy of the app using the README instructions.")
        case .unavailable: ("Unverified", "Concertino could not verify the Codex prompt hook. Check UserPromptSubmit in Codex Settings → Hooks.")
        }
    }
}

private actor MCPSettingsReader {
    private let registration = MCPRegistration(executable: Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]))
    private var stamp: FileStamp?
    private var cached: Result<MCPRegistrationState, Error>?

    func configure(_ agent: Agent) throws {
        cached = nil
        _ = try registration.registration(agent, connect: true)
    }

    func snapshot(for agent: Agent, recheck: Bool)
        -> (registration: Result<MCPRegistrationState, Error>, activity: MCPConnection.Activity) {
        let current = FileStamp(registration.configFile(agent))
        let result: Result<MCPRegistrationState, Error>
        if !recheck, let current, stamp == current, let cached {
            result = cached
        } else {
            result = Result { try registration.registration(agent) }
            cached = result
            stamp = current
        }
        return (result, MCPConnection.activity(agent))
    }
}

private struct MCPClientRow: View {
    let agent: Agent
    @Environment(\.appLanguage) private var lang
    @EnvironmentObject private var store: AppStore
    private var hookFolder: String {
        if case .project(let path) = store.route { return path }
        return FileManager.default.homeDirectoryForCurrentUser.path
    }
    @ViewState private var verifiedFolder: String?
    @ViewState private var hook: CodexHookStatus?
    @ViewState private var reader = MCPSettingsReader()
    @ViewState private var state: MCPRegistrationState?
    @ViewState private var activity = MCPConnection.Activity.inactive
    @ViewState private var configuring = false
    @ViewState private var error: String?
    @ViewState private var alert: ConfigurationError?
    @ViewState private var showDetails = false
    @ViewState private var revision = 0

    private struct ConfigurationError: Identifiable {
        let id: String
        let retryWrite: Bool
    }

    private func configure() {
        guard !configuring else { return }
        configuring = true
        Task {
            do { try await reader.configure(agent) }
            catch {
                let reason = (error as? MCPRegistration.Problem)?.rawValue ?? "The client could not save the MCP configuration."
                alert = ConfigurationError(id: reason, retryWrite: true)
            }
            configuring = false
            revision += 1
        }
    }

    private var transportStatus: (title: String, detail: String, color: Color)? {
        guard state == .ready else {
            if state == .disabled { return ("Disabled", "Concertino MCP is disabled in the %@ configuration.", .secondary) }
            return nil
        }
        switch activity {
        case .inactive:
            return ("Configured", "The configuration is in place. This status updates when %@ connects.", .secondary)
        case .current:
            return ("Connected", "%@ has an active connection to this build of Concertino MCP.", .green)
        case .otherBuild:
            return ("Other build", "%@ is connected to a different build of Concertino MCP.", .orange)
        case .mixed:
            return ("Other build", "%@ is connected to both the current build and a different build of Concertino MCP.", .orange)
        }
    }

    private var connectionStatus: (title: String, color: Color)? {
        guard let transportStatus else { return nil }
        if agent == .codex, state == .ready {
            guard verifiedFolder == hookFolder, let hook else { return nil }
            if let issue = hook.issue { return (issue.title, hook == .unavailable ? .secondary : .orange) }
        }
        return (transportStatus.title, transportStatus.color)
    }

    private var reconnectGuide: String? {
        guard activity == .otherBuild || activity == .mixed else { return nil }
        switch agent {
        case .codex: return lang.text("After your tasks finish, open Settings → MCP servers in Codex. Click Restart if shown. Otherwise, quit and reopen Codex (or ChatGPT if you use Codex there).")
        case .antigravity: return lang.text("In Antigravity, open Customizations → Installed → MCP Servers. Next to concertino, choose ⋮ → Restart.")
        }
    }

    private var configurationAction: String? {
        switch state {
        case .missing: return "Set up"
        case .disabled: return "Enable"
        case .repair: return "Repair"
        case .ready, nil: return nil
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            AgentIcon(agent: agent, size: 16)
            Text(verbatim: agent.name)
            Spacer()
            if let status = connectionStatus {
                let guide = reconnectGuide
                let scope = agent == .codex && state == .ready ? lang.text("Hook checked for %@", displayPath(hookFolder)) : nil
                let hookDetail = scope == nil ? nil : hook.map { lang.text($0.issue?.detail ?? "The Codex prompt hook is enabled and trusted.") }
                let transportDetail = transportStatus.map { lang.text($0.detail, agent.name) }
                let detail = [transportDetail, hookDetail, scope, guide].compactMap { $0 }.joined(separator: "\n\n")
                Button {
                    showDetails.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Circle().fill(status.color).frame(width: 6, height: 6)
                        Text(lang.text(status.title))
                        if guide != nil || (agent == .codex && hook?.issue != nil) {
                            Image(systemName: "info.circle").accessibilityHidden(true)
                        }
                    }
                }
                .buttonStyle(.plain).font(.callout).foregroundStyle(.secondary)
                .accessibilityHint(detail)
                .popover(isPresented: $showDetails) {
                    Text(detail)
                        .font(.callout)
                        .lineLimit(nil)
                        .frame(width: 256, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(12)
                }
            }
            if configuring || (state == nil && error == nil) || (agent == .codex && state == .ready && verifiedFolder != hookFolder) {
                ProgressView().controlSize(.small).accessibilityLabel(lang.text("Checking MCP configuration"))
            } else if let error {
                Button(lang.text("Unavailable")) {
                    alert = ConfigurationError(id: error, retryWrite: false)
                }
                .help(lang.text(error))
            } else if let configurationAction {
                Button(lang.text(configurationAction), action: configure)
            }
        }
        .frame(minHeight: 24)
        .controlSize(.small).buttonBorderShape(.capsule)
        .task(id: "\(revision)|\(agent == .codex ? hookFolder : "")") {
            var recheck = true
            while !Task.isCancelled {
                let snapshot = await reader.snapshot(for: agent, recheck: recheck)
                guard !Task.isCancelled else { return }
                activity = snapshot.activity
                switch snapshot.registration {
                case let .success(value):
                    state = value
                    error = nil
                case let .failure(failure):
                    let reason = (failure as? MCPRegistration.Problem)?.rawValue ?? "The MCP configuration could not be read."
                    state = nil
                    error = reason
                }
                if agent == .codex, state == .ready {
                    let folder = hookFolder
                    let result = await CodexHookReader.shared.statuses(for: [folder], recheck: recheck)
                    guard !Task.isCancelled else { return }
                    hook = result[folder] ?? .unavailable
                    verifiedFolder = folder
                } else {
                    verifiedFolder = nil
                    hook = nil
                }
                recheck = false
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
        .alert(item: $alert) { issue in
            Alert(title: Text(lang.text("Concertino MCP · %@", agent.name)),
                  message: Text(lang.text(issue.id)),
                  primaryButton: .default(Text(lang.text("Try again"))) {
                      if issue.retryWrite { configure() } else { revision += 1 }
                  },
                  secondaryButton: .cancel(Text(lang.text("OK"))))
        }
    }
}
