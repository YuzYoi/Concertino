import Foundation

public enum RouteTarget: String, CaseIterable, Sendable {
    case cloudflare = "Cloudflare", google = "Google", chatgpt = "ChatGPT", github = "GitHub"

    public var reference: Self { self == .cloudflare ? .google : .cloudflare }

    var probe: (url: String, expected: Int) {
        switch self {
        case .cloudflare: ("https://cp.cloudflare.com/generate_204", 204)
        case .google: ("https://www.gstatic.com/generate_204", 204)
        case .chatgpt: ("https://chatgpt.com/robots.txt", 200)
        case .github: ("https://github.com/robots.txt", 200)
        }
    }
}

public struct RouteSelector: Hashable, Sendable {
    public let name: String
    public let selected: String
    public let routes: [String]

    /// Sample across the list, which is often grouped by region. Do not silently test a whole subscription.
    public var shortlist: [String] { shortlist(pass: 0) }

    // Walk four interleaved lanes on later passes. A long subscription gets
    // coverage across regions without probing every node on each wake-up.
    public func shortlist(pass: Int) -> [String] {
        let choices = routes.filter { $0 != selected }
        if choices.count <= 4 { return choices }
        if pass <= 0 { return (0..<4).map { choices[$0 * (choices.count - 1) / 3] } }
        let offset = (pass - 1) % choices.count
        return (0..<4).map { choices[($0 * choices.count / 4 + offset) % choices.count] }
    }

    public func selecting(_ route: String) -> Self {
        Self(name: name, selected: route, routes: routes)
    }
}

public protocol RouteController: Sendable {
    func selectors() async throws -> [RouteSelector]
    func delay(route: String, target: RouteTarget) async -> Int?
    func select(_ route: String, in group: String) async throws
}

public struct RouteComparison: Sendable {
    public enum Outcome: Equatable, Sendable {
        case incomplete, unreachable, similar, keep, variable, referenceSlower, trial
    }

    public struct Round: Sendable {
        public let current, candidate: Int?
        var reversed: Self { Self(current: candidate, candidate: current) }
    }

    public let group: RouteSelector
    public let candidate: String
    public let target: RouteTarget
    public let measuredAt: Date
    public let rounds: [Round]

    public let referenceRounds: [Round]
    public static let primaryCount = 9
    public static let referenceCount = 5
    public static let pairCount = primaryCount + referenceCount

    public struct Comparison: Sendable {
        public let current, candidate: LatencySeries
        public let wins: Int
        let gain, noise, lowerQuartile: Int?
        let complete: Bool
        let sharedFailure: Bool
        private let pairedStall: Bool

        init(_ pairs: [Round], count: Int) {
            current = LatencySeries(pairs.map(\.current))
            candidate = LatencySeries(pairs.map(\.candidate))
            let gains = pairs.compactMap { pair -> Int? in
                guard let a = pair.current, let b = pair.candidate, (1...3500).contains(a), (1...3500).contains(b)
                else { return nil }
                return a - b
            }
            complete = pairs.count == count && gains.count == count
            sharedFailure = pairs.count >= 2 && current.sorted.isEmpty && candidate.sorted.isEmpty
            // Maxima alone miss a stall when the other route had an unrelated
            // spike at a different time. Compare each simultaneous pair too.
            pairedStall = pairs.contains { pair in
                guard let a = pair.current, let b = pair.candidate,
                      (1...3500).contains(a), (1...3500).contains(b) else { return false }
                return b - a > max(40, a / 5)
            }
            wins = gains.filter { $0 > 0 }.count
            let ordered = gains.sorted()
            lowerQuartile = ordered.isEmpty ? nil : ordered[(ordered.count - 1) / 4]
            let center = LatencySeries.middle(ordered)
            gain = center
            noise = center.flatMap { mid in LatencySeries.middle(gains.map { abs($0 - mid) }.sorted()) }
        }

        public var tailWorse: Bool {
            guard let baseline = current.sorted.last, let worst = candidate.sorted.last else { return true }
            // A single bad stall matters for interactive use even when the median is low.
            return pairedStall || worst > baseline + max(40, baseline / 5)
        }
    }

