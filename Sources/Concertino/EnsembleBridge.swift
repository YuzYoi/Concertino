import ConcertinoCore
import CryptoKit
import Foundation

/// An inline run lives in its calling desktop conversation. No NSApplication,
/// window, distributed command, or second writer on the Designer is involved.
struct EnsembleBridge: Sendable {
    static let live = EnsembleBridge(root: EnsembleHistory.root)
    let root: URL
    var callerDirectory: URL?
    var directory: URL { root.appendingPathComponent("Requests", isDirectory: true) }
    private var unknown: EnsembleIssue { EnsembleIssue("This Ensemble run is unavailable.") }

    struct Handle: Codable, Equatable, Sendable {
        let request: UUID
        let token: UUID

        init(request: UUID) { self.request = request; token = UUID() }
        init?(_ text: String) {
            let fields = text.split(separator: ".", omittingEmptySubsequences: false)
            guard text.utf8.count == 73, fields.count == 2, let id = UUID(uuidString: String(fields[0])),
                  let token = UUID(uuidString: String(fields[1])) else { return nil }
            request = id
            self.token = token
        }
        var value: String { request.uuidString.lowercased() + "." + token.uuidString.lowercased() }
    }

    struct Work: Codable, Sendable {
        let goal: String
        let plan: EnsemblePlan
        let rules: EnsembleRules
        var results: [EnsembleRole: String] = [:]
        var peer: String?
        var peerUsesGemini: Bool?
        var sending: UUID?
        var model: String?
        var effort: String?
        var consent = UUID()
        var offered = Date()
        var confirmation: String { String(consent.uuidString.suffix(12)).lowercased() }
    }

    struct Ticket: Codable, Sendable {
        let handle: Handle
        let owner: Data
        let fingerprint: Data
        let created: Date
        var work: Work?
        var flow: EnsembleFlow
        var cards: [String: [String: String]]
        var summary: String?
        var current: Int? { flow.steps.firstIndex { $0.state != .done && $0.state != .stopped } }
        var next: EnsembleRole? { current.map { flow.steps[$0].role } }

        static func digest(_ fields: String...) -> Data {
            Data(SHA256.hash(data: Data(fields.joined(separator: "\0").utf8)))
        }

        static func owner(_ identity: EnsembleCommand.Identity) -> Data {
            digest(identity.sessionID, identity.path, identity.project)
        }
    }

    enum Action {
        case next(EnsembleRole), report(EnsembleRole, String), finish(String), stop
    }

    struct Reply {
        let uri: String?
        let output: String?
    }

    struct Access {
        let identity: () throws -> EnsembleCommand.Identity
        let balances: (EnsembleRules) -> [Agent: EnsembleBudget]
        let confirm: ((Ticket, EnsembleCommand.Identity) throws -> Bool)?
        var confirmationLabel = "Confirm and run"
        var options: (EnsembleRole, Agent, EnsembleRules, Bool) throws -> ReplyOptions = { _, _, _, _ in .init() }
        let deliver: (_ caller: EnsembleCommand.Identity, _ prompt: String, _ peer: String?,
                      _ request: UUID, _ options: ReplyOptions) throws -> Reply
    }

    struct Update {
        let ticket: Ticket
        var message: String = ""
        var output: String?
        var awaitingReply = false
    }

