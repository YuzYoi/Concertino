import Foundation

/// Protect TeX delimiters, matrix rows and native figure references from
/// Markdown. Code spans and fenced examples keep their original spelling.
struct MessageMath {
    private struct Formula {
        let raw: String
        let tex: String
        let display: Bool
    }
    private let formulae: [Formula]
    private(set) var figures: [String: String] = [:]
    let markdown: String
    // Stop an unfinished equation at the next opening delimiter. Scanning
    // to the end for every stray opener stalls long transcripts. A double
    // backslash still permits matrix row spacing such as \\[4pt].
    private static let expressions = try? NSRegularExpression(pattern: #"""
    (?msx)
      ^\x20{0,3}(\x60{3,}+|~{3,}+)[^\n]*+\n.*?(?:^\x20{0,3}\1[\x20\t]*$|\z)
      | (?<!\x60)(\x60++)(?!\x60)[^\n]*?\2(?!\x60)
      | (\x{E200}visualize\x{E202}[^\n\x{E201}]{1,8192}\x{E201})
      | (?<!\\)\\\[((?:(?!(?<!\\)\\[\[\]]).)++)\\\]
      | (?<!\\)\\\(((?:(?!(?<!\\)\\[()]).)++)\\\)
      | (?<!\\)\$\$(.+?)\$\$
      | (?<![\\\d])\$(?![\s$])([^$\n]*?[^\s$\\])\$(?![\d$])
    """#)
    private static let token = try? NSRegularExpression(pattern: #"\x{E360}(\d+)\x{E361}"#)

    init(_ text: String, assistant: Bool = true) {
        guard let expressions = Self.expressions, !text.contains("\u{e360}"), !text.contains("\u{e362}"),
              (assistant && text.contains(VisualizationFile.start)) ||
              text.contains("\\(") || text.contains("\\[") || text.contains("$") else {
            markdown = text
            formulae = []
            return
        }
        let input = text as NSString
        var result = "", offset = 0, items = [Formula](), references = [String: String]()
        expressions.enumerateMatches(in: text, range: NSRange(location: 0, length: input.length)) { match, _, stop in
            guard let match else { return }
            if match.range(at: 3).location != NSNotFound {
                guard assistant, references.count < 32,
                      let path = VisualizationFile.path(from: input.substring(with: match.range)) else { return }
                // The parser must not interpret underscores or asterisks in
                // the JSON path, nor join the chart with adjacent prose.
                let token = "\u{e362}\(references.count)\u{e363}"
                references[token] = path
                result += input.substring(with: NSRange(location: offset, length: match.range.location - offset))
                result += "\n\n" + token + "\n\n"
                offset = NSMaxRange(match.range)
                return
            }
            guard let index = (4...7).first(where: { match.range(at: $0).location != NSNotFound }) else { return }
            if items.count >= 200 { stop.pointee = true; return }
            let range = match.range(at: index)
            guard range.length <= 8192 else { return }
            let display = index == 4 || index == 6
            result += input.substring(with: NSRange(location: offset, length: match.range.location - offset))
            let marker = "\u{e360}\(items.count)\u{e361}"
            result += display ? "\n\n" + marker + "\n\n" : marker
            items.append(Formula(raw: input.substring(with: match.range), tex: input.substring(with: range), display: display))
            offset = NSMaxRange(match.range)
        }
        markdown = offset == 0 ? text : result + input.substring(from: offset)
        formulae = items
        figures = references
    }

    /// All prose is escaped. Only the bundled typesetter sees TeX and it
    /// receives it as textContent, never as program text or unescaped HTML.
    private func substitute(_ text: String, markup: Bool) -> String {
        func literal(_ value: String) -> String { markup ? LocalPreview.escape(value) : value }
        guard let token = Self.token, !formulae.isEmpty, text.contains("\u{e360}") else { return literal(text) }
        let input = text as NSString
        var output = "", offset = 0
        for match in token.matches(in: text, range: NSRange(location: 0, length: input.length)) {
            guard let index = Int(input.substring(with: match.range(at: 1))), formulae.indices.contains(index) else { continue }
            output += literal(input.substring(with: NSRange(location: offset, length: match.range.location - offset)))
            let item = formulae[index]
            let mode = item.display ? "display" : "inline"
            output += markup ? "<span data-tex=\"\(mode)\">\(LocalPreview.escape(item.tex))</span>" : item.raw
            offset = NSMaxRange(match.range)
        }
        return output + literal(input.substring(from: offset))
    }

    func original(_ text: String) -> String { substitute(text, markup: false) }

    func includesFormula(_ value: AttributedString) -> Bool {
        !formulae.isEmpty && value.characters.contains("\u{e360}")
    }

    private func inline(_ content: AttributedString) -> String {
        content.runs.map { run -> String in
            var fragment = substitute(String(content[run.range].characters), markup: true)
            let intent = run.inlinePresentationIntent ?? []
            if intent.contains(.stronglyEmphasized) { fragment = "<strong>" + fragment + "</strong>" }
            if intent.contains(.emphasized) { fragment = "<em>" + fragment + "</em>" }
            if intent.contains(.strikethrough) { fragment = "<del>" + fragment + "</del>" }
            if intent.contains(.code) { fragment = "<code>" + fragment + "</code>" }
            return fragment
        }.joined()
    }

    func paragraph(_ item: MessageDocument.Paragraph, includingProse: Bool = false) -> String? {
        guard includesFormula(item.content) || includingProse else { return nil }
        let element = item.heading.map { "h\(min(6, max(1, $0)))" } ?? "p"
        let marker = item.marker.map { LocalPreview.escape($0) + "  " } ?? ""
        let content = "<\(element)>\(marker)\(inline(item.content))</\(element)>"
        return item.quotation ? "<blockquote>\(content)</blockquote>" : content
    }

    func table(_ rows: [[AttributedString]]) -> String? {
        guard rows.contains(where: { $0.contains(where: includesFormula) }) else { return nil }
        return "<div class=\"scroll-table\"><table>" + rows.enumerated().map { index, cells in
            let element = index == 0 ? "th" : "td"
            return "<tr>" + cells.map { "<\(element)>\(inline($0))</\(element)>" }.joined() + "</tr>"
        }.joined() + "</table></div>"
    }
}

enum FormulaResources {
    /// Data URLs let WebKit render without read access to the application
    /// bundle or a working directory, including when the Mac is offline.
    static let assets: (style: String, script: String)? = {
        guard let root = AppResources.bundle.resourceURL?.appendingPathComponent("KaTeX"),
              let script = try? String(contentsOf: root.appendingPathComponent("katex.min.js"), encoding: .utf8),
              var css = try? String(contentsOf: root.appendingPathComponent("katex.min.css"), encoding: .utf8),
              let pattern = try? NSRegularExpression(pattern: #"src:url\((fonts/KaTeX_[A-Za-z0-9_-]+\.woff2)\)[^}]+"#)
        else { return nil }
        let input = css as NSString
        for match in pattern.matches(in: css, range: NSRange(location: 0, length: input.length)).reversed() {
            let font = root.appendingPathComponent(input.substring(with: match.range(at: 1)))
            guard let bytes = try? Data(contentsOf: font), let range = Range(match.range, in: css) else { return nil }
            css.replaceSubrange(range, with: "src:url(data:font/woff2;base64,\(bytes.base64EncodedString())) format('woff2')")
        }
        return (css, script + """

        for (const item of document.querySelectorAll('[data-tex]')) {
          const raw = item.textContent;
          try {
            katex.render(raw, item, {displayMode: item.dataset.tex === 'display', trust: false,
                         strict: 'ignore', maxSize: 18, maxExpand: 500, throwOnError: true});
          } catch (_) { item.textContent = raw; }
        }
        """)
    }()
}
