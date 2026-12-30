import CryptoKit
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

struct ReplyReference {
    let sessionID: String
    let step: Int?
    let length: Int
    let fingerprint: String

    init(sessionID: String, message: Message) {
        self.init(sessionID: sessionID, step: message.id, length: message.text.count,
                  fingerprint: Self.hash(message.text))
    }

    init(sessionID: String, step: Int?, length: Int, fingerprint: String) {
        self.sessionID = sessionID
        self.step = step
        self.length = length
        self.fingerprint = fingerprint
    }

    init?(_ token: String, sessionID: String) {
        let prefix = "v1/" + sessionID + "/"
        guard token.utf8.count <= 180, token.hasPrefix(prefix) else { return nil }
        let parts = token.dropFirst(prefix.count).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 3, let length = Int(parts[1]), length > 0,
              parts[2].utf8.count == 64,
              parts[2].utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        let step = Int(parts[0])
        guard step != nil || parts[0] == "-" else { return nil }
        self.init(sessionID: sessionID, step: step, length: length, fingerprint: String(parts[2]))
    }

    var token: String { "v1/\(sessionID)/\(step.map(String.init) ?? "-")/\(length)/\(fingerprint)" }

    private static let hex = Array("0123456789abcdef".utf8)

    static func hash(_ content: String) -> String {
        let digest = SHA256.hash(data: Data(content.utf8))
        return String(unsafeUninitializedCapacity: SHA256.Digest.byteCount * 2) { bytes in
            var index = 0
            for byte in digest {
                bytes[index] = hex[Int(byte >> 4)]
                bytes[index + 1] = hex[Int(byte & 15)]
                index += 2
            }
            return index
        }
    }

    func index(in messages: [Message]) -> Int? {
        func matches(_ message: Message) -> Bool {
            !message.isUser && message.text.count == length && Self.hash(message.text) == fingerprint
        }
        // A mirror can insert earlier steps or renumber messages. The preferred
        // position is only accepted when the full assistant text still matches.
        if let step, let index = messages.firstIndex(where: { $0.id == step }), matches(messages[index]) { return index }
        return messages.firstIndex(where: matches)
    }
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

    /// Recheck the selected source without falling back to a different conversation file.
    public static func currentSource(for original: Session, home: URL = FileManager.default.homeDirectoryForCurrentUser,
                                     codexHome: URL? = nil) throws -> Session {
        guard Session.id(from: original.link) == original.id else { throw SourceError.unavailable("Invalid session.") }
        let current: Session?
        switch original.agent {
        case .codex:
            current = CodexSource.session(uuid: original.uuid, at: codexHome ?? home.appendingPathComponent(".codex"),
                                          matching: original.sourceFile)
        case .antigravity:
            current = try AntigravitySource.currentGroupSource(original, at: home.appendingPathComponent(".gemini/antigravity"))
        }
        guard let current, current.id == original.id, current.sourceFile == original.sourceFile,
              current.projectID == original.projectID, current.codexProjectID == original.codexProjectID,
              current.archived == original.archived else { throw SourceError.unavailable("The source changed.") }
        return current
    }

    static func session(_ id: String, home: URL = FileManager.default.homeDirectoryForCurrentUser, codexHome: URL? = nil) throws -> Session {
        let session: Session?
        if id.hasPrefix("antigravity/") {
            let source = AntigravitySource.index(at: home.appendingPathComponent(".gemini/antigravity"),
                                                 conversation: UUID(uuidString: String(id.dropFirst("antigravity/".count))))
            session = source.sessions.first(where: { $0.id == id })
        } else if id.hasPrefix("codex/") {
            let uuid = String(id.dropFirst("codex/".count))
            session = CodexSource.session(uuid: uuid, at: codexHome ?? home.appendingPathComponent(".codex"))
        } else {
            session = nil
        }
        guard let session else {
            throw SourceError.unavailable("The linked session was not found on this Mac.")
        }
        return session
    }

    static func alternateMessages(for session: Session, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [Message]? {
        guard session.agent == .antigravity,
              let body = AntigravitySource.alternateBody(for: session, at: home.appendingPathComponent(".gemini/antigravity")) else { return nil }
        var alternate = session
        alternate.sourceFile = body
        return try? LocalIndex.messages(for: alternate)
    }

    /// Resolve the complete native message once, before a reader applies
    /// its own page size or local storage bound.
    static func referencedReply(_ reference: ReplyReference, in session: Session,
                                home: URL = FileManager.default.homeDirectoryForCurrentUser) throws
        -> (text: String, index: Int, total: Int) {
        guard reference.sessionID == session.id else {
            throw SourceError.unavailable("Use the reply_ref returned for this Concertino conversation.")
        }
        let primary = (try? LocalIndex.messages(for: session)) ?? []
        if let index = reference.index(in: primary) { return (primary[index].text, index, primary.count) }
        if let alternate = alternateMessages(for: session, home: home), let index = reference.index(in: alternate) {
            return (alternate[index].text, index, alternate.count)
        }
        throw SourceError.unavailable("The confirmed reply is not in the current transcript. Retry this same request after it syncs.")
    }

    public static func read(_ uri: String, offset: Int = 0, limit: Int = 10_000, replyRef: String? = nil,
                            home: URL = FileManager.default.homeDirectoryForCurrentUser,
                            codexHome: URL? = nil) throws -> SessionTranscriptPage {
        guard let url = URL(string: uri), let id = Session.id(from: url) else {
            throw SourceError.unavailable("Use a Concertino session link copied from this Mac.")
        }
        guard offset >= 0, (1...16_000).contains(limit) else {
            throw SourceError.unavailable("offset must be nonnegative and limit must be between 1 and 16000.")
        }
        let session = try session(id, home: home, codexHome: codexHome)
        if let replyRef {
            guard let reference = ReplyReference(replyRef, sessionID: id) else {
                throw SourceError.unavailable("Use the reply_ref returned for this Concertino conversation.")
            }
            let (content, index, total) = try referencedReply(reference, in: session, home: home)
            guard offset <= reference.length else { throw SourceError.unavailable("offset is past the end of the reply.") }
            let first = content.index(content.startIndex, offsetBy: offset)
            let length = min(limit, reference.length - offset)
            let last = content.index(first, offsetBy: length)
            let passages: [SessionTranscriptPage.Passage] = length == 0 ? [] : [
                .init(messageIndex: index, role: "assistant", characterOffset: offset, text: String(content[first..<last]))
            ]
            let end = offset + length
            return SessionTranscriptPage(uri: session.link.absoluteString, agent: session.agent.rawValue, title: session.title,
                totalMessages: total, messages: passages, nextOffset: end < reference.length ? end : nil)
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
