import ConcertinoCore
import SwiftUI

/// A Codex prompt reply is a complete user message. Keep the original text for
/// indexing and conversation identity, and present both fields as literal text.
struct CodexQuestionReply {
    struct Pair {
        let question: String
        let answer: String
    }

    private struct ItemID: Decodable {
        init(from decoder: Decoder) throws {
            var parts = try decoder.unkeyedContainer()
            guard try parts.decode(String.self) == "request_user_input_async",
                  try !parts.decode(String.self).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  try parts.decode(Int.self) >= 0, parts.isAtEnd else {
                throw DecodingError.dataCorruptedError(in: parts, debugDescription: "Invalid question item ID")
            }
        }
    }

    let pairs: [Pair]
    var plainText: String { pairs.map { $0.question + "\n" + $0.answer }.joined(separator: "\n\n") }

    init?(_ message: Message, agent: Agent) {
        guard agent == .codex, message.isUser, !message.isDelegatedTask, message.annotations == nil,
              message.text.utf8.first(where: { $0 > 32 }) == UInt8(ascii: "<") else { return nil }
        let start = "<send_user_message_question_reply>", end = "</send_user_message_question_reply>"
        let raw = message.text.trimmingCharacters(in: .newlines)
        guard raw.hasPrefix(start), raw.hasSuffix(end) else { return nil }
        let body = raw.dropFirst(start.count).dropLast(end.count)
        let decoder = JSONDecoder()
        guard let rows = try? decoder.decode([[String: String]].self, from: Data(body.utf8)), !rows.isEmpty else { return nil }
        var result: [Pair] = []
        for row in rows {
            guard row.count == 3, let id = row["questionItemId"],
                  (try? decoder.decode(ItemID.self, from: Data(id.utf8))) != nil,
                  let question = row["question"], !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let answer = row["answer"], !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            result.append(Pair(question: question, answer: answer))
        }
        pairs = result
    }

    struct Content: View {
        let reply: CodexQuestionReply
        let terms: [String]
        let typography: TranscriptTypography

        var body: some View {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(reply.pairs.indices, id: \.self) { index in
                    let pair = reply.pairs[index]
                    VStack(alignment: .leading, spacing: 4) {
                        Text(MessageHighlight.string(pair.question, terms: terms)).foregroundStyle(.secondary)
                        Text(MessageHighlight.string(pair.answer, terms: terms)).foregroundStyle(.primary)
                    }
                }
            }
            .font(typography.body)
            .lineSpacing(typography.lineSpacing + 1)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
        }
    }
}
