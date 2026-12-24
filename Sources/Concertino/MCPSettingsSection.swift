import SwiftUI
import ConcertinoCore

struct MCPSettingsSection: View {
    let agents: [Agent]
    let metrics: SettingsMetrics
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsHeading("Concertino MCP")
            ForEach(agents, id: \.self) { agent in
                MCPClientRow(agent: agent).frame(minHeight: metrics.rowHeight)
            }
        }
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

extension AntigravityHookStatus {
    var issue: (title: String, detail: String)? {
        let detail = "Check the Concertino PreInvocation hook in Antigravity. Use the README to reinstall it for this copy of the app."
        switch self {
        case .ready: return nil
        case .missing: return ("Hook missing", detail)
        case .disabled: return ("Hook disabled", detail)
        case .unavailable: return ("Unverified", detail)
        }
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
    @ViewState private var antigravityHook: AntigravityHookStatus?
    @ViewState private var state: MCPRegistrationState?
    @ViewState private var activity = MCPConnection.Activity.inactive
    @ViewState private var projectActivity = MCPConnection.Activity.inactive
    @ViewState private var configuring = false
    @ViewState private var error: String?
    @ViewState private var alert: ConfigurationError?
    @ViewState private var revision = 0

    private struct ConfigurationError: Identifiable {
        let id: String
        let retryWrite: Bool
    }

    private func configure() {
        guard !configuring else { return }
        configuring = true
        Task {
            do { try await MCPSettingsReader.shared.configure(agent) }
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
        if projectActivity == .current && (activity == .otherBuild || activity == .mixed) {
            return ("Reconnect for new tools", "Projects are connected. Reconnect %@ to use Ensemble and local commands in a chat.", .orange)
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
        if agent == .antigravity, state == .ready {
            guard let antigravityHook else { return nil }
            if let issue = antigravityHook.issue { return (issue.title, .orange) }
        }
        return (transportStatus.title, transportStatus.color)
    }

    private var reconnectGuide: String? {
        guard activity == .otherBuild || activity == .mixed else { return nil }
        switch agent {
        case .codex: return lang.text("When tasks finish, restart the server in Codex Settings → MCP servers, or reopen Codex or ChatGPT.")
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
        HStack(spacing: 9) {
            AgentIcon(agent: agent).frame(width: 18)
            Text(verbatim: agent.name).lineLimit(1)
            Spacer()
            if let status = connectionStatus {
                let guide = reconnectGuide
                let scope = agent == .codex && state == .ready ? lang.text("Hook checked for %@", displayPath(hookFolder)) : nil
                let hookDetail = agent == .antigravity ? antigravityHook?.issue.map { lang.text($0.detail) }
                    : hook.map { lang.text($0.issue?.detail ?? "The Codex prompt hook is enabled and trusted.") }
                let transportDetail = transportStatus.map { lang.text($0.detail, agent.name) }
                let detail = [transportDetail, hookDetail, scope, guide].compactMap { $0 }.joined(separator: "\n\n")
                let title = lang.text(status.title)
                InfoButton(label: "\(agent.name) · \(title) · \(lang.text("Connection details"))",
                           status: (title, status.color)) {
                    Text(verbatim: detail)
                        .font(.callout).lineSpacing(2)
                        .lineLimit(nil)
                        .frame(width: 264, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(12)
                }
                .accessibilityHint(detail)
            }
            if configuring || (state == nil && error == nil) || (agent == .codex && state == .ready && verifiedFolder != hookFolder) {
                ProgressView().controlSize(.small).accessibilityLabel(lang.text("Checking MCP configuration"))
            } else if let error {
                Button(lang.text("Unavailable")) {
                    alert = ConfigurationError(id: error, retryWrite: false)
                }
                .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 12))
                .help(lang.text(error))
            } else if let configurationAction {
                Button(lang.text(configurationAction), action: configure)
                    .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 12))
            }
        }
        .font(.body)
        .task(id: "\(revision)|\(agent == .codex ? hookFolder : "")") {
            var recheck = true
            while !Task.isCancelled {
                let snapshot = await MCPSettingsReader.shared.snapshot(for: agent, recheck: recheck)
                guard !Task.isCancelled else { return }
                activity = snapshot.activity
                projectActivity = snapshot.projectActivity
                switch snapshot.registration {
                case let .success(value):
                    state = value
                    error = nil
                case let .failure(failure):
                    let reason = (failure as? MCPRegistration.Problem)?.rawValue ?? "The MCP configuration could not be read."
                    state = nil
                    error = reason
                }
                if agent == .antigravity, state == .ready {
                    antigravityHook = await MCPSettingsReader.shared.antigravityHook(recheck: recheck)
                } else { antigravityHook = nil }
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
