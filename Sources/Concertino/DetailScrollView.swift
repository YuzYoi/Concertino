import SwiftUI

/// Local reads usually finish during navigation. Don't flash a spinner on
/// those frames or delay the data itself when it arrives.
struct DetailLoadingIndicator: View {
    @ViewState private var waiting = false

    var body: some View {
        Color.clear.frame(width: 16, height: 16)
            .overlay { if waiting { ProgressView().controlSize(.small) } }
            .task {
                do { try await Task.sleep(for: .milliseconds(220)) } catch { return }
                waiting = true
            }
    }
}

/// Lightweight native macOS ScrollView wrapper — zero per-frame preference recalculation
/// during momentum scrolling, keeping trackpad scrolling locked at 120fps.
struct DetailScrollView<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            content
        }
        .scrollIndicators(.automatic, axes: .vertical)
    }
}
