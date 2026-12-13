import SwiftUI

struct AboutView: View {
    @Environment(\.appLanguage) private var lang
    @ViewState private var checking = false
    @ViewState private var result: ReleaseCheck?
    private let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    private let build = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String).flatMap(Int.init)

    var body: some View {
        VStack(spacing: 0) {
            Image(nsImage: NSApp.applicationIconImage).resizable().interpolation(.high)
                .frame(width: 64, height: 64).accessibilityHidden(true)
            Text(verbatim: "Concertino").font(.system(size: 17, weight: .semibold))
                .padding(.top, 12)
            if let version, let build {
                Text(lang.text("Version %@ (Build %@)", version, String(build)))
                    .foregroundStyle(.secondary).padding(.top, 5)
                Group {
                    if case .available = result {
                        Link(lang.text("View release"), destination: ReleaseCheck.page)
                    } else {
                        Button(lang.text(checking ? "Checking…" : "Check for Updates")) {
                            checking = true
                            result = nil
                        }.disabled(checking)
                    }
                }
                .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 14))
                .padding(.vertical, 14)
                .task(id: checking) {
                    guard checking else { return }
                    let value = await ReleaseCheck.check(version: version, build: build)
                    if !Task.isCancelled {
                        result = value
                        checking = false
                    }
                }
            }
            Text(verbatim: status)
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
                .frame(height: 32).accessibilityAddTraits(.updatesFrequently)
        }
        .font(.callout)
        .padding(.horizontal, 22).padding(.top, 26).padding(.bottom, 18)
        .frame(width: 360)
    }

    private var status: String {
        switch result {
        case .available(let version, let build):
            let label = build.map { lang.text("Version %@ (Build %@)", version, String($0)) } ?? version
            return lang.text("Update available · %@", label)
        case .current: return lang.text("No newer release available.")
        case .noPublicRelease: return lang.text("No public release found.")
        case .unknownBuild: return lang.text("The release has no build number.")
        case .rateLimited: return lang.text("GitHub rate limit reached. Try again later.")
        case .failed: return lang.text("Couldn’t check for updates. Try again.")
        case nil: return "Powered by Starry"
        }
    }
}
