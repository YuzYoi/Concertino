import SwiftUI

/// A single divider separates the folder tree from every detail page.
/// Temporary constraints in a small window never replace the saved width.
struct SidebarSizing {
    let window: CGFloat
    let pixel: CGFloat
    var minimumDetail: CGFloat = DesignTokens.minimumConversationWidth

    func width(_ preferred: CGFloat?) -> CGFloat {
        let minimum = DesignTokens.railExpandedWidth
        let maximum = min(340, ((window - minimumDetail - pixel) / pixel).rounded(.down) * pixel)
        guard let preferred, preferred.isFinite else { return minimum }
        return max(minimum, min(maximum, (preferred / pixel).rounded() * pixel))
    }
}

struct SidebarDivider: View {
    @Environment(\.appLanguage) private var lang
    @Environment(\.colorSchemeContrast) private var contrast
    let sizing: SidebarSizing
    let width: CGFloat
    @Binding var preferred: CGFloat?
    @Binding var dragging: CGFloat?
    @ViewState private var hovered = false

    var body: some View {
        SessionDivider(width: width) { value in
            let next = sizing.width(value)
            if dragging != next { dragging = next }
        } finish: { value in
            preferred = value.map(sizing.width)
            dragging = nil
        }
        .frame(width: 10)
        .overlay {
            if hovered || dragging != nil {
                Rectangle().fill(Color.primary.opacity(contrast == .increased ? 0.24 : 0.10))
                    .frame(width: 1).allowsHitTesting(false)
            }
        }
        .onHover { hovered = $0 }
        .help(lang.text("Drag to resize. Double-click to reset."))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(lang.text("Sidebar width"))
        .accessibilityValue(lang.number(Int(width.rounded())))
        .accessibilityAdjustableAction { direction in
            preferred = sizing.width(width + (direction == .increment ? 16 : -16))
        }
        .accessibilityAction(named: Text(lang.text("Reset width"))) { preferred = nil }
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
