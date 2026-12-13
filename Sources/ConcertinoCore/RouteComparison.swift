import Foundation

public enum RouteTarget: String, CaseIterable, Sendable {
    case cloudflare = "Cloudflare", google = "Google", chatgpt = "ChatGPT", github = "GitHub"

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

    func selecting(_ route: String) -> Self {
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
        case incomplete, similar, keep, trial
    }

    public struct Round: Sendable {
        public let current, candidate: Int?
    }

    public let group: RouteSelector
    public let candidate: String
    public let target: RouteTarget
    public let measuredAt: Date
    public let rounds: [Round]

    public var currentMedian: Int? { median(rounds.compactMap(\.current)) }
    public var candidateMedian: Int? { median(rounds.compactMap(\.candidate)) }
    private func median(_ times: [Int]) -> Int? {
        guard times.count == rounds.count, !times.isEmpty else { return nil }
        return times.sorted()[times.count / 2]
    }

    // Each pair must improve. A single fast outlier or failed request cannot authorize a switch.
    public var outcome: Outcome {
        guard rounds.count == 3, let before = currentMedian, let after = candidateMedian,
              rounds.allSatisfy({ ($0.current ?? 0) > 0 && ($0.candidate ?? 0) > 0 })
        else { return .incomplete }
        let savings = rounds.compactMap { pair -> Int? in
            guard let a = pair.current, let b = pair.candidate else { return nil }
            return a - b
        }
        let threshold = max(50, Int(ceil(Double(before) * 0.20)))
        if savings.allSatisfy({ $0 > 0 }), savings.sorted()[1] >= threshold, before - after >= threshold { return .trial }
        return after - before >= threshold ? .keep : .similar
    }

    public func isFresh(at date: Date) -> Bool {
        (0..<120).contains(date.timeIntervalSince(measuredAt))
    }

    public enum Failure: Error { case changed, insufficient, notConfirmed }

    public static func measure(using controller: any RouteController, group: RouteSelector, candidate: String,
                               target: RouteTarget, progress: @Sendable (Int) async -> Void = { _ in }) async throws -> Self {
        guard group.routes.contains(group.selected), group.routes.contains(candidate), candidate != group.selected,
              try await controller.selectors().contains(group) else { throw Failure.changed }
        var pairs: [Round] = []
        for index in 0..<3 {
            let first = index == 1 ? candidate : group.selected
            let second = index == 1 ? group.selected : candidate
            try Task.checkCancellation()
            let a = await controller.delay(route: first, target: target)
            try Task.checkCancellation()
            let b = await controller.delay(route: second, target: target)
            try Task.checkCancellation()
            pairs.append(index == 1 ? Round(current: b, candidate: a) : Round(current: a, candidate: b))
            await progress(index + 1)
        }
        guard try await controller.selectors().contains(group) else { throw Failure.changed }
        try Task.checkCancellation()
        return Self(group: group, candidate: candidate, target: target, measuredAt: Date(), rounds: pairs)
    }

    public enum Change: Sendable { case verified(RouteComparison), restored, uncertain }

    /// Invoked only after the user confirms this exact comparison. Once the write begins,
    /// UI cancellation must not interrupt verification and restoration.
    public func apply(using controller: any RouteController) async throws -> Change {
        guard outcome == .trial, isFresh(at: Date()) else { throw Failure.insufficient }
        guard try await controller.selectors().contains(group), isFresh(at: Date()) else { throw Failure.changed }
        try Task.checkCancellation()
        return await Task.detached(priority: .userInitiated) {
            let changed = group.selecting(candidate)
            do {
                try await controller.select(candidate, in: group.name)
                let verification = try await Self.measure(using: controller, group: changed, candidate: group.selected,
                                                          target: target)
                let check = Self(group: group, candidate: candidate, target: target, measuredAt: verification.measuredAt,
                                 rounds: verification.rounds.map { Round(current: $0.candidate, candidate: $0.current) })
                if check.outcome == .trial { return Change.verified(check) }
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
