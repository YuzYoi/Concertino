import ConcertinoCore
import SwiftUI

/// A native conversation has one source. Keep its portrait with the fixed
/// title and leave the client's own mark intact in SessionMetadata.
struct ReadingHeader: View {
    static let portraitSize: CGFloat = 38
    static let spacing: CGFloat = 12
    @AppStorage(ScoreTheme.preferenceKey) private var theme = ScoreTheme.music
    let session: Session
    let project: String?
    let link: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: Self.spacing) {
            if theme != .classic {
                SessionFace(session: session, size: Self.portraitSize)
                    .padding(.top, 5)
                    .accessibilityHidden(true)
            }
            SessionToolbar(session: session, project: project, link: link)
        }
    }
}

// Only offsets live alongside the transcript. Build snippets on demand so
// opening a large conversation doesn't parse its history or copy the text.
enum ReadingOutline {
    static func author(_ message: Message, agent: String, in language: AppLanguage) -> String {
        if message.isDelegatedTask { return language.text("From the parent session") }
        return message.isUser ? language.text("You") : agent
    }

    static func currentPrompt(in messages: [Message], prompts: [Int], anchorID: Int?) -> Int? {
        guard let anchorID, let row = messages.firstIndex(where: { $0.id == anchorID }) else { return prompts.last }
        return prompts.last(where: { $0 <= row }) ?? prompts.first
    }

    static func matches(in messages: [Message], terms: [String]) throws -> [Int] {
        guard !terms.isEmpty else { return [] }
        return try messages.indices.filter { index in
            try Task.checkCancellation()
            let text = messages[index].displayText
            return terms.allSatisfy { text.range(of: $0, options: MessageQuery.options)?.isEmpty == false }
        }
    }

    static func excerpt(_ message: Message, terms: [String]) -> String {
        let text = terms.isEmpty && !message.bodyText.isEmpty ? message.bodyText : message.displayText
        let hit = terms.first.flatMap { text.range(of: $0, options: MessageQuery.options) }
        let lower = hit.flatMap { text.index($0.lowerBound, offsetBy: -22, limitedBy: text.startIndex) } ?? text.startIndex
        let upper = text.index(hit?.upperBound ?? lower, offsetBy: 116, limitedBy: text.endIndex) ?? text.endIndex
        var start = lower, end = upper
        // Avoid dragging the next paragraph's table or code into a match.
        if let hit {
            start = text[start..<hit.lowerBound].range(of: "\n\n", options: .backwards)?.upperBound ?? start
            end = text[hit.upperBound..<end].range(of: "\n\n")?.lowerBound ?? end
        }
        var snippet = text[start..<end].split(whereSeparator: \.isWhitespace).joined(separator: " ")
        // Strip only presentation syntax. A search for a link destination or
        // a literal Markdown example must still show the matching source.
        if !terms.isEmpty, let rich = try? AttributedString(markdown: snippet, options: .init(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )) {
            let plain = String(rich.characters)
            if terms.allSatisfy({ plain.range(of: $0, options: MessageQuery.options) != nil }) { snippet = plain }
        }
        return (start == lower && lower > text.startIndex ? "…" : "") + snippet +
            (end == upper && upper < text.endIndex ? "…" : "")
    }
}

struct ReadingNavigation {
    let entry: SessionTranscriptState.Entry
    let agentName: String
    let jump: (Message, [String]) -> Void
}

private struct ReadingNavigationKey: EnvironmentKey {
    static let defaultValue: ReadingNavigation? = nil
}

extension EnvironmentValues {
    var readingNavigation: ReadingNavigation? {
        get { self[ReadingNavigationKey.self] }
        set { self[ReadingNavigationKey.self] = newValue }
    }
}

struct ReadingOutlineButton: View {
    @Environment(\.appLanguage) private var lang
    @ViewState private var presented = false
    let navigation: ReadingNavigation