    public var primary: Comparison { Comparison(rounds, count: Self.primaryCount) }
    public var reference: Comparison { Comparison(referenceRounds, count: Self.referenceCount) }
    public var currentMedian: Int? { primary.current.median }
    public var candidateMedian: Int? { primary.candidate.median }

    public var requiredGain: Int? {
        currentMedian.map { Self.threshold(for: $0) }
    }

    private static func threshold(for baseline: Int) -> Int {
        max(50, Int(ceil(Double(baseline) * 0.20)))
    }

    public var outcome: Outcome {
        let main = primary, check = reference
        if main.sharedFailure || check.sharedFailure { return .unreachable }
        guard main.complete, check.complete, let before = main.current.median, let after = main.candidate.median,
              let paired = main.gain, let noise = main.noise, let baseline = check.current.median,
              let control = check.candidate.median, let controlGain = check.gain else { return .incomplete }
        let threshold = Self.threshold(for: before)
        if after - before >= threshold { return .keep }
        guard before - after >= threshold, paired >= threshold else { return .similar }
        // A fast middle sample can hide a long tail of near-ties. Require
        // seven of the nine pairs to clear at least half the target gain.
        guard main.wins >= 8, (main.lowerQuartile ?? 0) * 2 >= threshold, paired >= noise * 3,
              !main.tailWorse, sustainedGain(threshold) else { return .variable }
        let tolerance = max(30, baseline / 5)
        guard max(control - baseline, -controlGain) < tolerance,
              let floor = check.lowerQuartile, floor > -tolerance, !check.tailWorse else { return .referenceSlower }
        return .trial
    }

    // Do not let a burst of fast samples hide a reversal at the beginning,
    // middle or end. Every third must have a majority of meaningful wins.
    private func sustainedGain(_ threshold: Int) -> Bool {
        guard rounds.count == Self.primaryCount else { return false }
        return stride(from: 0, to: rounds.count, by: 3).allSatisfy { index in
            rounds[index...].prefix(3).filter { pair in
                guard let a = pair.current, let b = pair.candidate else { return false }
                return (a - b) * 2 >= max(threshold, Self.threshold(for: a))
            }.count >= 2
        }
    }

    /// Both windows must independently qualify. Compare the candidate's
    /// upper quartile with the original's lower quartile across both windows.
    /// A step change in the whole link requires a new baseline.
    public func confirms(_ first: Self) -> Bool {
        guard first.group == group, first.candidate == candidate, first.target == target,
              first.outcome == .trial, outcome == .trial else { return false }
        let a = first.primary, b = primary
        let lower = (Self.primaryCount - 1) / 4
        let upper = Self.primaryCount - 1 - lower
        let baseline = min(a.current.sorted[lower], b.current.sorted[lower])
        let slower = max(a.candidate.sorted[upper], b.candidate.sorted[upper])
        return (baseline - slower) * 2 >= Self.threshold(for: baseline)
    }

    public func isFresh(at date: Date) -> Bool {
        (0..<120).contains(date.timeIntervalSince(measuredAt))
    }

    public enum Failure: Error { case changed, insufficient, notConfirmed }

    /// Screen at most four alternatives. These readings are discarded before confirmation
    /// so a lucky result cannot qualify the winner for a switch.
    public static func shortlistWinner(using controller: any RouteController, group: RouteSelector,
                                       target: RouteTarget, pass: Int = 0) async throws -> String {
        guard try await controller.selectors().contains(group) else { throw Failure.changed }
        let candidates = group.shortlist(pass: pass)
        guard candidates.count > 1 else {
            guard let only = candidates.first else { throw Failure.insufficient }
            return only
        }
        let start = ContinuousClock.now
        var best: (name: String, score: Int)?
        for offset in stride(from: 0, to: candidates.count, by: 2) {
            try Task.checkCancellation()
            guard start.duration(to: .now) < .seconds(12) else { throw Failure.insufficient }
            let first = candidates[offset]
            let second = offset + 1 < candidates.count ? candidates[offset + 1] : nil
            @Sendable func score(_ route: String?) async -> Int? {
                guard let route, !Task.isCancelled, let a = await controller.delay(route: route, target: target),
                      !Task.isCancelled, let b = await controller.delay(route: route, target: target.reference),
                      !Task.isCancelled, let c = await controller.delay(route: route, target: target),
                      [a,b,c].allSatisfy({ (1...3500).contains($0) }) else { return nil }
                return 2 * max(a, c) + b
            }
            async let a = score(first)
            async let b = score(second)
            for (name, value) in [(first, await a), (second, await b)] {
                if let name, let value, value < (best?.score ?? Int.max) { best = (name, value) }
            }
        }
        try Task.checkCancellation()
        guard let best, start.duration(to: .now) < .seconds(12) else { throw Failure.insufficient }
        return best.name
    }

