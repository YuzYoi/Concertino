#if CONCERTINO_PORTABLE_TEST
import Foundation

/// Exercise the in-app entry point (not the MCP adapter) and use the same
/// detached worker dispatch as the app. Only the disposable test bundle runs it.
enum ConversationTurnChecks {
    static func handle(_ args: [String]) throws -> Bool {
        guard Bundle.main.bundleIdentifier?.hasPrefix("io.github.idealstarry.concertino.fixture.") == true else { return false }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let env = ProcessInfo.processInfo.environment
        let root = home.resolvingSymlinksInPath().path
        guard env["CFFIXED_USER_HOME"].flatMap(canonicalRoot) == root,
              env["CODEX_HOME"].flatMap(canonicalRoot) == root + "/.codex",
              Bundle.main.bundleURL.resolvingSymlinksInPath().path == root + "/Fixture.app",
              FileManager.default.fileExists(atPath: home.appendingPathComponent("isolated-turn-fixture").path),
              CodexAppServer.executable(home: home)?.resolvingSymlinksInPath().path.hasPrefix(root + "/Applications/") == true else {
            throw SourceError.unavailable("Refusing to test on a real conversation.")
        }
        if ConversationTurn.handleWorker(args) { return true }
        guard args.count == 4, args[0] == "--test-conversation" else { throw SourceError.unavailable("Invalid test mode.") }
        let session = try SessionLinkReader.session(args[1])
        let project = home.appendingPathComponent("project").path
        let destination: ConversationTurn.Destination
        switch args[2] {
        case "original": destination = .original
        case "review": destination = .newConversation(review: true)
        default: destination = .linked(try SessionLinkReader.session(args[2]))
        }
        let turn = try ConversationTurn(source: session, project: project, destination: destination, prompt: args[3])
        if args[3] == "Retry overloaded" {
            do {
                _ = try turn.poll(waitSeconds: 5)
                throw SourceError.unavailable("Expected a refusal.")
            } catch where error.localizedDescription.lowercased().contains("overload") {}
        }
        for _ in 0..<6 {
            let result = try turn.poll()
            if ["syncing", "running"].contains(result.status) { continue }
            let replay = try turn.poll(waitSeconds: 0)
            guard result.status == "completed", let token = result.replyRef, replay.replyRef == token,
                  result.uri == replay.uri, replay.requestID == result.requestID, let uri = result.uri else {
                throw SourceError.unavailable("Unconfirmed turn or duplicate dispatch.")
            }
            print(result.surface, uri)
            return true
        }
        throw SourceError.unavailable("No terminal reply received.")
    }
}
#endif
