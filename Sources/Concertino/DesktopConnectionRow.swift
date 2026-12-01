import SwiftUI
import ConcertinoCore

struct DesktopConnectionRow: View {
    let path: String
    @Environment(\.appLanguage) private var lang
    @EnvironmentObject private var store: AppStore
    @ViewState private var state: DesktopProjectConnection?
    @ViewState private var connecting = false
    @ViewState private var error: String?

    private static let helper = Bundle.main.url(forResource: "DesktopSidecar", withExtension: "py", subdirectory: "Probe")
        ?? Bundle.module.url(forResource: "DesktopSidecar", withExtension: "py", subdirectory: "Probe")
    private static let revision = DesktopProjectConnection.revision(of: helper)
    private let purpose = "Start or continue Antigravity conversations in this project from Codex."

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Image(systemName: "link").foregroundStyle(.secondary)
                Text(lang.text("Antigravity Desktop"))
                Spacer()
                if connecting {
                    ProgressView().controlSize(.small)
                    Text(lang.text("Connecting…")).foregroundStyle(.secondary)
                } else {
                    switch state {
                    case .available(let id): action("Connect", id: id)
                    case .update(let id): action("Update connection", id: id)
                    case .connected:
                        Label(lang.text("Connected"), systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.secondary).symbolRenderingMode(.hierarchical)
                    case .offline(let id):
                        Text(lang.text("Offline")).foregroundStyle(.secondary)
                        action("Retry", id: id)
                    case .missing: Text(lang.text("Project not added")).foregroundStyle(.secondary)
                    case .conflict: Text(lang.text("Unavailable")).foregroundStyle(.secondary)
                    case nil: ProgressView().controlSize(.small)
                    }
                }
            }
            .font(.callout)
            .frame(minHeight: 24)
            if let hint {
                Text(hint).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .help(lang.text(purpose))
        .task(id: store.libraryVisible) {
            guard store.libraryVisible else { return }
            while !Task.isCancelled {
                await refresh()
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
            }
        }
    }

    private var hint: String? {
        if let error { return error }
        if connecting { return nil }
        switch state {
        case .offline: return lang.text("Open Antigravity Desktop to reconnect.")
        case .missing: return lang.text("Add this folder to Projects in Antigravity Desktop.")
        case .conflict: return lang.text("Check this folder’s project and existing connection in Antigravity Desktop.")
        default: return nil
        }
    }

    private func refresh() async {
        let path = path, revision = Self.revision
        let observed = await Task.detached(priority: .utility) {
            DesktopProjectConnection.status(path: path, revision: revision)
        }.value
        guard !Task.isCancelled else { return }
        state = observed
        if observed == .connected { error = nil }
    }

    private func action(_ title: String, id: String) -> some View {
        Button(lang.text(title)) {
            guard !connecting, let helper = Self.helper else { return }
            connecting = true
            error = nil
            Task {
                do {
                    let path = path
                    try await Task.detached(priority: .userInitiated) {
                        try DesktopProjectConnection.connect(path: path, id: id, helper: helper)
                    }.value
                } catch { self.error = lang.text("Connection failed.") + " " + error.localizedDescription }
                await refresh()
                connecting = false
            }
        }
        .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small)
        .disabled(Self.helper == nil)
        .accessibilityHint(lang.text(purpose))
    }
}
