import SwiftUI

/// Mac and iPhone share an 18-point optical grid. Touch targets are sized separately.
enum WorkspaceSymbol {
    static let side: CGFloat = 18
    static let hover = Animation.easeOut(duration: 0.12)
    static let preferences = "slider.horizontal.3"
    static let search = "magnifyingglass"
    static let compose = "square.and.pencil"
    static let mention = "at"
    static let colorKey = "concertino.colorAgentIcons"

    // Account for the transparent space inside the original agent artwork.
    static func artwork(antigravity: Bool, in box: CGFloat) -> CGFloat {
        box * (antigravity ? 19 : 17) / side
    }
}

private struct ColorAgentIcons: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var colorAgentIcons: Bool {
        get { self[ColorAgentIcons.self] }
        set { self[ColorAgentIcons.self] = newValue }
    }
}

/// The tab and lower edge stay put as the front of the folder opens.
struct ProjectFolderOutline: Shape {
    static let stroke = StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round)
    var opening: CGFloat
    var animatableData: CGFloat {
        get { opening }
        set { opening = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let t = min(1, max(0, opening))
        let inset = t * 1.8
        let edge = 8.75 - t * 1.25
        let hinge = CGPoint(x: 1.5, y: 13)
        var path = Path()
        // When closed, the front panel already draws the left edge below the seam.
        // Start the back at the seam so the two strokes meet without retracing it.
        path.move(to: t == 0 ? CGPoint(x: hinge.x, y: edge) : hinge)
        path.addLine(to: CGPoint(x: 1.5, y: 5))
        path.addQuadCurve(to: CGPoint(x: 3.5, y: 3), control: CGPoint(x: 1.5, y: 3))
        path.addLine(to: CGPoint(x: 6, y: 3))
        path.addCurve(to: CGPoint(x: 9.5, y: 4.75), control1: CGPoint(x: 7.8, y: 3),
                      control2: CGPoint(x: 7.7, y: 4.75))
        path.addLine(to: CGPoint(x: 14.5 - inset, y: 4.75))
        path.addQuadCurve(to: CGPoint(x: 16.5 - inset, y: 7), control: CGPoint(x: 16.5 - inset, y: 4.75))
        path.addLine(to: CGPoint(x: 16.5 - inset, y: edge))
        path.move(to: hinge)
        path.addQuadCurve(to: CGPoint(x: 3.5, y: 15), control: CGPoint(x: 1.5, y: 15))
        path.addLine(to: CGPoint(x: 14.5 - inset, y: 15))
        path.addQuadCurve(to: CGPoint(x: 16.5 - inset, y: 13.2), control: CGPoint(x: 16.5 - 0.5 * t - inset, y: 15))
        path.addLine(to: CGPoint(x: 16.5, y: edge + t * 1.5))
        path.addQuadCurve(to: CGPoint(x: 16.5 - t * 1.3, y: edge), control: CGPoint(x: 16.5, y: edge))
        // Keep the curve tangent to the sloping left edge at every opening angle.
        let corner = CGPoint(x: hinge.x + 2.35 * t, y: edge)
        let join = CGPoint(x: corner.x + (hinge.x - corner.x) * 0.24 * t,
                           y: edge + (hinge.y - edge) * 0.24 * t)
        path.addLine(to: CGPoint(x: corner.x + t * 1.35, y: edge))
        path.addQuadCurve(to: join, control: corner)
        path.closeSubpath()
        let scale = min(rect.width, rect.height) / 18
        return path.applying(CGAffineTransform(translationX: rect.midX - 9 * scale, y: rect.midY - 9 * scale)
            .scaledBy(x: scale, y: scale))
    }
}

struct ProjectFolderGlyph: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var open = false
    var side: CGFloat = WorkspaceSymbol.side

    private var stroke: StrokeStyle {
        var style = ProjectFolderOutline.stroke
        style.lineWidth *= side / WorkspaceSymbol.side
        return style
    }

    var body: some View {
        ProjectFolderOutline(opening: open ? 1 : 0)
            .stroke(style: stroke)
            .frame(width: side, height: side)
            .animation(reduceMotion ? nil : WorkspaceSymbol.hover, value: open)
            .accessibilityHidden(true)
    }
}

struct SendArrow: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: 14, y: 19.3))
        path.addLine(to: CGPoint(x: 14, y: 8.9))
        path.move(to: CGPoint(x: 9.4, y: 13))
        path.addLine(to: CGPoint(x: 14, y: 8.4))
        path.addLine(to: CGPoint(x: 18.6, y: 13))
        let scale = min(rect.width, rect.height) / 28
        return path.applying(CGAffineTransform(translationX: rect.midX - 14 * scale, y: rect.midY - 14 * scale)
            .scaledBy(x: scale, y: scale))
    }

    static func stroke(for diameter: CGFloat) -> StrokeStyle {
        StrokeStyle(lineWidth: 1.2 * diameter / 28, lineCap: .round, lineJoin: .miter)
    }
}
