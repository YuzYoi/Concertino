import SwiftUI
import ConcertinoCore

struct MessageSearchRequest: Identifiable {
    let id = UUID()
    let text: String
    var project: String? = nil
}

enum MessageHighlight {
    static func string(_ text: String, terms: [String]) -> AttributedString {
        marked(AttributedString(text), terms: terms)
    }

    static func marked(_ text: AttributedString, terms: [String]) -> AttributedString {
        var value = text
        // Bound the number of style runs, including repeated single-character hits.
        var remaining = 80
        for term in terms where !term.isEmpty && remaining > 0 {
            var start = value.startIndex
            while start < value.endIndex, remaining > 0,
                  let range = value[start...].range(of: term, options: MessageQuery.options),
                  !range.isEmpty {
                value[range].backgroundColor = Color.yellow.opacity(0.32)
                start = range.upperBound
                remaining -= 1
            }
        }
        return value
    }
}

struct LibraryPanelHeader: View {
    @Environment(\.appLanguage) private var lang
    @Environment(\.dismiss) private var dismiss
    let title: String
    var close: (() -> Void)? = nil

    var body: some View {
        HStack {
            Text(lang.text(title)).font(AppTypography.dialogTitle).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            HeaderIconButton(action: { if let close { close() } else { dismiss() } }) {
                Image(systemName: "xmark").font(.system(size: 12, weight: .medium))
            }.keyboardShortcut(.cancelAction).help(lang.text("Close")).accessibilityLabel(lang.text("Close"))
        }
    }
}

/// Changes to search criteria reset the page. Background rescans update
/// the same list in place and must not discard a reader's scroll position.
struct MessageSearchPage {
    struct Criteria: Hashable {
        let text: String
        var path: String?
        var agent: Agent?
        var role: Bool?
        var days = 0
        var sources = 0

        var valid: Bool { !text.isEmpty && text.count <= 256 }
    }

    struct Job: Equatable {
        let criteria: Criteria
        let revision: Int
        let limit: Int
    }

    private(set) var completed: Job?
    private(set) var result = MessageResults()
    private var criteria: Criteria?
    private var limit = 100

    func job(_ input: Criteria, revision: Int) -> Job {
        Job(criteria: input, revision: revision, limit: criteria == input ? limit : 100)
    }

    func visible(for input: Criteria) -> MessageResults {
        criteria == input ? result : MessageResults()
    }

    mutating func showMore() { limit += 100 }

    mutating func begin(_ job: Job) {
        guard criteria != job.criteria else { return }
        criteria = job.criteria
        limit = job.limit
        result = MessageResults()
        completed = nil
    }

    mutating func accept(_ matches: MessageResults, job: Job, final: Bool) {
        guard job.criteria == criteria, job.limit == limit, final || completed == nil else { return }
        result = matches
        if final { completed = job }
    }
}

