import SwiftUI

struct AboutView: View {
    private let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String

    var body: some View {
        VStack(spacing: 0) {
            Image(nsImage: NSApp.applicationIconImage).resizable().interpolation(.high)
                .frame(width: 64, height: 64).accessibilityHidden(true)
            Text(verbatim: "Concertino").font(.system(size: 17, weight: .semibold))
                .padding(.top, 18)
            VStack(spacing: 0) {
                Text(verbatim: "Powered by Starry")
                if let version { Text(verbatim: "Version \(version)") }
            }.font(.system(size: 12)).foregroundStyle(.secondary).padding(.top, 18)
        }
        .padding(.vertical, 36).frame(width: 380)
        .background(Color(nsColor: .textBackgroundColor))
    }
}
