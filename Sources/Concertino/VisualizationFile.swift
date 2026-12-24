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
        let prefix = home.appendingPathComponent("visualizations").path + "/"
        guard path.hasPrefix(prefix), path.utf8.count < PATH_MAX, !path.utf8.contains(0) else { return nil }
        let parts = path.dropFirst(prefix.count).split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 5, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              parts.prefix(3).allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }),
              (1...12).contains(Int(parts[1]) ?? 0), (1...31).contains(Int(parts[2]) ?? 0),
              UUID(uuidString: parts[3])?.uuidString.lowercased() == parts[3], sessionID == "codex/" + parts[3],
              !parts[4].hasPrefix("."), parts[4].hasSuffix(".html") else { return nil }
        // Walk descriptors instead of checking a resolved string then reopening
        // it. A replaced directory, symlink, hard link or FIFO fails closed.
        var directory = open(home.path, O_RDONLY | O_CLOEXEC | O_DIRECTORY)
        guard directory >= 0 else { return nil }
        defer { close(directory) }
        for piece in ["visualizations"] + parts.prefix(4) {
            let next = openat(directory, piece, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW)
            guard next >= 0 else { return nil }
            close(directory)
            directory = next
        }
        let fd = openat(directory, parts[4], O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid(), info.st_nlink == 1,
              info.st_size > 0, info.st_size <= byteLimit,
              let data = try? file.read(upToCount: byteLimit + 1), data.count == info.st_size else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
