import ConcertinoCore
import Foundation

/// Render the system Markdown parser's block structure. Transcript text and
/// IDs remain untouched for search, copying, handoff receipts and note links.
struct MessageDocument: Sendable {
    struct Paragraph: Sendable {
        var content: AttributedString
        var heading: Int?
        var indent = 0
        var marker: String?
        var quotation = false
    }

    struct Table: Sendable {
        let columns: [PresentationIntent.TableColumn]
        var rows: [[AttributedString]]

        // Preserve empty cells and the header when pasting into a spreadsheet.
        // A line break or tab inside a cell must not create another row or column.
        var tabSeparatedText: String {
            rows.map { row in
                row.map { cell in
                    String(cell.characters.map { $0.isNewline || $0 == "\t" ? " " : $0 })
                }.joined(separator: "\t")
            }.joined(separator: "\n")
        }
    }

    enum Block: Sendable {
        case paragraph(Paragraph)
        case rule
        case code(language: String, source: String, preview: Bool)
        case visualization(path: String)
        case screenshot(VisualizationFile.Screenshot, alt: String)
        case typeset(html: String, original: String)
        case table(Table)
        case literal(String)
    }

    let blocks: [Block]
    static let maxBytes = 256 * 1024
    private static let htmlHints: Set<String> = [
        "html", "htm", "html-preview", "intelligence-ui", "intelligence_ui", "interactive-html", "text/html", "svg"
    ]

