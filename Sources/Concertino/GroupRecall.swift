import ConcertinoCore
import Foundation

/// A disposable index into the conversation journal. No second transcript,
/// native session contents or model-generated "memory" is stored. Deleting
/// a conversation or reopening the archive rebuilds it from surviving rows.
struct GroupRecall: Equatable, Sendable {
    struct Exchange: Encodable, Sendable {
        struct Report: Encodable, Sendable {
            let name: String
            let state: String
            let reply: String?
        }
        let user: String
        var host: String?
        var proposed: String?
        var approved: String?
        var reports: [Report]?
    }

    private struct Scope: Hashable, Sendable {
        let host: UUID
        let topic: UUID?
    }
    private struct Post: Equatable, Sendable {
        let offset: Int
        let signal: Signal
        let terms: Set<String>
        let identifiers: Set<String>
        let changes: [Set<String>]
    }

    // An older report may say only "MOON91", without naming the subject
    // corrected to SUN25. Associate the old identifier with the correction
    // before ranking any reports. Never apply it to a later use of the code.
    private struct Corrections {
        private var cutoff = [String: Int]()
        private var compounds = [String: [(index: Int, labels: Set<String>)]]()

        init(_ current: [Set<String>], before boundary: Int, after floor: Int, entries: [Post], room: GroupRoom) {
            for terms in current { register(terms, at: boundary) }
            for post in entries.reversed() where post.offset < boundary {
                guard post.offset > floor else { break }
                guard post.signal == .revision || !post.identifiers.isEmpty,
                      room.messages[post.offset].receipts.first?.phase == .replied else { continue }
                if !post.identifiers.isEmpty, let change = latestChange(to: post.terms) {
                    for id in post.identifiers { cutoff[id] = max(change, cutoff[id] ?? -1) }
                }
                for terms in post.changes { register(terms, at: post.offset) }
            }
        }

        static func isIdentifier(_ word: String) -> Bool {
            word.contains(where: \.isNumber) && word.contains(where: \.isLetter)
        }

        private mutating func register(_ terms: Set<String>, at index: Int) {
            // "Release date" and "release code" may be changed in either
            // order. Keep every occurrence of the shared word so matches
            // must agree on a single post, even within one combined turn.
            let labels = terms.filter { !Self.isIdentifier($0) }
            for word in terms {
                if labels.count > 1 && labels.contains(word) {
                    compounds[word, default: []].append((index, labels))
                } else if cutoff[word] == nil {
                    cutoff[word] = index
                }
            }
        }

        private func latestChange(to terms: Set<String>) -> Int? {
            guard !terms.isEmpty, !cutoff.isEmpty || !compounds.isEmpty else { return nil }
            var latest = terms.compactMap { cutoff[$0] }.max()
            guard !compounds.isEmpty else { return latest }
            let matches = terms.compactMap { word in compounds[word].map { (word: word, entries: $0) } }
            guard let common = matches.max(by: { $0.entries.count < $1.entries.count }) else { return latest }
            if matches.count == 1, let first = common.entries.first,
               terms.allSatisfy({ $0 == common.word || Self.isIdentifier($0) }) {
                return max(latest ?? -1, first.index)
            }
            // Every matching pair includes a word other than the most
            // common one. Don't scan every 'release' for each edited date.
            for (word, entries) in matches where word != common.word {
                for change in entries {
                    guard change.index > (latest ?? -1) else { break }
                    if change.labels.contains(where: { $0 != word && terms.contains($0) }) {
                        latest = change.index
                        break
                    }
                }
            }
            return latest
        }

        func affects(_ terms: Set<String>, at index: Int) -> Bool {
            (latestChange(to: terms) ?? -1) > index
        }

        func affects(_ excerpt: String, at index: Int) -> Bool {
            (!cutoff.isEmpty || !compounds.isEmpty) && affects(GroupRecall.words(excerpt), at: index)
        }
    }
    private var questions = [Scope: [Post]]()
    private var answers = [UUID: [Int]]()
    private var batches = Set<UUID>()

    mutating func record(_ message: GroupMessage, at offset: Int, parent: GroupMessage?) {
        if message.isAnswer {
            guard let parent, parent.topic == message.topic,
                  parent.sharedWithHost != nil || parent.addressedHost != nil else { return }
            answers[parent.id, default: []].append(offset)
            if message.precedingPosts?.isEmpty == false { batches.insert(parent.id) }
        } else if let host = message.addressedHost ?? message.sharedWithHost, message.departure == nil {
            // Quotes and directed posts cannot establish or revoke a decision.
            guard message.replyTo == nil || message.sharedWithHost != nil else { return }
            let signal: Signal = message.sharedWithHost != nil ? .report : Signal(message.text)
            // Tokenize a decision once. Ordinary chat and model output never
            // get a keyword index, even in very long conversations.
            let terms = signal == .decision || signal == .revision ? Self.subject(message.text) : []
            let identifiers = terms.filter(Corrections.isIdentifier)
            let changes = signal == .revision ? Self.changes(message.text, terms) : []
            let post = Post(offset: offset, signal: signal, terms: terms, identifiers: identifiers, changes: changes)
            questions[Scope(host: host, topic: message.topic), default: []].append(post)
        }
    }