    var body: some View {
        let title = lang.text("Conversation outline")
        Button { presented.toggle() } label: {
            Image(systemName: "list.bullet.indent")
                .font(.system(size: DesignTokens.headerIconSize, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .buttonStyle(InlineActionStyle(inset: 4, minimumHeight: 24, minimumWidth: 24, presented: presented))
        .help(title).accessibilityLabel(title)
        .popover(isPresented: $presented) {
            ReadingOutlinePanel(navigation: navigation)
        }
    }
}

struct ReadingOutlinePanel: View {
    @Environment(\.appLanguage) private var lang
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @ViewState private var search = ""
    @ViewState private var result: (request: Request, rows: [Int])?
    @ViewState private var submitted: Request?
    let navigation: ReadingNavigation

    private struct Request: Equatable {
        let revision: Date
        let query: String
    }

    private var entry: SessionTranscriptState.Entry { navigation.entry }

    var body: some View {
        let request = Request(revision: entry.readAt, query: search.trimmingCharacters(in: .whitespacesAndNewlines))
        let valid = request.query.count <= 256
        let terms = valid ? MessageQuery(request.query).terms : []
        let outline = entry.prompts.isEmpty ? Array(entry.messages.indices) : entry.prompts
        let rows = terms.isEmpty ? outline : (result?.request == request ? result?.rows : nil)
        let active = ReadingOutline.currentPrompt(in: entry.messages, prompts: outline, anchorID: entry.reading.anchor?.messageID)
        let selected = active.flatMap { outline.firstIndex(of: $0) }
        VStack(alignment: .leading, spacing: 10) {
            Text(lang.text("Conversation outline")).font(AppTypography.sectionTitle).accessibilityAddTraits(.isHeader)
            LibrarySearchField(label: "Find in this conversation", prompt: "Find in this conversation",
                               text: $search, focused: $focused)
                .onSubmit {
                    guard !terms.isEmpty else { return }
                    if let first = rows?.first { choose(first, terms: terms) }
                    else if rows == nil { submitted = request }
                }
            Group {
                if !valid {
                    Text(lang.text("Use up to 256 characters.")).foregroundStyle(.secondary)
                } else if let rows {
                    if rows.isEmpty {
                        Text(lang.text("No matching results")).foregroundStyle(.secondary)
                    } else {
                        ScrollViewReader { scroll in
                            DetailScrollView {
                                LazyVStack(spacing: 2) {
                                    ForEach(rows.indices, id: \.self) { index in
                                        item(rows[index], number: index + 1, terms: terms,
                                             selected: terms.isEmpty && index == selected)
                                    }
                                }
                            }
                            .onAppear { if let selected, terms.isEmpty { scroll.scrollTo(selected, anchor: .center) } }
                            .onChange(of: request.query) { _, _ in
                                if let top = terms.isEmpty ? selected : rows.indices.first { scroll.scrollTo(top, anchor: .center) }
                            }
                        }
                    }
                } else {
                    DetailLoadingIndicator()
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: min(320, max(88, CGFloat(outline.count) * 36)))
        }
        .padding(14).frame(width: 354)
        .font(.body).foregroundStyle(.primary)
        .onAppear { focused = true }
        .onChange(of: request) { _, current in
            if submitted != current { submitted = nil }
        }
        .task(id: request) {
            guard !terms.isEmpty else { return }
            do {
                try await Task.sleep(for: .milliseconds(100))
                let messages = entry.messages
                let scan = Task.detached(priority: .userInitiated) {
                    try ReadingOutline.matches(in: messages, terms: terms)
                }
                let matched = try await withTaskCancellationHandler { try await scan.value } onCancel: { scan.cancel() }
                try Task.checkCancellation()
                result = (request, matched)
                if submitted == request, let first = matched.first { choose(first, terms: terms) }
            } catch is CancellationError { return }
            catch { result = (request, []) }
        }
    }

    private func choose(_ row: Int, terms: [String]) {
        dismiss()
        navigation.jump(entry.messages[row], terms)
    }

    private func item(_ row: Int, number: Int, terms: [String], selected: Bool) -> some View {
        let message = entry.messages[row]
        let title = ReadingOutline.excerpt(message, terms: terms)
        return Button { choose(row, terms: terms) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                if terms.isEmpty {
                    Text(verbatim: lang.number(number))
                        .font(.caption.weight(.medium)).monospacedDigit().foregroundStyle(.secondary)
                        .frame(minWidth: 18, alignment: .trailing)
                }
                VStack(alignment: .leading, spacing: 3) {
                    if !terms.isEmpty || message.isDelegatedTask {
                        Text(ReadingOutline.author(message, agent: navigation.agentName, in: lang))
                            .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    }
                    Text(MessageHighlight.string(title.isEmpty ? lang.text("Attachment") : title, terms: terms))
                        .lineLimit(2).lineSpacing(2).frame(maxWidth: .infinity, alignment: .leading)
                }
                if let date = message.timestamp {
                    Text(verbatim: lang.compactDateOrTime(date, relativeTo: .now))
                        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        .fixedSize().help(lang.timestamp(date))
                }
            }
            .padding(8)
        }
        .buttonStyle(DetailRowStyle(selected: selected))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
