import SwiftUI

struct AboutView: View {
    let version: String?

    var body: some View {
        VStack(spacing: 0) {
            Image(nsImage: NSApp.applicationIconImage).resizable().interpolation(.high)
                .frame(width: 80, height: 80).accessibilityHidden(true)
            Text(verbatim: "Concertino").font(.system(size: 21, weight: .semibold))
                .padding(.top, 9)
            VStack(spacing: 3) {
                Text(verbatim: "Powered by Starry")
                if let version { Text(verbatim: "Version \(version)") }
            }.font(.system(size: 12)).foregroundStyle(.secondary).padding(.top, 10)
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 14)
        .textSelection(.enabled)
    }
}