    /// Use the question's position, not completion order. A member may
    /// finish after the follow-up was posted but before its input is ready.
    func exchanges(in room: GroupRoom, for turn: GroupHostTurn) -> [Exchange] {
        let scope = Scope(host: turn.host.id, topic: turn.post.topic)
        guard room.profile.host(in: scope.topic) == turn.host, let entries = questions[scope],
              let boundary = room.position(turn.preceding.first?.id ?? turn.post.id) else { return [] }
        var query = Set<String>(), current = [Set<String>]()
        for post in turn.posts {
            let words = Self.subject(post)
            query.formUnion(words)
            switch Signal(post) {
            case .forget: return []
            case .revision: current += Self.changes(post, words)
            default: break
            }
        }
        // A withdrawal also cuts through an earlier batch answered by a
        // single turn. Never reintroduce its text via a later approval.
        let floor = entries.last { $0.offset < boundary && $0.signal == .forget }?.offset ?? -1
        let revised = Corrections(current, before: boundary, after: floor, entries: entries, room: room)
        var recent = [(Int, Exchange)]()
        var reports = [(Int, Exchange)]()
        var decisions = [(offset: Int, exchange: Exchange, score: Int)]()
        var executed = Set<UUID>()
        for entry in entries.reversed() where entry.offset < boundary {
            guard entry.offset > floor else { break }
            let post = room.messages[entry.offset]
            if entry.signal == .report {
                guard reports.count < 2,
                      let exchange = report(for: post, at: entry.offset, host: turn.host, in: room,
                                            after: floor, revised: revised) else { continue }
                if let original = post.replyTo.flatMap(room.message)?.replyTo {
                    executed.insert(original)
                }
                if recent.count < 6 { recent.append((entry.offset, exchange)) }
                else { reports.append((entry.offset, exchange)) }
                continue
            }

            let combined = batches.contains(post.id)
            if recent.count >= 6 && !combined {
                if entry.signal == .ordinary { continue }
                // Revisions always need to be considered. Skip loading the
                // answers of older decisions that cannot win a retained slot.
                if entry.signal == .decision && decisions.count == 3 &&
                    2 * query.intersection(entry.terms).count <= decisions[2].score { continue }
            }
            guard !executed.contains(post.id), let offsets = answers[post.id], offsets.count == 1,
                  let offset = offsets.first else { continue }
            let answer = room.messages[offset]
            guard answer.host == turn.host, answer.hostRecall != nil || recent.count < 6,
                  let posts = room.hostPosts(for: answer) else { continue }

            // Corrections belong to individual posts, even in a combined turn.
            // Keep the user's corrected text, never an answer repeating both values.
            var kept = [String]()
            var score: Int?
            var revisedInBatch = false
            for source in posts.reversed() {
                let signal = posts.count == 1 ? entry.signal : Signal(source.text)
                if signal == .forget { break }
                if signal == .decision || signal == .revision {
                    let terms = posts.count == 1 ? entry.terms : Self.subject(source.text)
                    guard let position = room.position(source.id) else { continue }
                    if signal == .revision { revisedInBatch = true }
                    // A private correction can retire a stale fact without
                    // making the private request eligible for recall.
                    if revised.affects(terms, at: position) || answer.hostRecall == .excluded { continue }
                    // Break relevance ties in favour of an explicit correction.
                    score = max(score ?? 0, 2 * query.intersection(terms).count + (signal == .revision ? 1 : 0))
                } else if answer.hostRecall == .excluded || answer.hostRecall == .decisions {
                    continue
                } else if revised.affects(Self.excerpt(source.text), at: room.position(source.id) ?? entry.offset) {
                    continue
                }
                kept.append(source.text)
            }
            guard !kept.isEmpty else { continue }
            let includeReply = answer.hostRecall == .exchange && !revisedInBatch && kept.count == posts.count &&
                !revised.affects(Self.excerpt(answer.text), at: entry.offset) &&
                !revised.affects(answer.proposal?.summary ?? "", at: entry.offset)
            let exchange = Exchange(user: Self.excerpt(kept.reversed().joined(separator: "\n")),
                                    host: includeReply ? Self.excerpt(answer.text) : nil,
                                    proposed: includeReply ? answer.proposal?.summary : nil)
            if recent.count < 6 { recent.append((entry.offset, exchange)) }
            else if let score {
                // Keep at most three older decisions. Prefer terms from the
                // current question; for a tie the latest original post wins.
                let index = decisions.firstIndex { $0.score < score } ?? decisions.count
                if index < 3 {
                    decisions.insert((entry.offset, exchange, score), at: index)
                    if decisions.count > 3 { decisions.removeLast() }
                }
            }
        }
        // Reserve space for the last exchange and older commitments before
        // filling in small talk. A large paste cannot evict everything before it.
        let retained = decisions.map { ($0.offset, $0.exchange) } + reports
        let priorities = recent.prefix(1) + retained + recent.dropFirst()
        var remaining = 12_000 - 2 // JSON array brackets
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return priorities.filter { _, exchange in
            guard let bytes = try? encoder.encode(exchange).count, bytes <= remaining else { return false }
            remaining -= bytes + 1 // reserve the next comma
            return true
        }.sorted { $0.0 < $1.0 }.map(\.1)
    }

