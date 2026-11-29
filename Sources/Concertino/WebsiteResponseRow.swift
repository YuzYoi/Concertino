import SwiftUI
import ConcertinoCore

enum SiteIcons {
    static let images: [String: NSImage] = {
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
}

struct WebsiteResponseRow: View {
    @Environment(\.appLanguage) private var lang
    let site: NetworkSite
    let reading: HTTPReading?
    let finished: Bool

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
        let elapsed = reading?.successfulMilliseconds
        GridRow {
            HStack(spacing: 8) {
                if let logo = SiteIcons.images[site.id] {
                    Image(nsImage: logo).resizable().interpolation(.high).scaledToFit()
                        .frame(width: 16, height: 16).accessibilityHidden(true)
                }
                Text(lang.text(site.name)).lineLimit(1)
            }.frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 3) {
                Circle().fill(dot).frame(width: 7, height: 7)
                    .overlay { Circle().strokeBorder(.primary.opacity(0.14), lineWidth: 0.5) }
                Text(verbatim: "9999").monospacedDigit().fixedSize().hidden()
                    .overlay {
                        Text(verbatim: elapsed.map(String.init) ?? (finished ? "-" : "…")).monospacedDigit()
                    }
                Text(verbatim: "ms").opacity(finished || elapsed != nil ? 1 : 0)
            }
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
