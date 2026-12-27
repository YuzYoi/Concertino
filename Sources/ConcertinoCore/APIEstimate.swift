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
    public private(set) var unlabeledTokens: Int?
    public struct Retained: Codable, Sendable {
        public fileprivate(set) var tokens = 0
        public fileprivate(set) var dollars: Double?
    }
    public private(set) var retained: Retained?
    private var byModel: [String: Line] = [:]
    // Consecutive requests usually share a model. Don't serialize this lookup hint.
    private var lastModel: (raw: String, edition: APIPriceCatalog.Edition, timeline: APIPriceCatalog.Timeline)?
    private enum CodingKeys: String, CodingKey {
        case pricedRequests, unpricedRequests, unpricedTokens, unknownModelTokens, unlabeledTokens, byModel, retained
    }

    private mutating func timeline(for model: String, in catalog: APIPriceCatalog) -> APIPriceCatalog.Timeline? {
        if let lastModel, lastModel.raw == model, lastModel.edition == catalog.edition { return lastModel.timeline }
        guard let result = catalog.timeline(for: model) else { return nil }
        lastModel = (model, catalog.edition, result)
        return result
    }

    public var lines: [Line] {
        byModel.values.sorted { $0.dollars == $1.dollars ? $0.id < $1.id : $0.dollars > $1.dollars }
    }
    public var dollars: Double? {
        guard pricedRequests > 0 else { return nil }
        return byModel.values.reduce(0) { $0 + $1.dollars }
    }

    mutating func addRetained(_ event: UsageEvent, prices: APIPriceCatalog) {
        var part = retained ?? Retained()
        part.tokens += event.tokens
        if let amount = add(event, prices: prices) { part.dollars = (part.dollars ?? 0) + amount }
        retained = part
    }

    @discardableResult
    mutating func add(_ event: UsageEvent, prices: APIPriceCatalog = .bundled) -> Double? {
        guard event.tokens > 0 else { return nil }
        let write = event.cacheWriteTokens ?? 0
        let model = event.model.flatMap { timeline(for: $0, in: prices) }
        let matched = model?.rate(at: event.date)
        guard let model, let rate = matched, let input = event.inputTokens, (0...event.tokens).contains(input),
              let read = event.cachedTokens, (0...(event.tokens - input)).contains(read),
              let output = event.outputTokens, output == event.tokens - input - read,
              (0...input).contains(write) else {
            unpricedRequests += 1
            unpricedTokens += event.tokens
            if matched == nil {
                unknownModelTokens += event.tokens
                if event.model?.isEmpty != false { unlabeledTokens = (unlabeledTokens ?? 0) + event.tokens }
            }
            return nil
        }

        // The long-context threshold is per prompt, including cache hits. It is
        // not applied to a total across multiple calls, or to generated tokens.
        let tier = rate.long.flatMap { input + read > $0.above ? $0.prices : nil } ?? rate.standard
        let prompt = Double(input - write) * tier.input + Double(read) * tier.read + Double(write) * tier.write
        let cost = (prompt + Double(output) * tier.output) / 1_000_000
        var line = byModel[model.name] ?? Line(id: model.name)
        line.tokens += event.tokens
        line.dollars += cost
        byModel[model.name] = line
        pricedRequests += 1
        return cost
    }
}
