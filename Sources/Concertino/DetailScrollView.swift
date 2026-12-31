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

/// Let AppKit position, track and fade the same short knob we draw. Simply
/// painting a shorter thumb inside the stock one leaves its travel too short.
final class CompactScrollBar: NSScroller {
    override class var isCompatibleWithOverlayScrollers: Bool { true }
    nonisolated private static let thumbLength: CGFloat = 28

    // Limit the knob's travel to the distance the conversation can scroll.
    // Mini scrollers leave 3 pt at either end of their slot.
    nonisolated static func conversationInset(viewport: CGFloat, document: CGFloat) -> CGFloat {
        let overflow = max(0, document - viewport)
        return max(0, (viewport - overflow - thumbLength - 6) / 2)
    }

    override var knobProportion: CGFloat {
        get { super.knobProportion }
        set {
            let track = rect(for: .knobSlot).height
            // Preserve a full knob when the document fits. AppKit enforces
            // its own minimum draggable height for very long documents.
            super.knobProportion = newValue < 1 && track > 0 ? min(newValue, Self.thumbLength / track) : newValue
        }
    }

    override func drawKnob() {
        if NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast {
            super.drawKnob()
            return
        }
        let knob = rect(for: .knob)
        guard !knob.isEmpty else { return }
        let width = min(3, knob.width)
        let thumb = knob.insetBy(dx: (knob.width - width) / 2, dy: 0)
        let ink: NSColor = knobStyle == .light ? .white : knobStyle == .dark ? .black : .labelColor
        ink.withAlphaComponent(hitPart == .knob ? 0.38 : 0.20).setFill()
        NSBezierPath(roundedRect: thumb, xRadius: width / 2, yRadius: width / 2).fill()
    }
}

private struct CompactScroller: NSViewRepresentable {
    let insideContent: Bool

    func makeNSView(context: Context) -> Anchor {
        let view = Anchor()
        view.insideContent = insideContent
        return view
    }
    func updateNSView(_ view: Anchor, context: Context) { view.apply() }

    final class Anchor: NSView {
        var insideContent = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
            if window != nil { DispatchQueue.main.async { [weak self] in self?.apply() } }
        }

        // List and TextEditor provide their own scroll view. Match only
        // the control occupying this background, never another pane.
        private var matchingControl: NSScrollView? {
            guard !bounds.isEmpty else { return nil }
            // SwiftUI may wrap the background in a separate graphics view.
            var branch: NSView = self
            for _ in 0..<3 {
                guard let host = branch.superview, !(host is NSScrollView) else { break }
                let area = convert(bounds, to: host)
                for sibling in host.subviews where sibling !== branch && sibling.frame == area {
                    if let scroll = sibling as? NSScrollView { return scroll }
                    for case let scroll as NSScrollView in sibling.subviews where scroll.frame == sibling.bounds {
                        return scroll
                    }
                }
                branch = host
            }
            return nil
        }

        func apply() {
            guard window != nil, let scroll = insideContent ? enclosingScrollView : matchingControl,
                  scroll.hasVerticalScroller, let original = scroll.verticalScroller,
                  !(original is CompactScrollBar) else { return }
            let bar = CompactScrollBar(frame: original.frame)
            bar.controlSize = .mini
            scroll.verticalScroller = bar
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }
}

extension View {
    func compactScroller() -> some View {
        background { CompactScroller(insideContent: false).allowsHitTesting(false).accessibilityHidden(true) }
    }

    func compactScrollContent() -> some View {
        background { CompactScroller(insideContent: true).allowsHitTesting(false).accessibilityHidden(true) }
    }
}

struct DetailScrollView<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            content.compactScrollContent()
        }
        .scrollIndicators(.automatic, axes: .vertical)
    }
}
