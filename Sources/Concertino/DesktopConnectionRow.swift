import SwiftUI
import ConcertinoCore

struct SessionAgentBadges: View {
    let agents: [Agent]
    @ScaledMetric(relativeTo: .caption) private var rowHeight: CGFloat = 20

    var body: some View {
        HStack(spacing: 10) {
            ForEach(agents, id: \.self) { agent in
                HStack(spacing: 4) {
                    AgentIcon(agent: agent, size: 13)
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
    @Environment(\.appLanguage) private var lang
    @EnvironmentObject private var store: AppStore

    private var state: DesktopProjectConnection? { store.desktopConnections[path] }
    private let purpose = "Connect this project and allow Antigravity to create, continue, read, and look up linked chats through Concertino."

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 9) { SessionAgentBadges(agents: agents); control }
                .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 5) { SessionAgentBadges(agents: agents); control }
        }
    }

    @ViewBuilder private var control: some View {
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
        if state?.isConnected == true { return lang.text("Concertino tools are allowed in this project. Click to disconnect.") }
        return lang.text(purpose)
    }

    @ViewBuilder private func connectButton(id: String?, progress: ProjectConnectionAction? = nil) -> some View {
        let connected = state?.isConnected == true
        let title = lang.text(progress?.rawValue ?? (connected ? "Connected" : "Connect"))
        let button = Button {
            Task { await store.setDesktopConnection(!connected, path: path, id: id) }
        } label: {
            HStack(spacing: 4) {
                Circle().fill(connected && progress == nil ? Color.green : .gray).frame(width: 6, height: 6)
                Text(title).lineLimit(1)
            }
            .fixedSize()
        }
        .disabled(progress != nil)
        .help(progress == nil ? hint : title).accessibilityLabel(title).accessibilityHint(progress == nil ? hint : "")
        .controlSize(.small).buttonBorderShape(.capsule)
        #if compiler(>=6.2)
        if #available(macOS 26, *) { button.buttonStyle(.glass) } else { button.buttonStyle(.bordered) }
        #else
        button.buttonStyle(.bordered)
        #endif
    }
}
