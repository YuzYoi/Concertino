import Foundation

public struct GitTree: Sendable {
    public struct Worktree: Hashable, Sendable {
        public let path: String
        public let branch: String
    }
    public struct Item: Hashable, Sendable {
        public let name: String
        public let object: String
        public let isFolder: Bool
    }
    public let root: String
    public let worktrees: [Worktree]

    private static func git(_ path: String, _ arguments: [String]) -> Data? {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["--no-optional-locks", "-C", path] + arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? bytes : nil
    }

    public static func read(at path: String) -> GitTree? {
        guard !path.isEmpty, let top = git(path, ["rev-parse", "--show-toplevel"]) else { return nil }
        var root = String(decoding: top, as: UTF8.self)
        if root.last == "\n" { root.removeLast() }
        guard let data = git(path, ["worktree", "list", "--porcelain", "-z"]) else { return nil }
        var worktrees: [Worktree] = [], location = "", branch = "", head = ""
        for part in data.split(separator: 0, omittingEmptySubsequences: false) {
            let line = String(decoding: part, as: UTF8.self)
            if line.hasPrefix("worktree ") { location = String(line.dropFirst(9)) }
            if line.hasPrefix("branch refs/heads/") { branch = String(line.dropFirst("branch refs/heads/".count)) }
            if line.hasPrefix("HEAD ") { head = String(line.dropFirst(5).prefix(8)) }
            if line.isEmpty, !location.isEmpty {
                worktrees.append(Worktree(path: location, branch: branch.isEmpty ? head : branch))
                location = ""; branch = ""; head = ""
            }
        }
        return GitTree(root: root, worktrees: worktrees)
    }

    public func items(in object: String = "HEAD") -> [Item]? {
        guard object == "HEAD" || ([40, 64].contains(object.count) && object.allSatisfy(\.isHexDigit)),
              let data = Self.git(root, ["ls-tree", "-z", object]) else { return nil }
        return data.split(separator: 0).compactMap { record in
            guard let tab = record.firstIndex(of: 9) else { return nil }
            let metadata = String(decoding: record[..<tab], as: UTF8.self).split(separator: " ")
            guard metadata.count == 3 else { return nil }
            let name = String(decoding: record[record.index(after: tab)...], as: UTF8.self)
            return Item(name: name, object: String(metadata[2]), isFolder: metadata[1] == "tree")
        }.sorted { a, b in
            if a.isFolder != b.isFolder { return a.isFolder }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }
}
