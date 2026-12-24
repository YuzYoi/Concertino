import Foundation

/// Persist the address, role and fingerprint, never a second copy of a transcript.
public struct MessageAddress: Codable, Hashable, Sendable {
    public let sessionID: String
    public let step: Int
    public let isUser: Bool
    private let fingerprint: String
    private let bytes: Int

    public init(session: Session, message: Message) {
        sessionID = session.id
        step = message.id
        isUser = message.isUser
        fingerprint = ReplyReference.hash(message.text)
        bytes = message.text.utf8.count
    }

    public func messageID(in messages: [Message], sessionID: String) -> Int? {
        guard self.sessionID == sessionID else { return nil }
        func matches(_ message: Message) -> Bool {
            message.isUser == isUser && message.text.utf8.count == bytes && ReplyReference.hash(message.text) == fingerprint
        }
        if let item = messages.first(where: { $0.id == step }), matches(item) { return step }
        // Trimming or inserting turns can renumber a Codex transcript.
        var found: Int?
        for item in messages where matches(item) {
            guard found == nil else { return nil }
            found = item.id
        }
        return found
    }
}

public struct MessageMatch: Identifiable, Sendable {
    public let address: MessageAddress
    public let excerpt: String
    public let date: Date?
    public var id: MessageAddress { address }
}

public struct MessageResults: Sendable {
    public private(set) var matches: [MessageMatch] = []
    public fileprivate(set) var scanned = 0
    public fileprivate(set) var unavailable = 0
    public fileprivate(set) var more = false
    public init() {}

    fileprivate mutating func add(session: Session, message: Message, around range: Range<String.Index>) {
        let text = message.displayText
        let start = text.index(range.lowerBound, offsetBy: -42, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(range.upperBound, offsetBy: 100, limitedBy: text.endIndex) ?? text.endIndex
        let excerpt = (start == text.startIndex ? "" : "…")
            + text[start..<end].split(whereSeparator: \.isWhitespace).joined(separator: " ")
            + (end == text.endIndex ? "" : "…")
        matches.append(MessageMatch(address: MessageAddress(session: session, message: message),
                                    excerpt: excerpt, date: message.timestamp))
    }
}

/// Match all terms within the same visible message, including filenames and paths.
/// No regular expressions or query operators apply to user input.
public struct MessageQuery: Equatable, Sendable {
    public let terms: [String]
    public let since: Date?
    public let authorIsUser: Bool?
    public static let options: String.CompareOptions = [.caseInsensitive, .widthInsensitive, .diacriticInsensitive]

    public init(_ text: String, since: Date? = nil, authorIsUser: Bool? = nil) {
        terms = text.split(whereSeparator: \.isWhitespace).map(String.init)
        self.since = since
        self.authorIsUser = authorIsUser
    }

    /// An added word, a later cutoff or a narrower author filter can only
    /// remove hits. Never assume a substring is a safe prefix under Unicode folding.
    fileprivate func refines(_ previous: Self) -> Bool {
        (previous.authorIsUser == nil || previous.authorIsUser == authorIsUser)
            && (previous.since == nil || (since ?? .distantPast) >= (previous.since ?? .distantPast))
            && previous.terms.allSatisfy(terms.contains)
    }

    fileprivate func match(_ message: Message) -> Range<String.Index>? {
        if let authorIsUser, message.isUser != authorIsUser { return nil }
        if let since, (message.timestamp ?? .distantPast) < since { return nil }
        var first: Range<String.Index>?
        for term in terms {
            guard let hit = message.displayText.range(of: term, options: Self.options), !hit.isEmpty else { return nil }
            if first == nil || hit.lowerBound < first!.lowerBound { first = hit }
        }
        return first
    }
}

/// One local index per enabled source set. Only changed transcripts are decoded
/// on a subsequent search. Evict old entries rather than persisting chat text.
public actor MessageIndex {
    private final class Entry {
        let version: TranscriptVersion?
        let messages: [Message]
        let cost: Int
        var lastRead: Int
        var hits: (query: MessageQuery, offsets: [Int])?

        init(_ messages: [Message], version: TranscriptVersion?, tick: Int) {
            self.version = version
            self.messages = messages
            self.lastRead = tick
            // Include space for the previous query's matching row indices.
            let row = MemoryLayout<Message>.stride + 2 * MemoryLayout<Int>.stride
            cost = messages.reduce(640 + row * messages.count) { $0 + $1.storageBytes }
        }
    }
    private let budget: Int
    private var cache: [String: Entry] = [:]
    private var bytes = 0
    private var tick = 0
    private(set) var reads = 0

    public init(byteLimit: Int = 32 * 1024 * 1024) { budget = byteLimit }

    private func read(_ session: Session) throws -> Entry {
        tick += 1
        let version = TranscriptVersion(session)
        if let version, let entry = cache[session.id], entry.version == version {
            entry.lastRead = tick
            return entry
        }
        bytes -= cache.removeValue(forKey: session.id)?.cost ?? 0
        reads += 1
        let messages: [Message]
        switch session.agent {
        case .codex:
            messages = try CodexSource.transcript(in: session, turn: nil, answer: nil, forSearch: true).messages
        case .antigravity:
            messages = try AntigravitySource.transcript(in: session, forSearch: true).messages
        }
        try Task.checkCancellation()
        let entry = Entry(messages, version: version, tick: tick)
        if let version, entry.cost <= budget, version == TranscriptVersion(session) {
            while bytes + entry.cost > budget, let victim = cache.min(by: { $0.value.lastRead < $1.value.lastRead }) {
                bytes -= victim.value.cost
                cache.removeValue(forKey: victim.key)
            }
            cache[session.id] = entry
            bytes += entry.cost
        }
        return entry
    }

    public func search(_ query: MessageQuery, sessions: [Session], limit: Int = 100,
                       progress: (@Sendable (MessageResults) async -> Void)? = nil) async throws -> MessageResults {
        var result = MessageResults()
        guard !query.terms.isEmpty, limit > 0 else { return result }
        var last = ContinuousClock.now
        for session in sessions {
            try Task.checkCancellation()
            do {
                let entry = try autoreleasepool { try read(session) }
                let prior = entry.hits.flatMap { query.refines($0.query) ? $0.offsets : nil }
                var offsets: [Int] = []
                for i in 0..<(prior?.count ?? entry.messages.count) {
                    try Task.checkCancellation()
                    let offset = prior?[i] ?? (entry.messages.count - 1 - i)
                    let message = entry.messages[offset]
                    guard let range = query.match(message) else { continue }
                    if result.matches.count == limit {
                        result.more = true
                        result.scanned += 1
                        return result
                    }
                    offsets.append(offset)
                    result.add(session: session, message: message, around: range)
                }
                // Only a fully searched transcript is safe to reuse when paging.
                entry.hits = (query, offsets)
            } catch is CancellationError { throw CancellationError() }
            catch { result.unavailable += 1 }
            result.scanned += 1
            if let progress, last.duration(to: .now) > .milliseconds(120) {
                await progress(result)
                last = .now
            }
        }
        return result
    }
}
