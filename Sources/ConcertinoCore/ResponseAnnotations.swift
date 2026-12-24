import Foundation

/// A display projection of a Codex message. Keep the transcript itself intact
/// for message addresses, original replies and handoff verification.
public final class ResponseAnnotations: Sendable {
    public struct Selection: Equatable, Sendable {
        public let number: Int
        public let text: String
        public let comment: String?
    }

    public let body: String
    public let selections: [Selection]
    public let references: [Selection]
    public let attachments: [MessageAttachment]
    public let plainText: String
    public let isBrowserStatus: Bool

    var storageBytes: Int {
        let rows = (selections.count + references.count) * MemoryLayout<Selection>.stride
        let files = attachments.count * MemoryLayout<MessageAttachment>.stride
        return rows + files + plainText.utf8.count + (selections.isEmpty && attachments.isEmpty ? 0 : plainText.utf8.count)
    }

    private init(body: String, selections: [Selection] = [], references: [Selection] = [],
                 attachments: [MessageAttachment] = [], isBrowserStatus: Bool = false) {
        self.body = body
        self.selections = selections
        self.references = references
        self.attachments = attachments
        self.isBrowserStatus = isBrowserStatus
        if selections.isEmpty && attachments.isEmpty {
            plainText = body
        } else {
            var parts = selections.flatMap { [$0.text, $0.comment].compactMap { $0 } }
            parts += attachments.compactMap(\.name)
            if !body.isEmpty { parts.append(body) }
            plainText = parts.joined(separator: "\n\n")
        }
    }

    /// The desktop client sometimes appends this block to the last word
    /// without a newline. Never match a partial block or one inside prose.
    public static func removingMemoryFooter(_ raw: String) -> String? {
        let close = "</oai-mem-citation>"
        guard raw.utf8.count >= close.utf8.count else { return nil }
        if let byte = raw.utf8.last, (33...126).contains(byte), byte != UInt8(ascii: ">") { return nil }
        var text = raw[...]
        while text.last?.isWhitespace == true { text.removeLast() }
        guard text.hasSuffix(close),
              let open = text.range(of: "<oai-mem-citation>", options: .backwards) else { return nil }
        let content = text[open.upperBound..<text.index(text.endIndex, offsetBy: -close.count)]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let structured = content.hasPrefix("<citation_entries>") && content.contains("</citation_entries>") &&
            (content.hasSuffix("</citation_entries>") || content.hasSuffix("</rollout_ids>"))
        var prefix = text[..<open.lowerBound]
        // The older, plain-text form occupies its own lines.
        guard structured || (prefix.last?.isNewline == true && !content.contains("<") &&
                             text[open.upperBound].isNewline) else { return nil }
        while prefix.last?.isNewline == true { prefix.removeLast() }
        return String(prefix)
    }

    private struct Input: Decodable {
        let id: String?
        let text: String
        let annotation: String?
    }

    /// One resolver per transcript pass. An explicit ID can refer to an older
    /// selection. A bare ordinal only makes sense for the latest user turn.
    struct Reader {
        private var latest: [Selection] = []
        private var byID: [String: Selection] = [:]

        mutating func read(_ raw: String, isUser: Bool, imageCount: Int = 0,
                           record: MessageAttachment.Record? = nil) -> ResponseAnnotations? {
            if isUser {
                latest = []
                let selections = raw.utf8.count <= 256 * 1024 ? request(raw) : nil
                let text = selections?.body ?? raw
                if let files = AttachmentRequest(text, imageCount: imageCount, record: record) {
                    return ResponseAnnotations(body: files.body, selections: latest, attachments: files.files)
                }
                return selections
            }
            let cleaned = ResponseAnnotations.removingMemoryFooter(raw)
            let text = cleaned ?? raw
            if let title = Self.browserTitle(text) {
                return ResponseAnnotations(body: title, isBrowserStatus: true)
            }
            if text.utf8.count <= 256 * 1024, let response = reply(text) { return response }
            return cleaned.map { ResponseAnnotations(body: $0) }
        }

