import ConcertinoCore
import Foundation

/// Only these display keys can enter the group journal. Native RPC failures
/// may include the prompt, a filesystem path or another conversation's link.
enum GroupTurnFailure: String, LocalizedError, Sendable {
    case busy = "The original session is busy. Check its last message before sending."
    case unavailable = "The original session or folder is unavailable. Check this member’s session."
    case invalidMessage = "Enter a message of up to 64 KB."
    case settings = "These reply settings are unavailable in this session."
    case connection = "Connect this project to reply in Antigravity."
    case unanswered = "Ended without a reply"
    case failed = "The original client couldn’t finish this turn. Check the session."
    case uncertain = "Delivery is unconfirmed. Check the original session before sending again."
    case mismatch = "The reply couldn’t be verified. Check the original session."
    case oversized = "Open the original conversation to check the full reply."

    var errorDescription: String? { rawValue }
    var mayHaveSent: Bool {
        switch self {
        case .busy, .unavailable, .invalidMessage, .settings, .connection: false
        case .unanswered, .failed, .uncertain, .mismatch, .oversized: true
        }
    }
    var isUnconfirmed: Bool { self == .uncertain || self == .mismatch }

    init(_ issue: ConversationTurn.OriginalIssue) {
        switch issue {
        case .changed: self = .unavailable
        case .busy: self = .busy
        case .settings: self = .settings
        case .failed: self = .failed
        case .unconfirmed: self = .uncertain
        case .mismatch: self = .mismatch
        case .oversized: self = .oversized
        }
    }
}

/// The caller freezes each membership and journals its request before
/// invoking send. Only submit can launch work. Observation, cancellation
/// and verification cannot retry, create a conversation or select a peer.
@MainActor final class GroupTurnDriver {
    struct Transport {
        var submit: @MainActor (ConversationTurn) async throws -> Void = { turn in
            try await offMain { _ = try turn.poll(waitSeconds: 0) }
        }
        var observe: @MainActor (ConversationTurn) async throws -> AgentTurnStatus? = { turn in
            try await offMain { try turn.readOriginalReceipt() }
        }
        var resolve: @MainActor (ConversationTurn, AgentTurnStatus) async throws -> (session: Session, text: String) = { turn, receipt in
            try await offMain { try turn.confirmedReply(receipt) }
        }
        var changes: (@MainActor (ConversationTurn) async -> AsyncStream<Void>?)?

        private static func offMain<T: Sendable>(_ operation: @escaping @Sendable () throws -> T) async throws -> T {
            let task = Task.detached(priority: .userInitiated) {
                try Task.checkCancellation()
                return try operation()
            }
            return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        }
    }

    @MainActor private final class ReceiptWait {
        private var sleeper: Task<Void, Error>?
        private var retry: Duration?

        func changed() {
            // A worker publishes before it unlocks. Retry briefly if the first
            // read races that unlock, which produces no directory notification.
            retry = .milliseconds(20)
            sleeper?.cancel()
        }

        func pause(for maximum: Duration) async throws {
            let delay = min(retry ?? maximum, maximum)
            retry = delay * 3 < maximum ? delay * 3 : nil
            if delay <= .milliseconds(20) { return try await Task.sleep(for: delay) }
            let nap = Task { try await Task.sleep(for: delay) }
            sleeper = nap
            _ = await withTaskCancellationHandler { await nap.result } onCancel: { nap.cancel() }
            sleeper = nil
            try Task.checkCancellation()
        }
    }

    private let transport: Transport
    private let timeout: Duration
    private let interval: Duration
    private var attempted = Set<UUID>()

    init(transport: Transport = .init(), timeout: Duration = .seconds(3600), interval: Duration = .seconds(1)) {
        self.transport = transport
        self.timeout = timeout
        self.interval = interval
    }

