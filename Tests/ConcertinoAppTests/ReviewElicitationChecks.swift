import Foundation
@testable import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

enum ReviewElicitationChecks {
    static func run() throws {
        let suite = "io.github.idealstarry.concertino.check." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let path = "/Projects/One", project = UUID().uuidString
        var options = AutoHandoffs(in: defaults)
        try expect(!options.isEnabled(path: path, project: project), "Opening an unverified project cannot opt it into review suggestions.")
        try options.set(true, path: path, project: project, in: defaults)
        let stored = AutoHandoffs(in: defaults)
        try expect(stored.switchTarget(path: path, connection: .offline(project)) == project
                   && stored.switchTarget(path: path, connection: .update(project)) == project
                   && stored.switchTarget(path: path, connection: .offline("another")) == nil
                   && stored.switchTarget(path: path, connection: .conflict) == nil,
                   "An existing Auto setting should be revocable only for its original project")
        try expect(stored.isEnabled(path: path, project: project)
                   && !stored.isEnabled(path: path + "/nested", project: project)
                   && !stored.isEnabled(path: path, project: UUID().uuidString), "Auto escaped its project.")
        let second = "/Projects/Two", other = UUID().uuidString
        var fresh = ProjectReviewDefaults(defaults: defaults)
        try expect(!fresh.consume(path: second, connection: .connected(other), link: .connected) &&
                   !fresh.consume(path: path, connection: .connected(project), link: .connected),
                   "Discovery overwrote a previously manual or automatic project")
        fresh.register(path: second, project: other)
        fresh = ProjectReviewDefaults(defaults: defaults)
        try expect(!fresh.consume(path: path, connection: .connected(other), link: .connected) &&
                   !fresh.consume(path: second, connection: .offline(other), link: .connected) &&
                   !fresh.consume(path: second, connection: .connected(other), link: .waitingForClients) &&
                   !fresh.consume(path: second, connection: .connected(other), link: .otherBuild(.codex)) &&
                   fresh.consume(path: second, connection: .connected(other), link: .connected),
                   "Only fully verified first grants can initialize suggestions")
        try options.set(true, path: second, project: other, in: defaults)
        try options.set(false, path: second, project: other, in: defaults)
        fresh = ProjectReviewDefaults(defaults: defaults)
        try expect(!fresh.consume(path: second, connection: .connected(other), link: .connected)
                   && !AutoHandoffs(in: defaults).isEnabled(path: second, project: other)
                   && AutoHandoffs(in: defaults).isEnabled(path: path, project: project),
                   "A manual choice changed after reopening, or escaped the project")
        for state in [DesktopProjectConnection.conflict, .available(other), .missing, .connected(project)] {
            fresh.register(path: second, project: other)
            try expect(!fresh.consume(path: second, connection: state, link: .connected)
                       && !fresh.consume(path: second, connection: .connected(other), link: .connected),
                       "Revoking or replacing the project must discard a pending default")
        }
        fresh.register(path: second, project: other)
        fresh.cancel(path: second, project: other)
        try expect(ProjectReviewDefaults(defaults: defaults).pending.isEmpty, "Disconnect revived a pending preference")
        try options.set(false, path: path, project: project, in: defaults)
        try expect(options.switchTarget(path: path, connection: .offline(project)) == nil
                   && options.switchTarget(path: path, connection: .connected(project)) == project,
                   "An offline project must not offer to turn Auto on")
        try expect(!AutoHandoffs(in: defaults).isEnabled(path: path, project: project), "Failed to disable Auto.")
        try options.set(true, path: path, project: project, in: defaults)
        try expect(stored != options, "Re-enabling revived a stale confirmation.")

        typealias Frame = ReviewElicitation.Object
        func supported(_ mode: Frame, version: String = "2025-11-25") -> Bool {
            ReviewElicitation.supportsForms(["capabilities": ["elicitation": mode]], negotiated: version)
        }
        try expect(supported([:]) && supported(["form": Frame()]) && supported([:], version: "2025-06-18")
                   && !supported(["url": Frame()]) && !supported([:], version: "2025-03-26")
                   && !ReviewElicitation.supportsForms([:], negotiated: nil), "The client did not negotiate form support.")

        for answer in ["approve", "decline", "skip", "empty", "cancel", "error", "close", "parent", "timeout"] {
            let forms = ReviewElicitation()
            let q = forms.register(parent: 27)!
            try expect(forms.register(parent: 27) == nil, "Accepted a duplicate request.")
            var messages = [String]()
            do {
                try q.ask(source: .codex, path: path, scope: "Check this scope", write: { frame in
                    messages.append(frame["method"] as! String)
                    guard frame["method"] as? String == "elicitation/create" else { return }
                    let params = frame["params"] as! Frame
                    let props = (params["requestedSchema"] as! Frame)["properties"] as! Frame
                    let values = (props["decision"] as! Frame)["enum"] as! [String]
                    var response: Frame = ["jsonrpc": "2.0", "id": q.id]
                    let choice = answer == "skip" ? values[0] : values[1]
                    switch answer {
                    case "close": forms.close(); return
                    case "parent":
                        _ = forms.receive(["jsonrpc": "2.0", "method": "notifications/cancelled", "params": ["requestId": 27]])
                        return
                    case "error": response["error"] = ["code": -32601]
                    case "empty": response["result"] = ["action": "accept"]
                    default:
                        let action = ["decline", "cancel"].contains(answer) ? answer : "accept"
                        response["result"] = ["action": action, "content": ["decision": choice]] as Frame
                    }
                    if answer == "timeout" { response["id"] = "review-unrelated" }
                    _ = forms.receive(response)
                }, timeout: 0.03)
                try expect(answer == "approve", "Received permission from \(answer).")
            } catch let error as ReviewElicitation.Failure {
                let expected: ReviewElicitation.Failure = answer == "timeout" ? .timedOut : answer == "error" ? .unavailable : .closed
                try expect(answer != "approve" && error == expected, "Wrong reply for \(answer).")
            }
            try expect(messages == (answer == "timeout" ? ["elicitation/create", "notifications/cancelled"] : ["elicitation/create"]),
                       "Wrong form count or missing cancellation.")
        }
    }
}
