import Darwin
import Foundation

/// Only the current human posts grant a file name. Project roots resolve that name;
/// they never authorize browsing a directory or opening an inferred neighbour.
enum GroupHostFile {
    private enum Failure: Error { case unavailable }

    private struct Page: Encodable {
        let text: String
        let offset: Int
        let nextOffset: Int
        let hasMore: Bool
    }

    private static let maximumBytes = 1_048_576

    nonisolated static func read(path: String, offset: Int, limit: Int, posts: [String], roots: [String]) throws -> Data {
        guard offset >= 0, offset <= maximumBytes, limit > 0,
              valid(path), authorized(path, by: posts) else { throw Failure.unavailable }

        let candidates: Set<String>
        if path.hasPrefix("/") {
            candidates = [canonical(path)]
        } else if path.hasPrefix("~/") {
            candidates = [canonical(NSHomeDirectory() + String(path.dropFirst()))]
        } else {
            guard !roots.isEmpty, roots.allSatisfy({ $0.hasPrefix("/") && $0 != "/" }) else {
                throw Failure.unavailable
            }
            let relative = path.hasPrefix("./") ? String(path.dropFirst(2)) : path
            candidates = Set(roots.map { root in
                canonical((root.hasSuffix("/") ? root : root + "/") + relative)
            })
        }

        // Resolve all candidates before reading a single byte. A second hit makes the
        // request ambiguous, even if one of the matches is not a readable text file.
        var selected: Int32 = -1
        defer { if selected >= 0 { close(selected) } }
        for name in candidates {
            guard let fd = try openFile(name) else { continue }
            guard selected < 0 else {
                close(fd)
                throw Failure.unavailable
            }
            selected = fd
        }
        guard selected >= 0 else { throw Failure.unavailable }
        let text = try contents(of: selected)
        guard let start = text.index(text.startIndex, offsetBy: offset, limitedBy: text.endIndex) else {
            throw Failure.unavailable
        }
        // Offsets count whole characters. Independently bound the bytes of a page:
        // one grapheme can itself contain arbitrarily many combining characters.
        var end = start, count = 0, bytes = 0
        while count < min(limit, 4096), end < text.endIndex {
            let next = text.index(after: end)
            // Count the extra byte JSON needs for quotes, backslashes and
            // line breaks (CRLF is a single Swift Character).
            for byte in text[end..<next].utf8 {
                bytes += byte < 32 || byte == 34 || byte == 92 ? 2 : 1
            }
            guard bytes <= 12_288 else { break }
            count += 1
            end = next
        }
        guard count > 0 || start == text.endIndex else { throw Failure.unavailable }
        let page = Page(text: String(text[start..<end]), offset: offset, nextOffset: offset + count,
                        hasMore: end < text.endIndex)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let payload = try encoder.encode(page)
        guard payload.count <= 16_384 else { throw Failure.unavailable }
        return payload
    }

    private static let quotes: [Character: Character] = [
        "\u{60}": "\u{60}", "\"": "\"", "'": "'", "“": "”", "‘": "’", "「": "」", "『": "』", "《": "》"
    ]

    private static let denied = try! NSRegularExpression(
        pattern: #"算了|撤回|别|別|勿|不(?:必|再|要|能|可以|可|准|许|許|看|读|讀|用|需|允许|允許|打开|打開)|禁[止读讀]|无需|無需|撤[销銷]|取消|排除|除[了外]|読まない|見ない|除く|やめて|取り消し|キャンセル|\b(?:not|never[ ]?mind|withdraw|never|don['’]t|do\s+not|except|exclude|skip|avoid|without|stop|cancel|revoke)\b"#,
        options: .caseInsensitive
    )
    private static let replacement = try! NSRegularExpression(
        pattern: #"改(?:成|为|為|读|讀|看)|换成|換成|只(?:读|讀|看)|仅(?:限|读|看)|僅(?:限|讀|看)|\b(?:instead|only|rather than|switch to)\b"#,
        options: .caseInsensitive
    )
    private static let verb = try! NSRegularExpression(
        pattern: #"^(?:请|請|你|先|再|帮我|幫我|麻烦|麻煩|只|仅|僅|改成|改为|改為|我要|改){0,4}(?:读取|讀取|阅读|閱讀|查看|查阅|查閱|看看|打开|打開|参考|參考|改成|改为|换成|核对|总结|讀|读|看)(?:一下|下)?(?:(?:这份文件|这个文件|本地文件|文件|檔案|文档|路径)$)?"#
    )
    private static let englishVerb = try! NSRegularExpression(
        pattern: #"^(?:please\s+)?(?:read|review|check|inspect|show|open|summarize|use|consult|see|look at)(?:\s|$)"#,
        options: .caseInsensitive
    )
    private static let excluding = try! NSRegularExpression(
        pattern: #"\b(?:instead of|rather than)\b|而不是|而非"#, options: .caseInsensitive
    )
    // An example or transcript can span several clauses or lines. Reject its
    // post before splitting punctuation, including a colon before a filename.
    private static let quotedExample = try! NSRegularExpression(
        pattern: #"(?:示例|举例|舉例|例子|例如|引用|原文|たとえば|例えば|\b(?:example|quote|transcript|forwarded message)\b)(?=[\s:：，,「『“‘"'`])"#,
        options: .caseInsensitive
    )
    private static let otherSubject = try! NSRegularExpression(
        pattern: #"私聊|私信|会话|會話|对话|對話|群聊|聊天|消息记录|网页|網頁|网站|網址|网址|搜索|搜尋|检索|検索|联网|上网|セッション|チャット|\b(?:chat|conversation|session|thread|dm|message|web|online|website|search|google|look up)\b"#,
        options: .caseInsensitive
    )

