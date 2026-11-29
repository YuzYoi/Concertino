import SwiftUI
import ConcertinoCore

struct WebsiteResponseRow: View {
    @Environment(\.appLanguage) private var lang
    let site: NetworkSite
    let reading: HTTPReading?
    let finished: Bool

    private static let logos: [String: NSImage] = {
        let monochrome: Set<String> = ["chatgpt", "github"]
        var images: [String: NSImage] = [:]
        for site in NetworkDiagnostics.sites {
            func url(in bundle: Bundle) -> URL? {
                bundle.url(forResource: site.id, withExtension: "png", subdirectory: "Marks/Sites")
            }
            if let file = url(in: .main) ?? url(in: .module), let image = NSImage(contentsOf: file) {
                image.isTemplate = monochrome.contains(site.id)
                images[site.id] = image
            }
        }
        return images
    }()

    private var dot: Color {
        switch reading?.signal {
        case .fast: .green
        case .moderate: .yellow
        case .slow, .httpError: .red
        case nil: finished ? .red : Color(nsColor: .tertiaryLabelColor)
        }
    }

    private var statusText: String {
        guard let reading else { return lang.text(finished ? "Unavailable" : "Checking network") }
        return switch reading.signal {
        case .fast: lang.text("Fast · under 300 ms")
        case .moderate: lang.text("Moderate · 300–999 ms")
        case .slow: lang.text("Slow · 1,000 ms or more")
        case .httpError: lang.text("Request failed")
        }
    }

    var body: some View {
        GridRow {
            HStack(spacing: 8) {
                if let logo = Self.logos[site.id] {
                    Image(nsImage: logo).resizable().interpolation(.high).scaledToFit()
                        .frame(width: 16, height: 16).accessibilityHidden(true)
                }
                Text(lang.text(site.name)).lineLimit(1)
            }.frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 5) {
                Circle().frame(width: 7, height: 7)
                Text(verbatim: "9999 ms").monospacedDigit()
            }
            .fixedSize().hidden()
            .overlay(alignment: .leading) { result }
            .gridColumnAlignment(.trailing)
        }
        .help(site.url.host().map { $0 + " · " + statusText } ?? statusText)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(lang.text(site.name))
        .accessibilityValue(reading?.successfulMilliseconds.map { "\(statusText), \($0) ms" } ?? statusText)
    }

    private var result: some View {
        HStack(spacing: 5) {
            Circle().fill(dot).frame(width: 7, height: 7)
                .overlay { Circle().strokeBorder(.primary.opacity(0.14), lineWidth: 0.5) }
            if let elapsed = reading?.successfulMilliseconds {
                Text(verbatim: "\(elapsed) ms").monospacedDigit()
            } else {
                Text(verbatim: finished ? "- ms" : "…").foregroundStyle(.secondary)
            }
        }.lineLimit(1).minimumScaleFactor(0.8)
    }
}
