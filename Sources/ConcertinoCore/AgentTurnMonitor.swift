import Foundation

public struct AgentLoopRecord: Identifiable, Equatable, Sendable {
    public enum Direction: String, Sendable {
        case antigravityToCodex
        case codexToAntigravity

        public var sourceAgent: Agent { self == .antigravityToCodex ? .antigravity : .codex }
        public var targetAgent: Agent { self == .antigravityToCodex ? .codex : .antigravity }
    }

    public enum Phase: String, Sendable {
        case running
        case syncing
        case awaitingRetry
        case completed
        case replied
        case endedWithoutReply
        case failed
        case deliveryUnconfirmed

        public var isActive: Bool { self == .running || self == .syncing }
        public var needsAttention: Bool { self == .awaitingRetry || self == .deliveryUnconfirmed || self == .failed }
    }

    public let id: String
    public let requestID: String
    public let direction: Direction
    public let phase: Phase
    public let surface: String
    public let callerURI: String
    public let targetURI: String?
    public let projectPath: String?
    public let promptPreview: String?
    public let model: String?
    public let error: String?
    public let startedAt: Date
    public let updatedAt: Date
    public internal(set) var isIndependentReview = false
    public internal(set) var isSuggestedReview = false
}

public enum AgentTurnMonitor {
    private struct CodexTicketView: Decodable {
        let independentReview: Bool?
        let prompt: String
        let root: String
        let target: String?
        let model: String?
        let effort: String?
    }

    private struct CodexProgressView: Decodable {
        let thread: String?
        let model: String?
    }

    private struct AntigravityTicketView: Decodable {
        let independentReview: Bool?
        struct Selection: Decodable {
            let model: String?
            let effort: String?
        }
        let prompt: String
        let root: String
        let target: String?
        let surface: String
        let selection: Selection?
    }

    private struct AntigravityReceiptView: Decodable {
        let requestID: String?
        let status: String?
        let uri: String?
        let observedModel: String?
        let projectPath: String?
        let callerURI: String?
        let surface: String?
    }

    private struct AntigravityOutcomeView: Decodable {
        let uuid: String?
    }

    public static func snapshot(supportDirectory: URL? = nil, now: Date = Date(), limit: Int = 8,
                                since: Date? = nil, includingPendingReviews: Bool = false) -> [AgentLoopRecord] {
        records(supportDirectory: supportDirectory, now: now, limit: limit, since: since,
                reviewGuard: includingPendingReviews)
    }

    static func isReviewing(_ uri: String, in supportDirectory: URL?) -> Bool {
        records(supportDirectory: supportDirectory, now: Date(), limit: 0, since: nil, reviewGuard: true)
            .contains { $0.targetURI == uri && $0.isIndependentReview }
    }

    private static func records(supportDirectory: URL?, now: Date, limit: Int, since: Date?,
                                reviewGuard: Bool) -> [AgentLoopRecord] {
        let base = supportDirectory ?? SessionLinks.supportDirectory
        let fm = FileManager.default
        let cutoff = since ?? now.addingTimeInterval(-24 * 3600)

        typealias Candidate = (direction: AgentLoopRecord.Direction, owner: String, request: String, job: URL, started: Date, modified: Date, running: Bool)
        var activeCandidates: [Candidate] = []
        var pendingCandidates: [Candidate] = []
        var finishedCandidates: [Candidate] = []
        let roots: [(AgentLoopRecord.Direction, URL)] = [
            (.antigravityToCodex, base.appendingPathComponent("CodexTurns/Requests", isDirectory: true)),
            (.codexToAntigravity, base.appendingPathComponent("AgentTurns/Requests", isDirectory: true))
        ]
        for (direction, requestsRoot) in roots {
            guard let owners = try? fm.contentsOfDirectory(at: requestsRoot, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles) else { continue }
            for ownerURL in owners {
                let owner = ownerURL.lastPathComponent
                guard UUID(uuidString: owner) != nil,
                      let jobs = try? fm.contentsOfDirectory(at: ownerURL, includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey], options: .skipsHiddenFiles) else { continue }
                for job in jobs {
                    if Task.isCancelled { return [] }
                    let request = job.lastPathComponent
                    guard UUID(uuidString: request) != nil else { continue }
                    let values = try? job.resourceValues(forKeys: [.contentModificationDateKey, .isDirectoryKey])
                    guard values?.isDirectory == true else { continue }
                    let running = AgentTurnWorker.isRunning(in: job)
                    // Native reviews can continue between two same-ID polls.
                    let active = running || AgentTurnWorker.isObserving(in: job)
                        || (reviewGuard && fm.fileExists(atPath: job.appendingPathComponent("syncing").path))
                    if limit == 0 && !active { continue }
                    let fallback = values?.contentModificationDate ?? .distantPast
                    let range = dateRange(in: job, fallback: fallback)
                    if active {
                        activeCandidates.append((direction, owner.lowercased(), request.lowercased(), job, range.earliest, range.latest, running))
                    } else if range.latest >= cutoff {
                        let entry: Candidate = (direction, owner.lowercased(), request.lowercased(), job, range.earliest, range.latest, false)
                        if range.hasReceipt { finishedCandidates.append(entry) }
                        else { pendingCandidates.append(entry) }
                    }
                }
            }
        }

