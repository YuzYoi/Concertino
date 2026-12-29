import CryptoKit
import Foundation
#if !CONCERTINO_PORTABLE_TEST
import XCTest
@testable import ConcertinoCore
#endif

/// Synthetic journals only. No client, connection, model lookup or settings store.
enum GroupTurnOptionsChecks {
    private struct Failure: Error { let reason: String }

    private static func check(_ condition: Bool, _ reason: String) throws {
        guard condition else { throw Failure(reason: reason) }
    }

    private static func reject(_ issue: ConversationTurn.OriginalIssue, _ body: () throws -> Void) throws {
        do { try body() }
        catch let actual as ConversationTurn.OriginalIssue where issue == actual { return }
        throw Failure(reason: "Expected a rejected group selection or mismatched receipt")
    }

    static func run() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for agent in Agent.allCases {
            let uuid = UUID().uuidString.lowercased(), request = UUID()
            let source = Session(agent: agent, uuid: uuid, title: "Fixture", roots: [root.path], updated: Date(),
                archived: false, isChild: false, isSideChat: false,
                projectID: agent == .antigravity ? UUID().uuidString.lowercased() : nil,
                sourceFile: root.appendingPathComponent(uuid + ".jsonl"),
                antigravityOrigin: agent == .antigravity ? .desktop : nil, codexDirectory: agent == .codex ? root.path : nil,
                codexProjectID: agent == .codex ? "fixture" : nil)
            func turn(_ options: ReplyOptions) throws -> ConversationTurn {
                try ConversationTurn(original: source, directory: root.path, prompt: "  test  ",
                                     requestID: request, options: options)
            }
            let old = try ConversationTurn(original: source, directory: root.path, prompt: "test", requestID: request)
            let name = agent == .codex ? "fixture-model" : "gemini-4-neon"
            let high = try turn(.init(model: name, effort: "high"))
            let low = try turn(.init(model: name, effort: "low"))
            let modelOnly = try turn(.init(model: name))
            let inputs = try [old, high, low, modelOnly].map { try $0.originalInput() }
            try check(Set(inputs).count == 4 && high.singleSubmission && high.target?.id == source.id,
                      "Model, effort, and inheritance must remain distinct on this exact source")
            for invalid in [ReplyOptions(mode: .plan), .init(mode: .standard), .init(speed: .standard),
                            .init(model: name, speed: .fast), .init(model: ""), .init(model: "a b"),
                            .init(effort: "bad\nvalue"), .init(model: name, effort: "-flag")] {
                try reject(.settings) { _ = try turn(invalid) }
            }
            if agent == .antigravity {
                for invalid in [ReplyOptions(effort: "high"), .init(model: name, effort: "huge"),
                                .init(model: name + "-high", effort: "low"),
                                .init(model: String(repeating: "a", count: 128), effort: "low")] {
                    try reject(.settings) { _ = try turn(invalid) }
                }
                let legacy = AntigravityWorkflow.inputFingerprint(target: uuid, root: root.path, prompt: "test")
                let chosen = AntigravityWorkflow.inputFingerprint(target: uuid, root: root.path, prompt: "test",
                    details: "\0model=gemini-4-neon\0effort=high")
                try check(inputs[0] == Data(legacy.utf8) && inputs[1] == Data(chosen.utf8),
                          "The reader must reproduce the dispatched Antigravity variant fingerprint")
                try variants(high.options)
            } else {
                let legacy: [String: Any] = ["target": uuid, "root": root.path, "prompt": "test",
                                              "replyProject": "fixture", "replyCLI": false]
                let json = try JSONSerialization.data(withJSONObject: legacy, options: [.sortedKeys])
                try check(inputs[0] == Data(SHA256.hash(data: json)), "Preserve the pre-selection Codex input")
                let effortOnly = try turn(.init(effort: "high"))
                try check(try !inputs.contains(effortOnly.originalInput()), "Codex may inherit the model alone")
                try delayedReply(high, in: root)
                try delayedReply(effortOnly, in: root)
            }
            try journal(legacy: old, selected: high, other: low, in: root.appendingPathComponent(uuid))
        }
    }

    private static func variants(_ options: ReplyOptions) throws {
        let models = ReplyCatalog.antigravityModels("gemini-4-neon-high\tGemini 4 Neon (High)\nplain\tPlain")
        let variant = try AntigravityWorkflow.originalVariant(options, offered: models)
        try check(variant == "gemini-4-neon-high", "Send exactly the model ID advertised by the client")
        for invalid in [ReplyOptions(model: options.model), .init(model: options.model, effort: "low"),
                        .init(model: "absent"), .init(model: "plain", effort: "high")] {
            try reject(.settings) { _ = try AntigravityWorkflow.originalVariant(invalid, offered: models) }
        }
        let exact = try AntigravityWorkflow.originalVariant(.init(model: variant, effort: "high"), offered: models)
        try check(exact == variant, "Do not append a variant suffix twice")
        // Compact protobuf fixture for the same request's generation.
        func matches(_ model: String, _ title: String) -> Bool {
            let record = [UInt8](arrayLiteral: 34, 3, 90, 1, 65, 154, 1, UInt8(model.utf8.count))
                + Array(model.utf8) + [170, 1, UInt8(title.utf8.count)] + Array(title.utf8)
            let evidence = AntigravitySource.GenerationModel(Data([10, UInt8(record.count)] + record))
            return AntigravityWorkflow.confirmsOriginalVariant(variant, evidence: evidence)
        }
        try check(matches("opaque", "Gemini 4 Neon (High)") && matches("gemini-4-neon", "Gemini Neon (High)") &&
                  !matches("opaque", "Gemini 4 Neon (Low)") && !matches(variant, "Gemini 4 Neon (Low)") &&
                  !matches("gemini-4-neon-low", "Gemini 4 Neon (High)") &&
                  !AntigravityWorkflow.confirmsOriginalVariant(variant, evidence: nil),
                  "Native generation evidence must confirm the effort and model")
    }

    private static func journal(legacy: ConversationTurn, selected: ConversationTurn, other: ConversationTurn,
                                in job: URL) throws {
        try FileManager.default.createDirectory(at: job, withIntermediateDirectories: true)
        let source = selected.source, project = source.codexProjectID ?? source.projectID
        let input = job.appendingPathComponent("input"), result = job.appendingPathComponent("receipt.json")
        try Data("desktop".utf8).write(to: job.appendingPathComponent("surface"))
        try Data((project ?? "").utf8).write(to: job.appendingPathComponent("desktop-project"))
        let token = ReplyReference(sessionID: source.id, step: 1, length: 2, fingerprint: ReplyReference.hash("ok"))
        var receipt = AgentTurnStatus(surface: "desktop", status: "completed", requestID: selected.id.uuidString.lowercased(),
            callerURI: source.link.absoluteString, projectPath: selected.directory, uri: source.link.absoluteString,
            projectID: project, replyLength: 2, replyRef: token.token)
        let old = try JSONEncoder().encode(receipt)
        try check(!String(decoding: old, as: UTF8.self).contains("selectionFingerprint"), "No new field on legacy receipts")
        try legacy.originalInput().write(to: input)
        try old.write(to: result)
        try check(try legacy.readOriginalReceipt(in: job) != nil, "Old receipts must still decode")
        try reject(.mismatch) { _ = try selected.readOriginalReceipt(in: job) }
        try selected.originalInput().write(to: input)
        try reject(.mismatch) { _ = try selected.readOriginalReceipt(in: job) }
        receipt.selectionFingerprint = try selected.originalInput()
        receipt.observedModel = selected.agent == .codex ? "fixture-model" : "gemini-4-neon-high"
        try JSONEncoder().encode(receipt).write(to: result)
        let stored = try selected.readOriginalReceipt(in: job)
        try check(stored?.replyRef == token.token && selected.matchesOriginalReceipt(receipt, reply: "ok") &&
                  !legacy.matchesOriginalReceipt(receipt) && !other.matchesOriginalReceipt(receipt),
                  "A receipt cannot cross model/effort selections under the same nonce")
        try other.originalInput().write(to: input)
        try reject(.mismatch) { _ = try other.readOriginalReceipt(in: job) }
        receipt.observedModel = "wrong"
        try check(!selected.matchesOriginalReceipt(receipt), "Reject an unexpected reported model")
    }

    private static func delayedReply(_ turn: ConversationTurn, in job: URL) throws {
        let progress: [String: Any] = ["project": "fixture", "thread": turn.source.uuid,
            "turn": "selected", "answer": "ok", "creating": false, "submitting": true, "model": "fixture-model",
            "selectionFingerprint": try turn.originalInput().base64EncodedString()]
        try JSONSerialization.data(withJSONObject: progress).write(to: job.appendingPathComponent("progress.json"))
        func read(_ model: String, _ effort: String, late: Bool = false) throws -> AgentTurnStatus? {
            var data = Data()
            for (id, name, level) in [("before", "fixture-model", "high"), ("selected", model, effort),
                                       ("after", "other", "low")] {
                let settings = ["turn_id": id, "model": name, "effort": level]
                for record in [["type": "turn_context", "payload": settings],
                               ["type": "event_msg", "payload": ["type": "agent_message", "message": "ok"]]] {
                    data.append(try JSONSerialization.data(withJSONObject: record))
                    data.append(10)
                }
                if late && id == "selected" {
                    let later = ["turn_id": id, "model": "fixture-model", "effort": "high"]
                    data.append(try JSONSerialization.data(withJSONObject: ["type": "turn_context", "payload": later]))
                    data.append(10)
                }
            }
            try data.write(to: turn.source.sourceFile)
            return try CodexWorkflow.syncedOriginalReceipt(turn, in: job, session: turn.source)
        }
        guard let synced = try read("fixture-model", "high") else { throw Failure(reason: "Missing delayed reply") }
        try check(turn.matchesOriginalReceipt(synced, reply: "ok"), "Use the exact Codex turn, never the newest one")
        try reject(.mismatch) { _ = try read("fixture-model", "low") }
        try reject(.mismatch) { _ = try read("fixture-model", "low", late: true) }
        try reject(.mismatch) { _ = try read("other", "high") }
    }
}

#if !CONCERTINO_PORTABLE_TEST
final class GroupTurnOptionsTests: XCTestCase {
    func testGroupSelections() throws { try GroupTurnOptionsChecks.run() }
}
#endif
