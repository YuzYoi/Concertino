import SwiftUI

/// Local reads usually finish during navigation. Don't flash a spinner on
/// those frames or delay the data itself when it arrives.
struct DetailLoadingIndicator: View {
    var active = true
    @ViewState private var waiting = false

    var body: some View {
        Color.clear.frame(width: 16, height: 16)
            .overlay { if active && waiting { ProgressView().controlSize(.small) } }
            .accessibilityHidden(!active)
            .task(id: active) {
                waiting = false
                guard active else { return }
                do { try await Task.sleep(for: .milliseconds(220)) } catch { return }
                if !Task.isCancelled { waiting = true }
            }
    }
}

/// The visual width of the scroll thumb is set by AppKit, independently
/// of SwiftUI's content control size. Keep native gestures and autohiding.
private struct CompactScroller: NSViewRepresentable {
    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) { view.apply() }

    final class Anchor: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
            if window != nil { DispatchQueue.main.async { [weak self] in self?.apply() } }
        }

        // List and TextEditor provide their own scroll view. Match only
        // the control occupying this background, never another pane.
        private var matchingControl: NSScrollView? {
            guard let host = superview?.superview, !bounds.isEmpty else { return nil }
            let area = convert(bounds, to: host)
            for container in host.subviews where container.frame == area {
                if let scroll = container as? NSScrollView { return scroll }
                if let scroll = container.subviews.first(where: { $0 is NSScrollView }) as? NSScrollView {
                    return scroll
                }
            }
            return nil
        }

        func apply() {
            guard let bar = (matchingControl ?? enclosingScrollView)?.verticalScroller,
                  bar.controlSize != .mini else { return }
            bar.controlSize = .mini
        }
    }
}

extension View {
    func compactScroller() -> some View {
        background { CompactScroller().allowsHitTesting(false).accessibilityHidden(true) }
    }
}

struct DetailScrollView<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            content.compactScroller()
        }
        .scrollIndicators(.automatic, axes: .vertical)
    }
}
