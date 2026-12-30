import ConcertinoCore
import Foundation

extension EnsembleProject {
    func matchesConnection(_ connection: DesktopProjectConnection?) -> Bool {
        guard case .connected(let id) = connection else { return false }
        return reference(for: .antigravity)?.projectID == id
    }

    func acceptsDesigner(_ session: Session) -> Bool {
        session.supportsOriginalDesktop(in: path) &&
            (session.agent != .antigravity || session.projectID == reference(for: .antigravity)?.projectID) &&
            conversations(for: session.agent).contains { $0.hasSameDesktopSource(as: session, in: path) }
    }
}

/// The only text accepted for a handoff is the visible, user-prepared draft.
/// Never derive a request from session titles, transcripts or run results.
extension AppStore {
    // A merged sidebar row is a display group, never a source of missing conversations.
    func ensembleDraftProject(at path: String, designer: Session? = nil) -> EnsembleProject? {
        guard canCollaborate, tree.group[path] != nil, let project = ensembleProject(at: path), project.ready,
              designer.map(project.acceptsDesigner) ?? true else { return nil }
        return project
    }

    func isEnsembleConnected(_ project: EnsembleProject) -> Bool {
        isProjectConnected(project.path) && project.matchesConnection(desktopConnections[project.path])
    }

    func openEnsembleDraft(_ text: String, at path: String) {
        guard ensembleDraftProject(at: path) != nil else {
            alert = "The calling project or session link has changed."
            return
        }
        guard !ensemble.phase.locked, !ensemble.quitting else {
            alert = "Finish the current Ensemble run before opening a draft."
            return
        }
        guard StudioDraft.isValid(text) else {
            alert = "Enter a request of up to 48 KB."
            return
        }
        openDetail(.ensemble(path)) { store in
            guard !store.ensemble.phase.locked, !store.ensemble.quitting,
                  store.ensembleDraftProject(at: path) != nil else {
                store.alert = "The calling project or session link has changed."
                return
            }
            store.ensemble.chooseProject(path)
            if !store.ensemble.prepareHandoff(text, at: path) {
                store.alert = "This folder already has a draft. Finish or clear it first."
            }
        }
    }
}

enum StudioDraft {
    static func isValid(_ text: String) -> Bool {
        text.utf8.count <= 48_000 && !text.utf8.contains(0) &&
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
