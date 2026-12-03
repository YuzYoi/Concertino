import Foundation

public struct SessionTranscriptPage: Encodable {
    public struct Passage: Encodable {
        public let messageIndex: Int
        public let role: String
        public let characterOffset: Int
        public let text: String
    }
    public let uri: String
    public let agent: String
    public let title: String
    public let totalMessages: Int
    public let messages: [Passage]
    public let nextOffset: Int?
}

public enum SessionLinkReader {
    // Offsets use Swift Characters and concatenate message text with no separators, as read() does below.
    static func offset(of reply: Message, in messages: [Message]) -> Int? {
        var position = 0
        for message in messages {
            if message.id == reply.id {
                return !message.isUser && message.text == reply.text ? position : nil
            }
            position += message.text.count
        }
        return nil
    }

    public static func read(_ uri: String, offset: Int = 0, limit: Int = 10_000,
                            home: URL = FileManager.default.homeDirectoryForCurrentUser,
                            codexHome: URL? = nil) throws -> SessionTranscriptPage {
        guard let url = URL(string: uri), let id = Session.id(from: url) else {
            throw SourceError.unavailable("Use a Concertino session link copied from this Mac.")
        }
        guard offset >= 0, (1...16_000).contains(limit) else {
            throw SourceError.unavailable("offset must be nonnegative and limit must be between 1 and 16000.")
        }
        let source = id.hasPrefix("antigravity/")
            ? AntigravitySource.index(at: home.appendingPathComponent(".gemini/antigravity"))
            : CodexSource.index(at: codexHome ?? home.appendingPathComponent(".codex"))
        guard let session = source.sessions.first(where: { $0.id == id }) else {
            throw SourceError.unavailable("The linked session was not found on this Mac.")
        }
        let messages = try LocalIndex.messages(for: session)
        var passages: [SessionTranscriptPage.Passage] = []
        var position = 0, copied = 0
        for (i, message) in messages.enumerated() {
            let count = message.text.count
            defer { position += count }
            guard position + count > offset, copied < limit, passages.count < 50 else { continue }
            let start = max(0, offset - position)
            let length = min(count - start, limit - copied)
            let first = message.text.index(message.text.startIndex, offsetBy: start)
            let last = message.text.index(first, offsetBy: length)
            passages.append(.init(messageIndex: i, role: message.isUser ? "user" : "assistant",
                                  characterOffset: start, text: String(message.text[first..<last])))
            copied += length
        }
        guard offset <= position else { throw SourceError.unavailable("offset is past the end of the conversation.") }
        let end = offset + copied
        return SessionTranscriptPage(uri: session.link.absoluteString, agent: session.agent.rawValue,
            title: session.title, totalMessages: messages.count, messages: passages, nextOffset: end < position ? end : nil)
    }
}
