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
    private let purpose = "Start or continue Antigravity conversations in this project from Codex."

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 9) { SessionAgentBadges(agents: agents); control }
                .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 5) { SessionAgentBadges(agents: agents); control }
        }
    }

    @ViewBuilder private var control: some View {
        switch state {
        case .connected(let id), .available(let id):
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
        if let error = store.connectionErrors[path] { return lang.text("Connection failed.") + " " + error }
        switch state {
        case .connected: return lang.text("Codex can start Antigravity Desktop chats in this project. Click to disconnect.")
        case .missing: return lang.text("Add this folder to Projects in Antigravity Desktop.")
        case .conflict: return lang.text("Check this folder’s project and existing connection in Antigravity Desktop.")
        default: return lang.text(purpose)
        }
    }

    @ViewBuilder private func connectButton(id: String?) -> some View {
        let connected = state?.isConnected == true
        let title = lang.text(connected ? "Connected" : "Connect")
        let button = Button {
            if let id { Task { await store.setDesktopConnection(!connected, path: path, id: id) } }
        } label: {
            HStack(spacing: 5) {
                Circle().fill(connected ? Color.green : .gray).frame(width: 6, height: 6)
                ZStack {
                    Text(lang.text("Connect")).hidden()
                    Text(lang.text("Connected")).hidden()
                    Text(title)
                }
            }
            .fixedSize()
        }
        .disabled(id == nil || store.connectingProjects.contains(path))
        .help(hint).accessibilityLabel(title).accessibilityHint(hint)
        .controlSize(.small).buttonBorderShape(.capsule)
        #if compiler(>=6.2)
        if #available(macOS 26, *) { button.buttonStyle(.glass) } else { button.buttonStyle(.bordered) }
        #else
        button.buttonStyle(.bordered)
        #endif
    }
}
