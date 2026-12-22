import SwiftUI

/// The hairline has already been deducted from the available width.
struct SessionPaneLayout {
    let available: CGFloat
    let automatic: CGFloat
    let pixel: CGFloat

    func listWidth(_ preferred: CGFloat?) -> CGFloat {
        let width = preferred.flatMap { $0.isFinite ? $0 : nil } ?? automatic
        let maximum = ((available - DesignTokens.minimumConversationWidth) / pixel).rounded(.down) * pixel
        return min(maximum, max(DesignTokens.minimumSessionListWidth, (width / pixel).rounded() * pixel))
    }
}

struct ResizableSessionPanes<List: View, Conversation: View>: View {
    @Environment(\.appLanguage) private var lang
    @Environment(\.colorSchemeContrast) private var contrast
    let layout: SessionPaneLayout
    @Binding var preferred: CGFloat?
    @ViewBuilder let list: () -> List
    @ViewBuilder let conversation: () -> Conversation
    @ViewState private var dragging: CGFloat?
    @ViewState private var hovered = false

    var body: some View {
        let width = layout.listWidth(dragging ?? preferred)
        HStack(spacing: 0) {
            list().frame(width: width)
            Hairline(axis: .vertical)
                .overlay {
                    if hovered || dragging != nil {
                        Rectangle().fill(Color.primary.opacity(contrast == .increased ? 0.24 : 0.10))
                            .frame(width: 1).allowsHitTesting(false)
                    }
                    SessionDivider(width: width) { value in
                        let next = layout.listWidth(value)
                        if dragging != next { dragging = next }
                    } finish: { value in
                        // Save only the requested width. A small window can
                        // temporarily clamp it without changing the preference.
                        preferred = value.map { layout.listWidth($0) }
                        dragging = nil
                    }
                    .frame(width: 10)
                    .onHover { hovered = $0 }
                    .help(lang.text("Drag to resize. Double-click to reset."))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(lang.text("Session list width"))
                    .accessibilityValue(lang.number(Int(width.rounded())))
                    .accessibilityAdjustableAction { direction in
                        preferred = layout.listWidth(width + (direction == .increment ? 16 : -16))
                    }
                    .accessibilityAction(named: Text(lang.text("Reset width"))) { preferred = nil }
                }
                .zIndex(1)
            conversation().frame(width: layout.available - width)
        }
    }
}

/// Use window coordinates so the divider can follow the pointer without
/// changing the origin of the drag. The hit area overlaps both pane margins.
private struct SessionDivider: NSViewRepresentable {
    let width: CGFloat
    let resize: (CGFloat) -> Void
    let finish: (CGFloat?) -> Void

    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ view: Handle, context: Context) { view.divider = self }
    static func dismantleNSView(_ view: Handle, coordinator: ()) { view.divider = nil }

    final class Handle: NSView {
        var divider: SessionDivider?
        private var origin: CGFloat?
        private var moved = false

        override var mouseDownCanMoveWindow: Bool { false }
        override func resetCursorRects() {
            super.resetCursorRects()
            addCursorRect(bounds, cursor: .resizeLeftRight)
        }

        override func mouseDown(with event: NSEvent) {
            guard let divider else { return }
            moved = false
            if event.clickCount == 2 {
                origin = nil
                divider.finish(nil)
            } else {
                origin = event.locationInWindow.x - divider.width
            }
        }

        override func mouseDragged(with event: NSEvent) {
            guard let origin else { return }
            moved = true
            divider?.resize(event.locationInWindow.x - origin)
        }

        override func mouseUp(with event: NSEvent) {
            if moved, let origin { divider?.finish(event.locationInWindow.x - origin) }
            origin = nil
            moved = false
        }
    }
}
