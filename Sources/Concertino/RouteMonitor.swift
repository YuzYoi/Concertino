import Foundation
import ConcertinoCore

/// Evidence belongs to one running advisor. Nothing survives an app launch.
/// Wall time is used only for labels and expiring results. Cooldowns use monotonic time.
struct RouteMonitor {
    struct Timing {
        var interval: TimeInterval = 300
        var confirmation: TimeInterval = 30
        var cooldown: TimeInterval = 900
    }
    let timing: Timing
    private var observation: (result: RouteComparison, ended: ContinuousClock.Instant)?
    private var lockedUntil: ContinuousClock.Instant?
    private(set) var pass = 0
    private var misses = 0

    var contender: String? { observation?.result.candidate }
    var retryInterval: TimeInterval {
        if observation != nil { return timing.confirmation }
        return timing.interval * Double(1 << min(2, max(0, misses - 1)))
    }

    init(timing: Timing = Timing()) { self.timing = timing }

    mutating func reset() {
        observation = nil
        pass = 0
        misses = 0
    }

    mutating func missed() {
        observation = nil
        misses = min(3, misses + 1)
        pass &+= 1
    }

    mutating func hold(at now: ContinuousClock.Instant = .now) {
        reset()
        lockedUntil = now.advanced(by: .seconds(timing.cooldown))
    }

    func coolingDown(at now: ContinuousClock.Instant = .now) -> Bool {
        lockedUntil.map { $0 > now } ?? false
    }

    /// Only a *second*, independent run on the same pair can authorize a write.
    /// A user clicking Check now repeatedly cannot skip the observation period.
    mutating func consider(_ result: RouteComparison, started: ContinuousClock.Instant,
                           ended: ContinuousClock.Instant = .now, date: Date = Date()) -> Bool {
        if result.outcome == .incomplete || result.outcome == .unreachable {
            missed()
            return false
        }
        pass &+= 1
        misses = 0
        guard result.outcome == .trial, result.isFresh(at: date), !coolingDown(at: started) else {
            observation = nil
            return false
        }
        if let first = observation, first.result.group == result.group, first.result.target == result.target,
           first.result.candidate == result.candidate, first.result.isFresh(at: date),
           first.ended.duration(to: ended) < .seconds(120) {
            guard first.ended.duration(to: started) >= .seconds(timing.confirmation),
                  result.measuredAt > first.result.measuredAt else { return false }
            guard result.confirms(first.result) else {
                observation = (result, ended)
                return false
            }
            observation = nil
            return true
        }
        observation = (result, ended)
        return false
    }
}
