import SwiftUI
import ConcertinoCore

struct MCPSettingsSection: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: "Concertino MCP").font(.headline)
            ForEach(Agent.allCases, id: \.self) { agent in
                MCPClientRow(agent: agent)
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
            Text(verbatim: agent.name).lineLimit(1)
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
                        Circle().fill(status.color).frame(width: 7, height: 7).accessibilityHidden(true)
                        Text(lang.text(status.title))
                        if guide != nil || (agent == .codex && hook?.issue != nil) {
                            Image(systemName: "info.circle").accessibilityHidden(true)
                        }
                    }
                }
                .buttonStyle(InlineActionStyle(inset: 9)).font(.body).foregroundStyle(.secondary)
                .padding(.trailing, -9)
                .accessibilityHint(detail)
                .popover(isPresented: $showDetails) {
                    Text(detail)
                        .font(.body)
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
        .font(.body)
        .frame(minHeight: 28)
        .controlSize(.regular).buttonBorderShape(.capsule)
        .task(id: "\(revision)|\(agent == .codex ? hookFolder : "")") {
            var recheck = true
            while !Task.isCancelled {
                let snapshot = await MCPSettingsReader.shared.snapshot(for: agent, recheck: recheck)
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
