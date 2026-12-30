import SwiftUI
import ConcertinoCore

extension Quota {
    // Freshness belongs to a single window. The five-hour reading can be
    // stale while the weekly reading from the same report is still useful.
    func isLastKnown(at now: Date, cached: Bool) -> Bool {
        cached || observed > now || now.timeIntervalSince(observed) > (minutes == 10_080 ? 3600 : 900)
    }
}

/// Small, in-memory samples from the normal refresh path. A repaint or cached
/// startup preview must never advance the trend or trigger a provider request.
struct QuotaTrends {
    private struct Window: Hashable {
        let minutes: Int
        let group: String

        init(_ quota: Quota) {
            minutes = quota.minutes
            group = quota.group
        }
    }

    private var samples: [Agent: [Window: [Quota]]] = [:]

    static func span(_ minutes: Int) -> TimeInterval {
        minutes == 300 ? 10 * 60 : 30 * 60
    }

    mutating func record(_ readings: [Quota], for agent: Agent) {
        guard !readings.isEmpty else { samples[agent] = nil; return }
        var windows = samples[agent] ?? [:]
        var latest: Date?
        for q in readings where q.minutes == 300 || q.minutes == 10_080 {
            guard let reset = q.resets, (0...100).contains(q.usedPercent),
                  (0...Double(q.minutes * 60)).contains(reset.timeIntervalSince(q.observed)) else { continue }
            let span = Self.span(q.minutes)
            latest = max(latest ?? q.observed, q.observed)
            let key = Window(q)
            var points = windows[key] ?? []
            if let last = points.last {
                if q.observed < last.observed { continue }
                // Some providers vary reset timestamps by a second or two.
                if q.source != last.source || q.planName != last.planName || q.usedPercent < last.usedPercent ||
                    abs(reset.timeIntervalSince(last.resets ?? .distantPast)) > 5 {
                    points.removeAll(keepingCapacity: true)
                } else if q.observed.timeIntervalSince(last.observed) < 60 {
                    continue
                }
            }
            // Keep the latest sample at or before the cutoff at the front.
            // This bounds memory and makes rendering the same report constant-time.
            if let anchor = points.lastIndex(where: { q.observed.timeIntervalSince($0.observed) >= span }) {
                points.removeFirst(anchor)
            }
            if let first = points.first, q.observed.timeIntervalSince(first.observed) > 2 * span {
                points.removeFirst()
            }
            points.append(q)
            windows[key] = points
        }
        // Partial reports may omit another group or window for a few refreshes.
        if let latest {
            windows = windows.filter { key, points in
                guard let last = points.last else { return false }
                return latest.timeIntervalSince(last.observed) <= 2 * Self.span(key.minutes)
            }
        }
        samples[agent] = windows
    }

    func baseline(for q: Quota, agent: Agent) -> Quota? {
        let span = Self.span(q.minutes)
        guard let first = samples[agent]?[Window(q)]?.first, q.source == first.source, q.planName == first.planName,
              (span...2 * span).contains(q.observed.timeIntervalSince(first.observed)) else { return nil }
        return first
    }
}

enum QuotaForecast: Equatable {
    case refresh, exhausted, unused
    case budget(sustainable: Double)
    case projection(Projection)

    struct Projection: Equatable {
        let average: Double
        let nearTerm: Double
        let sustainable: Double
        let depletion: Date?
        let remainingAtReset: Double
        let provisional: Bool
        let usesSchedule: Bool

        var pace: String {
            if provisional { return "Early estimate" }
            if depletion != nil { return "Fast pace" }
            if remainingAtReset > 25 { return "Plenty left" }
            return "On pace"
        }
    }

