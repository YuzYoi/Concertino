import Foundation
@testable import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
import XCTest
@testable import Concertino
#endif

enum ProjectToolsChecks {
    static func run() async throws {
        var page = MessageSearchPage()
        var query = MessageSearchPage.Criteria(text: "swift")
        let first = page.job(query, revision: 1)
        try expect(first.limit == 100 && page.completed == nil && query.valid,
                   "Opening with a search term must start in the loading state")
        page.begin(first)
        page.accept(MessageResults(), job: first, final: true)
        page.showMore()
        let expanded = page.job(query, revision: 1)
        page.accept(MessageResults(), job: expanded, final: true)
        let refresh = page.job(query, revision: 2)
        page.begin(refresh)
        page.accept(MessageResults(), job: refresh, final: false)
        try expect(refresh.limit == 200 && refresh.criteria == expanded.criteria && page.completed == expanded,
                   "Preserve the expanded list and its identity across a background refresh")
        query.role = true
        let filtered = page.job(query, revision: 2)
        page.begin(filtered)
        page.accept(MessageResults(), job: refresh, final: true)
        try expect(filtered.limit == 100 && filtered == page.job(query, revision: 2) && page.completed == nil,
                   "A changed filter starts directly on page one and rejects late results")
        query.sources += 1
        try expect(page.job(query, revision: 2) != filtered && !MessageSearchPage.Criteria(text: "").valid,
                   "A change to the enabled sources invalidates the prior search")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let path = "/tmp/Sample"
        func make(_ agent: Agent) -> Session {
            Session(agent: agent, uuid: UUID().uuidString.lowercased(), title: "Example", roots: [path],
                    updated: now, archived: false, isChild: false, isSideChat: false, projectID: "project",
                    sourceFile: URL(fileURLWithPath: "/dev/null"))
        }
        let origin = make(.codex), peer = make(.antigravity)
        func capacity(_ agent: Agent, _ left: Double, minutes: Int = 300, age: Double = 0,
                      cached: Bool = false, group: String = "Gemini") -> HandoffCapacity {
            let reading = Quota(minutes: minutes, usedPercent: 100 - left, resets: now.addingTimeInterval(30),
                                observed: now.addingTimeInterval(-age), group: agent == .codex ? "" : group)
            return HandoffCapacity([reading], agent: agent, cached: cached, now: now)
        }
        let ample = capacity(.antigravity, 75)
        let low = capacity(.codex, 9)
        try expect(ample.hasRoom(comparedTo: low) && !ample.hasRoom(comparedTo: capacity(.codex, 5, minutes: 10080)) &&
                   !ample.hasRoom(comparedTo: capacity(.codex, 55)), "Only compare like windows when one is low")
        try expect(capacity(.codex, 90, age: 901).remaining == nil && capacity(.codex, 40, age: -10).remaining == nil &&
                   capacity(.antigravity, 98, cached: true).remaining == nil &&
                   capacity(.antigravity, 98, group: "Claude").remaining == nil, "Stale or unrelated model quota")
        func turn(_ phase: AgentLoopRecord.Phase, review: Bool = false, at root: String = "/tmp/Sample") -> AgentLoopRecord {
            var row = AgentLoopRecord(id: "turn", requestID: "one", direction: .codexToAntigravity, phase: phase,
                                      surface: "desktop", callerURI: origin.link.absoluteString, targetURI: peer.link.absoluteString,
                                      projectPath: root, promptPreview: nil, model: "model-1", error: nil,
                                      startedAt: now.addingTimeInterval(-20), updatedAt: now)
            row.isIndependentReview = review
            return row
        }
        func advice(_ task: HandoffTask, connected: Bool = true, linked: Bool = true,
                    left: Double = 62, right: Double = 75, turns: [AgentLoopRecord] = []) -> HandoffAdvice {
            HandoffAdvice(task: task, session: origin, path: path, connected: connected, peers: linked ? [peer] : [],
                          capacity: [.codex: capacity(.codex, left), .antigravity: capacity(.antigravity, right)], loops: turns)
        }
        try expect(advice(.resume).recipient == .codex && advice(.resume, left: 5).recipient == .antigravity &&
                   advice(.review).recipient == .antigravity && advice(.review, connected: false).recipient == nil &&
                   advice(.review, right: 0).recipient == nil && advice(.review, right: 0.5).recipient == nil &&
                   advice(.resume, left: 0, right: 0).recipient == nil,
                   "Continuity, reviewer, disconnected and exhausted decisions")
        try expect(advice(.resume, turns: [turn(.endedWithoutReply)]).reason == "The last handoff ended without a reply." &&
                   advice(.resume, turns: [turn(.failed)]).reason == "The most recent handoff to this assistant failed." &&
                   advice(.resume, left: 5, turns: [turn(.failed, review: true)]).recipient == .antigravity,
                   "A missing reply is not a delivery failure, and reviews do not change continuation history")
        let otherSession = HandoffAdvice(task: .resume, session: make(.codex), path: path, connected: true, peers: [],
                                         capacity: [.codex: low, .antigravity: ample], loops: [turn(.failed)])
        try expect(otherSession.recipient == .antigravity, "A failure from another chat must not block this handoff")
        try expect(HandoffChoice.original.quotaWarning(current: 0, other: 10) == "The current assistant has no quota left." &&
                   HandoffChoice.fresh.quotaWarning(current: 0, other: 20) == nil &&
                   HandoffChoice.linked(peer.id).quotaWarning(current: 50, other: 0.5) == "The other assistant has less than 1% left.",
                   "A quota change while editing should not be reported as a broken session link")
        for phase in [AgentLoopRecord.Phase.running, .syncing, .deliveryUnconfirmed, .awaitingRetry] {
            try expect(advice(.review, turns: [turn(phase)]).recipient == nil, "Duplicate handoff while \(phase)")
        }
        let incoming = turn(.completed, review: true)
        let response = HandoffAdvice(task: .review, session: peer, path: path, connected: true, peers: [],
                                     capacity: [:], loops: [incoming])
        try expect(response.recipient == nil, "A reviewer must never suggest another review")
        let ambiguous = HandoffAdvice(task: .investigate, session: origin, path: path, connected: true,
                                      peers: [peer, make(.antigravity)], capacity: [.antigravity: ample],
                                      loops: [turn(.completed)])
        try expect(ambiguous.recipient == .codex && ambiguous.continuation == nil &&
                   advice(.investigate, turns: [turn(.completed)]).continuation == peer.link.absoluteString &&
                   advice(.review, turns: [turn(.completed)]).continuation == nil,
                   "Only an unambiguous peer gets a linked draft and an independent review always starts fresh")
        try expect(advice(.investigate, turns: [turn(.completed)]).recipient == .antigravity &&
                   advice(.investigate, turns: [turn(.failed)]).recipient == .codex &&
                   advice(.investigate, linked: false, turns: [turn(.completed)]).recipient == .codex &&
                   advice(.review, turns: [turn(.completed)]).model == nil, "Respect task, link and model history")
        var library = Library(refreshed: now)
        library.sessions = [origin, peer]
        let both = Set(Agent.allCases)
        let review = Insights(library: library, agents: both, loops: [incoming])
        let other = Insights(library: library, agents: both, loops: [turn(.completed, review: true, at: "/other")])
        let single = Insights(library: library, agents: [.codex], loops: [incoming])
        try expect(review.relatedReviews[origin.id] == [peer.id] && other.relatedReviews.isEmpty && single.relatedReviews.isEmpty,
                   "Only actual completed reviews in this project and enabled sources")
        let text = "Fixed the panel placement in commit c01cafe."
        guard let reply = SessionReply(sessionID: origin.id, date: now, text: text) else { throw AppCheckFailure("Fixture reply") }
        let messages = [Message(id: 3, isUser: true, text: "Please fix it"), Message(id: 7, isUser: false, text: text)]
        let source = WeeklySource(session: origin, outcome: reply, messages: messages)
        try expect(source?.request?.step == 3 && source?.reply.step == 7 && source?.candidate == "c01cafe" &&
                   WeeklySource(session: origin, outcome: reply, messages: messages + messages) == nil &&
                   WeeklySource.candidate(in: text + " Also acde444.") == nil, "Locate only unambiguous source messages and hints")
        try await git(origin: origin)
    }

