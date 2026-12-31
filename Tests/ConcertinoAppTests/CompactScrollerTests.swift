import SwiftUI
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

@MainActor enum CompactScrollerChecks {
    static func run() async throws {
        let frame = NSRect(x: 0, y: 0, width: 720, height: 300)
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        defer { panel.contentView = nil }
        let fixture = HStack(spacing: 0) {
            DetailScrollView { Color.clear.frame(height: 700) }
            List(0..<60, id: \.self) { Text(String($0)) }.listStyle(.inset).compactScroller()
            // An editor inside an unrelated scroller must leave its parent alone.
            ScrollView {
                TextEditor(text: .constant(String(repeating: "Line\n", count: 40)))
                    .compactScroller().frame(height: 160)
                Color.clear.frame(height: 400)
            }
            ScrollView([.horizontal, .vertical]) {
                Color.clear.frame(width: 640, height: 700).compactScrollContent()
            }
        }.frame(width: frame.width, height: frame.height)
        let host = NSHostingView(rootView: fixture)
        host.sizingOptions = []
        host.frame = frame
        panel.contentView = host
        host.layoutSubtreeIfNeeded()
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        host.layoutSubtreeIfNeeded()

        func scrolls(_ view: NSView) -> [NSScrollView] {
            [view as? NSScrollView].compactMap { $0 } + view.subviews.flatMap(scrolls)
        }
        let all = scrolls(host)
        let styled = all.filter { $0.verticalScroller is CompactScrollBar }
        try expect(styled.count == 4 && styled.contains { $0.documentView is NSTableView } &&
                   styled.contains { $0.documentView is NSTextView && $0.enclosingScrollView?.verticalScroller != nil &&
                       !($0.enclosingScrollView?.verticalScroller is CompactScrollBar) },
                   "Style the detail, list, nested editor and two-axis content without changing the editor's parent")
        try expect(styled.contains { $0.hasHorizontalScroller && !($0.horizontalScroller is CompactScrollBar) },
                   "Keep the system horizontal scrollbar on zoomed content")

        // Use the actual conversation viewport so a bottom anchor cannot move
        // a short document below the top of its clip on older macOS versions.
        for extra: CGFloat in [-180, 0, 1, 40, 700] {
            let conversation = ConversationScrollView(following: .constant(true), revision: 0) { _ in
                Color.clear.frame(height: frame.height + extra)
            }
            let reader = NSHostingView(rootView: conversation)
            reader.sizingOptions = []
            reader.frame = frame
            panel.contentView = reader
            for _ in 0..<3 {
                reader.layoutSubtreeIfNeeded()
                await withCheckedContinuation { continuation in
                    DispatchQueue.main.async { continuation.resume() }
                }
            }
            guard let scroll = scrolls(reader).first, let bar = scroll.verticalScroller as? CompactScrollBar,
                  let document = scroll.documentView else { throw AppCheckFailure("Missing conversation scroller") }
            let clip = scroll.contentView.bounds
            try expect(abs(clip.minY - max(0, extra)) <= 0.5 && document.frame.height >= clip.height,
                       "Start short conversations at the top and long ones at the latest message")
            if extra > 0 {
                let travel = bar.rect(for: .knobSlot).height - bar.rect(for: .knob).height
                try expect(travel > 0 && travel <= extra + 1 && (extra <= 40 || travel > 240),
                           "Short overflows must not fling the knob across the entire track")
            }
        }

        let scroll = NSScrollView(frame: frame)
        panel.contentView = scroll
        scroll.autohidesScrollers = true
        scroll.hasVerticalScroller = true
        let document = NSView(frame: frame)
        scroll.documentView = document
        let bar = CompactScrollBar(frame: NSRect(x: 0, y: 0, width: 15, height: frame.height))
        bar.controlSize = .mini
        scroll.verticalScroller = bar
        for style in [NSScroller.Style.overlay, .legacy] {
            scroll.scrollerStyle = style
            for height: CGFloat in [300, 301, 900, 50_000, 300] {
                document.setFrameSize(NSSize(width: 160, height: height))
                scroll.layoutSubtreeIfNeeded()
                scroll.reflectScrolledClipView(scroll.contentView)
                let travel = height - scroll.contentView.bounds.height
                if travel <= 0 {
                    try expect(!bar.isEnabled || bar.isHidden, "No draggable thumb when the document fits")
                    continue
                }
                try expect(bar.scrollerStyle == style && bar.target === scroll && bar.action != nil &&
                           bar.accessibilityRole() == .scrollBar, "Keep the native scrolling action, style and AX role")
                for progress: CGFloat in [0, 0.5, 1] {
                    scroll.contentView.scroll(to: CGPoint(x: 0, y: (travel * progress).rounded()))
                    scroll.reflectScrolledClipView(scroll.contentView)
                    let knob = bar.rect(for: .knob)
                    let slot = bar.rect(for: .knobSlot)
                    // The plain document's origin is at the bottom, the knob's is at the top.
                    let fraction = 1 - scroll.contentView.bounds.minY / travel
                    let expected = slot.minY + (slot.height - knob.height) * fraction
                    let point = bar.convert(CGPoint(x: knob.midX, y: knob.midY), to: nil)
                    try expect(knob.height > 0 && knob.height <= 29 && abs(knob.minY - expected) <= 1 &&
                               bar.testPart(point) == .knob, "The compact thumb should track and hit the full scroll range")
                    if height == 900 && progress == 0.5 { try checkInk(bar, knob: knob) }
                }
            }
        }
        try expect(!panel.isVisible && !panel.isKeyWindow, "Scrollbar checks should stay offscreen")
    }

    /// NSScroller's hit rectangle can be wider than the actual ink. Measure
    /// the drawing at 2× on a transparent canvas, independently of the track.
    private static func checkInk(_ bar: NSScroller, knob: NSRect) throws {
        guard !NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast else { return }
        guard let canvas = CGContext(data: nil, width: 80, height: 80, bitsPerComponent: 8, bytesPerRow: 320,
                                     space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let bytes = canvas.data?.assumingMemoryBound(to: UInt8.self) else {
            throw AppCheckFailure("Cannot render scroll thumb")
        }
        canvas.clear(CGRect(x: 0, y: 0, width: 80, height: 80))
        canvas.translateBy(x: 40, y: 40)
        canvas.scaleBy(x: 2, y: 2)
        canvas.translateBy(x: -knob.midX, y: -knob.midY)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: canvas, flipped: false)
        bar.drawKnob()
        NSGraphicsContext.restoreGraphicsState()
        let row = (0..<80).map { bytes[40 * 320 + $0 * 4 + 3] }.filter { $0 != 0 }
        let column = (0..<80).filter { bytes[$0 * 320 + 40 * 4 + 3] != 0 }
        try expect(row.count == 6 && row.allSatisfy { (50...52).contains($0) } && column.count == 56,
                   "The default thumb should paint at 3 × 28 pt with 20 percent opacity")
        withExtendedLifetime(canvas) {}
    }
}
