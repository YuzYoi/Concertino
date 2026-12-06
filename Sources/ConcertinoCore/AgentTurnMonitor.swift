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
        case completed
        case failed
        case deliveryUnconfirmed

        public var isActive: Bool { self == .running || self == .syncing }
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
}

public enum AgentTurnMonitor {
    private struct CodexTicketView: Decodable {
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
        let uri: String?
        let observedModel: String?
    }

    private struct AntigravityOutcomeView: Decodable {
        let uuid: String?
    }

    public static func snapshot(supportDirectory: URL? = nil, now: Date = Date(), limit: Int = 8) -> [AgentLoopRecord] {
        let base = supportDirectory ?? SessionLinks.supportDirectory
        let fm = FileManager.default
        let cutoff = now.addingTimeInterval(-24 * 3600)

        var candidates: [(direction: AgentLoopRecord.Direction, owner: String, request: String, job: URL, modified: Date)] = []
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
                    let request = job.lastPathComponent
                    guard UUID(uuidString: request) != nil else { continue }
                    let values = try? job.resourceValues(forKeys: [.contentModificationDateKey, .isDirectoryKey])
                    guard values?.isDirectory == true else { continue }
                    let modified = latestModificationDate(in: job) ?? values?.contentModificationDate ?? .distantPast
                    if modified >= cutoff || AgentTurnWorker.isRunning(in: job) {
                        candidates.append((direction, owner.lowercased(), request.lowercased(), job, modified))
                    }
                }
            }
        }

        candidates.sort { $0.modified > $1.modified }
        var records: [AgentLoopRecord] = []
        for item in candidates.prefix(max(limit * 3, 24)) {
            if let record = readRecord(direction: item.direction, owner: item.owner, request: item.request,
                                       job: item.job, updatedAt: item.modified) {
                records.append(record)
            }
        }
        records.sort { lhs, rhs in
            if lhs.phase.isActive != rhs.phase.isActive { return lhs.phase.isActive }
            if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
            return lhs.id < rhs.id
        }
        return Array(records.prefix(limit))
    }

    private static func latestModificationDate(in job: URL) -> Date? {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: job, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles) else {
            return nil
        }
        return files.compactMap { (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate }.max()
    }

    private static func earliestDate(in job: URL, fallback: Date) -> Date {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: job, includingPropertiesForKeys: [.creationDateKey, .contentModificationDateKey], options: .skipsHiddenFiles) else {
            return fallback
        }
        let dates = files.compactMap { url -> Date? in
            let vals = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
            return vals?.creationDate ?? vals?.contentModificationDate
        }
        return dates.min() ?? fallback
    }

    private static func summarizePrompt(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let line = raw
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty }) ?? ""
        guard !line.isEmpty else { return nil }
        if line.count <= 96 { return line }
        return String(line.prefix(95)) + "…"
    }

    private static func readRecord(direction: AgentLoopRecord.Direction, owner: String, request: String,
                                   job: URL, updatedAt: Date) -> AgentLoopRecord? {
        let fm = FileManager.default
        let decoder = JSONDecoder()
        let running = AgentTurnWorker.isRunning(in: job)
        let startedAt = earliestDate(in: job, fallback: updatedAt)
        let callerURI = "concertino://session/\(direction.sourceAgent.rawValue)/\(owner)"
        let id = "\(direction.rawValue)/\(owner)/\(request)"

        let receiptURL = job.appendingPathComponent("receipt.json")
        let failedURL = job.appendingPathComponent("failed")
        let errorURL = job.appendingPathComponent("error")
        let syncingURL = job.appendingPathComponent("syncing")
        let ticketURL = job.appendingPathComponent("ticket.json")

        switch direction {
        case .antigravityToCodex:
            let ticket = (try? Data(contentsOf: ticketURL)).flatMap { try? decoder.decode(CodexTicketView.self, from: $0) }
            let progress = (try? Data(contentsOf: job.appendingPathComponent("progress.json"))).flatMap { try? decoder.decode(CodexProgressView.self, from: $0) }
            let receipt = (try? Data(contentsOf: receiptURL)).flatMap { try? decoder.decode(AgentTurnStatus.self, from: $0) }
            let failureText = (try? String(contentsOf: failedURL, encoding: .utf8)) ?? (try? String(contentsOf: errorURL, encoding: .utf8))

            let phase: AgentLoopRecord.Phase
            if let receipt, receipt.status == "completed" { phase = .completed }
            else if running { phase = .running }
            else if fm.fileExists(atPath: syncingURL.path) { phase = .syncing }
            else if failureText != nil { phase = .failed }
            else if ticket != nil || progress != nil { phase = .syncing }
            else { return nil }

            let targetID = progress?.thread ?? ticket?.target
            let targetURI = receipt?.uri ?? targetID.map { "concertino://session/codex/" + $0 }
            let model = receipt?.observedModel ?? progress?.model ?? [ticket?.model, ticket?.effort].compactMap { $0 }.joined(separator: " · ").nilIfEmpty
            return AgentLoopRecord(
                id: id, requestID: request, direction: direction, phase: phase,
                surface: receipt?.surface ?? "desktop",
                callerURI: receipt?.callerURI ?? callerURI,
                targetURI: targetURI,
                projectPath: receipt?.projectPath ?? ticket?.root,
                promptPreview: summarizePrompt(ticket?.prompt),
                model: model,
                error: phase == .failed ? failureText?.trimmingCharacters(in: .whitespacesAndNewlines) : nil,
                startedAt: startedAt, updatedAt: updatedAt
            )

        case .codexToAntigravity:
            let ticket = (try? Data(contentsOf: ticketURL)).flatMap { try? decoder.decode(AntigravityTicketView.self, from: $0) }
            let receipt = (try? Data(contentsOf: receiptURL)).flatMap { try? decoder.decode(AntigravityReceiptView.self, from: $0) }
            let unconfirmed = (try? Data(contentsOf: job.appendingPathComponent("cli-unconfirmed.json"))).flatMap { try? decoder.decode(AntigravityReceiptView.self, from: $0) }
            let outcome = (try? Data(contentsOf: job.appendingPathComponent("outcome.json"))).flatMap { try? decoder.decode(AntigravityOutcomeView.self, from: $0) }
            let desktopID = (try? String(contentsOf: job.appendingPathComponent("desktop-id"), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
            let surface = (try? String(contentsOf: job.appendingPathComponent("surface"), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ticket?.surface ?? "desktop"
            let failureText = (try? String(contentsOf: failedURL, encoding: .utf8)) ?? (try? String(contentsOf: errorURL, encoding: .utf8))

            let phase: AgentLoopRecord.Phase
            if receipt != nil { phase = .completed }
            else if unconfirmed != nil { phase = .deliveryUnconfirmed }
            else if running { phase = .running }
            else if fm.fileExists(atPath: syncingURL.path) { phase = .syncing }
            else if failureText != nil { phase = .failed }
            else if ticket != nil || desktopID != nil { phase = .syncing }
            else { return nil }

            let targetID = desktopID ?? outcome?.uuid ?? ticket?.target
            let targetURI = receipt?.uri ?? unconfirmed?.uri ?? targetID.map { "concertino://session/antigravity/" + $0 }
            let model = receipt?.observedModel ?? unconfirmed?.observedModel ?? [ticket?.selection?.model, ticket?.selection?.effort].compactMap { $0 }.joined(separator: " · ").nilIfEmpty
            return AgentLoopRecord(
                id: id, requestID: request, direction: direction, phase: phase,
                surface: surface,
                callerURI: callerURI,
                targetURI: targetURI,
                projectPath: ticket?.root,
                promptPreview: summarizePrompt(ticket?.prompt),
                model: model,
                error: phase == .failed ? failureText?.trimmingCharacters(in: .whitespacesAndNewlines) : nil,
                startedAt: startedAt, updatedAt: updatedAt
            )
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