    private static func git(origin: Session) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Git fixture \(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func command(_ args: [String]) async throws -> String {
            let values = ["-i", "PATH=/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM=1", "GIT_CONFIG_GLOBAL=/dev/null",
                          "/usr/bin/git", "-C", root.path, "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                          "-c", "core.hooksPath=/dev/null"] + args
            guard let (status, output) = await VPSDiagnostics.run("/usr/bin/env", values, timeout: 6), status == 0 else {
                throw AppCheckFailure("Local Git fixture failed")
            }
            return output.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        _ = try await command(["init", "--quiet", "-b", "trunk"])
        let repository = ProjectGit(path: root.path)
        let unborn = await repository.history(limit: 10)
        try expect(repository.isRepository && unborn?.rows.isEmpty == true, "An empty repo is distinct from a missing repo")
        try Data("sample\n".utf8).write(to: root.appendingPathComponent("Sample.swift"))
        _ = try await command(["add", "Sample.swift"])
        _ = try await command(["commit", "-qm", "Example change"])
        let hash = try await command(["rev-parse", "HEAD"])
        let commit = await LocalCommit.read(String(hash.prefix(10)), at: root.path)
        try expect(commit?.revision == hash && commit?.title == "Example change" &&
                   commit?.changes.contains("+sample") == true, "Verify actual local commit and patch in a path with spaces")
        guard let first = await repository.history(limit: 1)?.rows.first?.commit,
              let added = await repository.changes(in: first)?.files.first else { throw AppCheckFailure("Missing Git root") }
        let addition = await repository.patch(for: added, in: first)
        try expect(first.id == hash && first.parents.isEmpty && added.change == .added &&
                   added.path == "Sample.swift" && addition?.raw.contains("+sample") == true &&
                   addition?.lines.first?.kind == .addition && addition?.lines.first?.text == "sample",
                   "Root compares with the empty tree")
        let complex = ProjectGit.Patch("@@ -1 +1 @@\n---old\r\n+++new\r\n@@ -8 +8 @@\n-foo\n+\n same\n", truncated: false)
        try expect(complex.lines.map(\.kind) == [.header, .deletion, .addition, .header, .deletion, .addition, .context] &&
                   complex.lines[1].text == "--old" && complex.lines[2].text == "++new" &&
                   complex.lines[5].text.isEmpty && Set(complex.lines.map(\.id)).count == complex.lines.count,
                   "Do not strip source lines that resemble file headers, including CRLF or blank changes")
        let tips = (0..<60).map { i in
            ProjectGit.Commit(id: "tip\(i)", parents: ["base\(i)"], date: Date(), author: "", refs: "", title: "")
        }
        let crowded = ProjectGit.Page(tips, more: false)
        try expect(crowded.columns == 0 && crowded.rows.map(\.id) == tips.map(\.id) &&
                   crowded.rows.allSatisfy { $0.through.isEmpty }, "Bound graph memory without losing unrelated commits")
        _ = try await command(["commit", "--allow-empty", "-qm", "Empty change"])
        let emptyID = try await command(["rev-parse", "HEAD"])
        let empty = await LocalCommit.read(emptyID, at: root.path)
        try expect(empty?.changes == "" && empty?.previewUnavailable == false,
                   "An empty patch remains a valid commit without an empty scrolling panel")
        _ = try await command(["switch", "-qc", "side"])
        let renamed = "示例 space [1].swift"
        _ = try await command(["mv", "Sample.swift", renamed])
        _ = try await command(["commit", "-qm", "Rename on the side branch"])
        let side = try await command(["rev-parse", "HEAD"])
        _ = try await command(["switch", "-q", "trunk"])
        try Data("main\n".utf8).write(to: root.appendingPathComponent("Main.txt"))
        _ = try await command(["add", "Main.txt"])
        _ = try await command(["commit", "-qm", "Main change"])
        let trunk = try await command(["rev-parse", "HEAD"])
        _ = try await command(["merge", "--no-ff", "-qm", "Merge side", "side"])
        let head = try await command(["rev-parse", "HEAD"])
        let short = await repository.history(limit: 2)
        guard let page = await repository.history(limit: 20), let merge = page.rows.first,
              let changes = await repository.changes(in: merge.commit), let file = changes.files.first,
              let base = page.rows.first(where: { $0.id == emptyID }) else { throw AppCheckFailure("Missing Git graph") }
        try expect(short?.rows.count == 2 && short?.hasMore == true && !page.hasMore && page.rows.count == 5 &&
                   page.columns == 2 && merge.id == head && merge.commit.parents == [trunk, side] &&
                   merge.outgoing == [0, 1] && merge.commit.refs.contains("trunk") &&
                   page.rows.contains { $0.id == side && $0.commit.refs.contains("side") } && base.incoming,
                   "Page all local branches, connect both parents of a merge and rejoin at the common ancestor")
        let renamePatch = await repository.patch(for: file, in: merge.commit)
        let noChanges = await repository.changes(in: base.commit)
        let status = try await command(["status", "--porcelain"])
        try expect(changes.files.count == 1 && !changes.truncated && file.change == .renamed && file.path == renamed &&
                   file.previous == "Sample.swift" && file.name == renamed && file.oldName == "Sample.swift" &&
                   renamePatch?.raw.contains("rename from Sample.swift") == true && renamePatch?.renameOnly == true &&
                   noChanges?.files.isEmpty == true && status.isEmpty, "Read literal Unicode paths against first parent only")
        _ = try await command(["mv", renamed, "Sample.swift"])
        _ = try await command(["commit", "-qm", "Restore filename"])
        let largeFile = root.appendingPathComponent("Sample.swift")
        try Data(repeating: 65, count: 2_000_000).write(to: largeFile)
        _ = try await command(["commit", "-qam", "A very long line"])
        let largeID = try await command(["rev-parse", "HEAD"])
        let large = await LocalCommit.read(largeID, at: root.path)
        try expect(large?.title == "A very long line" && large?.changes.hasSuffix("\n…") == true &&
                   (large?.changes.utf8.count ?? .max) <= 24_004, "Bound Git preview even without newlines")
        guard let giant = await repository.history(limit: 1)?.rows.first?.commit,
              let change = await repository.changes(in: giant)?.files.first,
              let patch = await repository.patch(for: change, in: giant) else { throw AppCheckFailure("Missing large patch") }
        try expect(patch.truncated && !patch.renameOnly && patch.raw.utf8.count <= 32_768,
                   "A truncated line cannot be mistaken for a complete file")
        try Data([0, 255, 1, 3]).write(to: root.appendingPathComponent("Asset.bin"))
        _ = try await command(["add", "Asset.bin"])
        _ = try await command(["commit", "-qm", "Binary fixture"])
        guard let asset = await repository.history(limit: 1)?.rows.first?.commit,
              let blob = await repository.changes(in: asset)?.files.first,
              let binary = await repository.patch(for: blob, in: asset) else { throw AppCheckFailure("Missing binary patch") }
        try expect(binary.binary && binary.lines.isEmpty && !binary.renameOnly, "Binary files have no textual additions")
        let exact = await VPSDiagnostics.readPrefix("/usr/bin/printf", ["123456"], timeout: 2, bytes: 6)
        let continuous = await VPSDiagnostics.readPrefix("/usr/bin/yes", ["x"], timeout: 2, bytes: 777)
        try expect(exact?.truncated == false && exact?.text == "123456" &&
                   continuous?.truncated == true && continuous?.text.utf8.count == 777,
                   "Do not truncate complete previews or wait for EOF from an unlimited producer")
        let nested = root.appendingPathComponent("Nested")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let missing = await LocalCommit.read(hash, at: nested.path)
        let noParent = await ProjectGit(path: nested.path).history(limit: 1)
        try expect(noParent == nil, "Never display history of an enclosing project")
        try expect(missing == nil && !LocalCommit.accepts("--all") && !LocalCommit.accepts("f00dcaf;id") &&
                   !LocalCommit.accepts("HEAD") && !LocalCommit.accepts("12"), "No parent discovery or revision expressions")
        // Stable builds share this file with the weekly review. Linking a commit must
        // preserve existing private data, even though the app no longer offers notes.
        let legacy = ProjectNote(session: origin, text: "Existing private text", kind: .decision)
        let original = try ProjectNotebook(project: root.path).saving(.save(legacy), root: root)
        let book = try original.saving(.commit(result: "explicit", revision: hash), root: root)
        let unlink = try book.saving(.commit(result: "explicit", revision: nil), root: root)
        let reopened = try ProjectNotebook.load(project: root.path, root: root)
        try expect(book.revisions["explicit"] == hash && unlink.revisions.isEmpty, "Only user-linked commits are stored")
        try expect(book.notes == original.notes && reopened == original, "Preserve existing data when linking or unlinking a commit")
    }
}

#if !CONCERTINO_PORTABLE_TEST
final class ProjectToolsTests: XCTestCase {
    func testProjectTools() async throws { try await ProjectToolsChecks.run() }
}
#endif
