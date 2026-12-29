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
            guard store.ensemble.draft.isEmpty else {
                // Matching text can still be a reply to a private session
                // or have automatic dispatch enabled.
                if store.ensemble.draft != text || store.ensemble.selectedSession != nil || !store.ensemble.confirm {
                    store.alert = "This folder already has a draft. Finish or clear it first."
                }
                return
            }
            // A prepared brief starts a fresh conversation, retaining only
            // the folder's chosen client and its existing model preferences.
            store.ensemble.chooseDesigner(store.ensemble.chosenDesigner)
            store.ensemble.confirm = true
            store.ensemble.draft = text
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

/// This is a reader shortcut. Selecting a conversation here never chooses
/// a Designer, changes a draft or sends a message to either client.
struct StudioConversations: View {
    @Environment(\.appLanguage) private var lang
    @EnvironmentObject private var store: AppStore
    @ViewState private var presented = false
    let sessions: [Session]
    let compact: Bool
    private static let previewCount = 4

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(lang.text("Recent sessions")).font(AppTypography.sectionTitle)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                if sessions.count > Self.previewCount {
                    Button { presented.toggle() } label: {
                        HStack(spacing: 5) {
                            Text(lang.text("All sessions"))
                            Image(systemName: "chevron.down").font(.system(size: 9, weight: .medium))
                        }
                        .font(.callout)
                    }
                    .buttonStyle(InlineActionStyle(inset: 6, minimumHeight: 28, presented: presented))
                    .accessibilityLabel(lang.text("Show all sessions"))
                    .popover(isPresented: $presented, arrowEdge: .bottom) {
                        StudioSessionList(sessions: sessions) { id in
                            presented = false
                            store.openInLibrary(id, rememberRoute: true)
                        }
                    }
                }
            }
            .frame(height: 30)
            ForEach(sessions.prefix(Self.previewCount)) { session in
                let title = session.displayTitle(in: lang)
                Button { store.openInLibrary(session.id, rememberRoute: true) } label: {
                    HStack(spacing: 10) {
                        if compact {
                            AgentIcon(agent: session.agent, size: .inline)
                        } else {
                            SessionFace(session: session, size: 28)
                        }
                        Text(verbatim: title).lineLimit(1)
                        Spacer(minLength: 2)
                        if !compact {
                            Text(verbatim: session.clientName).font(.callout).foregroundStyle(.secondary).fixedSize()
                        }
                        Text(lang.compactDateOrTime(session.updated, relativeTo: .now))
                            .font(.callout).monospacedDigit().foregroundStyle(.secondary)
                            .fixedSize().frame(minWidth: 66, alignment: .trailing)
                    }
                    .padding(.horizontal, 7).frame(height: 36)
                }
                .buttonStyle(DetailRowStyle())
                .help([title, session.clientName, lang.timestamp(session.updated)].joined(separator: " · "))
                .accessibilityHint(lang.text("Open conversation"))
            }
        }
    }
}

private struct StudioSessionList: View {
    @Environment(\.appLanguage) private var lang
    @ViewState private var search = ""
    @FocusState private var focused: Bool
    let sessions: [Session]
    let open: (String) -> Void

    var body: some View {
        let query = SessionQuery(search.trimmingCharacters(in: .whitespacesAndNewlines), in: lang)
        let matches = search.isEmpty ? sessions : sessions.filter(query.matches)
        VStack(alignment: .leading, spacing: 5) {
            if sessions.count > 6 || !search.isEmpty {
                LibrarySearchField(label: "Search this project by session title or ID", prompt: "Search titles",
                                   text: $search, focused: $focused)
                    .padding(.horizontal, 4)
            }
            if matches.isEmpty {
                Text(lang.text("No matching sessions")).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 46)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(matches) { session in
                            let title = session.displayTitle(in: lang)
                            Button { open(session.id) } label: {
                                HStack(spacing: 10) {
                                    SessionFace(session: session, size: 32)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(verbatim: title).lineLimit(1)
                                        HStack(spacing: 5) {
                                            AgentIcon(agent: session.agent, size: .inline)
                                            Text(verbatim: session.clientName)
                                            Spacer(minLength: 2)
                                            Text(verbatim: lang.timestamp(session.updated)).monospacedDigit()
                                        }
                                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                                .padding(.horizontal, 9).frame(height: 48)
                            }
                            .buttonStyle(DetailRowStyle()).help(title)
                        }
                    }
                }
                .frame(height: CGFloat(min(6, matches.count)) * 48)
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .padding(7).frame(width: 350)
    }
}