    /// Later corrections replace earlier grants. A denial applies to its own
    /// clause, so "只读 A.md，不要读 B.md" cannot accidentally grant B.md.
    private static func authorized(_ path: String, by posts: [String]) -> Bool {
        guard let last = path.split(separator: "/").last else { return false }
        // Quoting a common word alone is not permission to try it in every
        // project. An extensionless file can still be named as ./name.
        guard last.contains(".") || path.hasPrefix("/") || path.hasPrefix("~/") || path.hasPrefix("./") else {
            return false
        }
        var grant = false
        for post in posts {
            if matches(quotedExample, post) || GroupHostIntent.isReported(post) {
                grant = false
                continue
            }
            var revoked = false
            var negativeList = false
            var otherSection = false
            var fence: Substring?
            func apply(_ clause: Substring) {
                var words = clause.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !words.isEmpty else { return }
                if let match = excluding.firstMatch(in: words, range: NSRange(words.startIndex..., in: words)),
                   let range = Range(match.range, in: words) {
                    if words[range.upperBound...].localizedCaseInsensitiveContains(String(last)) {
                        revoked = true
                        grant = false
                    }
                    words = String(words[..<range.lowerBound])
                }
                if GroupHostIntent.isWithdrawn(words) {
                    revoked = true
                    grant = false
                    return
                }
                if matches(denied, words) {
                    negativeList = true
                } else if matches(verb, words) || matches(englishVerb, words) {
                    negativeList = false
                }
                // Revocation is deliberately broader than a grant, including
                // a different spelling of the same basename on a Mac volume.
                let target = words.trimmingCharacters(in: CharacterSet(charactersIn: ".?! "))
                let cancelAll = !target.contains(".") && !target.contains("/")
                if negativeList && (cancelAll || words.localizedCaseInsensitiveContains(String(last))) {
                    revoked = true
                    grant = false
                }
                if matches(replacement, words) || GroupHostIntent.isCorrection(words) { grant = false }
                // A chat title, a public search term and a file can share
                // exactly the same spelling. Never infer one from the other.
                if !revoked, !otherSection, mentions(path, in: words),
                   !matches(otherSubject, words.replacingOccurrences(of: path, with: " ")) {
                    grant = !negativeList
                }
            }
            for line in post.split(whereSeparator: \.isNewline) {
                let text = line.drop(while: \.isWhitespace)
                if let marker = fence {
                    let run = text.prefix(while: { $0 == marker.first })
                    if run.count >= marker.count, text[run.endIndex...].allSatisfy(\.isWhitespace) { fence = nil }
                    continue
                }
                if text.hasPrefix("\u{60}\u{60}\u{60}") || text.hasPrefix("~~~") {
                    fence = text.prefix(while: { $0 == text.first })
                    continue
                }
                guard !text.hasPrefix(">") else { continue }
                // A heading can designate several names on subsequent lines.
                // A chat title or search term never grants access to its namesake.
                let heading = text.trimmingCharacters(in: .whitespaces)
                if heading.last == ":" || heading.last == "：" {
                    if matches(otherSubject, heading) { otherSection = true }
                    else if heading.range(of: #"(?:文件|檔案|文档|ファイル|\bfiles?)\s*[:：]$"#,
                                          options: [.regularExpression, .caseInsensitive]) != nil { otherSection = false }
                }
                var start = text.startIndex
                var closing: Character?
                for i in text.indices {
                    let c = text[i]
                    if closing == nil && "，。；！？,;".contains(c) {
                        apply(text[start..<i])
                        start = text.index(after: i)
                    } else if c == closing {
                        closing = nil
                    } else if closing == nil && (c != "'" || text[..<i].last?.isLetter != true) {
                        closing = quotes[c]
                    }
                }
                apply(text[start...])
            }
        }
        return grant
    }

