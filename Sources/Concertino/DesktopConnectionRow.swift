import SwiftUI
import ConcertinoCore

struct SessionAgentBadges: View {
    let agents: [Agent]
    @ScaledMetric(relativeTo: .caption) private var rowHeight = DesignTokens.sessionMetadataHeight

    var body: some View {
        HStack(spacing: 10) {
            ForEach(agents, id: \.self) { agent in
                HStack(spacing: 5) {
                    AgentIcon(agent: agent, size: .inline)
                    Text(agent.name)
                }
            }
        }
        .font(.caption).foregroundStyle(.secondary)
        .frame(minHeight: rowHeight)
    }
}

struct DesktopConnectionRow: View {
    let path: String
    let agents: [Agent]

    var body: some View {
        let control = DesktopConnectionButton(path: path, agents: agents)
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { SessionAgentBadges(agents: agents); control }
                .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 5) { SessionAgentBadges(agents: agents); control }
        }
    }
}

struct DesktopConnectionButton: View {
    let path: String
    let agents: [Agent]
    @Environment(\.appLanguage) private var lang
    @EnvironmentObject private var store: AppStore

    @ViewState private var showStatus = false
    private var state: DesktopProjectConnection? { store.desktopConnections[path] }
    private let purpose = "Connect this project and allow Antigravity to create, continue, read, and look up linked chats through Concertino."

    var body: some View {
        if let action = store.pendingConnections[path] {
            connectButton(id: nil, progress: action)
        } else {
            idleControl
        }
    }

    @ViewBuilder private var idleControl: some View {
        switch state {
        case .connected(let id), .available(let id), .recoverable(let id):
            connectButton(id: id)
        case .update(let id), .offline(let id):
            connectButton(id: id)
                .contextMenu {
                    Button(lang.text("Disconnect")) { Task { await store.setDesktopConnection(false, path: path, id: id) } }
                }
        case .conflict:
            connectButton(id: nil)
        case .missing where agents.contains(.antigravity):
            connectButton(id: nil)
        case nil:
            connectButton(id: nil).hidden()
        case .missing:
            EmptyView()
        }
    }

    private var hint: String {
        if let error = store.connectionErrors[path] { return lang.text(error) }
        if let reason = state?.unavailableReason { return lang.text(reason) }
        if case .recoverable = state { return lang.text("Connect will restore this folder’s Antigravity project and set up its Concertino automation.") }
        if state?.isConnected == true {
            return store.projectLinks[path]?.guidance(in: lang) ?? lang.text("Checking MCP configuration")
        }
        return lang.text(purpose)
    }

    @ViewBuilder private func connectButton(id: String?, progress: ProjectConnectionAction? = nil) -> some View {
        let enabled = state?.isConnected == true
        let link = store.projectLinks[path]
        let actionTitle: String = switch state {
        case .offline: "Reconnect"
        case .update: "Update"
        case .connected: link?.title ?? "Enabled"
        default: "Connect"
        }
        let title = lang.text(progress?.rawValue ?? actionTitle)
        Button {
            if enabled { showStatus = true }
            else { Task { await store.setDesktopConnection(true, path: path, id: id) } }
        } label: {
            HStack(spacing: 4) {
                if enabled && progress == nil {
                    Circle().fill(link?.color ?? .gray).frame(width: 6, height: 6)
                        .accessibilityHidden(true)
                }
                Text(title).lineLimit(1)
            }
            .fixedSize()
        }
        .disabled(progress != nil)
        .popover(isPresented: $showStatus) {
            VStack(alignment: .leading, spacing: 10) {
                Text(hint).font(.callout).fixedSize(horizontal: false, vertical: true)
                Button(lang.text("Disconnect")) {
                    showStatus = false
                    Task { await store.setDesktopConnection(false, path: path, id: id) }
                }
                .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 12))
            }.frame(width: 250, alignment: .leading).padding(12)
        }
        .help(progress == nil ? hint : title).accessibilityLabel(title).accessibilityHint(progress == nil ? hint : "")
        .font(.subheadline)
        .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 9, minimumHeight: DesignTokens.sessionMetadataHeight))
        .onChange(of: enabled) { _, isEnabled in if !isEnabled { showStatus = false } }
    }
}

extension ProjectLinkStatus {
    func guidance(in lang: AppLanguage) -> String {
        switch self {
        case .hookIssue(let hook): lang.text(hook.issue?.detail ?? "Checking MCP configuration")
        case .antigravityHookIssue(let hook): lang.text(hook.issue?.detail ?? "Checking MCP configuration")
        case .otherBuild(let agent): lang.text("%@ is connected to a different build of Concertino MCP.", agent.name)
        case .waitingForClients: lang.text("This project is enabled. Check the connection for each client in Settings → Concertino MCP.")
        case .connected: lang.text("Concertino tools are allowed in this project.")
        }
    }
}

private extension ProjectLinkStatus {
    var title: String {
        switch self {
        case .connected: "Connected"
        case .waitingForClients: "Enabled"
        case .otherBuild: "Other build"
        case .hookIssue(let hook): hook.issue?.title ?? "Unverified"
        case .antigravityHookIssue(let hook): hook.issue?.title ?? "Unverified"
        }
    }

    var color: Color {
        switch self {
        case .connected: .green
        case .waitingForClients, .hookIssue(.unavailable): .gray
        case .hookIssue, .antigravityHookIssue, .otherBuild: .orange
        }
    }
}
