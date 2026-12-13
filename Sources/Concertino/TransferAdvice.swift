import SwiftUI
import ConcertinoCore

/// Rank measured throughput only within one run, never against ICMP or a different server.
enum TransferAdvice: Equatable {
    enum Use: String, CaseIterable { case balanced = "Balanced", download = "Download", upload = "Upload" }
    case insufficient, similar, prefer(String)

    init(sample: VPSSample, use: Use) {
        self = .insufficient
        guard case .proxy(let routes, false) = sample.routePlan, routes.count > 1 else { return }
        let scored: [(label: String, score: Double)] = routes.compactMap { route in
            guard route.unavailable != true, let attempts = route.attempts, attempts == VPSSample.attempts else { return nil }
            func adjusted(_ values: [Double]?, _ timeouts: Int?) -> Double? {
                guard let values, (3...attempts).contains(values.count),
                      (0...(attempts - values.count)).contains(timeouts ?? 0),
                      values.allSatisfy({ $0.isFinite && $0 > 0 }), let median = VPSSample.median(values)
                else { return nil }
                return median * Double(values.count) / Double(attempts)
            }
            let down = adjusted(route.downloads, route.downloadTimeouts)
            let up = adjusted(route.uploads, route.uploadTimeouts)
            let score: Double?
            switch use {
            case .balanced:
                guard let down, let up else { return nil }
                score = 2 / (1 / down + 1 / up)
            case .download: score = down
            case .upload: score = up
            }
            guard let score, score.isFinite, score > 0 else { return nil }
            let label = "\(route.kind):\(route.port)"
            let unique = !routes.contains { $0.name != route.name && $0.kind == route.kind && $0.port == route.port }
            return (unique ? label : route.name, score)
        }
        let ranked = scored.sorted { $0.score > $1.score }
        guard ranked.count > 1 else { return }
        self = ranked[0].score >= ranked[1].score * 1.20 ? .prefer(ranked[0].label) : .similar
    }
}

struct TransferAdviceRow: View {
    @Environment(\.appLanguage) private var lang
    @ViewState private var use = TransferAdvice.Use.balanced
    let sample: VPSSample

    private var summary: String {
        switch TransferAdvice(sample: sample, use: use) {
        case .insufficient: lang.text("Need two routes with at least 3 of 4 successful tests.")
        case .similar: lang.text("Similar results in this test.")
        case .prefer(let label): lang.text("Best in this test · %@", label)
        }
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Picker(lang.text("Priority"), selection: $use) {
                ForEach(TransferAdvice.Use.allCases, id: \.self) { item in Text(lang.text(item.rawValue)).tag(item) }
            }.labelsHidden().fixedSize()
            Text(verbatim: summary).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }.help(lang.text("Ranks median speed by success rate. Balanced accounts for both directions."))
    }
}