    private func report(for post: GroupMessage, at index: Int, host: GroupHost,
                        in room: GroupRoom, after floor: Int, revised: Corrections) -> Exchange? {
        guard post.sharedWithHost == host.id, !post.receipts.isEmpty else { return nil }
        func superseded(_ text: String) -> Bool {
            revised.affects(Self.excerpt(text), at: index)
        }
        let results = answers[post.id, default: []].map { room.messages[$0] }
        var exchange = Exchange(user: superseded(post.text) ? "" : Self.excerpt(post.text))
        if let request = post.replyTo {
            guard let plan = room.message(request), plan.topic == post.topic, plan.host == host,
                  let tasks = plan.proposal, tasks.parts.map(\.memberID) == post.receipts.map(\.memberID),
                  let sources = room.hostPosts(for: plan), let user = sources.first,
                  let start = room.position(user.id), start > floor else { return nil }
            if plan.hostRecall == .exchange, user.replyTo == nil,
               !sources.contains(where: { superseded($0.text) }), !superseded(plan.text) {
                exchange = Exchange(user: Self.excerpt(sources.map(\.text).joined(separator: "\n")), host: Self.excerpt(plan.text))
            }
            if !tasks.parts.contains(where: { superseded($0.task) }) { exchange.approved = tasks.summary }
        }
        let limit = min(1_536, 4_096 / post.receipts.count)
        let reports = post.receipts.compactMap { receipt -> Exchange.Report? in
            guard let member = room.profile.member(receipt.memberID), member.joinedAfter <= index,
                  member.participation == .smart, !room.profile.usesAnotherProject(member),
                  member.alias == receipt.alias else { return nil }
            var response: String?
            if receipt.phase == .replied && receipt.quiet != true {
                guard let answer = results.first(where: { $0.author?.id == member.id }),
                      let speaker = answer.author, speaker.sessionID == member.sessionID,
                      speaker.alias == member.alias, speaker.role == member.role else { return nil }
                // Old reports can outlive a corrected decision. Keep the
                // other members' evidence, not the obsolete answer.
                let visible = Self.excerpt(answer.text, bytes: limit)
                if !revised.affects(visible, at: index) { response = visible }
            }
            return .init(name: receipt.alias, state: receipt.quiet == true ? "quiet" : receipt.phase.rawValue,
                         reply: response)
        }
        guard !reports.isEmpty else { return nil }
        exchange.reports = reports
        return exchange
    }

    private static func excerpt(_ text: String, bytes: Int = 1_536) -> String {
        let utf8 = text.utf8
        guard utf8.count > bytes else { return text }
        var start = utf8.index(utf8.startIndex, offsetBy: bytes / 2)
        var end = utf8.index(utf8.endIndex, offsetBy: -bytes / 2)
        while utf8[start] & 0xc0 == 0x80 { utf8.formIndex(before: &start) }
        while utf8[end] & 0xc0 == 0x80 { utf8.formIndex(after: &end) }
        return String(decoding: utf8[..<start], as: UTF8.self) + " … " + String(decoding: utf8[end...], as: UTF8.self)
    }

    // These signals only rank the user's own words. They can never supply
    // tool arguments, grant access or change who receives a post.
    private enum Signal: Sendable {
        case ordinary, report, decision, revision, forget

