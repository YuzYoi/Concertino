import SwiftUI
import ConcertinoCore

struct SessionAgentBadges: View {
    let agents: [Agent]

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
        VStack(alignment: .leading, spacing: 5) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 9) { SessionAgentBadges(agents: agents); control }
                    .fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 5) { SessionAgentBadges(agents: agents); control }
            }
            if let hint {
                Text(hint).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .help(lang.text(purpose))
    }

    @ViewBuilder private var control: some View {
        if store.connectingProjects.contains(path) {
            HStack(spacing: 5) {
                ProgressView().controlSize(.mini)
                Text(lang.text("Connecting…"))
            }.font(.caption).foregroundStyle(.secondary)
        } else {
            switch state {
            case .available(let id): action("Connect", id: id)
            case .update(let id): action("Update connection", id: id)
            case .connected:
                HStack(spacing: 5) {
                    Circle().fill(.green).frame(width: 6, height: 6).accessibilityHidden(true)
                    Text(lang.text("Connected"))
                }.font(.caption).foregroundStyle(.secondary)
            case .offline(let id):
                HStack(spacing: 6) {
                    Text(lang.text("Offline")).font(.caption).foregroundStyle(.secondary)
                    action("Retry", id: id)
                }
            case .conflict: Text(lang.text("Unavailable")).font(.caption).foregroundStyle(.secondary)
            case .missing, nil: EmptyView()
            }
        }
    }

    private var hint: String? {
        if let error = store.connectionErrors[path] { return lang.text("Connection failed.") + " " + error }
        if store.connectingProjects.contains(path) { return nil }
        switch state {
        case .available: return lang.text(purpose)
        case .offline: return lang.text("Open Antigravity Desktop to reconnect.")
        case .missing where agents.contains(.antigravity): return lang.text("Add this folder to Projects in Antigravity Desktop.")
        case .conflict: return lang.text("Check this folder’s project and existing connection in Antigravity Desktop.")
        default: return nil
        }
    }

    @ViewBuilder private func action(_ title: String, id: String) -> some View {
        let button = Button(lang.text(title)) { Task { await store.connectDesktop(path: path, id: id) } }
            .accessibilityHint(lang.text(purpose)).controlSize(.small).buttonBorderShape(.capsule)
        #if compiler(>=6.2)
        if #available(macOS 26, *) { button.buttonStyle(.glass) } else { button.buttonStyle(.bordered) }
        #else
        button.buttonStyle(.bordered)
        #endif
    }
}
