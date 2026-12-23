import ConcertinoCore
import Foundation

/// All invocations are local to an explicitly selected project. Never walk
/// into an ancestor repository, update the index, fetch objects or run a pager.
struct ProjectGit: Identifiable, Sendable {
    var id: String { path }
    let path: String

    var isRepository: Bool {
        guard path.hasPrefix("/"), !path.utf8.contains(0) else { return false }
        var info = stat()
        let dotGit = URL(fileURLWithPath: path).appendingPathComponent(".git")
        guard lstat(dotGit.path, &info) == 0 else { return false }
        // Linked worktrees use a .git file instead of a directory.
        return [S_IFDIR, S_IFREG].contains(info.st_mode & S_IFMT)
    }

    var arguments: [String] {
        ["-i", "PATH=/usr/bin:/bin", "LC_ALL=C", "GIT_CONFIG_NOSYSTEM=1", "GIT_CONFIG_GLOBAL=/dev/null",
         "GIT_TERMINAL_PROMPT=0", "GIT_NO_LAZY_FETCH=1", "GIT_ALLOW_PROTOCOL=", "GIT_OPTIONAL_LOCKS=0",
         "/usr/bin/git", "--no-pager", "--no-replace-objects", "--literal-pathspecs", "-C", path,
         "--git-dir=.git", "--work-tree=.", "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null",
         "-c", "log.showSignature=false", "-c", "i18n.logOutputEncoding=UTF-8"]
    }

    struct Commit: Identifiable, Sendable {
        let id: String
        let parents: [String]
        let date: Date
        let author, refs, title: String
        var shortID: String { String(id.prefix(8)) }
    }

    struct Entry: Identifiable, Sendable {
        struct Line: Sendable {
            let from, to: Int
        }
        let commit: Commit
        let column: Int
        let incoming: Bool
        let through: [Line]
        let outgoing: [Int]
        var id: String { commit.id }
    }

    struct Page: Sendable {
        let rows: [Entry]
        let columns: Int
        let hasMore: Bool
        let truncated: Bool

        init(_ commits: [Commit], more: Bool, truncated: Bool = false) {
            hasMore = more
            self.truncated = truncated
            // Topological order guarantees that each parent is still ahead.
            // Retain one lane per pending parent, joining lanes at merges.
            var lanes: [String] = []
            var entries: [Entry] = []
            var widest = 1
            for commit in commits {
                let existing = lanes.firstIndex(of: commit.id)
                let at = existing ?? lanes.count
                let prior = lanes
                if existing != nil { lanes.remove(at: at) }
                var insertion = at
                for parent in commit.parents where !lanes.contains(parent) {
                    lanes.insert(parent, at: insertion)
                    insertion += 1
                }
                // A repository with many unrelated branch tips can otherwise
                // allocate a quadratic number of paths that overlap at this width.
                guard max(lanes.count, at + 1) <= 12 else {
                    rows = commits.map { Entry(commit: $0, column: 0, incoming: false, through: [], outgoing: []) }
                    columns = 0
                    return
                }
                let slots = Dictionary(uniqueKeysWithValues: lanes.enumerated().map { ($1, $0) })
                let through = prior.enumerated().compactMap { start, id in
                    slots[id].map { Entry.Line(from: start, to: $0) }
                }
                entries.append(Entry(commit: commit, column: at, incoming: existing != nil,
                                     through: through, outgoing: commit.parents.compactMap { slots[$0] }))
                widest = max(widest, at + 1, lanes.count)
            }
            rows = entries
            columns = widest
        }
    }

    enum Change: String, Sendable {
        case added = "A", modified = "M", deleted = "D", renamed = "R", type = "T"
        var title: String {
            switch self {
            case .added: "Added"
            case .modified: "Modified"
            case .deleted: "Deleted"
            case .renamed: "Renamed"
            case .type: "File type changed"
            }
        }
    }

    struct File: Identifiable, Sendable {
        let id: Int
        let change: Change
        let path: String
        let previous: String?
        var label: String { (previous.map { $0 + " → " } ?? "") + path }
        var name: String { (path as NSString).lastPathComponent }
        var directory: String { (path as NSString).deletingLastPathComponent }
        var oldName: String? {
            guard let previous else { return nil }
            return (previous as NSString).deletingLastPathComponent == directory
                ? (previous as NSString).lastPathComponent : previous
        }
    }

    struct Changes: Sendable {
        let files: [File]
        let truncated: Bool
    }

    private static func hash(_ value: String) -> Bool {
        [40, 64].contains(value.utf8.count) && LocalCommit.accepts(value)
    }

