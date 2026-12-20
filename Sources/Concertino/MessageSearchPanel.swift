import SwiftUI
import ConcertinoCore

struct MessageSearchRequest: Identifiable {
    let id = UUID()
    let text: String
    var project: String? = nil
}

enum MessageHighlight {
    static func string(_ text: String, terms: [String]) -> AttributedString {
        var value = AttributedString(text)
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

struct MessageSearchPanel: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @Environment(\.dismiss) private var dismiss
    @ViewState private var text: String
    @ViewState private var project: String?
    @ViewState private var agent: Agent?
    @ViewState private var days = 0
    @ViewState private var role: Bool?
    @ViewState private var limit = 100
    @ViewState private var result = MessageResults()
    @ViewState private var searching = false
    @ViewState private var token = UUID()
    @FocusState private var focused: Bool

    init(_ request: MessageSearchRequest) {
        _text = ViewState(initialValue: request.text)
        _project = ViewState(initialValue: request.project)
    }

    private struct Request: Hashable {
        let text: String
        let path: String?
        let agent: Agent?
        let role: Bool?
        let days: Int
        let revision: Int
    }

    private var request: Request {
        Request(text: text.trimmingCharacters(in: .whitespacesAndNewlines),
                path: project, agent: agent, role: role, days: days, revision: store.libraryRevision)
    }

    private var projectName: String {
        guard let project else { return lang.text("All projects") }
        return project.isEmpty ? lang.text("Standalone") : store.projectLabel(for: project)
    }

    private var filters: some View {
        HStack(spacing: 12) {
            InlineValueMenu(title: lang.text("Project"), value: projectName) {
                Button(lang.text("All projects")) { project = nil }
                Button(lang.text("Standalone")) { project = "" }
                Divider()
                ForEach(store.library.projects.filter { !$0.path.isEmpty }) { item in
                    Button(store.projectLabel(for: item.path)) { project = item.path }
                }
            }
            Spacer(minLength: 0)
            InlineValueMenu(title: lang.text("Agent"), value: agent?.name ?? lang.text("All agents")) {
                Button(lang.text("All agents")) { agent = nil }
                ForEach(store.detectedAgents, id: \.self) { item in Button(item.name) { agent = item } }
            }.fixedSize()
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
        Button {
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
                Text(verbatim: [match.address.isUser ? lang.text("You") : session.clientName,
                                store.searchResultContext(for: session, in: lang)].joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(9)
        }.buttonStyle(DetailRowStyle())
    }

    var body: some View {
        let input = request
        let terms = MessageQuery(input.text).terms
        VStack(alignment: .leading, spacing: 10) {
            LibraryPanelHeader(title: "Search messages")
            LibrarySearchField(label: "Search messages", prompt: "Words, filenames or paths", text: $text, focused: $focused)
            filters
            Hairline()
            if input.text.isEmpty || input.text.count > 256 || (result.matches.isEmpty && !searching) {
                Text(lang.text(input.text.isEmpty ? "Search local questions and replies across enabled sources." :
                               input.text.count > 256 ? "Use up to 256 characters." : "No matching results"))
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
                            Button(lang.text("Show more")) { limit += 100 }
                                .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 12))
                                .frame(maxWidth: .infinity).padding(.top, 8)
                        }
                    }
                }.id(input)
            }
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
        .padding(22).frame(width: 620, height: 474).background(Surface.paper)
        .onAppear { focused = true }
        .onChange(of: input) { limit = 100 }
        .task(id: SearchJob(request: input, limit: limit)) { await search(input, limit: limit) }
    }

    private struct SearchJob: Equatable {
        let request: Request
        let limit: Int
    }

    @MainActor private func search(_ input: Request, limit: Int) async {
        let current = UUID()
        token = current
        if limit == 100 { result = MessageResults() }
        searching = !input.text.isEmpty && input.text.count <= 256
        guard searching else { return }
        defer { if token == current { searching = false } }
        do {
            try await Task.sleep(for: .milliseconds(210))
            let calendar = Calendar.current
            let since = input.days > 0 ? calendar.date(byAdding: .day, value: 1 - input.days, to: calendar.startOfDay(for: .now)) : nil
            let query = MessageQuery(input.text, since: since, authorIsUser: input.role)
            let index = store.messageIndex
            let sessions = store.library
            let enabled = store.workspace.enabledAgents
            let progress: @Sendable (MessageResults) async -> Void = { @MainActor partial in
                if !Task.isCancelled && token == current && request == input && limit == 100 { result = partial }
            }
            let worker = Task.detached(priority: .userInitiated) {
                let candidates: [Session]
                switch input.path {
                case .none: candidates = sessions.searchSessions("")
                case "": candidates = sessions.sessions.filter(\.isProjectless)
                case .some(let path): candidates = sessions.projects.first { $0.path == path }?.sessions ?? []
                }
                let selected = candidates.filter { enabled.contains($0.agent) && (input.agent == nil || input.agent == $0.agent) }
                return try await index.search(query, sessions: selected, limit: limit, progress: progress)
            }
            let final = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            if !Task.isCancelled, token == current, request == input { result = final }
        } catch { /* Cancelled when filters, the library or the search text changes. */ }
    }
}
