import SwiftUI

struct MessageBody: View, Equatable {
    let text: String
    let terms: [String]
    let documents: MessageDocuments
    let typography: TranscriptTypography
    let assistantSession: String?
    var canPreviewHTML = true

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.documents === rhs.documents && lhs.typography == rhs.typography &&
            lhs.text == rhs.text && lhs.terms == rhs.terms && lhs.assistantSession == rhs.assistantSession &&
            lhs.canPreviewHTML == rhs.canPreviewHTML
    }

    var body: some View {
        let blocks = documents.document(text, assistant: assistantSession != nil).blocks
        let paragraphLimit = assistantSession == nil ? nil : DesignTokens.maximumParagraphWidth
        let firstPreview = blocks.firstIndex { if case .code(_, _, true) = $0 { return true }; return false }
        VStack(alignment: .leading, spacing: 11) {
            ForEach(blocks.indices, id: \.self) { index in
                switch blocks[index] {
                case .paragraph(let paragraph):
                    paragraphView(paragraph).frame(maxWidth: paragraphLimit, alignment: .leading)
                case .rule: Hairline().padding(.vertical, 4)
                case .table(let table):
                    MessageTable(table: table, terms: terms, typography: typography)
                case .literal(let source):
                    PlainMessage(text: source, terms: terms)
                        .font(typography.body)
                        .frame(maxWidth: paragraphLimit, alignment: .leading)
                case .visualization(let path):
                    if let assistantSession {
                        ConversationFigure(path: path, sessionID: assistantSession).id(path)
                    }
                case .typeset(let html, let original):
                    if FormulaResources.assets != nil {
                        MessageHTML(source: html, mode: .math, fallback: original, terms: terms).id(html)
                    } else {
                        PlainMessage(text: original, terms: terms)
                            .font(typography.body).frame(maxWidth: paragraphLimit, alignment: .leading)
                    }
                case .code(let language, let source, let preview):
                    MessageCode(language: language, source: source, preview: preview && canPreviewHTML, typography: typography,
                                initiallyVisible: firstPreview == index && assistantSession != nil, terms: terms)
                        .id(source)
                }
            }
        }
        .lineSpacing(typography.lineSpacing)
        .textSelection(.enabled)
        .environment(\.openURL, OpenURLAction { url in
            MessageDocument.webLink(url) ? .systemAction : .discarded
        })
    }

    private func paragraphView(_ item: MessageDocument.Paragraph) -> some View {
        let font: Font = item.heading.map { level in
            .system(size: (level == 1 ? 19 : level == 2 ? 16 : 14) + typography.increase, weight: .semibold)
        } ?? typography.body
        return HStack(alignment: .firstTextBaseline, spacing: 7) {
            if item.indent > 0 {
                Text(verbatim: item.marker ?? "").foregroundStyle(.secondary)
                    .frame(minWidth: 11, alignment: .trailing)
            }
            Text(MessageHighlight.marked(item.content, terms: terms))
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(font)
        .padding(.leading, CGFloat(min(6, max(0, item.indent - 1))) * 15)
        .padding(.leading, item.quotation ? 11 : 0)
        .overlay(alignment: .leading) { if item.quotation { Capsule().fill(.tertiary).frame(width: 3) } }
        .padding(.top, item.heading == nil ? 0 : 3)
    }
}

private struct ConversationFigure: View {
    @Environment(\.appLanguage) private var lang
    let path: String
    let sessionID: String
    @ViewState private var source: String?
    @ViewState private var unavailable = false

    var body: some View {
        Group {
            if let source {
                MessageHTML(source: source, mode: .figure)
            } else if unavailable {
                Label(lang.text("Figure unavailable on this Mac."), systemImage: "chart.xyaxis.line")
                    .font(.callout).foregroundStyle(.secondary)
            } else { Color.clear.frame(height: 140) }
        }.task(id: sessionID) {
            guard source == nil else { return }
            let result = await Task.detached(priority: .userInitiated) {
                VisualizationFile.read(path, sessionID: sessionID)
            }.value
            guard !Task.isCancelled else { return }
            source = result
            unavailable = result == nil
        }
    }
}

private struct PlainMessage: View {
    @Environment(\.appLanguage) private var lang
    let text: String
    let terms: [String]
    @ViewState private var expanded = false

    var body: some View {
        let shortened = text.utf8.count > 24_000 && !expanded && terms.isEmpty
        Text(MessageHighlight.string(shortened ? String(text.prefix(8000)) : text, terms: terms))
            .fixedSize(horizontal: false, vertical: true)
        if shortened {
            Button(lang.text("Show full message")) { expanded = true }.buttonStyle(TextActionStyle())
        }
    }
}

private struct MessageCode: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    let language: String
    let source: String
    let preview: Bool
    let typography: TranscriptTypography
    let initiallyVisible: Bool
    let terms: [String]
    @ViewState private var preference: Bool?
    @ViewState private var interactive = false

    var body: some View {
        let showSource = preference ?? (!initiallyVisible || !terms.isEmpty)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text(verbatim: preview ? "HTML" : String(language.prefix(32))).lineLimit(1)
                Spacer(minLength: 0)
                if preview {
                    if !showSource, source.range(of: #"<script\b|\bon[a-z]+\s*="#,
                                                options: [.regularExpression, .caseInsensitive]) != nil {
                        Button(lang.text(interactive ? "Stop interaction" : "Enable interaction")) { interactive.toggle() }
                    }
                    Button(lang.text(showSource ? "Preview" : "Source code")) {
                        interactive = false
                        preference = !showSource
                    }
                }
                Button { store.copy(source, feedback: "Copied") } label: { Image(systemName: "doc.on.doc") }
                    .help(lang.text("Copy code")).accessibilityLabel(lang.text("Copy code"))
            }
            .font(.caption).foregroundStyle(.secondary).buttonStyle(.plain)
            if preview && !showSource {
                MessageHTML(source: source, mode: interactive ? .figure : .staticHTML)
            } else {
                PlainMessage(text: source, terms: terms).font(typography.callout.monospaced())
            }
        }
        .padding(10)
        .background(Surface.paper, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Surface.rule).allowsHitTesting(false) }
        .onDisappear { interactive = false }
    }
}
