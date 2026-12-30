import ConcertinoCore
import SwiftUI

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
