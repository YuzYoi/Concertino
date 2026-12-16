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

    /// A bounded batch, with separate slots for exploration and known good routes.
    public var shortlist: [String] { shortlist(pass: 0) }

    public func shortlist(pass: Int, preferred: [String] = []) -> [String] {
        let choices = routes.filter { $0 != selected }
        let count = choices.count
        let limit = count <= 8 ? 4 : min(16, max(8, Int(ceil(sqrt(Double(count)) * 2))))
        if count <= limit { return choices }
        // Move each lane forward one position per pass. Even if preferences
        // change every time, all entries get a turn within ceil(count / lanes).
        let lanes = limit > 4 ? limit - 2 : limit
        let offset = max(0, pass) % count
        var batch = (0..<lanes).map { choices[(($0 * count + lanes - 1) / lanes + offset) % count] }
        if batch.count < limit {
            for route in preferred.prefix(2) where choices.contains(route) && !batch.contains(route) {
                batch.append(route)
            }
            for index in 0..<count {
                if batch.count == limit { break }
                let route = choices[(index + offset + 1) % count]
                if !batch.contains(route) { batch.append(route) }
            }
        }
        return batch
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
        case incomplete, unreachable, similar, keep, variable, referenceSlower, trial, failover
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
        max(12, (baseline + 4) / 5)
    }

    public var outcome: Outcome {
        let main = primary, check = reference
        if main.sharedFailure || check.sharedFailure { return .unreachable }
        // A missing time is never a very large delay. Only a complete
        // asymmetric outage on BOTH sites can bypass the latency comparison.
        if Self.outage(rounds) && Self.outage(referenceRounds) { return .failover }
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
        let tolerance = max(15, baseline / 5)
        guard max(control - baseline, -controlGain) < tolerance,
              let floor = check.lowerQuartile, floor > -tolerance, !check.tailWorse else { return .referenceSlower }
        return .trial
    }

    private static func outage(_ pairs: [Round]) -> Bool {
        pairs.count >= 2 && pairs.allSatisfy {
            $0.current == nil && (1...3500).contains($0.candidate ?? 0)
        }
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
        guard first.group == group, first.candidate == candidate, first.target == target else { return false }
        if outcome == .failover { return first.outcome == .failover }
        guard first.outcome == .trial, outcome == .trial else { return false }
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

    public struct Screen: Equatable, Sendable {
        public let name: String
        /// Lower is better. Nil is a failed probe, never a cancelled probe.
        public let score: Int?
        public init(name: String, score: Int?) { self.name = name; self.score = score }
    }

    /// A caller that does not have historical scores can use live readings only.
    public static func shortlistWinner(using controller: any RouteController, group: RouteSelector,
                                       target: RouteTarget, pass: Int = 0) async throws -> String {
        let candidates = group.shortlist(pass: pass)
        if candidates.count <= 1 {
            guard try await controller.selectors().contains(group) else { throw Failure.changed }
            guard let only = candidates.first else { throw Failure.insufficient }
            return only
        }
        let batch = try await screen(using: controller, group: group, target: target, pass: pass, preferred: [])
        guard let best = batch.min(by: { ($0.score ?? .max) < ($1.score ?? .max) }),
              best.score != nil else { throw Failure.insufficient }
        return best.name
    }

    /// Screen four routes concurrently at most, then compare the winner with
    /// new samples. Keep completed results if a slow batch exhausts the budget.
    public static func screen(using controller: any RouteController, group: RouteSelector,
                              target: RouteTarget, pass: Int, preferred: [String]) async throws -> [Screen] {
        guard try await controller.selectors().contains(group) else { throw Failure.changed }
        let candidates = group.shortlist(pass: pass, preferred: preferred)
        let start = ContinuousClock.now
        @Sendable func probe(_ name: String) async -> Screen {
            guard !Task.isCancelled, let a = await controller.delay(route: name, target: target),
                  !Task.isCancelled, let b = await controller.delay(route: name, target: target.reference),
                  !Task.isCancelled, let c = await controller.delay(route: name, target: target),
                  [a, b, c].allSatisfy({ (1...3500).contains($0) }) else { return Screen(name: name, score: nil) }
            return Screen(name: name, score: 2 * max(a, c) + b)
        }
        return try await withThrowingTaskGroup(of: (Int, Screen).self) { tasks in
            var next = 0
            var results = Array<Screen?>(repeating: nil, count: candidates.count)
            while next < min(4, candidates.count) {
                let i = next
                tasks.addTask { (i, await probe(candidates[i])) }
                next += 1
            }
            while let (index, result) = try await tasks.next() {
                try Task.checkCancellation()
                guard start.duration(to: .now) < .seconds(12) else { tasks.cancelAll(); break }
                results[index] = result
                if next < candidates.count {
                    let i = next
                    tasks.addTask { (i, await probe(candidates[i])) }
                    next += 1
                }
            }
            try Task.checkCancellation()
            return results.compactMap { $0 }
        }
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
            if series.count >= 2 && series.suffix(2).allSatisfy({ $0.current == nil || $0.candidate == nil }) {
                // The first three probes visit reference, primary, primary.
                // Allow the fourth to distinguish a dead route from a bad site.
                if index == 2 && (Self.outage(pairs) || Self.outage(pairs.map(\.reversed))) { continue }
                break
            }
        }
        guard try await controller.selectors().contains(group) else { throw Failure.changed }
        try Task.checkCancellation()
        return Self(group: group, candidate: candidate, target: target, measuredAt: Date(),
                    rounds: pairs, referenceRounds: references)
    }

    public enum Change: Sendable { case verified(RouteComparison), backup, restored, uncertain }

    private func reachable(_ route: String, using controller: any RouteController) async -> Bool {
        for site in [target, target.reference] {
            guard let ms = await controller.delay(route: route, target: site), (1...3500).contains(ms) else { return false }
        }
        return true
    }

    /// Invoked for a confirmed comparison or a corroborated automatic decision.
    /// Once the write begins, UI cancellation must not interrupt verification and restoration.
    public func apply(using controller: any RouteController, confirming first: Self? = nil,
                      stillValid: @escaping @Sendable () -> Bool = { true }) async throws -> Change {
        let emergency = outcome == .failover
        guard emergency || outcome == .trial, isFresh(at: Date()) else { throw Failure.insufficient }
        if emergency {
            guard let first, first.measuredAt < measuredAt, first.isFresh(at: Date()), confirms(first)
            else { throw Failure.notConfirmed }
        }
        guard try await controller.selectors().contains(group), isFresh(at: Date()) else { throw Failure.changed }
        try Task.checkCancellation()
        return try await Task.detached(priority: .userInitiated) { () throws -> Change in
            guard stillValid(), isFresh(at: Date()) else { throw Failure.changed }
            let changed = group.selecting(candidate)
            if emergency {
                // A timed-out PUT may have succeeded. Verify the selection and
                // the backup directly, without waiting on another dead route.
                try? await controller.select(candidate, in: group.name)
                guard let catalog = try? await controller.selectors() else { return .uncertain }
                if catalog.contains(group) { return .restored }
                guard catalog.contains(changed) else { return .uncertain }
                if await reachable(candidate, using: controller), await reachable(candidate, using: controller),
                   stillValid(), (try? await controller.selectors().contains(changed)) == true { return .backup }
                // Never intentionally send traffic back to a still-dead node.
                guard await reachable(group.selected, using: controller) else { return .uncertain }
                do { try await restore(using: controller); return .restored }
                catch { return .uncertain }
            }
            do {
                try await controller.select(candidate, in: group.name)
                let verification = try await Self.measure(using: controller, group: changed, candidate: group.selected,
                                                          target: target)
                let check = Self(group: group, candidate: candidate, target: target, measuredAt: verification.measuredAt,
                                 rounds: verification.rounds.map(\.reversed), referenceRounds: verification.referenceRounds.map(\.reversed))
                if stillValid(), check.outcome == .failover { return .backup }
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
