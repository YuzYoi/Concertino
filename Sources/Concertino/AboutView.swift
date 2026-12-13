import SwiftUI

struct AboutView: View {
    @Environment(\.appLanguage) private var lang
    let version: String?
    private let releaseDate = Bundle.main.object(forInfoDictionaryKey: "ConcertinoReleaseDate") as? Date

    // The package stores a calendar day. Don't shift it when the Mac changes zones.
    static func releaseLine(for date: Date, in lang: AppLanguage) -> String {
        let style = Date.FormatStyle(date: .abbreviated, time: .omitted, locale: lang.locale,
                                     calendar: Calendar(identifier: .gregorian), timeZone: .gmt)
        return lang.text("Released %@", date.formatted(style))
    }

    var body: some View {
        VStack(spacing: 0) {
            Image(nsImage: NSApp.applicationIconImage).resizable().interpolation(.high)
                .frame(width: 80, height: 80).accessibilityHidden(true)
            Text(verbatim: "Concertino").font(.system(size: 18, weight: .semibold))
                .padding(.top, 8)
            VStack(spacing: 4) {
                Text(verbatim: "Powered by Starry")
                if let version { Text(verbatim: lang.text("Version %@", version)) }
                if let releaseDate { Text(verbatim: Self.releaseLine(for: releaseDate, in: lang)) }
            }.font(.system(size: 12)).foregroundStyle(.secondary).padding(.top, 10)
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 13)
        .textSelection(.enabled)
    }
}
