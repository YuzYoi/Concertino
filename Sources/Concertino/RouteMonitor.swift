import Foundation
import ConcertinoCore

/// Only fresh observations from this session can authorize a switch.
/// Wall time is used only for labels and expiring results. Cooldowns use monotonic time.
struct RouteMonitor {
    struct Timing {
        var interval: TimeInterval = 300
        var confirmation: TimeInterval = 30
        var cooldown: TimeInterval = 900
        var heartbeat: TimeInterval = 30
    }
    let timing: Timing
    private var observation: (result: RouteComparison, ended: ContinuousClock.Instant)?
    private var lockedUntil: ContinuousClock.Instant?
    private var rescueLockedUntil: ContinuousClock.Instant?
    private(set) var pass = 0
    private var misses = 0

    var contender: String? { observation?.result.candidate }
    var previous: RouteComparison? { observation?.result }
    // A sustained common outage should not cause full scans twice a minute.
    var alarmInterval: TimeInterval { timing.heartbeat * Double(1 << min(2, max(0, misses - 1))) }
    private func confirmationDelay(_ result: RouteComparison) -> TimeInterval {
        result.outcome == .failover ? min(5, timing.confirmation) : timing.confirmation
    }
    var retryInterval: TimeInterval {
        if let observation { return confirmationDelay(observation.result) }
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

    mutating func declined() {
        observation = nil
        misses = 0
        pass &+= 1
    }

    mutating func hold(at now: ContinuousClock.Instant = .now, rescue: Bool = false, remaining: TimeInterval? = nil) {
        reset()
        lockedUntil = now.advanced(by: .seconds(min(timing.cooldown, remaining ?? timing.cooldown)))
        if rescue { rescueLockedUntil = now.advanced(by: .seconds(min(60, timing.cooldown))) }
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
        let emergency = result.outcome == .failover
        let blocked = emergency ? (rescueLockedUntil.map { $0 > started } ?? false) : coolingDown(at: started)
        guard (emergency || result.outcome == .trial), result.isFresh(at: date), !blocked else {
            observation = nil
            return false
        }
        if let first = observation, first.result.group == result.group, first.result.target == result.target,
           first.result.candidate == result.candidate, first.result.outcome == result.outcome, first.result.isFresh(at: date),
           first.ended.duration(to: ended) < .seconds(120) {
            guard first.ended.duration(to: started) >= .seconds(confirmationDelay(result)),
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