    public static func measure(using controller: any RouteController, group: RouteSelector, candidate: String,
                               target: RouteTarget, progress: @Sendable (Int) async -> Void = { _ in }) async throws -> Self {
        guard group.routes.contains(group.selected), group.routes.contains(candidate), candidate != group.selected,
              try await controller.selectors().contains(group) else { throw Failure.changed }
        let start = ContinuousClock.now
        var pairs: [Round] = [], references: [Round] = []
        // Pair requests in time to minimize bias from a changing link. Interleave
        // a second host throughout the run, including its beginning and end.
        for index in 0..<pairCount {
            try Task.checkCancellation()
            if start.duration(to: .now) >= .seconds(20) { break }
            let control = index % 3 == 0
            let site = control ? target.reference : target
            async let a = controller.delay(route: group.selected, target: site)
            async let b = controller.delay(route: candidate, target: site)
            let pair = await Round(current: a, candidate: b)
            try Task.checkCancellation()
            if start.duration(to: .now) >= .seconds(20) { break }
            if control { references.append(pair) } else { pairs.append(pair) }
            await progress(index + 1)
            let series = control ? references : pairs
            if series.count >= 2 && series.suffix(2).allSatisfy({ $0.current == nil || $0.candidate == nil }) { break }
        }
        guard try await controller.selectors().contains(group) else { throw Failure.changed }
        try Task.checkCancellation()
        return Self(group: group, candidate: candidate, target: target, measuredAt: Date(),
                    rounds: pairs, referenceRounds: references)
    }

    public enum Change: Sendable { case verified(RouteComparison), restored, uncertain }

    /// Invoked for a confirmed comparison or a corroborated automatic decision.
    /// Once the write begins,
    /// UI cancellation must not interrupt verification and restoration.
    public func apply(using controller: any RouteController,
                      stillValid: @escaping @Sendable () -> Bool = { true }) async throws -> Change {
        guard outcome == .trial, isFresh(at: Date()) else { throw Failure.insufficient }
        guard try await controller.selectors().contains(group), isFresh(at: Date()) else { throw Failure.changed }
        try Task.checkCancellation()
        return try await Task.detached(priority: .userInitiated) { () throws -> Change in
            guard stillValid(), isFresh(at: Date()) else { throw Failure.changed }
            let changed = group.selecting(candidate)
            do {
                try await controller.select(candidate, in: group.name)
                let verification = try await Self.measure(using: controller, group: changed, candidate: group.selected,
                                                          target: target)
                let check = Self(group: group, candidate: candidate, target: target, measuredAt: verification.measuredAt,
                                 rounds: verification.rounds.map(\.reversed), referenceRounds: verification.referenceRounds.map(\.reversed))
                if stillValid(), check.confirms(self) { return .verified(check) }
            } catch {
                // A timed-out write can still have reached the controller.
            }
            do {
                try await restore(using: controller)
                return .restored
            } catch { return .uncertain }
        }.value
    }

    /// Do not overwrite a later manual selection or a replaced policy group.
    public func restore(using controller: any RouteController) async throws {
        let selectors = try await controller.selectors()
        if selectors.contains(group) { return }
        guard selectors.contains(group.selecting(candidate)) else { throw Failure.changed }
        try await controller.select(group.selected, in: group.name)
        guard try await controller.selectors().contains(group) else { throw Failure.notConfirmed }
    }
}