    init(_ quota: Quota, at now: Date, cached: Bool, baseline: Quota? = nil, schedule: UsageSchedule? = nil) {
        let weekly = quota.minutes == 10_080
        guard !quota.isLastKnown(at: now, cached: cached),
              weekly || quota.minutes == 300, (0...100).contains(quota.usedPercent),
              let reset = quota.resets, reset > now else { self = .refresh; return }
        let duration = Double(quota.minutes) * 60
        let remaining = reset.timeIntervalSince(quota.observed)
        let elapsed = duration - remaining
        guard elapsed >= 0 else { self = .refresh; return }
        if quota.usedPercent == 100 { self = .exhausted; return }
        if quota.usedPercent == 0 { self = .unused; return }
        let unit = weekly ? 86_400.0 : 3_600.0
        let sustainable = quota.remainingPercent / remaining * unit
        let used = quota.usedPercent
        let elapsedPercent = elapsed * 100 / duration

        // Providers typically report whole percentage points. When both the
        // time and use fit in one step, only the remaining budget is meaningful.
        guard elapsed > 0, max(used, elapsedPercent) > 1 else {
            self = .budget(sustainable: sustainable)
            return
        }

        // Percentages come exclusively from the provider. Reweight the time
        // axis by this agent's observed hours, never by the size of a request.
        let windowStart = reset.addingTimeInterval(-duration)
        let axis = schedule.flatMap { $0.exposure(from: windowStart, to: reset) == nil ? nil : $0 }
        func exposure(_ from: Date, _ to: Date) -> Double {
            axis?.exposure(from: from, to: to) ?? to.timeIntervalSince(from)
        }
        let work = exposure(windowStart, reset)
        let past = exposure(windowStart, quota.observed)
        let future = exposure(quota.observed, reset)
        // An unexpected burst during a normally quiet night isn't evidence
        // that every future active hour will burn quota at that inflated rate.
        let basis = max(past, min(elapsed, work * used / 100))
        let evidence = min(elapsedPercent, 100 * past / work)
        let prior = max(0, 1 - evidence / 5)
        let longRate = (used + prior) / (basis + prior * work / 100)
        var recentRate = longRate
        let lookback = QuotaTrends.span(quota.minutes)
        if let start = baseline, start.minutes == quota.minutes, quota.group == start.group,
           quota.source == start.source, quota.planName == start.planName, let previousReset = start.resets,
           abs(previousReset.timeIntervalSince(reset)) <= 5, start.usedPercent <= used,
           start.usedPercent >= 0, (lookback...2 * lookback).contains(quota.observed.timeIntervalSince(start.observed)),
           reset.timeIntervalSince(start.observed) <= duration + 5 {
            let startDate = max(windowStart, start.observed)
            let span = max(exposure(startDate, quota.observed), quota.observed.timeIntervalSince(startDate) * 0.25)
            let change = used - start.usedPercent
            // A rounded 0 / 1 step on a quiet account should barely move a long forecast.
            let weight = 0.6 * min(1, max(change, longRate * span) / 2)
            recentRate = min(longRate * 6, longRate + weight * (change / span - longRate))
        }
        // A burst can affect the next hour (five-hour window) or three hours
        // (weekly). Beyond that, use the whole-window pace again.
        let horizonEnd = min(reset, quota.observed.addingTimeInterval(6 * lookback))
        let horizon = exposure(quota.observed, horizonEnd)
        let nearUse = recentRate * horizon
        let projectedUse = nearUse + longRate * max(0, future - horizon)
        var depletion: Date?
        var effectiveRate = projectedUse / remaining
        if projectedUse > quota.remainingPercent + 0.000_001 {
            let untilEmpty = quota.remainingPercent <= nearUse
                ? quota.remainingPercent / recentRate
                : horizon + (quota.remainingPercent - nearUse) / longRate
            let end = axis?.date(after: quota.observed, exposure: untilEmpty)
                ?? quota.observed.addingTimeInterval(untilEmpty)
            guard end > quota.observed, end < reset else { self = .budget(sustainable: sustainable); return }
            depletion = end
            effectiveRate = quota.remainingPercent / end.timeIntervalSince(quota.observed)
        }
        if let depletion, depletion <= now { self = .refresh; return }
        // Use the same horizon for the visible pace and the projected outcome.
        self = .projection(Projection(average: effectiveRate * unit, nearTerm: recentRate * unit, sustainable: sustainable,
                                      depletion: depletion, remainingAtReset: max(0, quota.remainingPercent - projectedUse),
                                      provisional: prior > 0, usesSchedule: axis != nil))
    }
}

