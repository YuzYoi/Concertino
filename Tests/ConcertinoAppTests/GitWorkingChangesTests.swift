import Foundation
@testable import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
import XCTest
@testable import Concertino
#endif

enum GitWorkingChangesChecks {
    static func run() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("Changes \(UUID())")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let project = ProjectGit(path: root.path)
        @discardableResult func git(_ args: String...) async throws -> String {
            let command = ["-i", "PATH=/usr/bin:/bin", "HOME=" + root.path, "GIT_CONFIG_NOSYSTEM=1",
                           "GIT_CONFIG_GLOBAL=/dev/null", "GIT_ALLOW_PROTOCOL=", "GIT_TERMINAL_PROMPT=0",
                           "/usr/bin/git", "-C", root.path, "-c", "user.name=Fixture",
                           "-c", "user.email=fixture@example.invalid", "-c", "core.hooksPath=/dev/null"]
            guard let (status, output) = await VPSDiagnostics.run("/usr/bin/env", command + args, timeout: 5),
                  status == 0 else { throw AppCheckFailure("Local Git setup failed") }
            return output.trimmingCharacters(in: .newlines)
        }
        func write(_ name: String, _ text: String) throws {
            try Data(text.utf8).write(to: root.appendingPathComponent(name))
        }
        let branch = "topic/changes"
        func check(_ plus: Int?, _ minus: Int?, _ why: String, on name: String? = nil) async throws {
            let changes = await project.workingChanges()
            try expect(changes == .init(branch: name ?? branch, additions: plus, deletions: minus), why)
        }

        try await git("init", "-q", "-b", branch)
        try write("ignored.txt", "untracked\n")
        try await check(0, 0, "An unborn branch ignores untracked files")
        let alias = root.appendingPathComponent("project-link")
        try fm.createSymbolicLink(atPath: alias.path, withDestinationPath: ".")
        try expect(await ProjectGit(path: alias.path).workingChanges() == .init(branch: branch, additions: 0, deletions: 0),
                   "A project alias and the Git read policy must use the same physical root")
        try fm.removeItem(at: alias)
        let nested = root.appendingPathComponent("nested")
        try fm.createDirectory(at: nested, withIntermediateDirectories: false)
        let child = ProjectGit(path: nested.path)
        try expect(await child.workingChanges() == nil, "Never discover a parent project")
        let redirect = nested.appendingPathComponent(".git")
        try Data("gitdir: ../.git\n".utf8).write(to: redirect)
        try expect(await child.workingChanges() == nil, "A gitdir file must not redirect reads outside the project")
        try fm.removeItem(at: redirect)
        try fm.createSymbolicLink(atPath: redirect.path, withDestinationPath: "../.git")
        try expect(await child.workingChanges() == nil, "A project alias never authorizes an external .git symlink")
        try fm.removeItem(at: redirect)
        try write("first.txt", "a\nb\nc\n")
        try await git("add", "first.txt")
        try await check(3, 0, "A new repository compares staged files to the empty tree")
        try await git("commit", "-qm", "Base")
        try write("first.txt", "a\nstaged\nc\n")
        try await git("add", "first.txt")
        try write("first.txt", "a\nb\nd\ne\n")
        try write("second.txt", "new file\n")
        try await git("add", "second.txt")
        let index = root.appendingPathComponent(".git/index")
        let before = try Data(contentsOf: index)
        try await check(3, 1, "Count final tracked lines once, including staged additions and edits after staging")
        try expect(try Data(contentsOf: index) == before && !fm.fileExists(atPath: index.path + ".lock"),
                   "Reading changes preserves staged content and index metadata")
        try await git("commit", "-qam", "Tracked updates")
        let renamed = "文件\tname\n2\t3.txt"
        try await git("mv", "first.txt", renamed)
        try await check(0, 0, "A pure rename with unusual characters adds no lines")
        try write("asset.bin", "binary\0v1")
        try await git("add", "asset.bin")
        try await git("commit", "-qm", "Binary")
        try write("asset.bin", "binary\0v2")
        try await check(nil, nil, "A binary-only diff has no text counts")
        try fm.removeItem(at: root.appendingPathComponent("second.txt"))
        try await check(0, 1, "Binary data contributes no invented lines to a mixed diff")
        let sha = try await git("rev-parse", "HEAD")
        try await git("checkout", "-q", "--detach", "HEAD")
        let detached = String(sha.prefix(8))
        try await check(0, 1, "Detached HEAD displays the short commit", on: detached)

        try write(".gitattributes", "*.txt filter=example\n")
        try write(renamed, "filter input\n")
        try await git("config", "filter.example.clean", "touch filter-ran")
        try await check(nil, nil, "Preserve the branch but never request an external filter", on: detached)
        try expect(!fm.fileExists(atPath: root.appendingPathComponent("filter-ran").path), "No helper executed")
        let cancelled = Task { await project.workingChanges() }
        cancelled.cancel()
        try expect(await cancelled.value == nil, "Discard a cancelled inspection")
    }
}

#if !CONCERTINO_PORTABLE_TEST
final class GitWorkingChangesTests: XCTestCase {
    func testReadOnlyTotals() async throws { try await GitWorkingChangesChecks.run() }
}
#endif