    private static func mentions(_ path: String, in post: String) -> Bool {
        func boundary(_ char: Character) -> Bool {
            char.isWhitespace || "，。；：！？、（）【】()[],;".contains(char)
        }
        func ends(_ tail: Substring) -> Bool {
            guard let first = tail.first else { return true }
            if tail.hasPrefix("](") { return false }
            if ".?!".contains(first) { return tail.dropFirst().first.map(boundary) ?? true }
            if boundary(first) { return true }
            // Chinese particles can immediately follow a name, but a suffix
            // such as "的副本.md" is still part of a different filename.
            let word = tail.prefix(while: { !boundary($0) })
            return !word.contains(where: { "./\\:?#".contains($0) }) &&
                ["的", "里", "裡", "并", "並", "中", "然后", "然後", "后", "後", "即可", "文件中", "吗", "嗎", "吧"]
                    .contains(where: { word.hasPrefix($0) })
        }
        let length = path.count
        var rest = post[...]
        var canStart = true
        while let first = rest.first {
            if let closing = quotes[first], !(first == "'" && post[..<rest.startIndex].last?.isLetter == true) {
                guard let end = rest.dropFirst().firstIndex(of: closing) else { return false }
                let after = rest[rest.index(after: end)...]
                let before = post[..<rest.startIndex].suffix(48).trimmingCharacters(in: .whitespaces)
                if before.last != "/", !["内容", "says", "contents"].contains(where: before.lowercased().hasSuffix),
                   rest[rest.index(after: rest.startIndex)..<end].utf8.elementsEqual(path.utf8),
                   (ends(after) || after.first?.isASCII == false) { return true }
                rest = after
                canStart = false
            } else if boundary(first) || first == "'" {
                if !first.isWhitespace { canStart = true }
                rest.removeFirst()
            } else {
                let token = rest.prefix(while: { !boundary($0) && quotes[$0] == nil })
                var candidate = rest
                let word = String(token)
                if !first.isASCII, let prefix = verb.firstMatch(in: word, range: NSRange(word.startIndex..., in: word)) {
                    candidate = rest.dropFirst(prefix.range.length)
                }
                let english = matches(englishVerb, word)
                if canStart, !english, candidate.prefix(length).utf8.elementsEqual(path.utf8),
                   ends(candidate.dropFirst(length)) { return true }
                // "Read Notes v1.txt" never grants a second file named v1.txt.
                canStart = candidate.startIndex == token.endIndex || english || ["and", "和", "与", "與", "及"].contains(word) ||
                    (canStart && ["a", "the", "this", "only", "file", "path", "file:", "path:", "文件"].contains(word.lowercased()))
                rest = rest[token.endIndex...]
            }
        }
        return false
    }

