import Foundation

/// Local comparison against public text API rates, independent of the weekly charts.
public struct APIEstimate: Sendable, Codable {
    /// Include today so the displayed dates change at midnight, including across DST.
    public static func period(through now: Date, calendar: Calendar = .current) -> ClosedRange<Date> {
        let first = calendar.date(byAdding: .day, value: -29, to: now) ?? now
        return calendar.startOfDay(for: first)...now
    }

    public struct Line: Sendable, Identifiable, Codable {
        public let id: String
        public fileprivate(set) var tokens = 0
        public fileprivate(set) var dollars = 0.0
    }

    public private(set) var pricedRequests = 0
    public private(set) var unpricedRequests = 0
    public private(set) var unpricedTokens = 0
    public private(set) var unknownModelTokens = 0
    private var byModel: [String: Line] = [:]
    // Consecutive requests usually share a model. Don't serialize this lookup hint.
    private var lastRate: (name: String, rate: Rate)?
    private enum CodingKeys: String, CodingKey {
        case pricedRequests, unpricedRequests, unpricedTokens, unknownModelTokens, byModel
    }

    private mutating func rate(for model: String) -> Rate? {
        if let lastRate, lastRate.name == model { return lastRate.rate }
        guard let result = Rate.lookup(model) else { return nil }
        lastRate = (model, result)
        return result
    }

    public var lines: [Line] {
        byModel.values.sorted { $0.dollars == $1.dollars ? $0.id < $1.id : $0.dollars > $1.dollars }
    }
    public var dollars: Double? {
        guard pricedRequests > 0 else { return nil }
        return byModel.values.reduce(0) { $0 + $1.dollars }
    }

    @discardableResult
    mutating func add(_ event: UsageEvent) -> Double? {
        guard event.tokens > 0 else { return nil }
        let write = event.cacheWriteTokens ?? 0
        let matched = event.model.flatMap { rate(for: $0) }
        guard let rate = matched, let input = event.inputTokens, (0...event.tokens).contains(input),
              let read = event.cachedTokens, (0...(event.tokens - input)).contains(read),
              let output = event.outputTokens, output == event.tokens - input - read,
              (0...input).contains(write) else {
            unpricedRequests += 1
            unpricedTokens += event.tokens
            if matched == nil { unknownModelTokens += event.tokens }
            return nil
        }

        // The long-context threshold is per prompt, including cache hits. It is
        // not applied to a total across multiple calls, or to generated tokens.
        let long = rate.longContext && input + read > 272_000
        let prompt = Double(input - write) * rate.input + Double(read) * rate.read + Double(write) * rate.write
        let cost = (prompt * (long ? 2 : 1) + Double(output) * rate.output * (long ? 1.5 : 1)) / 1_000_000
        var line = byModel[rate.name] ?? Line(id: rate.name)
        line.tokens += event.tokens
        line.dollars += cost
        byModel[rate.name] = line
        pricedRequests += 1
        return cost
    }

    // Standard USD per million tokens, checked 2026-12-26.
    // https://developers.openai.com/api/docs/pricing/
    // https://developers.openai.com/api/docs/models/gpt-6.1-sol
    // https://ai.google.dev/gemini-api/docs/pricing
    // https://platform.claude.com/docs/en/about-claude/pricing
    private struct Rate: Sendable {
        let name: String
        let input, read, write, output: Double
        let longContext: Bool

        init(_ name: String, _ input: Double, _ read: Double, _ output: Double,
             write: Double? = nil, longContext: Bool = false) {
            self.name = name
            self.input = input
            self.read = read
            self.output = output
            self.write = write ?? input
            self.longContext = longContext
        }

        static func lookup(_ model: String) -> Self? {
            var key = model.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            // Antigravity may append the selected effort to a model display name
            // or raw model ID (e.g. "Gemini Neon (High)", "claude-opus-5-5-high",
            // "gemini-4-hydrogen-tiered-high").
            if let effort = key.lastIndex(of: "("), effort > key.startIndex,
               key[key.index(before: effort)] == " ",
               ["(low)", "(medium)", "(high)", "(xhigh)", "(max)", "(minimal)"].contains(key[effort...]) {
                key = String(key[..<key.index(before: effort)])
            }
            for suffix in ["-low", "-medium", "-high", "-xhigh", "-max", "-minimal"] where key.hasSuffix(suffix) {
                key = String(key.dropLast(suffix.count))
                break
            }
            if key.hasSuffix("-tiered") {
                key = String(key.dropLast("-tiered".count))
            }
            switch key {
            case "gpt-6.1-terra", "gpt-6.1 terra":
                return Self("GPT-6.1 Terra", 1, 0.05, 5, write: 1.25, longContext: true)
            case "gpt-6.1-sol", "gpt-6.1 sol":
                return Self("GPT-6.1 Sol", 2, 0.10, 10, write: 2.50, longContext: true)
            case "gpt-6.2-sol", "gpt-6.2 sol":
                return Self("GPT-6.2 Sol", 2, 0.10, 10, write: 2.50, longContext: true)
            case "gpt-6.2-astra", "gpt-6.2 astra":
                return Self("GPT-6.2 Astra", 8, 0.40, 40, write: 10, longContext: true)
            case "gpt-6.3-astra", "gpt-6.3 astra":
                return Self("GPT-6.3 Astra", 8, 0.40, 40, write: 10, longContext: true)
            case "gemini neon", "gemini-neon", "gemini 4 neon", "gemini-4-neon":
                return Self("Gemini Neon", 3, 0.15, 15)
            case "gemini hydrogen", "gemini-hydrogen", "gemini 4 hydrogen", "gemini-4-hydrogen":
                return Self("Gemini Hydrogen", 1.50, 0.075, 7.50)
            case "gemini helium", "gemini-helium", "gemini 4 helium", "gemini-4-helium":
                return Self("Gemini Helium", 1.50, 0.075, 7.50)
            case "gemini carbon", "gemini-carbon", "gemini 4 carbon", "gemini-4-carbon":
                return Self("Gemini Carbon", 4, 0.20, 20)
            case "claude opus 5.5", "claude-opus-5-5":
                return Self("Claude Opus 5.5", 4, 0.20, 20, write: 5)
            case "claude sonnet 5.5", "claude-sonnet-5-5":
                return Self("Claude Sonnet 5.5", 2, 0.10, 10, write: 2.50)
            default:
                return nil
            }
        }
    }
}
