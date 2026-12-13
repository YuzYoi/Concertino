import Foundation

/// Millisecond samples, including failed attempts. A missing observation is never a zero.
public struct LatencySeries: Sendable {
    public let samples: [Int?]
    public let sorted: [Int]
    public let median: Int?
    public let deviation: Int?
    public var failures: Int { samples.count - sorted.count }

    init(_ values: [Int?]) {
        samples = values.map { value in value.flatMap { (0...120_000).contains($0) ? $0 : nil } }
        let numbers = samples.compactMap { $0 }.sorted()
        sorted = numbers
        let center = Self.middle(numbers)
        median = center
        deviation = center.flatMap { mid in Self.middle(numbers.map { abs($0 - mid) }.sorted()) }
    }

    static func middle(_ sorted: [Int]) -> Int? {
        guard !sorted.isEmpty else { return nil }
        let mid = sorted.count / 2
        guard sorted.count.isMultiple(of: 2) else { return sorted[mid] }
        return Int((Double(sorted[mid - 1] + sorted[mid]) / 2).rounded())
    }
}