    private func folder(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString, isDirectory: true) }
    private func file(_ id: UUID) -> URL { folder(id).appendingPathComponent("run.json") }

    private func load(_ id: UUID, forRemoval: Bool = false) throws -> Ticket {
        let url = file(id)
        let attrs = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard attrs.isRegularFile == true, attrs.isSymbolicLink != true,
              (attrs.fileSize ?? Int.max) < 2_000_000 else { throw unknown }
        let ticket = try JSONDecoder().decode(Ticket.self, from: Data(contentsOf: url))
        guard ticket.handle.request == id, forRemoval || (0...86_400).contains(Date().timeIntervalSince(ticket.created)),
              ticket.flow.steps.count <= 4, Set(ticket.flow.steps.map(\.role)).count == ticket.flow.steps.count,
              ticket.work.map({ $0.plan.steps.map(\.role) == ticket.flow.steps.map(\.role) }) ?? ticket.flow.stage.terminal
        else { throw unknown }
        return ticket
    }

    private func write(_ ticket: Ticket) throws {
        let url = file(ticket.handle.request)
        try JSONEncoder().encode(ticket).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    func start(_ command: EnsembleCommand, plan text: String, rules: EnsembleRules,
               balances: [Agent: EnsembleBudget]) throws -> Ticket {
        guard !command.goal.isEmpty, !text.utf8.contains(0), text.utf8.count <= 40_000 else {
            throw EnsembleIssue("Enter a request and a plan for this run.")
        }
        let plan = try EnsemblePlan(reply: text)
        guard !plan.steps.isEmpty else { throw EnsembleIssue("Include at least one role in the plan.") }
        let caller = command.identity
        let fingerprint = Ticket.digest(command.goal, text)
        let owner = Ticket.owner(caller)
        // The app need never be opened for a conversation-initiated run.
        prune()
        return try withEnsembleLock(folder(command.request), wait: false) {
            if FileManager.default.fileExists(atPath: file(command.request).path) {
                let prior = try load(command.request)
                guard prior.owner == owner, prior.fingerprint == fingerprint else { throw unknown }
                return prior
            }
            let configured = rules.assignments(balances, designer: caller.client, transferIfEmpty: false)
            let assigned = rules.assignments(balances, designer: caller.client)
            let steps = plan.steps.map { step -> EnsembleFlow.Step in
                let assignedClient = assigned[step.role] ?? step.role.fallback
                return .init(role: step.role, client: assignedClient, after: step.after, state: .waiting,
                             relayed: configured[step.role] != assignedClient)
            }
            let requiresConsent = !command.verified || steps.contains { $0.client != caller.client }
            let stage: EnsembleFlow.Stage = requiresConsent ? .confirming : .working
            let cards = Dictionary(uniqueKeysWithValues: plan.steps.map {
                ($0.role.rawValue, ["task": $0.task])
            })
            let value = Ticket(handle: Handle(request: command.request), owner: owner, fingerprint: fingerprint,
                               created: command.created, work: Work(goal: command.goal, plan: plan, rules: rules),
                               flow: .init(stage: stage, designer: caller.client, steps: steps), cards: cards)
            try write(value)
            return value
        }
    }

    func progress(_ handle: Handle) throws -> Ticket {
        let ticket = try load(handle.request)
        guard ticket.handle == handle else { throw unknown }
        return ticket
    }

    func advance(_ handle: Handle, action: Action, access: Access) throws -> Update {
        let caller = try access.identity()
        guard (try? progress(handle))?.owner == Ticket.owner(caller) else { throw unknown }
        return try withEnsembleLock(folder(handle.request), wait: false) {
            var ticket = try progress(handle)
            guard ticket.owner == Ticket.owner(caller) else { throw unknown }
            guard !ticket.flow.stage.terminal, var work = ticket.work else { return Update(ticket: ticket) }

            func save(_ info: String = "", output: String? = nil) throws -> Update {
                ticket.work = work
                try write(ticket)
                return Update(ticket: ticket, message: info, output: output)
            }
            func end(_ stage: EnsembleFlow.Stage, _ final: String = "",
                     confirmationIssue: EnsembleFlow.ConfirmationIssue? = nil) throws -> Update {
                ticket.flow.stage = stage
                ticket.flow.confirmationIssue = confirmationIssue
                for i in ticket.flow.steps.indices where ticket.flow.steps[i].state != .done {
                    ticket.flow.steps[i].state = .stopped
                }
                ticket.work = nil
                ticket.summary = final.isEmpty ? nil : final
                try write(ticket)
                let archive = EnsembleHistory(path: caller.path, projectID: caller.project, root: root)
                let record = EnsembleRecord(id: ticket.handle.request, started: ticket.created, flow: ticket.flow,
                                            goal: work.goal, plan: work.plan, results: work.results, final: final)
                try archive.save(record)
                if root == EnsembleHistory.root {
                    DistributedNotificationCenter.default().postNotificationName(EnsembleHistory.didChange,
                        object: nil, userInfo: nil, deliverImmediately: true)
                }
                return Update(ticket: ticket)
            }
            if case .stop = action { return try end(.stopped) }

            if ticket.flow.stage == .confirming {
                guard (0...600).contains(Date().timeIntervalSince(work.offered)) else {
                    return try end(.stopped, confirmationIssue: .approvalExpired)
                }
                guard case .next(let role) = action, ticket.next == role else { throw EnsembleIssue("Review the plan in this conversation first.") }
                if !caller.confirms(work.confirmation, since: work.offered, in: callerDirectory) {
                    guard !caller.requiresChatConfirmation(in: callerDirectory), let confirm = access.confirm else {
                        let reply = access.confirmationLabel + " " + work.confirmation
                        return Update(ticket: ticket, message: """
                        Show the full plan, recipients and quota use. Ask the user to reply here within 10 minutes with exactly:
                        \(reply)
                        Wait for the next user prompt. Only the original prompt hook can confirm. Never approve it yourself.
                        """, awaitingReply: true)
                    }
                    let approved: Bool
                    do { approved = try confirm(ticket, caller) }
                    catch ReviewElicitation.Failure.timedOut { return try end(.stopped, confirmationIssue: .approvalExpired) }
                    catch ReviewElicitation.Failure.closed { return try end(.stopped, confirmationIssue: .unconfirmed) }
                    catch { return try end(.stopped, confirmationIssue: .formUnavailable) }
                    guard approved else { return try end(.stopped, confirmationIssue: .unconfirmed) }
                }
                guard (0...600).contains(Date().timeIntervalSince(work.offered)) else {
                    return try end(.stopped, confirmationIssue: .approvalExpired)
                }
                guard (try? access.identity()) == caller else {
                    return try end(.stopped, confirmationIssue: .callerChanged)
                }
                ticket.flow.stage = .working
                _ = try save()
            }
            if case .finish(let final) = action {
                guard ticket.flow.stage == .summarizing, ticket.current == nil,
                      !final.isEmpty, final.utf8.count <= 48_000 else { throw unknown }
                return try end(.done, final)
            }
            let role: EnsembleRole
            switch action {
            case .next(let value), .report(let value, _): role = value
            default: throw unknown
            }
            if let result = work.results[role] { return Update(ticket: ticket, output: result) }
            guard let i = ticket.current, ticket.flow.steps[i].role == role,
                  ticket.flow.stage == .working else { throw EnsembleIssue("Continue the next pending role in order.") }
            let step = work.plan.steps[i]
            let prompt = try work.plan.request(step, results: work.results)
            let agent = ticket.flow.steps[i].client

            func complete(_ text: String) throws -> Update {
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.utf8.count <= 48_000 else {
                    throw EnsembleIssue("Provide a concise step result.")
                }
                work.results[role] = text
                ticket.cards[role.rawValue]?["result"] = text
                work.sending = nil
                ticket.flow.steps[i].state = .done
                if ticket.current == nil { ticket.flow.stage = .summarizing }
                return try save(output: text)
            }
            if case .report(_, let text) = action {
                guard agent == caller.client, ticket.flow.steps[i].state == .running else { throw unknown }
                return try complete(text)
            }
            if ticket.flow.steps[i].state == .waiting {
                // Only completed peer turns establish a model. Empty continuation
                // options inherit it. An opaque ID can come from the Gemini-only picker.
                if caller.client == .codex, work.peer != nil, let model = work.model {
                    let family = AntigravityModelFamily.resolve(model, title: nil) ?? work.rules.antigravityFamily()
                    work.peerUsesGemini = family == .gemini
                }
                let selectsGemini = work.peer == nil ? role.usesDesignEffort : work.peerUsesGemini == true
                let live = EnsembleRules.balances(access.balances(work.rules),
                    selectingGemini: caller.client == .codex && selectsGemini)
                let target = EnsembleRules.available(agent, in: live)
                guard live[target]?.depleted != true else {
                    return try save("No confirmed quota. Wait or stop. Do not send using another tool.")
                }
                if target != agent {
                    ticket.flow.steps[i].client = target
                    ticket.flow.steps[i].relayed = true
                    // A new recipient always needs new consent, including
                    // when a role changed hands after the first approval.
                    if target != caller.client {
                        work.consent = UUID()
                        work.offered = Date()
                        ticket.flow.stage = .confirming
                        return try save("The destination changed. Confirm the updated plan in this chat.")
                    }
                }
                ticket.flow.steps[i].state = .running
                if target != caller.client {
                    // Persist options with the ID, so a poll cannot silently
                    // choose a different model or generate a second turn.
                    let options = try access.options(role, target, work.rules, work.peer != nil)
                    work.model = options.model
                    work.effort = options.effort
                    work.sending = UUID()
                }
                _ = try save()
            }
            if ticket.flow.steps[i].client == caller.client {
                return try save("Perform this role here as the current Designer. Do not start another session. "
                    + "Report the result with action report for \(role.rawValue).\n" + prompt)
            }
            guard let request = work.sending, try access.identity() == caller else { throw unknown }
            do {
                let reply = try access.deliver(caller, prompt, work.peer, request,
                                               ReplyOptions(model: work.model, effort: work.effort))
                if let uri = reply.uri, let peer = work.peer, uri != peer { throw unknown }
                guard let text = reply.output else {
                    return try save("The other client is working. Poll next with the same handle and role.")
                }
                guard let uri = reply.uri else { throw unknown }
                work.peer = uri
                return try complete(text)
            } catch {
                _ = try end(.failed)
                throw error
            }
        }
    }

    /// Forget the widget's cached copy as well as the project record. Keep a
    /// content-free receipt so replaying the original prompt cannot send again.
    func forget(_ record: EnsembleRecord) throws {
        guard FileManager.default.fileExists(atPath: file(record.id).path) else { return }
        try withEnsembleLock(folder(record.id), wait: false) {
            guard FileManager.default.fileExists(atPath: file(record.id).path) else { return }
            var ticket = try load(record.id, forRemoval: true)
            guard ticket.work == nil, ticket.created == record.started,
                  ticket.flow == record.flow else { return }
            ticket.flow = .init(stage: .unavailable)
            ticket.cards = [:]
            ticket.summary = nil
            try write(ticket)
        }
    }

    func prune(now: Date = Date()) {
        let fm = FileManager.default
        guard let folders = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isSymbolicLinkKey]) else { return }
        for entry in folders where UUID(uuidString: entry.lastPathComponent) != nil {
            guard (try? entry.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false else { continue }
            let file = entry.appendingPathComponent("run.json")
            guard let saved = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  now.timeIntervalSince(saved) > 86_400 else { continue }
            try? withEnsembleLock(entry, wait: false) {
                guard let updated = try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                      now.timeIntervalSince(updated) > 86_400 else { return }
                try fm.removeItem(at: file)
                _ = rmdir(entry.path)
            }
        }
    }
}
