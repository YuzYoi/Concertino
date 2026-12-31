import ConcertinoCore
import Foundation

extension ProjectGit {
    struct WorkingChanges: Equatable, Sendable {
        let branch: String
        let additions: Int?
        let deletions: Int?
    }

    // Reading working files can invoke a clean filter even with --no-textconv.
    // Constrain the Apple Git launcher and Git itself, including during a
    // concurrent config edit. Neither may spawn helpers or write the index.
    private static let workingPolicy = """
        (version 1)
        (allow default)
        (deny network* process-fork process-exec* file-write* file-read-data)
        (allow file-write* (literal "/dev/null"))
        (allow file-read-data (literal "/") (subpath "/usr/lib") (subpath "/System")
          (subpath "/Library/Apple/System") (subpath "/private/var/db/dyld")
          (literal "/dev/null") (literal "/dev/random") (literal "/dev/urandom")
          (subpath "/Library/Developer") (subpath "/Applications/Xcode.app") (subpath (param "ROOT")))
        (allow file-read-data process-exec* (literal "/usr/bin/git")
          (literal "/Library/Developer/CommandLineTools/usr/bin/git")
          (literal "/Applications/Xcode.app/Contents/Developer/usr/bin/git"))
        """

    func workingChanges() async -> WorkingChanges? {
        // Foundation can abbreviate /private/tmp and /private/var. Seatbelt
        // needs the physical spelling, and Git must use that same directory.
        guard !Task.isCancelled, isRepository, let resolved = realpath(path, nil) else { return nil }
        let physical = String(validatingUTF8: resolved)
        free(resolved)
        guard let root = physical, root != "/" else { return nil }
        let url = URL(fileURLWithPath: root, isDirectory: true)
        guard (try? url.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == true else { return nil }
        var invocation = ProjectGit(path: root).arguments
        guard let git = invocation.firstIndex(of: "/usr/bin/git") else { return nil }
        invocation.insert(contentsOf: ["/usr/bin/sandbox-exec", "-D", "ROOT=" + root, "-p", Self.workingPolicy], at: git)
        let args = invocation
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        @Sendable func read(_ command: [String], bytes: Int = 4096) async -> (Int32, String)? {
            guard !Task.isCancelled, .now < deadline,
                  let result = await VPSDiagnostics.readPrefix("/usr/bin/env", args + command, timeout: 2, bytes: bytes),
                  !Task.isCancelled, .now < deadline, !result.truncated else { return nil }
            return (result.status, result.text)
        }
        func revision() async -> (branch: String, hash: String)? {
            let resolve = ["rev-parse", "--revs-only", "HEAD", "--symbolic-full-name", "HEAD"]
            guard case let (0, output)? = await read(resolve) else { return nil }
            let hash: String, ref: String
            if output.isEmpty {
                guard case let (0, unborn)? = await read(["symbolic-ref", "-q", "HEAD"]) else { return nil }
                hash = ""
                ref = unborn.trimmingCharacters(in: .newlines)
            } else {
                let fields = output.split(separator: "\n")
                guard fields.count == 2 else { return nil }
                hash = String(fields[0])
                guard [40, 64].contains(hash.utf8.count), LocalCommit.accepts(hash) else { return nil }
                if fields[1] == "HEAD" { return (String(hash.prefix(8)), hash) }
                ref = String(fields[1])
            }
            let prefix = "refs/heads/"
            guard ref.hasPrefix(prefix), ref.count > prefix.count, !ref.contains("\u{FFFD}"),
                  ref.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
            return (String(ref.dropFirst(prefix.count)), hash)
        }
        async let config = read(["config", "--no-includes", "--name-only", "--get-regexp", #"^(filter\.|include(if)?\.)"#])
        guard let before = await revision() else { return nil }
        let unavailable = WorkingChanges(branch: before.branch, additions: nil, deletions: nil)
        // Do not silently count unfiltered bytes when conversion is configured.
        guard case (1, _)? = await config else { return Task.isCancelled ? nil : unavailable }
        var base = before.hash
        if base.isEmpty {
            // An unborn branch has no HEAD. Hash the empty tree without -w.
            guard case let (0, tree)? = await read(["hash-object", "-t", "tree", "--stdin"], bytes: 128) else { return nil }
            base = tree.trimmingCharacters(in: .newlines)
            guard [40, 64].contains(base.utf8.count), LocalCommit.accepts(base) else { return nil }
        }
        // A single comparison counts the final tracked content, even if the
        // same lines were edited again after staging. Git quotes path newlines.
        let command = ["-c", "diff.autoRefreshIndex=false", "-c", "core.bigFileThreshold=16m",
                       "diff", "--numstat", "--no-color", "--no-ext-diff", "--no-textconv",
                       "--ignore-submodules=all", "--find-renames", "-l200", base, "--"]
        guard case let (0, output)? = await read(command, bytes: 262_144) else { return Task.isCancelled ? nil : unavailable }
        guard let after = await revision(), after == before else { return nil }
        var added = 0, removed = 0, counted = output.isEmpty
        for line in output.split(separator: "\n") {
            let fields = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard fields.count == 3 else { return unavailable }
            if fields[0] == "-", fields[1] == "-" { continue }
            guard let a = Int(fields[0]), let d = Int(fields[1]), a >= 0, d >= 0,
                  a <= Int.max - added, d <= Int.max - removed else { return unavailable }
            added += a
            removed += d
            counted = true
        }
        guard !Task.isCancelled else { return nil }
        return counted ? WorkingChanges(branch: before.branch, additions: added, deletions: removed) : unavailable
    }
}