    func history(limit: Int) async -> Page? {
        guard isRepository, (1...1_000).contains(limit), !Task.isCancelled else { return nil }
        let args = arguments
        guard let head = await VPSDiagnostics.readPrefix("/usr/bin/env",
            args + ["rev-parse", "-q", "--verify", "HEAD^{commit}"], timeout: 3, bytes: 128),
              [0, 1].contains(head.status), !Task.isCancelled else { return nil }
        let tip = head.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard head.status == 1 || Self.hash(tip) else { return nil }
        var command = ["log", "--no-color", "--no-show-signature", "--no-notes", "--no-ext-diff",
                       "--no-textconv", "--no-patch", "--topo-order", "--decorate=short",
                       "--decorate-refs=refs/heads", "--decorate-refs=HEAD", "--branches",
                       "--format=%H%x00%P%x00%ct%x00%an%x00%D%x00%s", "-z", "-n", String(limit + 1)]
        if head.status == 0 { command.append(tip) }
        guard let output = await VPSDiagnostics.readPrefix("/usr/bin/env", args + command + ["--"],
            timeout: 5, bytes: 1_048_576), output.status == 0 || output.truncated, !Task.isCancelled else { return nil }
        let fields = output.text.split(separator: "\0", omittingEmptySubsequences: false).dropLast()
        var commits: [Commit] = []
        for i in stride(from: 0, to: fields.count, by: 6) {
            guard i + 5 < fields.count else { break }
            let id = String(fields[i]), parents = fields[i+1].split(separator: " ").map(String.init)
            guard Self.hash(id), parents.count <= 128, parents.allSatisfy(Self.hash),
                  let timestamp = Int64(fields[i+2]) else { return nil }
            let title = String(fields[i+5].prefix(512))
            commits.append(.init(id: id, parents: parents, date: Date(timeIntervalSince1970: Double(timestamp)),
                                 author: String(fields[i+3].prefix(120)), refs: String(fields[i+4].prefix(192)),
                                 title: title.isEmpty ? String(id.prefix(8)) : title))
        }
        guard !output.truncated || !commits.isEmpty else { return nil }
        let more = commits.count > limit
        return Page(Array(commits.prefix(limit)), more: more, truncated: !more && output.truncated)
    }

    /// Use the same immutable endpoints for the list and each file's patch,
    /// including root commits and the first-parent comparison of a merge.
    private func compare(_ commit: Commit, options: [String], files: [String] = [],
                         bytes: Int) async -> (text: String, truncated: Bool)? {
        guard Self.hash(commit.id), commit.parents.allSatisfy(Self.hash), !Task.isCancelled else { return nil }
        let revisions = Array(commit.parents.prefix(1)) + [commit.id]
        let flags = ["diff-tree", "--root", "-r", "--no-commit-id", "--no-color", "--no-ext-diff",
                     "--no-textconv", "--submodule=short", "--ignore-submodules=none", "--find-renames", "-l200"]
        let command = flags + options + revisions + ["--"] + files
        guard let output = await VPSDiagnostics.readPrefix("/usr/bin/env", arguments + command,
            timeout: 5, bytes: bytes), output.status == 0 || output.truncated, !Task.isCancelled else { return nil }
        return (output.text, output.truncated)
    }

    func changes(in commit: Commit) async -> Changes? {
        guard let result = await compare(commit, options: ["--name-status", "-z"], bytes: 524_288) else { return nil }
        var fields = result.text.split(separator: "\0", omittingEmptySubsequences: false).dropLast()
        var files: [File] = []
        while !fields.isEmpty, files.count < 1_000 {
            guard let kind = Change(rawValue: String(fields.removeFirst().prefix(1))) else { return nil }
            guard fields.count >= (kind == .renamed ? 2 : 1) else {
                return result.truncated ? Changes(files: files, truncated: true) : nil
            }
            let previous = kind == .renamed ? String(fields.removeFirst()) : nil
            files.append(File(id: files.count, change: kind, path: String(fields.removeFirst()), previous: previous))
        }
        return Changes(files: files, truncated: result.truncated || !fields.isEmpty)
    }

    struct Patch: Sendable {
        struct Line: Identifiable, Sendable {
            enum Kind: Sendable { case addition, deletion, context, header }
            let id: Int
            let kind: Kind
            let text: String
        }

        let raw: String
        let lines: [Line]
        let truncated: Bool
        let binary: Bool
        let renameOnly: Bool

        init(_ text: String, truncated: Bool) {
            raw = text
            self.truncated = truncated
            var body: [Line] = []
            var inHunk = false, binary = false, unchanged = false
            var header: Line?
            // A source line can itself begin with +++ or ---. Only interpret
            // file metadata outside a hunk. Keep other formats available verbatim.
            let parts = text.split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" }
            for (i, part) in parts.enumerated() {
                if part.hasPrefix("diff --git ") { inHunk = false }
                if part.hasPrefix("@@ ") {
                    inHunk = true
                    let location = Line(id: i, kind: .header, text: String(part))
                    if let header {
                        if body.first?.kind != .header { body.insert(header, at: 0) }
                        body.append(location)
                    } else { header = location }
                } else if inHunk, let marker = part.first {
                    let kind: Line.Kind
                    switch marker {
                    case "+": kind = .addition
                    case "-": kind = .deletion
                    case " ": kind = .context
                    default: kind = .header
                    }
                    body.append(Line(id: i, kind: kind, text: String(kind == .header ? part : part.dropFirst())))
                } else if part.hasPrefix("Binary files ") || part == "GIT binary patch" {
                    binary = true
                } else if part == "similarity index 100%" {
                    unchanged = true
                }
            }
            self.binary = binary
            lines = body
            renameOnly = unchanged && !binary && !truncated && body.isEmpty && text.contains("\nrename to ")
                && !text.contains("\nold mode ")
        }
    }

    func patch(for file: File, in commit: Commit) async -> Patch? {
        let names = [file.previous, file.path].compactMap { $0 }
        guard names.allSatisfy({ !$0.isEmpty && !$0.utf8.contains(0) && !$0.contains("\u{FFFD}") }),
              let output = await compare(commit, options: ["--patch", "--unified=3"], files: names, bytes: 32_768)
        else { return nil }
        return Patch(output.text, truncated: output.truncated)
    }
}
