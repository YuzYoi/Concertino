import Foundation
@testable import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
import XCTest
@testable import Concertino
#endif

enum ProjectToolsChecks {
    static func run() async throws {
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
            HandoffAdvice(task: task, session: origin, path: path, connected: connected, linked: linked,
                          capacity: [.codex: capacity(.codex, left), .antigravity: capacity(.antigravity, right)], loops: turns)
        }
        try expect(advice(.resume).recipient == .codex && advice(.resume, left: 5).recipient == .antigravity &&
                   advice(.review).recipient == .antigravity && advice(.review, connected: false).recipient == nil &&
                   advice(.review, right: 0).recipient == nil && advice(.review, right: 0.5).recipient == nil &&
                   advice(.resume, left: 0, right: 0).recipient == nil,
                   "Continuity, reviewer, disconnected and exhausted decisions")
        for phase in [AgentLoopRecord.Phase.running, .syncing, .deliveryUnconfirmed, .awaitingRetry] {
            try expect(advice(.review, turns: [turn(phase)]).recipient == nil, "Duplicate handoff while \(phase)")
        }
        let incoming = turn(.completed, review: true)
        let response = HandoffAdvice(task: .review, session: peer, path: path, connected: true, linked: false,
                                     capacity: [:], loops: [incoming])
        try expect(response.recipient == nil, "A reviewer must never suggest another review")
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
        try await git()
    }

    private static func git() async throws {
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
        _ = try await command(["init", "--quiet"])
        try Data("sample\n".utf8).write(to: root.appendingPathComponent("Sample.swift"))
        _ = try await command(["add", "Sample.swift"])
        _ = try await command(["commit", "-qm", "Example change"])
        let hash = try await command(["rev-parse", "HEAD"])
        let commit = await LocalCommit.read(String(hash.prefix(10)), at: root.path)
        try expect(commit?.revision == hash && commit?.title == "Example change" &&
                   commit?.changes.contains("+sample") == true, "Verify actual local commit and patch in a path with spaces")
        let nested = root.appendingPathComponent("Nested")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let missing = await LocalCommit.read(hash, at: nested.path)
        try expect(missing == nil && !LocalCommit.accepts("--all") && !LocalCommit.accepts("f00dcaf;id") &&
                   !LocalCommit.accepts("HEAD") && !LocalCommit.accepts("12"), "No parent discovery or revision expressions")
        let book = try ProjectNotebook(project: root.path).saving(.commit(result: "explicit", revision: hash), root: root)
        let unlink = try book.saving(.commit(result: "explicit", revision: nil), root: root)
        try expect(book.revisions["explicit"] == hash && unlink.revisions.isEmpty, "Only user-linked commits are stored")
    }
}

#if !CONCERTINO_PORTABLE_TEST
final class ProjectToolsTests: XCTestCase {
    func testProjectTools() async throws { try await ProjectToolsChecks.run() }
}
#endif
