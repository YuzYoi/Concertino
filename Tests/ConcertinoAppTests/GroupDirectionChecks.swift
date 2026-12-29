import Foundation
@testable import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

/// Synthetic catalogs only. Never open a client or read session state here.
enum GroupDirectionChecks {
    static func run() throws {
        let gpt = ReplyCatalog.Model(id: "gpt-6.3-astra", title: "GPT-6.3 Astra",
                                     efforts: ["xhigh", "low", "high", "medium"], requiredEffort: nil)
        let other = ReplyCatalog.Model(id: "other", title: "Other", efforts: ["low"], requiredEffort: nil)
        let variants = ReplyCatalog.antigravityModels("""
            gemini-helium-medium	Gemini Helium (Medium)
            gemini-helium-high	Gemini Helium (High)
            """)
        let codex = ReplyCatalog(models: [other, gpt], modes: [.plan], currentModel: gpt.id,
                                 currentEffort: "medium", currentSpeed: .fast)
        let desktop = ReplyCatalog(models: variants + [other], modes: [], currentModel: "gemini-helium", currentEffort: nil)
        func accepts(_ inputs: [String], _ expected: ReplyOptions, in catalog: ReplyCatalog,
                     agent: Agent, current: String? = nil) throws {
            for text in inputs {
                guard let request = GroupDirection.parse(text) else { throw AppCheckFailure("Missing direction in \(text)") }
                let options = try request.resolve(in: catalog, agent: agent, currentModel: current)
                try expect(options == expected, "Check \(text): \(options)")
            }
        }
        func rejects(_ inputs: [String], in catalog: ReplyCatalog, agent: Agent, current: String? = nil) throws {
            for text in inputs {
                guard let request = GroupDirection.parse(text) else { throw AppCheckFailure("Ignored direction in \(text)") }
                do {
                    _ = try request.resolve(in: catalog, agent: agent, currentModel: current)
                    throw AppCheckFailure("Unexpected fallback for \(text)")
                } catch let issue as LocalizedError {
                    try expect(issue.errorDescription?.contains("private") == false, "Use a constant error key")
                }
            }
        }

        try accepts(["@小林 请用高强度推理检查", "請將推理強度設為高", "@Sam use high effort to review",
                     "Please use high reasoning effort", "set reasoning effort to high", "effort=HIGH",
                     "推論の強度を高くして確認してください", "高い推論強度で調べて", "用高強度推理，檢查這段程式"],
                    .init(effort: "high"), in: codex, agent: .codex)
        try accepts(["把推理强度调到最高", "用 xhigh", "請將推理強度調至最高", "use extra high effort",
                     "use the highest reasoning effort", "推論強度を最高に設定してください"],
                    .init(effort: "xhigh"), in: codex, agent: .codex)
        try accepts(["用 GPT-6.3 Astra 模型检查", "使用 gpt-6.3-astra", "GPT-6.3 Astraモデルで確認して"],
                    .init(model: gpt.id), in: codex, agent: .codex)
        try accepts(["@Sam: model=gpt-6.3-astra effort=high", "use GPT-6.3 Astra with high effort to review",
                     "用 GPT-6.3 Astra 模型，請用高強度推理", "effort=high model=GPT-6.3 Astra",
                     "用 GPT-6.3 Astra 模型，高强度推理", "Use GPT-6.3 Astra model and high effort"],
                    .init(model: gpt.id, effort: "high"), in: codex, agent: .codex)
        try accepts(["@Lin 用 Gemini Helium 檢查", "use Gemini Helium to review", "Gemini Heliumを使って確認"],
                    .init(model: "gemini-helium", effort: "medium"), in: desktop, agent: .antigravity)
        try accepts(["effort=high", "把推理强度调到最高", "用 Gemini Helium，推理強度調到最高"],
                    .init(model: "gemini-helium", effort: "high"), in: desktop, agent: .antigravity)
        // A verified ID from this Antigravity session can fill the missing
        // catalog field, never replace live evidence or an explicit choice.
        let missing = ReplyCatalog(models: desktop.models, modes: [], currentModel: nil, currentEffort: nil)
        let high = ReplyOptions(model: "gemini-helium", effort: "high")
        try accepts(["effort=high"], high, in: missing, agent: .antigravity, current: high.model)
        try accepts(["effort=high"], high, in: desktop, agent: .antigravity, current: other.id)
        try accepts(["use Gemini Helium with high effort"], high, in: missing, agent: .antigravity, current: other.id)
        try rejects(["effort=high"], in: missing, agent: .antigravity, current: "missing-id")
        try rejects(["effort=high"], in: missing, agent: .antigravity, current: other.id)
        try rejects(["effort=high"], in: missing, agent: .codex, current: high.model)

        try rejects(["@助手 用最高档模型", "請用最強的模型", "use the strongest model", "最強のモデルで確認",
                     "model=private", "用 GPT-6.3 模型", "use GPT-6.3 Astra Plus to review", "用 Gemini Helium",
                     "effort=max", "effort=private", "model=other effort=high", "model=other model=gpt-6.3-astra",
                     "use high effort or low effort", "effort=high effort=low", "用高强度推理，推理强度调到最高",
                     "用高强度推理和低强度推理", "use GPT-6.3 Astra and GPT-6.3", "use high effort and low effort",
                     "effort=high.low", "model=gpt-6.3-astra@private", "model=gpt-6.3-astra effort=",
                     String(repeating: "effort=high ", count: 5_000)],
                    in: codex, agent: .codex)
        try rejects(["用 xhigh", "effort=max", "用 GPT-6.3 Astra"], in: desktop, agent: .antigravity)
        let duplicate = ReplyCatalog.Model(id: other.id, title: gpt.title, efforts: ["high"], requiredEffort: nil)
        let unknown = ReplyCatalog(models: [duplicate, gpt], modes: [], currentModel: nil, currentEffort: nil)
        try rejects(["用 GPT-6.3 Astra", "effort=high"], in: unknown, agent: .antigravity)
        let limited = ReplyCatalog(models: [gpt, other], modes: [], currentModel: other.id, currentEffort: nil)
        try rejects(["用高强度推理"], in: limited, agent: .codex)
        let unranked = ReplyCatalog.Model(id: "example", title: "Sample", efforts: ["high", "persistent"], requiredEffort: nil)
        let mixed = ReplyCatalog(models: [unranked], modes: [], currentModel: unranked.id, currentEffort: nil)
        try accepts(["用 Sample 模型"], .init(model: "example"), in: mixed, agent: .codex)
        try accepts(["effort=persistent"], .init(effort: "persistent"), in: mixed, agent: .codex)
        try rejects(["use the highest reasoning effort"], in: mixed, agent: .codex)

        for text in ["", "@小林 请检查", "请比较 GPT-6.3 Astra 和 Gemini Helium", "用高强度推理有什么区别？",
                     "不要把推理强度调到最高", "@Sam don't use high effort", "請別用最強模型", "不用 xhigh",
                     "推論の強度を高にしないで", "Gemini Heliumではなく別のモデル", "用 GPT-6.3 Astra 模型的费用",
                     "Which model should I use?", "Use high effort is a phrase.", "Using high effort can be slow.",
                     "使用高强度推理会变贵吗", "使用 GPT-6.3 Astra 可以吗", "Gemini Heliumを使ってほしくない",
                     "Use a linear model to fit the data.", "effort = high();", "model=other // comment",
                     "effort=high && model=other", "use" + String(repeating: " ", count: 63_000) + "a tool",
                     "Explain model=gpt-6.3-astra", "Review the text below.\neffort=high", "「用高强度推理」",
                     "'use high effort'", "@Sam “use high effort”", "> model=other", "    effort=high",
                     "let model = other", "// effort=high", "\u{60}effort=high\u{60}", "~~~\neffort=high\n~~~",
                     "effort=high\0", "effort=high " + String(repeating: "x", count: 64_000)] {
            try expect(GroupDirection.parse(text) == nil, "No override for \(text.prefix(80))")
        }
    }
}

#if !CONCERTINO_PORTABLE_TEST
import XCTest
final class GroupDirectionTests: XCTestCase {
    func testExplicitPerMessageSettings() throws { try GroupDirectionChecks.run() }
}
#endif