    private static func looksLikeMarkup(_ text: String) -> Bool {
        let prefix = text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64).lowercased()
        return ["<!doctype html", "<html", "<div", "<section", "<article", "<main", "<svg",
                "<details", "<style", "<table", "<canvas", "<figure"].contains { tag in
            prefix.hasPrefix(tag + ">") || prefix.hasPrefix(tag + " ") || prefix.hasPrefix(tag + "\n")
        }
    }

    init(_ raw: String, assistant: Bool = true, screenshots: (session: String, home: URL)? = nil) {
        let text = assistant ? ResponseAnnotations.removingMemoryFooter(raw) ?? raw : raw
        guard text.utf8.count <= Self.maxBytes else { blocks = [.literal(text)]; return }
        // A complete HTML document may contain blank lines and Markdown-like
        // syntax. Keep it as one document before parsing surrounding prose.
        let start = text.prefix(80).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if start.hasPrefix("<!doctype html") || start.hasPrefix("<html>") || start.hasPrefix("<html ") {
            blocks = [.code(language: "html", source: text, preview: true)]
            return
        }
        let math = MessageMath(text, assistant: assistant)
        guard let rich = try? AttributedString(markdown: math.markdown, options: .init(
            interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible
        )), !rich.characters.isEmpty else { blocks = [.literal(text)]; return }

        var result: [Block] = []
        var currentListItem: Int?
        var currentTable: Int?
        var table: Table?
        var cells = 0
        var passageLines = 0
        var pictureCount = 0

        func typeset(_ html: String, original: String) {
            // A derivation often alternates between equations and short
            // explanations. Share a renderer so they lay out and select as
            // one passage. Keep links and long stretches of text native.
            var index = result.endIndex
            var gap = "", textGap = ""
            while index > 0, result.endIndex - index < 3,
                  case .paragraph(let paragraph) = result[index - 1], paragraph.indent == 0,
                  !paragraph.content.runs.contains(where: { $0.link != nil }),
                  let prose = math.paragraph(paragraph, includingProse: true), prose.utf8.count + gap.utf8.count < 1600 {
                gap = prose + gap
                textGap = String(paragraph.content.characters) + "\n" + textGap
                index -= 1
            }
            // Very short TeX can occupy many screens. WebKit tiles for one
            // tall view can go blank when the enclosing transcript scrolls.
            // Split only between paragraphs, never inside an equation.
            let lines = (html.contains(#"data-tex="display""#) ? 4 : 2) + original.utf8.count / 100
            let total = passageLines + lines + 2 * (result.endIndex - index) + textGap.utf8.count / 100
            if index > 0, case .typeset(let preceding, let plain) = result[index - 1],
               total <= 28, preceding.utf8.count + gap.utf8.count + html.utf8.count <= 4_096 {
                result.removeSubrange(index...)
                result[index - 1] = .typeset(html: preceding + gap + html, original: plain + "\n" + textGap + original)
                passageLines = total
            } else {
                result.append(.typeset(html: html, original: original))
                passageLines = lines
            }
        }

        func finishTable() {
            if let completed = table {
                if let html = math.table(completed.rows) {
                    let plain = completed.rows.map { $0.map { math.original(String($0.characters)) }.joined(separator: "\t") }
                    typeset(html, original: plain.joined(separator: "\n"))
                } else { result.append(.table(completed)) }
            }
            table = nil
            currentTable = nil
        }

        func appendParagraph(_ paragraph: Paragraph) {
            if let html = math.paragraph(paragraph) {
                typeset(html, original: math.original(String(paragraph.content.characters)))
            } else { result.append(.paragraph(paragraph)) }
        }

        for (intent, range) in rich.runs[\.presentationIntent] {
            guard result.count < 512 else { blocks = [.literal(text)]; return }
            let components = intent?.components ?? []
            var content = AttributedString(rich[range])
            content.presentationIntent = nil
            for (url, subrange) in content.runs[\.link] {
                if let url {
                    content[subrange].imageURL = nil
                    if !Self.webLink(url) { content[subrange].link = nil }
                }
            }
            for (intent, range) in content.runs[\.inlinePresentationIntent].reversed() where intent?.contains(.softBreak) == true {
                content.replaceSubrange(range, with: AttributedString("\n"))
            }
            // Only Markdown's actual image runs qualify. Strip the attribute
            // before handing any prose to Text, including rejected images.
            var pictures: [(Range<AttributedString.Index>, VisualizationFile.Screenshot)] = []
            if assistant, let screenshots, case .paragraph = components.first?.kind,
               !components.contains(where: { if case .blockQuote = $0.kind { return true }; return false }),
               !content.runs.contains(where: { $0.inlinePresentationIntent?.contains(.inlineHTML) == true }) {
                for run in content.runs {
                    guard pictureCount < 12 else { break }
                    // An invalid outer Markdown link can leave its inner
                    // image active, with literal brackets around the run.
                    guard let url = run.imageURL, run.inlinePresentationIntent?.contains(.code) != true,
                          content.characters[..<run.range.lowerBound].last != "[" ||
                            content.characters[run.range.upperBound...].first != "]",
                          let picture = VisualizationFile.Screenshot(url, sessionID: screenshots.session,
                                                                     home: screenshots.home) else { continue }
                    pictures.append((run.range, picture))
                    pictureCount += 1
                }
            }
            content.imageURL = nil
            if case .table(let columns) = components.last?.kind, let id = components.last?.identity,
               case .tableCell(let column) = components.first?.kind, columns.indices.contains(column) {
                if currentTable != id {
                    finishTable()
                    currentTable = id
                    table = Table(columns: columns, rows: [])
                }
                let row = components.compactMap { part -> Int? in
                    if case .tableRow(let index) = part.kind { return index }
                    return nil
                }.first ?? 0
                cells += 1
                guard cells <= 480, row < 160, columns.count <= 16 else { blocks = [.literal(text)]; return }
                while (table?.rows.count ?? 0) <= row {
                    table?.rows.append(Array(repeating: AttributedString(), count: columns.count))
                }
                table?.rows[row][column] = content
                continue
            }
            finishTable()
            switch components.first?.kind {
            case .thematicBreak:
                result.append(.rule)
            case .codeBlock(let hint):
                let source = math.original(String(content.characters))
                let language = hint?.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
                let preview = Self.htmlHints.contains(language.lowercased()) || (language.isEmpty && Self.looksLikeMarkup(source))
                result.append(.code(language: language, source: source, preview: preview))
            case nil where Self.looksLikeMarkup(String(content.characters)):
                result.append(.code(language: "html", source: math.original(String(content.characters)), preview: true))
            default:
                if !math.figures.isEmpty, let path = math.figures[String(content.characters)] {
                    result.append(.visualization(path: path))
                    continue
                }
                var paragraph = Paragraph(content: content)
                for (index, component) in components.enumerated() {
                    switch component.kind {
                    case .header(let level): paragraph.heading = level
                    case .blockQuote: paragraph.quotation = true
                    case .listItem(let ordinal):
                        if paragraph.indent == 0, currentListItem != component.identity {
                            currentListItem = component.identity
                            if index + 1 < components.count, case .orderedList = components[index + 1].kind {
                                paragraph.marker = String(ordinal) + "."
                            } else { paragraph.marker = "•" }
                        }
                        paragraph.indent += 1
                    default: break
                    }
                }
                guard !pictures.isEmpty else { appendParagraph(paragraph); continue }
                // Keep prose on either side in order, including inline styling
                // and formulas. The image block itself supplies line spacing.
                func prose(_ range: Range<AttributedString.Index>) {
                    var fragment = content[range]
                    if fragment.characters.first == "\n" { fragment = fragment[fragment.characters.index(after: fragment.startIndex)...] }
                    if fragment.characters.last == "\n" { fragment = fragment[..<fragment.characters.index(before: fragment.endIndex)] }
                    guard !fragment.characters.allSatisfy(\.isWhitespace) else { return }
                    paragraph.content = AttributedString(fragment)
                    appendParagraph(paragraph)
                    paragraph.marker = nil
                }
                var cursor = content.startIndex
                for (range, picture) in pictures {
                    prose(cursor..<range.lowerBound)
                    let alt = math.original(String(content[range].characters))
                    result.append(.screenshot(picture, alt: alt == "\u{fffc}" ? "" : alt))
                    cursor = range.upperBound
                }
                prose(cursor..<content.endIndex)
            }
        }
        finishTable()
        blocks = result.isEmpty ? [.literal(text)] : result
    }

    static func webLink(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else { return false }
        return true
    }
}

/// One cache per mounted reader. NSCache permits background preparation
/// and releases the entire document tree when the reader goes away.
final class MessageDocuments: @unchecked Sendable {
    private final class Box {
        let document: MessageDocument
        init(_ document: MessageDocument) { self.document = document }
    }

    private let cache = NSCache<NSString, Box>()
    private let home: URL?

    init(home: URL? = nil) {
        self.home = home
        cache.countLimit = 96
        cache.totalCostLimit = 4 * 1024 * 1024
    }

    func document(_ text: String, assistant: Bool = true, screenshotsFor session: String? = nil) -> MessageDocument {
        guard text.utf8.count <= MessageDocument.maxBytes else { return MessageDocument(text, assistant: assistant) }
        let reader = assistant && session?.hasPrefix("codex/") == true && text.contains("![") ? session : nil
        let prefix = reader.map { "s" + $0 + "\u{0}" } ?? (assistant ? "a" : "u")
        let key = (prefix + text) as NSString
        if let stored = cache.object(forKey: key) { return stored.document }
        let screenshots = reader.map { ($0, home ?? LocalIndex.codexDirectory()) }
        let box = Box(MessageDocument(text, assistant: assistant, screenshots: screenshots))
        cache.setObject(box, forKey: key, cost: text.utf8.count * 3 + box.document.blocks.count * 256)
        return box.document
    }
}
