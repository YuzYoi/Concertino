import ConcertinoCore
import SwiftUI

/// The only text accepted for a handoff is the visible, user-prepared draft.
/// Never derive a request from session titles, transcripts or run results.
extension AppStore {
    func openEnsembleDraft(_ text: String, at path: String) {
        guard !path.isEmpty, tree.group[path] != nil else {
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
            guard !store.ensemble.phase.locked, !store.ensemble.quitting, store.tree.group[path] != nil else {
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

enum StudioDraft: CaseIterable, Identifiable {
    case plan, review, recap

    var id: Self { self }
    var title: String {
        switch self {
        case .plan: "Plan next steps"
        case .review: "Review changes"
        case .recap: "Summarize progress"
        }
    }
    var request: String {
        switch self {
        case .plan: "Read the project notes and propose the next three tasks. Include a way to verify each one. Leave the files unchanged."
        case .review: "Review the latest changes for regressions. List the most important findings first, with file references and a test for each. Leave the files unchanged."
        case .recap: "Summarize what is complete, what is blocked and what to do next, citing evidence in the project files. Leave the files unchanged."
        }
    }

    static func isValid(_ text: String) -> Bool {
        text.utf8.count <= 48_000 && !text.utf8.contains(0) &&
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

struct StudioSuggestions: View {
    @Environment(\.appLanguage) private var lang
    let insert: (String) -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 5) {
                ForEach(StudioDraft.allCases) { draft in
                    let prompt = lang.text(draft.request)
                    Button(lang.text(draft.title)) { insert(prompt) }
                        .font(.callout)
                        .buttonStyle(InlineActionStyle(inset: 7, minimumHeight: 28))
                        .help(prompt)
                        .accessibilityHint(lang.text("Insert an editable draft"))
                }
            }
            .fixedSize()
            Menu {
                ForEach(StudioDraft.allCases) { draft in
                    Button(lang.text(draft.title)) { insert(lang.text(draft.request)) }
                }
            } label: {
                EnsembleMenuLabel(title: lang.text("Draft ideas"))
            }
            .ensembleMenu(lang.text("Insert an editable draft"), value: lang.text("Draft ideas"))
        }
    }
}