        activeCandidates.sort { $0.modified > $1.modified }
        pendingCandidates.sort { $0.modified > $1.modified }
        finishedCandidates.sort { $0.modified > $1.modified }
        var activeRecords: [AgentLoopRecord] = []
        var historyRecords: [AgentLoopRecord] = []
        // Always retain every active turn before capping historical records.
        for item in activeCandidates {
            if let record = readRecord(direction: item.direction, owner: item.owner, request: item.request,
                                       job: item.job, startedAt: item.started, updatedAt: item.modified, running: item.running) {
                if record.phase.isActive || (reviewGuard && record.phase == .awaitingRetry) { activeRecords.append(record) }
                else if item.modified >= cutoff { historyRecords.append(record) }
            }
        }
        // Bound reads separately so a burst of completed turns cannot hide a pending retry.
        let budget = max(limit * 3, 24)
        for item in pendingCandidates.prefix(budget) + finishedCandidates.prefix(budget) {
            if Task.isCancelled { return [] }
            if let record = readRecord(direction: item.direction, owner: item.owner, request: item.request,
                                       job: item.job, startedAt: item.started, updatedAt: item.modified, running: item.running) {
                if record.phase.isActive { activeRecords.append(record) }
                else { historyRecords.append(record) }
            }
        }
        let sortOrder: (AgentLoopRecord, AgentLoopRecord) -> Bool = { lhs, rhs in
            if lhs.phase.needsAttention != rhs.phase.needsAttention { return lhs.phase.needsAttention }
            if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
            return lhs.id < rhs.id
        }
        activeRecords.sort(by: sortOrder)
        historyRecords.sort(by: sortOrder)
        let remainingSlots = max(0, limit - activeRecords.count)
        return activeRecords + Array(historyRecords.prefix(remainingSlots))
    }

    private static func dateRange(in job: URL, fallback: Date) -> (earliest: Date, latest: Date, hasReceipt: Bool) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: job,
            includingPropertiesForKeys: [.creationDateKey, .contentModificationDateKey],
            options: .skipsHiddenFiles
        ) else {
            return (fallback, fallback, false)
        }
        var earliest: Date?
        var latest: Date?
        var hasReceipt = false
        for url in files {
            if url.lastPathComponent == "receipt.json" { hasReceipt = true }
            guard let vals = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey]) else { continue }
            if let m = vals.contentModificationDate {
                latest = latest.map { max($0, m) } ?? m
            }
            if let c = vals.creationDate ?? vals.contentModificationDate {
                earliest = earliest.map { min($0, c) } ?? c
            }
        }
        let resolvedLatest = latest ?? fallback
        return (earliest ?? resolvedLatest, resolvedLatest, hasReceipt)
    }

    private static func summarizePrompt(_ raw: String?, review: Bool?) -> String? {
        guard var raw else { return nil }
        if review == true && raw.hasPrefix(IndependentReview.prefix) {
            raw.removeFirst(IndependentReview.prefix.count)
        }
        let line = raw
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty }) ?? ""
        guard !line.isEmpty else { return nil }
        if line.count <= 96 { return line }
        return String(line.prefix(95)) + "…"
    }

    private static func readRecord(direction: AgentLoopRecord.Direction, owner: String, request: String,
                                   job: URL, startedAt: Date, updatedAt: Date, running: Bool) -> AgentLoopRecord? {
        let fm = FileManager.default
        let decoder = JSONDecoder()
        let callerURI = "concertino://session/\(direction.sourceAgent.rawValue)/\(owner)"
        let id = "\(direction.rawValue)/\(owner)/\(request)"

        let receiptURL = job.appendingPathComponent("receipt.json")
        // Most rows are complete. Avoid opening two missing files for every
        // one, and don't treat a failure marker with unreadable text as success.
        var failedURL: URL { job.appendingPathComponent("failed") }
        var errorURL: URL { job.appendingPathComponent("error") }
        var hasFailure: Bool { fm.fileExists(atPath: failedURL.path) || fm.fileExists(atPath: errorURL.path) }
        var failureText: String? {
            let message = (try? String(contentsOf: failedURL, encoding: .utf8)) ?? (try? String(contentsOf: errorURL, encoding: .utf8))
            return message?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let syncingURL = job.appendingPathComponent("syncing")
        let ticketURL = job.appendingPathComponent("ticket.json")
        let suggested = fm.fileExists(atPath: job.appendingPathComponent("approval-requested").path)
            && fm.fileExists(atPath: job.appendingPathComponent("input").path)
        let review = suggested || fm.fileExists(atPath: job.appendingPathComponent("independent-review").path)

        // A receipt from another request must never redirect the row, its
        // project or its weekly review. Older receipts can omit the sender
        // and request ID, so compare them whenever they are present.
        func matches(_ requestID: String?, from source: String?, to link: String?,
                     target: String?, requested: String?) -> Bool {
            if let requestID, requestID.lowercased() != request { return false }
            if let source, source != callerURI,
               URL(string: source).flatMap(Session.id(from:)) != direction.sourceAgent.rawValue + "/" + owner {
                return false
            }
            guard let link else { return true } // Failure receipts may lack a destination.
            let prefix = direction.targetAgent.rawValue + "/"
            // The worker normally writes both canonical links. Only parse a
            // URL when there is no local ID or the spelling differs.
            if let target, requested == nil || requested == target, link == "concertino://session/" + prefix + target {
                return UUID(uuidString: target) != nil
            }
            guard let url = URL(string: link), let id = Session.id(from: url), id.hasPrefix(prefix) else { return false }
            if let target, id != prefix + target.lowercased() { return false }
            return requested.map { id == prefix + $0.lowercased() } ?? true
        }

        let receiptData = try? Data(contentsOf: receiptURL)
        switch direction {
        case .antigravityToCodex:
            let ticket = (try? Data(contentsOf: ticketURL)).flatMap { try? decoder.decode(CodexTicketView.self, from: $0) }
            let progress = (try? Data(contentsOf: job.appendingPathComponent("progress.json"))).flatMap { try? decoder.decode(CodexProgressView.self, from: $0) }
            let targetID = progress?.thread ?? ticket?.target
            let receipt = receiptData.flatMap { try? decoder.decode(AgentTurnStatus.self, from: $0) }.flatMap {
                matches($0.requestID, from: $0.callerURI, to: $0.uri, target: targetID, requested: ticket?.target) ? $0 : nil
            }
            let phase: AgentLoopRecord.Phase
            if let receipt, receipt.status == "completed", receipt.uri != nil { phase = .completed }
            else if receipt?.status == "failed" { phase = .failed }
            else if receipt?.status == "ended_without_reply" { phase = .endedWithoutReply }
            else if receiptData != nil { phase = .deliveryUnconfirmed }
            else if running { phase = .running }
            else if fm.fileExists(atPath: syncingURL.path) { phase = .awaitingRetry }
            else if hasFailure || progress != nil || ticket != nil { phase = .failed }
            else { return nil }

            let targetURI = receipt?.uri ?? targetID.map { "concertino://session/codex/" + $0 }
            let model = receipt?.observedModel ?? progress?.model ?? [ticket?.model, ticket?.effort].compactMap { $0 }.joined(separator: " · ").nilIfEmpty
            return AgentLoopRecord(
                id: id, requestID: request, direction: direction, phase: phase,
                surface: receipt?.surface ?? "desktop",
                callerURI: receipt?.callerURI ?? callerURI,
                targetURI: targetURI,
                projectPath: receipt?.projectPath ?? ticket?.root,
                promptPreview: summarizePrompt(ticket?.prompt, review: ticket?.independentReview),
                model: model,
                error: phase == .failed ? failureText : nil,
                startedAt: startedAt, updatedAt: updatedAt,
                isIndependentReview: review || ticket?.independentReview == true, isSuggestedReview: suggested
            )

        case .codexToAntigravity:
            let ticket = (try? Data(contentsOf: ticketURL)).flatMap { try? decoder.decode(AntigravityTicketView.self, from: $0) }
            let desktopID = (try? String(contentsOf: job.appendingPathComponent("desktop-id"), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
            let outcome = desktopID == nil ? (try? Data(contentsOf: job.appendingPathComponent("outcome.json")))
                .flatMap { try? decoder.decode(AntigravityOutcomeView.self, from: $0) } : nil
            let targetID = desktopID ?? outcome?.uuid ?? ticket?.target
            func readReceipt(_ data: Data?) -> AntigravityReceiptView? {
                guard let data, let value = try? decoder.decode(AntigravityReceiptView.self, from: data),
                      matches(value.requestID, from: value.callerURI, to: value.uri,
                              target: targetID, requested: ticket?.target) else { return nil }
                return value
            }
            let receipt = readReceipt(receiptData)
            let pendingData = receiptData == nil ? try? Data(contentsOf: job.appendingPathComponent("cli-unconfirmed.json")) : nil
            let unconfirmed = readReceipt(pendingData)
            let surface = (try? String(contentsOf: job.appendingPathComponent("surface"), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ticket?.surface ?? "desktop"
            let phase: AgentLoopRecord.Phase
            if let receipt {
                switch receipt.status {
                case "ended_without_reply": phase = .endedWithoutReply
                case "failed": phase = .failed
                case nil, "completed": phase = receipt.uri == nil ? .deliveryUnconfirmed : .completed
                default: phase = .deliveryUnconfirmed
                }
            } else if receiptData != nil || pendingData != nil { phase = .deliveryUnconfirmed }
            else if running { phase = .running }
            else if let observed = AgentTurnWorker.observedPhase(in: job) { phase = observed }
            else if fm.fileExists(atPath: syncingURL.path) { phase = .awaitingRetry }
            else if hasFailure { phase = .failed }
            else if surface == "desktop", let desktopID, ticket?.target == nil || ticket?.target == desktopID,
                      AntigravityWorkflow.recordedDesktopReply(in: job, conversation: desktopID) { phase = .replied }
            else if desktopID != nil || outcome != nil || ticket != nil { phase = .failed }
            else { return nil }

            let targetURI = receipt?.uri ?? unconfirmed?.uri ?? targetID.map { "concertino://session/antigravity/" + $0 }
            let model = receipt?.observedModel ?? unconfirmed?.observedModel ?? [ticket?.selection?.model, ticket?.selection?.effort].compactMap { $0 }.joined(separator: " · ").nilIfEmpty
            return AgentLoopRecord(
                id: id, requestID: request, direction: direction, phase: phase,
                surface: receipt?.surface ?? unconfirmed?.surface ?? surface,
                callerURI: receipt?.callerURI ?? unconfirmed?.callerURI ?? callerURI,
                targetURI: targetURI,
                projectPath: receipt?.projectPath ?? unconfirmed?.projectPath ?? ticket?.root,
                promptPreview: summarizePrompt(ticket?.prompt, review: ticket?.independentReview),
                model: model,
                error: phase == .failed ? failureText : nil,
                startedAt: startedAt, updatedAt: updatedAt,
                isIndependentReview: review || ticket?.independentReview == true, isSuggestedReview: suggested
            )
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
