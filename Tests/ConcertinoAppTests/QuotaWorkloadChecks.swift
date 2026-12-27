import Foundation
@testable import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

extension EnsembleChecks {
    static func workloadCalibration() throws {
        let now = Date(timeIntervalSinceReferenceDate: 790_000_000)
        let neon = "Gemini Neon (High)"
        func request(_ offset: Int, input: Int = 0, cached: Int = 0, output: Int = 0,
                     model: String? = "Gemini Neon") -> UsageEvent {
            UsageEvent(date: now.addingTimeInterval(Double(offset)), tokens: input + cached + output,
                       requestID: nil, inputTokens: input, cachedTokens: cached, outputTokens: output, model: model)
        }
        // All samples end exactly on a reading. The event at the initial
        // boundary contributes to the reference mix, never to the first drop.
        func replay(_ context: [UsageEvent], requests: [UsageEvent], minutes: Int = 10_080,
                    agent: Agent = .antigravity, lag: Bool = false, gap: Bool = false,
                    changePlan: Bool = false) -> EnsembleBudget {
            var profile = Profile()
            profile.available = true
            profile.quotaLeadIn = context
            profile.events = requests
            if gap { profile.markIncompleteUsage(from: now.addingTimeInterval(-200), through: now) }
            var library = Library(refreshed: now)
            library.profiles[agent] = profile
            var calibration = EnsembleCalibration()
            let group = agent == .antigravity ? "Gemini" : ""
            for step in 0...requests.count {
                let time = now.addingTimeInterval(Double(step - requests.count) * 60)
                let measured = Quota(minutes: minutes, usedPercent: Double(step * 2), resets: now.addingTimeInterval(1),
                                     observed: time, group: group, source: agent.name)
                calibration.record([measured], for: agent, in: library, at: now)
            }
            let reset = now.addingTimeInterval(60)
            var reading = Quota(minutes: minutes, usedPercent: 0, resets: reset.addingTimeInterval(Double(minutes * 60)),
                                observed: reset, group: group, source: agent.name)
            if changePlan { reading.planName = "Different plan" }
            library.refreshed = lag ? now : reset
            calibration.record([reading], for: agent, in: library, at: reset)
            return calibration.budget([reading], for: agent, cached: false, at: reset)
        }
        for agent in [Agent.codex, .antigravity] {
            let model = agent == .codex ? "GPT-6.3 Astra" : neon
            for scale in [1, 47] {
                let cold = [-120, -60, 0].map { request($0, input: 2_000 * scale, model: model) }
                let recent = [request(-180, cached: 820_000 * scale, model: model)]
                // Per 2 points, 2k fresh. Recent mix costs the same as
                // 6k fresh + 820k cache reads at 5% of fresh.
                let expected = Int((100_000.0 * Double(scale) * 826 / 47).rounded())
                for minutes in [300, 10_080] {
                    for lag in [true, false] {
                        let value = replay(recent, requests: cold, minutes: minutes, agent: agent, lag: lag)
                        try expect(value.basedOnWorkload && value.referenceTokens == expected && value.tokens == nil,
                                   "Apply relative mix and scale, including immediately after reset")
                        let wire = try JSONDecoder().decode(EnsembleBudget.self, from: JSONEncoder().encode(value))
                        try expect(wire.displayTokens == nil && wire.projection?.tokens == expected,
                                   "Share the projection for comparison without marking it as measured")
                    }
                }
                try expect(replay([], requests: cold, agent: agent).tokens == 100_000 * scale,
                           "Do not disturb a directly measured flat rate")
                try expect(replay(recent, requests: cold, agent: agent, changePlan: true).displayTokens == nil,
                           "Never import an estimate into another plan")
            }
        }

        let mixed = [request(-120, input: 2_000), request(-60, cached: 40_000), request(0, output: 400)]
        let result = replay([], requests: mixed)
        try expect(result.basedOnWorkload && result.displayTokens == 706_667,
                   "Equal work across input, cache and output should not look like volatile capacity")
        let otherPool = [request(-300, output: 1_000_000, model: "Claude Sonnet 5.5")]
        try expect(replay(otherPool, requests: mixed) == result, "Other pools cannot shift the target mix")
        let cheaper = [request(-300, input: 6_000, model: "Gemini Helium")]
        try expect(replay(cheaper, requests: mixed).displayTokens == 537_778,
                   "Account for different models in the same pool")
        let unknown = [request(-300, input: 300_000, model: nil)]
        try expect(replay(unknown, requests: mixed).displayTokens == nil, "Do not assign unclassified activity")
        try expect(replay([], requests: mixed, gap: true).displayTokens == nil, "Do not learn across missing data")
        var invalid = mixed
        invalid[1] = UsageEvent(date: mixed[1].date, tokens: 40_000, requestID: nil, inputTokens: 1,
                                cachedTokens: 40_000, outputTokens: 0, model: neon)
        try expect(replay([], requests: invalid).displayTokens == nil, "Never normalize inconsistent counters")
        let flat = (-4...0).map { request($0 * 60, input: 2_000) }
        // Earlier usage contradicts the raw full projection but the five
        // matched intervals disprove extrapolation from the old cache mix.
        try expect(replay([request(-400, cached: 800_000)], requests: flat).displayTokens == nil,
                   "Reject a correction that performs worse in rolling holdouts")
    }
}
