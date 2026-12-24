import SwiftUI
import ConcertinoCore

extension AutoHandoffs {
    // Keep an existing opt-in revocable when its desktop bridge goes offline.
    // Never transfer it to a new project that reuses the same folder.
    func switchTarget(path: String, connection: DesktopProjectConnection?) -> String? {
        switch connection {
        case .connected(let id): id
        case .offline(let id), .update(let id), .available(let id), .recoverable(let id):
            isEnabled(path: path, project: id) ? id : nil
        case .missing, .conflict, nil: nil
        }
    }
}

/// An authorization may finish before either client has refreshed its MCP
/// registration. Persist only the exact new grant while waiting. Discovery,
/// reconnecting, launching and changing folders never enqueue a preference.
struct ProjectReviewDefaults {
    private static let key = "projectReview.pending.v1"
    private let defaults: UserDefaults
    private(set) var pending: [String: String]

    init(defaults: UserDefaults) {
        self.defaults = defaults
        pending = defaults.dictionary(forKey: Self.key) as? [String: String] ?? [:]
    }

    mutating func register(path: String, project: String) {
        guard !path.isEmpty, UUID(uuidString: project) != nil else { return }
        pending[path] = project
        defaults.set(pending, forKey: Self.key)
    }

    mutating func cancel(path: String, project: String) {
        guard pending[path] == project else { return }
        pending[path] = nil
        if pending.isEmpty { defaults.removeObject(forKey: Self.key) }
        else { defaults.set(pending, forKey: Self.key) }
    }

    mutating func consume(path: String, connection: DesktopProjectConnection?, link: ProjectLinkStatus?) -> Bool {
        guard let id = pending[path], let connection else { return false }
        switch connection {
        case .connected(id):
            guard link == .connected else { return false }
            cancel(path: path, project: id)
            return true
        case .offline(id), .update(id): return false
        default:
            // Revoked, ambiguous, or now owned by a different project.
            cancel(path: path, project: id)
            return false
        }
    }
}

struct ProjectReviewPreference: View {
    @EnvironmentObject private var store: AppStore
    let path: String

    var body: some View {
        if store.canCollaborate,
           let id = store.autoHandoffs.switchTarget(path: path, connection: store.desktopConnections[path]),
           store.isProjectConnected(path) || store.autoHandoffs.isEnabled(path: path, project: id) {
            ProjectReviewSwitch(enabled: Binding(
                get: { store.autoHandoffs.isEnabled(path: path, project: id) },
                set: { store.setAutoHandoffs($0, path: path, project: id) }
            ), available: store.isProjectConnected(path))
            .disabled(store.pendingConnections[path] != nil)
        }
    }
}

struct ProjectReviewSwitch: View {
    @Environment(\.appLanguage) private var lang
    @Binding var enabled: Bool
    let available: Bool

    var body: some View {
        let hint = lang.text(available
            ? "Either client can suggest a review. Nothing is sent to the other client without your approval."
            : "Suggestions are paused until both clients reconnect. You can still turn them off.")
        HStack(spacing: 6) {
            Image(systemName: "checkmark.bubble")
                .font(.system(size: 13, weight: .medium)).frame(width: 18, height: 18)
                .foregroundStyle(.secondary).accessibilityHidden(true)
            Text(lang.text("MCP review suggestions")).lineLimit(1)
            CardHelpButton(label: lang.text("MCP review suggestions"), message: hint)
            Spacer(minLength: 4)
            Toggle(lang.text("MCP review suggestions"), isOn: $enabled)
                .toggleStyle(AppSwitchStyle()).controlSize(.mini)
                .disabled(!available && !enabled)
                .accessibilityHint(hint)
        }
        .help(hint)
        .frame(minHeight: 30)
    }
}
