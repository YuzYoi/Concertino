import ConcertinoCore
import Foundation

/// A snapshot of the loaded messages only. Attachment names are labels, never
/// paths to resolve. Their destinations are the original transcript entries.
struct ConversationReferences: Sendable {
    struct Row: Identifiable, Sendable {
        let id: String
        let title: String
        let message: Message
        let isImage: Bool
        let url: URL?
    }

    let sources: [Row]
    let requests: [Row]

    static func collect(_ messages: [Message]) -> Self {
        var sources = [Row](), requests = [Row]()
        var seen = Set<String>(), indices = [String: (offset: Int, titled: Bool)]()
        // Prioritize recent references and bound both work and retained messages.
        let limit = 100
        var remaining = 4 * 1024 * 1024
        for message in messages.reversed() {
            if Task.isCancelled { break }
            if sources.count < limit, let files = message.annotations?.attachments {
                for (offset, file) in files.enumerated() {
                    if Task.isCancelled || sources.count == limit { break }
                    let title = file.name ?? ""
                    // Clipboard images have no public filename or content ID.
                    let id = title.isEmpty ? "clipboard:\(message.id):\(offset)" : (file.isImage ? "image:" : "file:") + title
                    if seen.insert(id).inserted {
                        sources.append(Row(id: id, title: title, message: message, isImage: file.isImage, url: nil))
                    }
                }
            }
            if requests.count == limit || remaining == 0 {
                if sources.count == limit { break }
                continue
            }
            let text = message.bodyText
            let bytes = text.utf8.count
            // Never truncate a destination, e.g. immediately before a query string.
            guard bytes <= 256 * 1024, message.annotations?.isBrowserStatus != true else { continue }
            remaining = max(0, remaining - bytes)
            guard text.utf8.contains(UInt8(ascii: ":")), text.range(of: "/pull/", options: .literal) != nil else { continue }
            let body = text as NSString
            let full = NSRange(location: 0, length: body.length)
            links.enumerateMatches(in: text, options: .reportProgress, range: full) { match, _, stop in
                guard !Task.isCancelled, requests.count < limit else { stop.pointee = true; return }
                guard let match else { return }
                let named = match.range(withName: "target").location != NSNotFound
                let range = match.range(withName: named ? "target" : "bare")
                guard range.location != NSNotFound else { return } // Code or markup
                let raw = body.substring(with: range).trimmingCharacters(in: wrappers)
                guard raw.utf8.allSatisfy({ $0 < 128 }) else { return }
                let parts = raw.split(separator: "/")
                guard parts.count == 6, !parts[2].hasSuffix("-"), !parts[2].contains("--"),
                      parts[3].contains(where: { $0 != "." }), Int(parts[5]) != nil else { return }
                let repository = "\(parts[2])/\(parts[3])"
                let fallback = "\(repository)#\(parts[5])"
                let id = "pr:" + fallback.lowercased()
                let existing = indices[id]
                if let existing, existing.titled || !named { return }
                let label = named ? body.substring(with: match.range(withName: "title")).trimmingCharacters(in: .whitespaces) : ""
                let titled = matches(label, repository: repository, number: parts[5])
                guard existing == nil || titled, let url = URL(string: "https://github.com/\(repository)/pull/\(parts[5])") else { return }
                let row = Row(id: id, title: titled ? label : fallback, message: message, isImage: false, url: url)
                indices[id] = (existing?.offset ?? requests.count, titled)
                if let existing { requests[existing.offset] = row } else { requests.append(row) }
            }
        }
        if Task.isCancelled { return Self(sources: [], requests: []) }
        return Self(sources: sources, requests: requests)
    }

    private static let number = try! NSRegularExpression(pattern: #"(?:(?:([a-zA-Z0-9._-]+/[a-zA-Z0-9._-]+)\h*)?[#＃]|(?i:\bPR|\bpull\h+request))\h*(\d+)"#)

    private static func matches(_ label: String, repository: String, number expected: Substring) -> Bool {
        guard !label.isEmpty, !label.contains("://"), label.rangeOfCharacter(from: .controlCharacters) == nil else { return false }
        let text = label as NSString
        return number.matches(in: label, range: NSRange(location: 0, length: text.length)).allSatisfy {
            let project = $0.range(at: 1)
            return text.substring(with: $0.range(at: 2)) == expected &&
                (project.location == NSNotFound || text.substring(with: project).caseInsensitiveCompare(repository) == .orderedSame)
        }
    }

    // Consume code examples before matching Markdown destinations or complete
    // free-standing links. No credentials, ports, escapes, queries or fragments.
    private static let path = #"(?i:https://github\.com)/[A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9._-]{1,100}/pull/[1-9][0-9]{0,18}"#
    private static let wrappers = CharacterSet(charactersIn: "<>()（）")
    private static let links = try! NSRegularExpression(pattern: #"""
        (?xm)
          ^(?:\h{0,3}>\h?)*+ (?:\x20{4}|\x20{0,3}\t)[^\r\n]*+
        | ^(?:\h{0,3}>\h?)*+ \h{0,3} (?<fence>(?<mark>[`~])\k<mark>{2,}+) [^\r\n]*+\R
          (?s:.*?) (?: ^(?:\h{0,3}>\h?)*+ \h{0,3} \k<fence>\k<mark>*+\h*$ | \z )
        | (?is:<script\b.*?(?:</script\s*>|\z))
        | (?s:<!--.*?(?:-->|\z))
        | (?<!`)(?<ticks>`++)(?:[^`\r\n]++|\R(?!\h*\R))*+\k<ticks>(?!`)
        | (?<![!\\]) \[ (?<title>[^\[\]\r\n]{1,256}+) \] \( \h* (?<target><\#(path)>|\#(path)) (?:\h+"[^"\r\n]*+")? \h* \)
        | !?\[[^\[\]\r\n]*+\]\([^\[\])\r\n]*+\)
        | (?<![^\s|，。：；、]) (?<bare><\#(path)>|\(\#(path)\)|（\#(path)）|\#(path)) (?=\z|[\s|，。：；、！？]|[.,;!](?=\s|\z))
        """#)
}
