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
    public let plainText: String

    var storageBytes: Int {
        let rows = (selections.count + references.count) * MemoryLayout<Selection>.stride
        return rows + plainText.utf8.count + (selections.isEmpty ? 0 : plainText.utf8.count)
    }

    private init(body: String, selections: [Selection] = [], references: [Selection] = []) {
        self.body = body
        self.selections = selections
        self.references = references
        if selections.isEmpty {
            plainText = body
        } else {
            var parts = selections.flatMap { [$0.text, $0.comment].compactMap { $0 } }
            if !body.isEmpty { parts.append(body) }
            plainText = parts.joined(separator: "\n\n")
        }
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

        mutating func read(_ raw: String, isUser: Bool) -> ResponseAnnotations? {
            if isUser { latest = [] }
            guard raw.utf8.count <= 256 * 1024 else { return nil }
            if isUser { return request(raw) }
            return reply(raw)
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
