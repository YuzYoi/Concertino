import ConcertinoCore
import SwiftUI

struct MessageBody: View, Equatable {
    let text: String
    let terms: [String]
    let documents: MessageDocuments
    let typography: TranscriptTypography
    let assistantSession: String?
    var canPreviewHTML = true
    var showsSessionScreenshots = false

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.documents === rhs.documents && lhs.typography == rhs.typography &&
            lhs.text == rhs.text && lhs.terms == rhs.terms && lhs.assistantSession == rhs.assistantSession &&
            lhs.canPreviewHTML == rhs.canPreviewHTML && lhs.showsSessionScreenshots == rhs.showsSessionScreenshots
    }

    var renderedDocument: MessageDocument {
        documents.document(text, assistant: assistantSession != nil,
                           screenshotsFor: showsSessionScreenshots ? assistantSession : nil)
    }

    var body: some View {
        let blocks = renderedDocument.blocks
        let paragraphLimit = assistantSession == nil ? nil : DesignTokens.maximumParagraphWidth
        let firstPreview = blocks.firstIndex { if case .code(_, _, true) = $0 { return true }; return false }
        VStack(alignment: .leading, spacing: 10) {
            ForEach(blocks.indices, id: \.self) { index in
                switch blocks[index] {
                case .paragraph(let paragraph):
                    paragraphView(paragraph)
                        .padding(.top, paragraphSpacing(in: blocks, at: index, paragraph))
                        .frame(maxWidth: paragraphLimit, alignment: .leading)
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
                case .screenshot(let photo, let alt):
                    SessionScreenshot(photo: photo, alt: alt, terms: terms)
                        .font(typography.body).id(photo)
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
        .lineSpacing(typography.lineSpacing + 1)
        .textSelection(.enabled)
        .environment(\.openURL, OpenURLAction { url in
            MessageDocument.webLink(url) ? .systemAction : .discarded
        })
    }

    private func paragraphSpacing(in blocks: [MessageDocument.Block], at index: Int,
                                  _ item: MessageDocument.Paragraph) -> CGFloat {
        guard index > 0 else { return 0 }
        if item.heading != nil { return 7 }
        guard case .paragraph(let prior) = blocks[index - 1] else { return 0 }
        if prior.heading != nil { return -3 }
        if prior.indent > 0 && item.indent > 0 { return -4 }
        return 1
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
            Text(MessageHighlight.prose(item.content, terms: terms))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(item.heading == nil ? [] : .isHeader)
        }
        .font(font)
        .padding(.leading, CGFloat(min(6, max(0, item.indent - 1))) * 15)
        .padding(.leading, item.quotation ? 11 : 0)
        .overlay(alignment: .leading) { if item.quotation { Capsule().fill(.tertiary).frame(width: 3) } }
    }
}

private struct SessionScreenshot: View {
    let photo: VisualizationFile.Screenshot
    let alt: String
    let terms: [String]
    @ViewState private var image: CGImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let image {
                let aspect = CGFloat(image.width) / CGFloat(image.height)
                Image(image, scale: 2, label: Text(verbatim: alt))
                    .resizable().scaledToFit()
                    .frame(maxWidth: min(CGFloat(image.width) / 2, 540 * aspect), alignment: .leading)
            }
            if image == nil || terms.contains(where: { alt.range(of: $0, options: MessageQuery.options) != nil }) {
                Text(MessageHighlight.string(alt, terms: terms)).fixedSize(horizontal: false, vertical: true)
            }
        }.task(id: photo) {
            guard image == nil else { return }
            let picture = await TranscriptPictures.shared.load(photo)
            guard !Task.isCancelled else { return }
            image = picture
        }
    }
}

extension MessageHighlight {
    static func prose(_ text: AttributedString, terms: [String]) -> AttributedString {
        var content = text
        for (style, range) in text.runs[\.inlinePresentationIntent] where style?.contains(.code) == true {
            content[range].backgroundColor = Color.primary.opacity(0.07)
        }
        return marked(content, terms: terms)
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
    @ViewState private var wraps = true

    var body: some View {
        let showSource = preference ?? (!initiallyVisible || !terms.isEmpty)
        let showingPreview = preview && !showSource
        let languageName = language.isEmpty ? lang.text("Source code") : String(language.prefix(32))
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(verbatim: preview ? "HTML" : languageName)
                    .font(.caption.monospaced()).lineLimit(1)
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
                if !showingPreview {
                    let title = lang.text(wraps ? "Show unwrapped lines" : "Wrap lines")
                    Button { wraps.toggle() } label: {
                        Image(systemName: wraps ? "arrow.left.and.right" : "return")
                    }
                    .help(title).accessibilityLabel(title)
                }
                Button { store.copy(source, feedback: "Copied") } label: { Image(systemName: "doc.on.doc") }
                    .help(lang.text("Copy code")).accessibilityLabel(lang.text("Copy code"))
            }
            .font(.caption).foregroundStyle(.secondary)
            .buttonStyle(InlineActionStyle(inset: 4, minimumHeight: 22, minimumWidth: 22))
            .padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 4)
            .background(Color.primary.opacity(0.035))
            if showingPreview {
                MessageHTML(source: source, mode: interactive ? .figure : .staticHTML).padding(10)
            } else {
                // A closing Markdown fence contributes one terminal line
                // break. Keep the original bytes for Copy and HTML previews.
                let visibleSource = source.last?.isNewline == true ? String(source.dropLast()) : source
                let code = PlainMessage(text: visibleSource, terms: terms)
                    .font(typography.callout.monospaced()).lineSpacing(typography.lineSpacing)
                Group {
                    if wraps { code }
                    else {
                        ScrollView(.horizontal) { code.fixedSize(horizontal: true, vertical: true) }
                            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 10)
            }
        }
        .background(showingPreview ? Surface.paper : Color.primary.opacity(0.028))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Surface.rule).allowsHitTesting(false) }
        .onDisappear { interactive = false }
    }
}