    private static func valid(_ name: String) -> Bool {
        guard !name.isEmpty, name.utf8.count < PATH_MAX, !name.hasPrefix("//"),
              !name.contains("//"), !name.hasSuffix("/"), name == name.trimmingCharacters(in: .whitespacesAndNewlines),
              name.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }),
              !name.contains(where: { "\\:|&;*?$<>\"'\u{60}!".contains($0) }) else { return false }
        let skip = name.hasPrefix("~/") || name.hasPrefix("./") ? 2 : (name.hasPrefix("/") ? 1 : 0)
        return name.dropFirst(skip).split(separator: "/").allSatisfy {
            !$0.hasPrefix(".") && !$0.hasPrefix("~") && $0.utf8.count <= NAME_MAX
        }
    }

    // macOS supplies these aliases for its temporary directories. Never resolve
    // symlinks supplied by the caller or expand variables, globs or shell syntax.
    private static func canonical(_ name: String) -> String {
        (name.hasPrefix("/tmp/") || name.hasPrefix("/var/") ? "/private" : "") + name
    }

    private static let protectedNames: Set<String> = [
        "library", "keychains", "keychain", "mobile documents", "cloudstorage", "icloud drive",
        "cookies", "login data", "web data", "credentials", "passwd", "shadow", "netrc", "authorized_keys",
        "passwords", "secrets", "private keys"
    ]
    private static let protectedFiles = try! NSRegularExpression(
        pattern: #"(?i)(?:^|[._ -])(?:secrets?|credentials?|passwords?|passphrases?|private[-_ ]?keys?|api[-_ ]?keys?|tokens?|oauth|auth|id_rsa|id_ed25519|id_dsa|id_ecdsa|keychain|cookies?)(?:$|[._ -])|\.(?:pem|p12|pfx|key|keychain-db|kdbx?|sqlite3?|db|env|icloud|sh|bash|zsh|command)$"#
    )

    private static func openFile(_ name: String) throws -> Int32? {
        guard name.hasPrefix("/"), valid(name) else { throw Failure.unavailable }
        let parts = name.split(separator: "/").map(String.init)
        guard let base = parts.first, let file = parts.last,
              !["system", "library", "dev", "net", "network", "etc", "usr", "bin", "sbin", "cores", "applications"]
                .contains(base.lowercased()),
              base.lowercased() != "private" || name.hasPrefix("/private/tmp/") ||
                name.hasPrefix(canonical(FileManager.default.temporaryDirectory.path) + "/"),
              !parts.contains(where: { protectedNames.contains($0.lowercased()) }),
              !matches(protectedFiles, file) else { throw Failure.unavailable }

        let flags = O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC | O_NOCTTY
        var parent = open("/", flags | O_DIRECTORY)
        guard parent >= 0 else { throw Failure.unavailable }
        defer { close(parent) }
        for (index, component) in parts.enumerated() {
            let last = index == parts.count - 1
            var before = stat()
            guard fstatat(parent, component, &before, AT_SYMLINK_NOFOLLOW) == 0 else {
                if errno == ENOENT { return nil }
                throw Failure.unavailable
            }
            guard before.st_mode & S_IFMT == (last ? S_IFREG : S_IFDIR), before.st_flags & UInt32(SF_DATALESS) == 0,
                  !last || permitted(before) else { throw Failure.unavailable }
            let fd = openat(parent, component, flags | (last ? 0 : O_DIRECTORY))
            guard fd >= 0 else { throw Failure.unavailable }
            var opened = stat(), volume = statfs()
            guard fstat(fd, &opened) == 0, opened.st_dev == before.st_dev, opened.st_ino == before.st_ino,
                  fstatfs(fd, &volume) == 0, volume.f_flags & (UInt32(MNT_LOCAL) | UInt32(MNT_AUTOMOUNTED)) == MNT_LOCAL else {
                close(fd)
                throw Failure.unavailable
            }
            if last { return fd }
            close(parent)
            parent = fd
        }
        throw Failure.unavailable
    }

    private static func permitted(_ info: stat) -> Bool {
        info.st_mode & S_IFMT == S_IFREG && info.st_uid == geteuid() && info.st_nlink == 1 &&
            info.st_size >= 0 && info.st_size <= maximumBytes && info.st_flags & UInt32(SF_DATALESS) == 0
    }

    private static let credentials = try! NSRegularExpression(pattern: [
        #"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----"#,
        #"(?:^|[^a-z0-9])(?:sk-[a-z0-9_-]{16,}|gh[pousr]_[a-z0-9]{20,}|github_pat_[a-z0-9_]{16,}|AIza[a-z0-9_-]{30,}|(?:AKIA|ASIA)[A-Z0-9]{16}|xox[bp]-[a-z0-9-]{16,})"#,
        #"(?:authorization|proxy-authorization|set-cookie|cookie)\s*:|\bbearer\s+\S+|://[^\s/:@]+:[^\s/@]+@"#,
        #"(?:api[-_ ]?key|password|passwd|passphrase|secret|token|private[-_ ]?key|access[-_ ]?key)["']?\s*[:=]\s*\S"#
    ].joined(separator: "|"), options: [.caseInsensitive, .anchorsMatchLines])

    private static func matches(_ pattern: NSRegularExpression, _ text: String) -> Bool {
        pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private static func contents(of fd: Int32) throws -> String {
        var before = stat(), after = stat()
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        guard fstat(fd, &before) == 0, permitted(before),
              let bytes = try? file.read(upToCount: maximumBytes + 1) ?? Data(), bytes.count == before.st_size,
              fstat(fd, &after) == 0, permitted(after), before.st_size == after.st_size,
              before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec, before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec,
              let text = String(data: bytes, encoding: .utf8),
              text.unicodeScalars.allSatisfy({ $0.properties.generalCategory != .control || "\t\r\n".unicodeScalars.contains($0) }),
              !matches(credentials, text) else { throw Failure.unavailable }
        return text
    }
}
