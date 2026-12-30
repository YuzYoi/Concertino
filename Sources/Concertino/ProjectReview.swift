import Foundation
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