        // The browser sends a standalone status, with a JSON-quoted title.
        // Leave prose, code samples, other attributes and user input alone.
        private static func browserTitle(_ raw: String) -> String? {
            guard raw.utf8.count <= 4096, raw.utf8.first(where: { $0 > 32 }) == UInt8(ascii: ":") else { return nil }
            let prefix = "::browser-complete{title="
            let line = raw.trimmingCharacters(in: .newlines)
            guard line.hasPrefix(prefix), line.hasSuffix("}"),
                  !line.contains(where: \.isNewline),
                  let title = try? JSONDecoder().decode(String.self, from: Data(line.dropFirst(prefix.count).dropLast().utf8))
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                  !title.isEmpty, !title.contains(where: \.isNewline) else { return nil }
            return title
        }

        private mutating func request(_ raw: String) -> ResponseAnnotations? {
            guard let first = raw.utf8.first(where: { $0 > 32 }), first == 35 || first == 60 else { return nil }
            let start = raw.prefix(80).trimmingCharacters(in: .whitespacesAndNewlines)
            guard start.hasPrefix("# Response annotations:") || start.hasPrefix("<response-annotations>"),
                  let open = raw.range(of: "<response-annotations>"),
                  let close = raw.range(of: "</response-annotations>", range: open.upperBound..<raw.endIndex),
                  let inputs = try? JSONDecoder().decode([Input].self, from: Data(raw[open.upperBound..<close.lowerBound].utf8)),
                  (1...128).contains(inputs.count) else { return nil }
            var body = raw[close.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
            let heading = "## My request:"
            if body.hasPrefix(heading) {
                body = body.dropFirst(heading.count).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            var notes: [Selection] = []
            for (offset, input) in inputs.enumerated() {
                let text = input.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let comment = input.annotation?.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return nil }
                notes.append(Selection(number: offset + 1, text: text, comment: comment == "" ? nil : comment))
            }
            latest = notes
            for (input, selection) in zip(inputs, latest) {
                if let id = input.id, !id.isEmpty, id.utf8.count <= 128 { byID[id] = selection }
            }
            return ResponseAnnotations(body: body, selections: latest)
        }

        // Skip literal examples. Only consume complete, well-formed citations
        // in prose, never a similar-looking directive inside code.
        private static let citation = try? NSRegularExpression(pattern: #"""
        (?msx)
          ^\x20{0,3}(\x60{3,}+|~{3,}+)[^\n]*+\n.*?(?:^\x20{0,3}\1[\x20\t]*$|\z)
          | (?<!\x60)(\x60++)(?!\x60)[^\n]*?\2(?!\x60)
          | (?<![:\\]):{1,2}codex-annotation\{\h*
            (?:id="([A-Za-z0-9._:-]{1,128})"\h+)?
            index="([1-9][0-9]{0,3})"(?:\h+id="([A-Za-z0-9._:-]{1,128})")?\h*\}
        """#)

        private func reply(_ raw: String) -> ResponseAnnotations? {
            guard raw.utf8.contains(58), raw.contains(":codex-annotation{"), let pattern = Self.citation else { return nil }
            let input = raw as NSString
            var offset = 0
            var result = ""
            var references: [Selection] = []
            var firstNumber: Int?
            for match in pattern.matches(in: raw, range: NSRange(location: 0, length: input.length)) {
                guard match.range(at: 4).location != NSNotFound,
                      let number = Int(input.substring(with: match.range(at: 4))) else { continue }
                if firstNumber == nil { firstNumber = number }
                let selection: Selection?
                if let id = [3, 5].map({ match.range(at: $0) }).first(where: { $0.location != NSNotFound }) {
                    selection = byID[input.substring(with: id)]
                } else {
                    selection = latest.indices.contains(number - 1) ? latest[number - 1] : nil
                }
                if let selection, references.count < 128, !references.contains(selection) { references.append(selection) }
                result += input.substring(with: NSRange(location: offset, length: match.range.location - offset))
                offset = NSMaxRange(match.range)
                // Remove only the separator beside the citation. Trimming
                // the entire response would strip indented Markdown code.
                if offset < input.length, input.character(at: offset) == 32,
                   result.isEmpty || result.last == " " || result.last == "\n" {
                    offset += 1
                }
            }
            guard let firstNumber else { return nil }
            result += input.substring(from: offset)
            if result.last == " ", offset == input.length { result.removeLast() }
            var body = result.trimmingCharacters(in: .newlines)
            if body.allSatisfy(\.isWhitespace) {
                body = references.isEmpty ? "〔\(firstNumber)〕" : references.map(\.text).joined(separator: "\n\n")
            }
            return ResponseAnnotations(body: body, references: references)
        }
    }
}
