#if CONCERTINO_PORTABLE_TEST
import Foundation

/// Exercise the in-app entry point (not the MCP adapter) and use the same
/// detached worker dispatch as the app. Only the disposable test bundle runs it.
enum ConversationTurnChecks {
    static func handle(_ args: [String]) throws -> Bool {
        // The catalog reader permits the native CLI but no interpreters.
        if URL(fileURLWithPath: CommandLine.arguments[0]).lastPathComponent == "agy" {
            if args == ["--help"] {
                print("  models   List available models\n  --model value\n  --effort value\n  --mode plan | auto | accept-edits")
                return true
            }
            if args == ["models"] {
                print("gemini-4-neon-high\tGemini 4 Neon (High)")
                return true
            }
        }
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
        if args.count == 2, args[0] == "--test-ensemble-writer" {
            let session = try SessionLinkReader.session(args[1])
            let project = home.appendingPathComponent("project").path
            let owner = EnsembleCodexSession()
            defer { owner.finish() }
            let other = home.appendingPathComponent("active-writer")
            defer { try? FileManager.default.removeItem(at: other) }
            for phase in ["Plan", "Worker", "Summary"] {
                let turn = try ConversationTurn(source: session, project: project, destination: .original, prompt: phase)
                let status = try turn.poll(waitSeconds: 5, codexSession: owner)
                let answer = try turn.confirmedReply(status)
                let again = try turn.poll(waitSeconds: 0, codexSession: owner)
                guard status.status == "completed", answer.session.id == session.id, status.replyRef == again.replyRef else {
                    throw SourceError.unavailable("Ensemble lost its writer or its receipt.")
                }
                // A different client would reject a new thread/resume from here.
                if phase == "Plan" { try Data().write(to: other) }
            }
            owner.finish()
            let final = try ConversationTurn(source: session, project: project, destination: .original, prompt: "Too late")
            do {
                _ = try final.poll(waitSeconds: 5, codexSession: owner)
                throw SourceError.unavailable("A completed run still accepted a message.")
            } catch SourceError.unavailable(let detail) where detail.contains("link has changed") {}
            try FileManager.default.removeItem(at: other)
            let expiring = EnsembleCodexSession(idleTimeout: 0.01)
            defer { expiring.finish() }
            let draft = try ConversationTurn(source: session, project: project, destination: .original, prompt: "Waiting")
            let receipt = try draft.poll(waitSeconds: 5, codexSession: expiring)
            guard receipt.status == "completed" else { throw SourceError.unavailable("Plan was not delivered.") }
            try Data().write(to: other)
            Thread.sleep(forTimeInterval: 0.25)
            let late = try ConversationTurn(source: session, project: project, destination: .original, prompt: "Blocked")
            do {
                _ = try late.poll(waitSeconds: 5, codexSession: expiring)
                throw SourceError.unavailable("A different writer acquired this chat while idle.")
            } catch CodexWorkflow.ReplyBlock.activeWriter {}
            return true
        }
        if args.count == 2, args[0] == "--test-catalog" {
            let catalog = try ReplyCatalog.read(for: SessionLinkReader.session(args[1]))
            var values: [String: Any] = [
                "models": Dictionary(uniqueKeysWithValues: catalog.models.map { ($0.id, $0.efforts) }),
                "modes": catalog.modes.map(\.rawValue),
                "current": catalog.currentModel ?? "",
                "effort": catalog.currentEffort ?? ""
            ]
            if args[1].hasPrefix("codex/") {
                values["speeds"] = Dictionary(uniqueKeysWithValues: catalog.models.map { ($0.id, $0.speeds.map(\.rawValue)) })
                values["speed"] = (catalog.currentSpeed ?? catalog.projectSpeed)?.rawValue ?? ""
            }
            print(String(decoding: try JSONSerialization.data(withJSONObject: values), as: UTF8.self))
            return true
        }
        guard args.count == 4, args[0] == "--test-conversation" else { throw SourceError.unavailable("Invalid test mode.") }
        let session = try SessionLinkReader.session(args[1])
        let project = home.appendingPathComponent("project").path
        let destination: ConversationTurn.Destination
        switch args[2] {
        case "original": destination = .original
        case "review": destination = .newConversation(review: true)
        default: destination = .linked(try SessionLinkReader.session(args[2]))
        }
        let options = ReplyOptions(model: env["FIXTURE_REPLY_MODEL"], effort: env["FIXTURE_REPLY_EFFORT"],
                                   mode: env["FIXTURE_REPLY_MODE"].flatMap(ReplyOptions.Mode.init(rawValue:)),
                                   speed: env["FIXTURE_REPLY_SPEED"].flatMap(ReplyOptions.Speed.init(tier:)))
        let turn = try ConversationTurn(source: session, project: project, destination: destination, prompt: args[3], options: options)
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
