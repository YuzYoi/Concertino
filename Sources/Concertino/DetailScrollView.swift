import SwiftUI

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
