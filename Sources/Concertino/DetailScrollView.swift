import SwiftUI

struct DetailScrollView<Content: View>: View {
    @ViewBuilder let content: Content
    @StateObject private var destination = ScrollDestination()

    var body: some View {
        ScrollView {
            content
                .background { DocumentMarker(destination: destination).allowsHitTesting(false).accessibilityHidden(true) }
                .anchorPreference(key: DocumentBounds.self, value: .bounds) { $0 }
        }
        .scrollIndicators(.never, axes: .vertical)
        .overlayPreferenceValue(DocumentBounds.self) { anchor in
            GeometryReader { viewport in
                if let anchor {
                    let document = viewport[anchor]
                    let height = viewport.size.height
                    if height > 8, document.height > height + 0.5 {
                        let distance = document.height - height
                        let offset = max(-document.minY, 0)
                        ScrollThumb(progress: min(offset / distance, 1),
                                    visibleHeight: height, documentHeight: document.height,
                                    scrollTo: destination.scroll)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    }
                }
            }
        }
    }
}

private enum DocumentBounds: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        if let next = nextValue() { value = next }
    }
}

// Wheel, keyboard and momentum scrolling stay with the native scroll view.
// The thumb uses the same clip view when dragged, including on macOS 14.
private final class ScrollDestination: ObservableObject {
    weak var marker: NSView?

    @MainActor func scroll(to progress: CGFloat) {
        guard let scroll = marker?.enclosingScrollView, let document = scroll.documentView else { return }
        let clip = scroll.contentView
        let bounds = clip.convert(document.bounds, from: document)
        var visible = clip.bounds
        let distance = max(0, bounds.height - visible.height)
        let fraction = min(1, max(0, progress))
        visible.origin.y = bounds.minY + (clip.isFlipped ? fraction : 1 - fraction) * distance
        clip.scroll(to: clip.constrainBoundsRect(visible).origin)
        scroll.reflectScrolledClipView(clip)
    }
}

private struct DocumentMarker: NSViewRepresentable {
    let destination: ScrollDestination
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) { destination.marker = view }
}

private final class ScrollHideTimer: ObservableObject {
    private var pending: DispatchWorkItem?

    deinit { pending?.cancel() }

    func schedule(after delay: TimeInterval, perform action: @escaping () -> Void) {
        pending?.cancel()
        let work = DispatchWorkItem(block: action)
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func cancel() {
        pending?.cancel()
        pending = nil
    }
}

private struct ScrollThumb: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.appLanguage) private var lang
    @ViewState private var hovering = false
    @ViewState private var dragStart: CGFloat?
    @ViewState private var scrolling = false
    @ViewState private var alwaysVisible = NSScroller.preferredScrollerStyle == .legacy
    @StateObject private var hideTimer = ScrollHideTimer()

    let progress: CGFloat
    let visibleHeight: CGFloat
    let documentHeight: CGFloat
    let scrollTo: (CGFloat) -> Void

    var body: some View {
        let available = visibleHeight - 6
        let length = min(available, max(24, available * visibleHeight / documentHeight))
        let travel = available - length
        let active = hovering || dragStart != nil
        let visible = alwaysVisible || scrolling || active

        Capsule()
            .fill(.primary.opacity(contrast == .increased ? 0.32 : 0.16))
            .frame(width: active ? 4.5 : 3, height: length)
            .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.82), value: active)
            .opacity(visible ? 1 : 0)
            .animation(reduceMotion ? nil : .easeOut(duration: visible ? 0.12 : 0.28), value: visible)
            .padding(.trailing, 3)
            .frame(width: 14, alignment: .trailing)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged { value in
                    guard travel > 0 else { return }
                    let start = dragStart ?? progress
                    dragStart = start
                    scrollTo(start + value.translation.height / travel)
                }
                .onEnded { _ in dragStart = nil })
            .accessibilityLabel(lang.text("Scroll position"))
            .accessibilityValue(lang.percent(Double(progress) * 100))
            .accessibilityAdjustableAction { direction in
                let page = visibleHeight / (documentHeight - visibleHeight)
                scrollTo(progress + (direction == .increment ? page : -page))
            }
            .offset(y: 3 + progress * travel)
            .onChange(of: progress) { _, _ in
                if !scrolling { scrolling = true }
                hideTimer.schedule(after: 0.85) { scrolling = false }
            }
            .onDisappear { hideTimer.cancel() }
            .onReceive(NotificationCenter.default.publisher(for: NSScroller.preferredScrollerStyleDidChangeNotification)) { _ in
                alwaysVisible = NSScroller.preferredScrollerStyle == .legacy
            }
    }
}