struct MessageSearchPanel: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @Environment(\.dismiss) private var dismiss
    @ViewState private var text: String
    @ViewState private var project: String?
    @ViewState private var agent: Agent?
    @ViewState private var days = 0
    @ViewState private var role: Bool?
    @ViewState private var page = MessageSearchPage()
    @FocusState private var focused: Bool

    init(_ request: MessageSearchRequest) {
        _text = ViewState(initialValue: request.text)
        _project = ViewState(initialValue: request.project)
    }

    private var input: MessageSearchPage.Criteria {
        .init(text: text.trimmingCharacters(in: .whitespacesAndNewlines),
              path: project, agent: store.detectedAgents.count > 1 ? agent : nil,
              role: role, days: days, sources: store.sourceGeneration)
    }

    private var job: MessageSearchPage.Job {
        page.job(input, revision: store.libraryRevision)
    }

    private var projectName: String {
        guard let project else { return lang.text("All projects") }
        return project.isEmpty ? lang.text("Standalone") : store.treeLabel(project)
    }

    private var filters: some View {
        HStack(spacing: 12) {
            InlineValueMenu(title: lang.text("Project"), value: projectName) {
                Button(lang.text("All projects")) { project = nil }
                Button(lang.text("Standalone")) { project = "" }
                Divider()
                ForEach(store.tree.projects.filter { !$0.path.isEmpty }) { item in
                    Button(store.treeLabel(item.path)) { project = item.path }
                }
            }
            Spacer(minLength: 0)
            if store.detectedAgents.count > 1 {
                InlineValueMenu(title: lang.text("Agent"), value: agent?.name ?? lang.text("All agents")) {
                    Button(lang.text("All agents")) { agent = nil }
                    ForEach(store.detectedAgents, id: \.self) { item in Button(item.name) { agent = item } }
                }.fixedSize()
            }
            InlineValueMenu(title: lang.text("Author"), value: lang.text(role.map { $0 ? "You" : "Assistant" } ?? "All authors")) {
                Button(lang.text("All authors")) { role = nil }
                Button(lang.text("You")) { role = true }
                Button(lang.text("Assistant")) { role = false }
            }.fixedSize()
            InlineValueMenu(title: lang.text("Date"), value: period(days)) {
                ForEach([0, 1, 7, 30], id: \.self) { n in Button(period(n)) { days = n } }
            }.fixedSize()
        }
        .font(.callout)
    }

    private func period(_ count: Int) -> String {
        lang.text(count == 0 ? "All time" : count == 1 ? "Today" : count == 7 ? "Last 7 Days" : "Last 30 Days")
    }

    private func row(_ match: MessageMatch, session: Session, terms: [String]) -> some View {
        let context = store.searchResultContext(for: session, in: lang)
        let client = session.isCodexCLI || session.isAntigravityCLI ? session.agent.name : session.clientName
        let author = match.address.isUser ? lang.text("You") : client
        let repeated = !match.address.isUser && (context == author || context.hasPrefix(author + " · "))
        return Button {
            dismiss()
            store.openMessage(match.address, terms: terms)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 7) {
                    OpticalIcon(source: .agent(session.agent), symbolSize: 13, weight: .regular, boxSize: 16)
                    Text(verbatim: session.displayTitle(in: lang)).lineLimit(1).font(AppTypography.sectionTitle)
                    Spacer(minLength: 4)
                    if let date = match.date {
                        Text(verbatim: lang.timestamp(date)).font(.caption).foregroundStyle(.secondary).fixedSize()
                    }
                }
                Text(MessageHighlight.string(match.excerpt, terms: terms)).lineLimit(3).lineSpacing(2)
                Text(verbatim: repeated ? context : author + " · " + context)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(9)
        }.buttonStyle(DetailRowStyle())
    }

    var body: some View {
        let current = job
        let input = current.criteria
        let searching = input.valid && page.completed != current
        let result = page.visible(for: input)
        let terms = input.valid ? MessageQuery(input.text).terms : []
        VStack(alignment: .leading, spacing: 10) {
            LibraryPanelHeader(title: SessionCommand.messages.rawValue)
            LibrarySearchField(label: SessionCommand.messages.rawValue, prompt: "Search chat text, filenames or paths",
                               text: $text, focused: $focused)
            filters
            Hairline()
            if input.text.isEmpty {
                Spacer(minLength: 0)
            } else if !input.valid || (result.matches.isEmpty && !searching) {
                Text(lang.text(!input.valid ? "Use up to 256 characters." : "No matching results"))
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                DetailScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(result.matches) { match in
                            if let session = store.sessionsByID[match.address.sessionID] {
                                row(match, session: session, terms: terms)
                            }
                        }
                        if result.more && !searching {
                            Button(lang.text("Show more")) { page.showMore() }
                                .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 12))
                                .frame(maxWidth: .infinity).padding(.top, 8)
                        }
                    }
                }.id(input)
            }
            if input.valid {
                HStack(spacing: 8) {
                    if searching { ProgressView().controlSize(.small) }
                    Text(lang.text("%@ matches · %@ sessions searched", lang.number(result.matches.count), lang.number(result.scanned)))
                        .monospacedDigit()
                    Spacer()
                    if result.unavailable > 0 {
                        Text(lang.text("%@ could not be read", lang.number(result.unavailable)))
                    }
                }.font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(22).frame(width: 620, height: 474).background(Surface.paper)
        .onAppear { focused = true }
        .task(id: current) { await search(current) }
    }

    @MainActor private func search(_ current: MessageSearchPage.Job) async {
        guard !Task.isCancelled, current == job else { return }
        let input = current.criteria
        page.begin(current)
        guard input.valid else { return }
        do {
            try await Task.sleep(for: .milliseconds(210))
            guard current == job else { return }
            let calendar = Calendar.current
            let since = input.days > 0 ? calendar.date(byAdding: .day, value: 1 - input.days, to: calendar.startOfDay(for: .now)) : nil
            let query = MessageQuery(input.text, since: since, authorIsUser: input.role)
            let index = store.messageIndex
            let tree = store.tree
            let sessions = store.library
            let enabled = store.workspace.enabledAgents
            let progress: @Sendable (MessageResults) async -> Void = { @MainActor partial in
                if !Task.isCancelled && current == job && page.completed == nil {
                    page.accept(partial, job: current, final: false)
                }
            }
            let worker = Task.detached(priority: .userInitiated) {
                let selected: [Session]
                if let path = input.path {
                    selected = tree.list(path).filter { enabled.contains($0.agent) && (input.agent == nil || input.agent == $0.agent) }
                } else {
                    selected = try sessions.messageSessions(project: nil, agent: input.agent, enabled: enabled)
                }
                return try await index.search(query, sessions: selected, limit: current.limit, progress: progress)
            }
            let final = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            if !Task.isCancelled && current == job { page.accept(final, job: current, final: true) }
        } catch {
            if !Task.isCancelled && current == job { page.accept(MessageResults(), job: current, final: true) }
        }
    }
}
