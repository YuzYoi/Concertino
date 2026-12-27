import Foundation

/// Features for comparing the mix of *two* sets of requests. No monetary
/// amount or subscription capacity is inferred here. Use the same bundled
/// relative weights on both sides, independent of live price updates.
public struct TokenWorkload: Sendable {
    public private(set) var tokens = 0.0
    private var known = 0.0
    private var weighted = 0.0
    private var last: (name: String, prices: APIPriceCatalog.Prices?)?

    public init() {}

    public mutating func add(_ event: UsageEvent) {
        guard event.tokens > 0 else { return }
        tokens += Double(event.tokens)
        guard let model = event.model, !model.isEmpty,
              let input = event.inputTokens, (0...event.tokens).contains(input),
              let read = event.cachedTokens, (0...(event.tokens - input)).contains(read),
              let output = event.outputTokens, output == event.tokens - input - read else { return }
        let write = event.cacheWriteTokens ?? 0
        if last?.name != model {
            last = (model, APIPriceCatalog.bundled.timeline(for: model)?.rows.last?.rate.standard)
        }
        guard let prices = last?.prices, (0...input).contains(write) else { return }
        let work = Double(input - write) * prices.input + Double(write) * prices.write
            + Double(read) * prices.read + Double(output) * prices.output
        guard work > 0, work.isFinite else { return }
        known += Double(event.tokens)
        weighted += work
    }

    /// Require complete composition for a matched interval. A longer
    /// reference mix can tolerate a small unclassified tail.
    public func unitsPerToken(since start: Self? = nil) -> Double? {
        let count = known - (start?.known ?? 0)
        let all = tokens - (start?.tokens ?? 0)
        let units = weighted - (start?.weighted ?? 0)
        guard count > 0, count >= all * (start == nil ? 0.95 : 1),
              units.isFinite, units > 0 else { return nil }
        return units / count
    }
}
