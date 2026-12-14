import Foundation

/// Review is an explicit option on the existing desktop turn, with the same
/// caller, project, receipt and read permissions as an ordinary handoff.
enum IndependentReview {
    static let prefix = "Independent review · "

    static func guidance(for agent: Agent, proposal: String? = nil) -> String {
        let create = agent == .codex ? "create_antigravity_session" : "create_codex_session"
        let manual = """
        Only if the current user explicitly requests independent review or multi-agent testing, use \(create) for one desktop review in the shared project. Send only the necessary scope, without secrets. Set independent_review=true if offered. Otherwise ask in the prompt for evidence, no edits and no further delegation. Never delegate a received review. Poll running/syncing with the same tool, request_id and arguments. Read the completed reply with read_session(uri, reply_ref), following next_offset. Respect approvals. Check the findings and report disagreements or blocked reads in the original chat.
        """
        guard let proposal else { return manual + "\nManual mode. Disregard any earlier automatic review proposals." }
        let target = agent == .codex ? "Antigravity" : "Codex"
        let selector = agent == .antigravity ? "ask_question" : "the native question picker"
        return """
        Auto is on for this project. This replaces previous mode instructions. If the user requested a review, follow the manual flow below. Otherwise, propose one read-only \(target) review for a regression, conflicting test results, or changes to permissions, data integrity or cross-client sync. Skip routine work, opt-outs, incoming reviews and tasks already reviewed.
        Use propose_review with request_id \(proposal), current caller_context and a brief scope without secrets. It asks here before sending. On decline, cancellation, timeout or error, stop. Never bypass the decision.
        Only if propose_review is absent, ask here via \(selector) if available, otherwise in chat. Show the scope, destination and quota use. Offer Approve once or Skip. Wait for an explicit user request before using the manual review flow with a fresh ID.
        """ + "\n" + manual
    }

    // Keep this deterministic. The workflow binds the exact prompt to the request ID.
    static func prompt(for scope: String) throws -> String {
        let scope = scope.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !scope.isEmpty else {
            throw SourceError.unavailable("Describe the scope of the independent review.")
        }
        return """
        \(prefix)\(scope)

        You are the independent reviewer for this single pass. Check assumptions against the project and run relevant non-destructive tests where possible. Do not edit project files, send messages, or delegate to any agent. Report findings in severity order with evidence, tests run, limitations and disagreements. If nothing is wrong, say what you checked. Reply in this conversation for the requesting agent to read.
        """
    }

    // Block new sends from the reviewing chat, including ordinary continuations.
    // Polls for an existing request do not pass this gate a second time.
    static func checkCaller(_ uri: String, directory: URL? = nil) throws {
        guard !AgentTurnMonitor.isReviewing(uri, in: directory) else {
            throw SourceError.unavailable("Return this review to the requesting agent before sending another turn.")
        }
    }
}
