import SwiftUI
import ConcertinoCore

enum SiteIcons {
    static let images: [String: NSImage] = {
        let monochrome: Set<String> = ["chatgpt", "github"]
        var images: [String: NSImage] = [:]
        for site in NetworkDiagnostics.sites {
            if let file = AppResources.bundle.url(forResource: site.id, withExtension: "png", subdirectory: "Marks/Sites"),
               let image = NSImage(contentsOf: file) {
                image.isTemplate = monochrome.contains(site.id)
                images[site.id] = image
            }
        }
        return images
    }()
}

struct WebsiteResponseRow: View {
    @Environment(\.appLanguage) private var lang
    let site: NetworkSite
    let reading: HTTPReading?
    let finished: Bool
    var showBar = false

    private var dot: Color {
        switch reading?.signal {
        case .fast: .green
        case .moderate: .yellow
        case .slow, .httpError: .red
        case nil: finished ? .red : Color(nsColor: .tertiaryLabelColor)
        }
    }

    static func resultText(_ reading: HTTPReading?, finished: Bool, language: AppLanguage) -> String {
        guard let reading else { return finished ? language.text("Failed") : "…" }
        if let elapsed = reading.successfulMilliseconds { return "\(elapsed) ms" }
        return "HTTP \(reading.status)"
    }

    private var statusText: String {
        guard let reading else { return lang.text(finished ? "Unavailable" : "Checking network") }
        return switch reading.signal {
        case .fast: lang.text("Fast · under 300 ms")
        case .moderate: lang.text("Moderate · 300–999 ms")
        case .slow: lang.text("Slow · 1,000 ms or more")
        case .httpError: lang.text("Request failed") + " · HTTP \(reading.status)"
        }
    }

    var body: some View {
        let elapsed = reading?.successfulMilliseconds
        GridRow {
            HStack(spacing: 8) {
                if let logo = SiteIcons.images[site.id] {
                    Image(nsImage: logo).resizable().interpolation(.high).scaledToFit()
                        .frame(width: 16, height: 16).accessibilityHidden(true)
                }
                Text(lang.text(site.name)).lineLimit(1)
            }.frame(maxWidth: .infinity, alignment: .leading)
            if showBar {
                let ratio = elapsed.map { min(1.0, max(0.06, Double($0) / 1200.0)) } ?? 0
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.07))
                        if elapsed != nil {
                            Capsule().fill(dot.opacity(0.82))
                                .frame(width: max(4, geo.size.width * ratio))
                        }
                    }
                }
                .frame(width: 64, height: 5)
                .accessibilityHidden(true)
            }
            HStack(spacing: 6) {
                Circle().fill(dot).frame(width: 7, height: 7)
                    .overlay { Circle().strokeBorder(.primary.opacity(0.14), lineWidth: 0.5) }
                Text(verbatim: Self.resultText(reading, finished: finished, language: lang))
                    .monospacedDigit()
            }
            // Reserve the column for the pair so a shorter reading never leaves a gap after the dot.
            .frame(minWidth: 71, alignment: .trailing)
            .foregroundStyle(elapsed == nil ? Color.secondary : .primary)
            .lineLimit(1).minimumScaleFactor(0.8)
            .gridColumnAlignment(.trailing)
        }
        .help(site.url.host().map { $0 + " · " + statusText } ?? statusText)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(lang.text(site.name))
        .accessibilityValue(elapsed.map { "\(statusText), \($0) ms" } ?? statusText)
    }
}
