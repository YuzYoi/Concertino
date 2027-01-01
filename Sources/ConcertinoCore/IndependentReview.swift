import Foundation

/// Review is an explicit option on the existing desktop turn, with the same
/// caller, project, receipt and read permissions as an ordinary handoff.
enum IndependentReview {
    static let prefix = "Independent review · "

    static func isIncoming(agent: Agent, event: [String: Any]) -> Bool {
        (event[agent == .codex ? "prompt" : "lastUserInput"] as? String)?.hasPrefix(prefix) == true
    }

    static func guidance(for agent: Agent, proposal: String? = nil) -> String {
        let create = agent == .codex ? "create_antigravity_session" : "create_codex_session"
        let manual = """
        Only if the current user explicitly requests independent review or multi-agent testing, use \(create) for one shared-project desktop review with a fresh request_id. Minimize scope, omit secrets, respect approvals. Set independent_review=true if offered, else request evidence, no edits or delegation. Never delegate received reviews. Poll running/syncing with identical tool and arguments including request_id. Read completed replies via read_session(uri, reply_ref) and next_offset. Verify findings and report disagreements or blocked reads here.
        """
        guard let proposal else { return "No Auto proposal this turn. Ignore earlier proposals.\n" + manual }
        let target = agent == .codex ? "Antigravity" : "Codex"
        let selector = agent == .antigravity ? "ask_question" : "the native question picker"
        return """
        Auto is on. Ignore earlier proposals. Explicit review requests use manual below. Otherwise propose one read-only \(target) review for regressions, conflicting tests or changes to permissions, data integrity or cross-client sync. Skip routine work, opt-outs, incoming reviews and reviewed tasks.
        Use propose_review with request_id \(proposal), current caller_context and a brief scope without secrets. It asks here before sending. Stop on decline, cancellation, timeout or error. Never bypass.
        Only if propose_review is absent, ask here via \(selector) or chat if unavailable. Show scope, destination and quota use. Offer Approve once or Skip. Require explicit user approval before manual review.
        \(manual)
        """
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
