import SwiftUI

// Keep AppKit's animated knob, dragging, fade and accessibility. Only the slot
// normally painted behind the knob on hover is omitted.
final class SessionScroller: NSScroller {
    override class var isCompatibleWithOverlayScrollers: Bool { true }
    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}
}

struct SessionScrollIndicator: NSViewRepresentable {
    final class Anchor: NSView {
        private weak var installedIn: NSScrollView?
        private weak var replacement: SessionScroller?
        private var original: NSScroller?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { restore() } else { attach() }
        }

        func attach() {
            guard window != nil, let scroll = enclosingScrollView, let current = scroll.verticalScroller,
                  !(current is SessionScroller) else { return }
            restore()
            let indicator = SessionScroller(frame: current.frame)
            indicator.controlSize = current.controlSize
            original = current
            installedIn = scroll
            replacement = indicator
            scroll.verticalScroller = indicator
        }

        func restore() {
            if let scroll = installedIn, let replacement, scroll.verticalScroller === replacement {
                scroll.verticalScroller = original
            }
            installedIn = nil
            replacement = nil
            original = nil
        }
    }

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ anchor: Anchor, context: Context) {
        DispatchQueue.main.async { [weak anchor] in anchor?.attach() }
    }
    static func dismantleNSView(_ anchor: Anchor, coordinator: ()) { anchor.restore() }
}
