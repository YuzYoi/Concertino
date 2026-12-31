import ConcertinoCore
import Darwin
import Foundation

/// Only the original Codex visualization directory can supply a live figure.
/// An ordinary link to a local file in Markdown never grants file access.
enum VisualizationFile {
    static let start = "\u{e200}visualize\u{e202}"
    static let end = "\u{e201}"
    static let byteLimit = 2 * 1024 * 1024

    static func path(from marker: String) -> String? {
        guard marker.hasPrefix(start), marker.hasSuffix(end) else { return nil }
        let data = Data(marker.dropFirst(start.count).dropLast(end.count).utf8)
        struct Reference: Decodable { let path: String }
        return try? JSONDecoder().decode(Reference.self, from: data).path
    }

    static func read(_ path: String, sessionID: String, home: URL = LocalIndex.codexDirectory()) -> String? {
        guard let parts = components(path, sessionID: sessionID, home: home),
              parts.count == 5, !parts[4].hasPrefix("."), parts[4].hasSuffix(".html"),
              let data = bytes(parts, home: home, limit: byteLimit) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Only a Markdown image in this session can produce a readable reference.
    /// Do not resolve or normalize a URL before checking its individual components.
    struct Screenshot: Hashable, Sendable {
        private let home: URL
        private let parts: [String]

        init?(_ url: URL, sessionID: String, home: URL = LocalIndex.codexDirectory()) {
            let raw = url.absoluteString
            guard raw.hasPrefix("/"), !raw.hasPrefix("//"), url.baseURL == nil,
                  url.query == nil, url.fragment == nil, !raw.lowercased().contains("%2f"),
                  let path = raw.removingPercentEncoding, !path.contains("\\"),
                  path.rangeOfCharacter(from: .controlCharacters) == nil,
                  let parts = components(path, sessionID: sessionID, home: home),
                  parts.dropFirst(4).allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") }),
                  let name = parts.last,
                  ["png", "jpg", "jpeg", "heic", "heif", "avif", "webp", "gif"]
                    .contains((name as NSString).pathExtension.lowercased()) else { return nil }
            self.home = home
            self.parts = parts
        }

        func data() -> Data? {
            // Same decoded byte budget as a 20 MiB base64 message attachment.
            bytes(parts, home: home, limit: 15 * 1024 * 1024)
        }
    }

    private static func components(_ path: String, sessionID: String, home: URL) -> [String]? {
        let prefix = home.appendingPathComponent("visualizations", isDirectory: true).path + "/"
        guard path.hasPrefix(prefix), path.utf8.count < PATH_MAX, !path.utf8.contains(0) else { return nil }
        let parts = path.dropFirst(prefix.count).split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 5, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              parts.prefix(3).allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }),
              (1...12).contains(Int(parts[1]) ?? 0), (1...31).contains(Int(parts[2]) ?? 0),
              UUID(uuidString: parts[3])?.uuidString.lowercased() == parts[3], sessionID == "codex/" + parts[3] else { return nil }
        return parts
    }

    private static func bytes(_ parts: [String], home: URL, limit: Int) -> Data? {
        // Walk descriptors instead of checking a resolved string then reopening
        // it. A replaced directory, symlink, hard link or FIFO fails closed.
        var directory = open(home.path, O_RDONLY | O_CLOEXEC | O_DIRECTORY)
        guard directory >= 0 else { return nil }
        defer { close(directory) }
        for piece in ["visualizations"] + parts.dropLast() {
            let next = openat(directory, piece, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW)
            guard next >= 0 else { return nil }
            close(directory)
            directory = next
        }
        let fd = openat(directory, parts[parts.count - 1], O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid(), info.st_nlink == 1,
              info.st_size > 0, info.st_size <= limit,
              let data = try? file.read(upToCount: limit + 1), data.count == info.st_size else { return nil }
        return data
    }
}