        init(_ text: String) {
            // A question at the end doesn't cancel an earlier instruction.
            // Quoted passages and examples must never reset a conversation.
            let prose = GroupMentions.excludingReferences(in: text)
            var value = Signal.ordinary
            var start = prose.startIndex
            func read(_ end: String.Index) {
                let clause = prose[start..<end].trimmingCharacters(in: .whitespaces)
                guard !clause.isEmpty else { return }
                let range = NSRange(clause.startIndex..., in: clause)
                for (signal, pattern) in Self.patterns where pattern.firstMatch(in: clause, range: range) != nil {
                    if signal == .forget || value != .revision { value = signal }
                    break
                }
            }
            for index in prose.indices where ".。!！?？;；\n\r".contains(prose[index]) {
                if !"?？".contains(prose[index]) { read(index) }
                if value == .forget { self = .forget; return }
                start = prose.index(after: index)
            }
            read(prose.endIndex)
            self = value
        }

        private static let patterns: [(Signal, NSRegularExpression)] = [
            (.forget, #"^(?:(?:之前|先前|原来|原來)的[^。！？\n]{0,28}?)?(?:请|請|麻烦|麻煩|please )?(?:忘[记記掉了](?!没|沒|了?[吗嗎])|清空(?:之前的)?[记記][忆憶]|撤[回销銷]|取消之前的[约約]定|forget\b|disregard (?:the )?(?:earlier|previous)\b|(?:以前の|前の|さっきの)?.{0,20}忘れて(?!ない|いない|ません))"#),
            (.revision, #"^(?:更正|修正|改[为為成]|[纠糾]正|[变變]更|訂正|変更|correction\b|revised\b|change (?:the )?).*|(?:改[为為成]|[调調]整[为為]|に変更)"#),
            (.decision, #"(?:[决決]定|[约約]定|[记記]住|定[为為在]|就[这這][样樣]定|以[后後]都|一律|[暂暫][缓緩]|[确確][认認]采用|担当は|覚えて|にします|\b(?:decision|decided|agreed|remember|from now on|we'll use|let's use)\b)"#)
        ].map { ($0, try! NSRegularExpression(pattern: $1, options: [.caseInsensitive])) }
    }

    // Shared instruction words ("decision", "更正") do not identify
    // a subject. Strip them before forming CJK pairs to avoid overlap.
    private static let markers = try! NSRegularExpression(
        pattern: #"[决決]定|[记記]住|[约約]定|更正|修正|訂正|変更|[纠糾]正|改[为為成]|[调調]整[为為]|[暂暫][缓緩]|之前|以前|本[轮輪]|我们|我們|覚えて|にします|\b(?:decision|correction|revised|change|decided|agreed|remember|from|the|and|our|was|for|now|that|use|please|earlier|previous|what|how|this|should|will)\b"#)

    private static let binding = try! NSRegularExpression(
        pattern: #"改[为為成]|[调調]整[为為]|是|[为為]|を|は|\b(?:is|are|to)\b|[=＝]"#, options: [.caseInsensitive])

    private static func subject(_ text: String) -> Set<String> {
        words(excerpt(GroupMentions.excludingReferences(in: text), bytes: 512))
    }

    private static func changes(_ text: String, _ terms: Set<String>) -> [Set<String>] {
        let sample = excerpt(GroupMentions.excludingReferences(in: text), bytes: 512)
        // In "owner is Robin and editor is Mira" each title names a
        // separate subject. The new names need not appear in the old post.
        let clauses = sample.replacingOccurrences(of: #"\band\b"#, with: ",", options: [.regularExpression, .caseInsensitive])
        var fields = [Set<String>]()
        for clause in clauses.split(whereSeparator: { ",，。.;；、\n".contains($0) }) {
            guard !clause.contains(where: { "?？".contains($0) }),
                  let match = binding.firstMatch(in: clauses, range: NSRange(clause.startIndex..<clause.endIndex, in: clauses)),
                  let split = Range(match.range, in: clauses) else { continue }
            let subject = words(String(clause[..<split.lowerBound]))
            if !subject.isEmpty { fields.append(subject) }
        }
        if fields.isEmpty { return [terms] }
        let ids = terms.filter(Corrections.isIdentifier)
        if !ids.isEmpty { fields.append(ids) }
        return fields
    }

    private static func words(_ text: String) -> Set<String> {
        let sample = text.lowercased()
        let terms = markers.stringByReplacingMatches(in: sample, range: NSRange(sample.startIndex..., in: sample),
                                                     withTemplate: " ")
        var words = Set<String>()
        var previous: Character?
        for c in terms {
            if c.isASCII || !c.isLetter { previous = nil; continue }
            if let previous { words.insert(String([previous, c])) }
            previous = c
        }
        for word in terms.split(whereSeparator: { !$0.isASCII || !$0.isLetter && !$0.isNumber })
            where word.count >= 3 {
            words.insert(String(word))
        }
        return words
    }
}