extension AppLanguage {
    func estimateLabel(_ value: QuotaBudget) -> String {
        if let tokens = value.displayTokens {
            return tokens == 0 ? text("Quota exhausted") : text("About %@", self.tokens(tokens, compact: true))
        }
        if value.percent == 100, value.reason == nil || value.reason == .indexing {
            return text("No usage yet")
        }
        switch value.reason {
        case .unavailable: return text("No quota reported")
        case .stale: return text("Refresh for current quota")
        case .expired: return text("Quota reset · Refresh")
        case .noReset: return text("Reset time unavailable")
        case .indexing: return text("Checking local usage")
        case .missingUsage: return text("No matching local usage")
        case .variable: return text("Usage varies too much to estimate")
        case .recovering: return text("Quota recovering")
        case nil: break
        }
        guard value.percent != nil else { return text("No quota reported") }
        if let minutes = value.minutesToEstimate {
            return text("Estimate in about %@ min", number(minutes))
        }
        return text("Not enough usage this period")
    }
}

struct QuotaOutlook: View {
    @Environment(\.appLanguage) private var lang
    let quota: Quota
    let now: Date
    let outlook: QuotaForecast
    let budget: QuotaBudget

    private var hasEstimate: Bool { (budget.displayTokens ?? 0) > 0 }

    var body: some View {
        if hasEstimate || outlook != .refresh { readings }
    }

    private var readings: some View {
        VStack(spacing: 3) {
            if hasEstimate {
                let estimate = Text(lang.estimateLabel(budget)).foregroundStyle(.primary)
                    .lineLimit(1).minimumScaleFactor(0.85)
                if case .projection(let forecast) = outlook, !forecast.usesSchedule {
                    estimate.help(lang.text(forecast.pace) + " · " + rate(forecast.average))
                } else {
                    estimate
                }
            }
            switch outlook {
            case .refresh:
                EmptyView()
            case let .budget(sustainable):
                Text(verbatim: rate(sustainable, limit: true))
                    .font(.callout).foregroundStyle(.primary)
            case .exhausted:
                Text(lang.text("Quota used up")).foregroundStyle(AppPalette.coral)
            case .unused:
                if !hasEstimate { Text(lang.text("No usage yet")) }
            case .projection(let forecast) where quota.minutes == 10_080 && forecast.provisional && !forecast.usesSchedule:
                Text(verbatim: rate(forecast.sustainable, limit: true))
                    .font(.callout).foregroundStyle(.primary)
            case .projection(let forecast):
                if !hasEstimate && !forecast.usesSchedule {
                    Text(verbatim: lang.text(forecast.pace) + " · " + rate(forecast.average))
                        .foregroundStyle(forecast.provisional || forecast.depletion == nil ? Color.primary : AppPalette.coral)
                }
                if let end = forecast.depletion {
                    let left = Duration.seconds(max(60, end.timeIntervalSince(now))).formatted(
                        .units(allowed: [.days, .hours, .minutes], width: .abbreviated, maximumUnitCount: 1).locale(lang.locale))
                    if forecast.provisional && !forecast.usesSchedule {
                        Text(lang.text("About %@ remaining", left))
                    } else {
                        let warning = lang.text("May run out %@", timestamp(end))
                        ViewThatFits(in: .horizontal) {
                            Text(warning).fixedSize()
                            Text(lang.text("About %@ remaining", left))
                        }
                        .help(warning)
                        .accessibilityLabel(warning)
                        .foregroundStyle(forecast.provisional ? Color.primary : AppPalette.coral)
                    }
                    Text(verbatim: rate(forecast.sustainable, limit: true))
                } else if forecast.remainingAtReset < 0.5 {
                    Text(lang.text("Should last until reset"))
                } else {
                    Text(lang.text("About %@ left at reset", lang.percent(forecast.remainingAtReset)))
                }
            }
        }
        .multilineTextAlignment(.center)
        .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private func timestamp(_ date: Date) -> String {
        let time = date.formatted(.dateTime.hour().minute().locale(lang.locale))
        guard !Calendar.current.isDate(date, inSameDayAs: now) else { return time }
        return lang.timestamp(date)
    }

    private func rate(_ value: Double, limit: Bool = false) -> String {
        let digits = value < 0.1 ? 2 : 1
        let factor = digits == 2 ? 100.0 : 10.0
        let rounded = limit ? floor(value * factor) / factor : value
        let percent = (rounded / 100).formatted(.percent.precision(.fractionLength(0...digits)).locale(lang.locale))
        if limit {
            return lang.text(quota.minutes == 300 ? "Aim for %@ per hour" : "Aim for %@ per day", percent)
        }
        return lang.text(quota.minutes == 300 ? "%@/h" : "%@/day", percent)
    }
}
