import SwiftUI
import ConcertinoCore

extension Quota {
    // Freshness belongs to a single window. The five-hour reading can be
    // stale while the weekly reading from the same report is still useful.
    func isLastKnown(at now: Date, cached: Bool) -> Bool {
        cached || observed > now || now.timeIntervalSince(observed) > (minutes == 10_080 ? 3600 : 900)
    }
}

enum QuotaForecast: Equatable {
    case refresh, exhausted, unused
    case early(sustainable: Double, forecastFrom: Date)
    case projection(Projection)

    struct Projection: Equatable {
        let average: Double
        let sustainable: Double
        let depletion: Date?
        let remainingAtReset: Double

        var pace: String {
            if depletion != nil { return "Fast pace" }
            if remainingAtReset > 25 { return "Plenty left" }
            return "On pace"
        }
    }

    init(_ quota: Quota, at now: Date, cached: Bool) {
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
        // The remaining budget doesn't depend on a reliable consumption trend.
        // Anchor it to the same reading as the projection, even before the 5% gate.
        let unit = weekly ? 86_400.0 : 3_600.0
        let sustainable = quota.remainingPercent / remaining * unit
        let forecastFrom = reset.addingTimeInterval(-duration * 0.95)
        guard quota.observed >= forecastFrom else {
            self = .early(sustainable: sustainable, forecastFrom: forecastFrom)
            return
        }
        let average = quota.usedPercent / elapsed * unit
        let projected = quota.usedPercent * duration / elapsed
        let depletion = projected > 100.000_001
            ? quota.observed.addingTimeInterval(quota.remainingPercent / quota.usedPercent * elapsed) : nil
        if let depletion, depletion <= now { self = .refresh; return }
        self = .projection(Projection(average: average, sustainable: sustainable,
                                      depletion: depletion, remainingAtReset: max(0, 100 - projected)))
    }
}

struct QuotaOutlook: View {
    @Environment(\.appLanguage) private var lang
    let quota: Quota
    let now: Date
    let cached: Bool

    var body: some View {
        VStack(spacing: 4) {
            switch QuotaForecast(quota, at: now, cached: cached) {
            case .refresh:
                Text(lang.text("Refresh for a forecast"))
            case let .early(sustainable, forecastFrom):
                Text(verbatim: rate(sustainable, limit: true))
                    .font(.callout.weight(.medium)).foregroundStyle(.primary)
                if now >= forecastFrom {
                    Text(lang.text("Refresh for a forecast"))
                } else {
                    // Don't promise a time a few seconds before the gate actually opens.
                    let minute = Date(timeIntervalSince1970: ceil(forecastFrom.timeIntervalSince1970 / 60) * 60)
                    Text(lang.text("Forecast from %@", timestamp(minute)))
                }
            case .exhausted:
                Text(lang.text("Quota used up")).foregroundStyle(AppPalette.coral)
                Text(lang.text("Wait for the reset"))
            case .unused:
                Text(lang.text("No usage yet"))
            case .projection(let forecast):
                Text(verbatim: lang.text(forecast.pace) + " · " + rate(forecast.average))
                    .fontWeight(.medium)
                    .foregroundStyle(forecast.depletion == nil ? Color.primary : AppPalette.coral)
                if let end = forecast.depletion {
                    Text(lang.text("May run out %@", timestamp(end)))
                        .minimumScaleFactor(0.93)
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
        let day = date.formatted(.dateTime.month(.defaultDigits).day().locale(lang.locale))
        return "\(day) \(time)"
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
