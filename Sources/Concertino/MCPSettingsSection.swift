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

private actor MCPSettingsReader {
    private let registration = MCPRegistration(executable: Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]))
    private var stamp: FileStamp?
    private var cached: Result<MCPRegistrationState, Error>?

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

    private var connectionStatus: (title: String, detail: String, color: Color)? {
        switch activity {
        case .inactive:
            if state == .disabled {
                return ("Disabled", "Concertino MCP is disabled in the %@ configuration.", .secondary)
            }
            guard state == .ready else { return nil }
            return ("Configured", "The configuration is in place. This status updates when %@ connects.", .secondary)
        case .current:
            return ("Connected", "%@ has an active connection to this build of Concertino MCP.", .green)
        case .otherBuild:
            return ("Connected", "%@ is connected to a different build of Concertino MCP.", .orange)
        case .mixed:
            return ("Connected", "%@ is connected to both the current build and a different build of Concertino MCP.", .orange)
        }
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
                let detail = [lang.text(status.detail, agent.name), guide].compactMap { $0 }.joined(separator: "\n\n")
                Button {
                    showDetails.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Circle().fill(status.color).frame(width: 6, height: 6)
                        Text(lang.text(status.title))
                        if guide != nil {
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
            if configuring || (state == nil && error == nil) {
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
        .task(id: revision) {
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