    nonisolated static func canSend(_ session: Session) -> Bool {
        guard SessionFilter().matches(session) else { return false }
        if let directory = session.replyDirectory() { return session.supportsGroupReply(in: directory) }
        return session.isAntigravityDesktop && session.roots.contains(where: session.supportsGroupReply(in:))
    }

    func send(session: Session, directory: String, prompt: String, requestID: UUID,
              options: ReplyOptions = .init(), store: AppStore) async throws -> String {
        let outbox = store.conversationOutbox
        let generation = store.sourceGeneration
        guard !attempted.contains(requestID) else { throw GroupTurnFailure.uncertain }
        guard !Task.isCancelled, session.supportsGroupReply(in: directory)
        else { throw GroupTurnFailure.unavailable }
        let turn: ConversationTurn
        do {
            turn = try ConversationTurn(original: session, directory: directory, prompt: prompt,
                                        requestID: requestID, options: options)
        } catch let issue as ConversationTurn.OriginalIssue {
            throw GroupTurnFailure(issue)
        } catch { throw GroupTurnFailure.invalidMessage }
        func stillCurrent() -> Bool {
            store.sourceGeneration == generation && store.workspace.enabledAgents.contains(session.agent) &&
                store.groupCandidate(session.id).map(turn.matchesOriginalSource) == true
        }
        guard stillCurrent() else { throw GroupTurnFailure.unavailable }
        if session.isAntigravityDesktop,
           store.pendingConnections[directory] != nil ||
            ReplyCatalog.DesktopIssue.status(for: session, connection: store.desktopConnections[directory]) != nil {
            throw GroupTurnFailure.connection
        }
        guard store.movingCodexID != session.id, !store.isQuitting,
              !store.agentLoops.contains(where: { $0.phase.isActive && $0.targetURI == session.link.absoluteString }),
              outbox.reserveGroupTurn(session.id, request: requestID) else { throw GroupTurnFailure.busy }
        defer { outbox.releaseGroupTurn(session.id, request: requestID) }
        attempted.insert(requestID)
        let deadline = ContinuousClock.now.advanced(by: timeout)
        func checkObservation() throws {
            guard !Task.isCancelled, ContinuousClock.now < deadline else { throw GroupTurnFailure.uncertain }
            guard stillCurrent(), outbox.ownsGroupTurn(session.id, request: requestID) else { throw GroupTurnFailure.mismatch }
        }
        do {
            try await transport.submit(turn)
            try checkObservation()
            let wake = ReceiptWait()
            let changes = await transport.changes?(turn)
            let observation = changes.map { stream in
                Task { for await _ in stream { wake.changed() } }
            }
            defer { observation?.cancel() }
            while true {
                try checkObservation()
                let receipt = try await transport.observe(turn)
                try checkObservation()
                if let receipt {
                    guard turn.matchesOriginalReceipt(receipt) else { throw GroupTurnFailure.mismatch }
                    switch receipt.status {
                    case "running", "syncing": break
                    case "completed":
                        let answer = try await transport.resolve(turn, receipt)
                        try checkObservation()
                        guard turn.matchesOriginalSource(answer.session),
                              !answer.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                              turn.matchesOriginalReceipt(receipt, reply: answer.text) else { throw GroupTurnFailure.mismatch }
                        return answer.text
                    case "ended_without_reply": throw GroupTurnFailure.unanswered
                    case "failed": throw GroupTurnFailure.failed
                    default: throw GroupTurnFailure.uncertain
                    }
                }
                try await wake.pause(for: min(interval, ContinuousClock.now.duration(to: deadline)))
            }
        } catch let failure as GroupTurnFailure {
            throw failure
        } catch is CodexWorkflow.ReplyBlock {
            throw GroupTurnFailure.busy
        } catch is ReplyCatalog.DesktopIssue {
            throw GroupTurnFailure.connection
        } catch let issue as ConversationTurn.OriginalIssue {
            throw GroupTurnFailure(issue)
        } catch {
            throw GroupTurnFailure.uncertain
        }
    }
}
