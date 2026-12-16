import SwiftUI
import ConcertinoCore

/// Rank measured throughput only within one run, never against ICMP or a different server.
enum TransferAdvice: Equatable {
    enum Use: String, CaseIterable { case balanced = "Balanced", download = "Download", upload = "Upload" }
    case insufficient, unstable, similar, prefer(String)

    private struct Speed {
        let median: Double
        let spread: Double
    }

    init(sample: VPSSample, use: Use) {
        self = .insufficient
        guard case .proxy(let routes, false) = sample.routePlan, routes.count > 1 else { return }
        var noisy = false
        let scored: [(label: String, speed: Speed)] = routes.compactMap { route in
            guard route.unavailable != true, let attempts = route.attempts, attempts == VPSSample.attempts else { return nil }
            func adjusted(_ values: [Double]?, _ timeouts: Int?) -> Speed? {
                guard let values, (3...attempts).contains(values.count),
                      (0...(attempts - values.count)).contains(timeouts ?? 0),
                      values.allSatisfy({ $0.isFinite && $0 > 0 }), let median = VPSSample.median(values)
                else { return nil }
                // Two quick and two slow transfers have a misleading midpoint.
                // Require a cluster of three and discount any missing attempts.
                let distances = values.map { abs($0 - median) }
                guard median.isFinite, distances.filter({ $0 <= 0.4 * median }).count >= 3,
                      let deviation = VPSSample.median(distances) else { noisy = true; return nil }
                let fraction = Double(values.count) / Double(attempts)
                return Speed(median: median * fraction, spread: deviation * fraction)
            }
            let speed: Speed?
            switch use {
            case .balanced:
                guard let down = adjusted(route.downloads, route.downloadTimeouts),
                      let up = adjusted(route.uploads, route.uploadTimeouts) else { return nil }
                let score = 2 / (1 / down.median + 1 / up.median)
                let relativeSpread = max(down.spread / down.median, up.spread / up.median)
                speed = Speed(median: score, spread: score * relativeSpread)
            case .download: speed = adjusted(route.downloads, route.downloadTimeouts)
            case .upload: speed = adjusted(route.uploads, route.uploadTimeouts)
            }
            guard let speed, speed.median.isFinite, speed.median > 0 else { return nil }
            let label = "\(route.kind):\(route.port)"
            let unique = !routes.contains { $0.name != route.name && $0.kind == route.kind && $0.port == route.port }
            return (unique ? label : route.name, speed)
        }
        let ranked = scored.sorted { $0.speed.median > $1.speed.median }
        guard ranked.count > 1 else {
            if noisy { self = .unstable }
            return
        }
        let first = ranked[0].speed
        guard first.median >= ranked[1].speed.median * 1.20 else { self = .similar; return }
        let clear = ranked.dropFirst().allSatisfy { first.median - first.spread > $0.speed.median + $0.speed.spread }
        self = clear ? .prefer(ranked[0].label) : .unstable
    }
}

struct TransferAdviceRow: View {
    @Environment(\.appLanguage) private var lang
    @ViewState private var use = TransferAdvice.Use.balanced
    let sample: VPSSample

    private var summary: String {
        switch TransferAdvice(sample: sample, use: use) {
        case .insufficient: lang.text("Need two routes with at least 3 of 4 successful tests.")
        case .unstable: lang.text("Speeds varied too much to pick a route.")
        case .similar: lang.text("Similar results in this test.")
        case .prefer(let label): lang.text("Faster route · %@", label)
        }
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            InlineValueMenu(title: lang.text("Priority"), value: lang.text(use.rawValue)) {
                Picker(lang.text("Priority"), selection: $use) {
                    ForEach(TransferAdvice.Use.allCases, id: \.self) { item in
                        Text(lang.text(item.rawValue)).tag(item)
                    }
                }
                .pickerStyle(.inline).labelsHidden()
            }
            .fixedSize()
            Text(verbatim: summary).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }.help(lang.text("Ranks median speed by success rate. Balanced accounts for both directions."))
    }
}
