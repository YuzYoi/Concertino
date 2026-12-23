import SwiftUI

/// Role icons share one optical grid with the reasoning control.
struct EnsembleGlyph: View {
    let role: EnsembleRole?
    static let lineWidth: CGFloat = 1.25

    var body: some View {
        Self.path(for: role)
            .stroke(style: StrokeStyle(lineWidth: Self.lineWidth, lineCap: .round, lineJoin: .round))
            .foregroundStyle(Color.primary.opacity(0.68))
            .frame(width: 16, height: 16)
            .frame(width: 18, height: 18)
            .accessibilityHidden(true)
    }

    static func path(for role: EnsembleRole?) -> Path {
        var p = Path()
        func line(_ x: CGFloat, _ y: CGFloat, _ endX: CGFloat, _ endY: CGFloat) {
            p.move(to: CGPoint(x: x, y: y))
            p.addLine(to: CGPoint(x: endX, y: endY))
        }
        switch role {
        case .worker:
            p.addRoundedRect(in: CGRect(x: 1.25, y: 2, width: 13.5, height: 12), cornerSize: CGSize(width: 2.6, height: 2.6))
            line(4.25, 5.75, 6.5, 8)
            p.addLine(to: CGPoint(x: 4.25, y: 10.25))
            line(8.25, 10.25, 11.5, 10.25)
        case .designer:
            // A concave thumb rest keeps the palette legible at sidebar size.
            p.move(to: CGPoint(x: 8, y: 1.25))
            p.addCurve(to: CGPoint(x: 8, y: 14.75), control1: CGPoint(x: -0.8, y: 1.25), control2: CGPoint(x: -1.25, y: 14.75))
            p.addCurve(to: CGPoint(x: 9.4, y: 12.45), control1: CGPoint(x: 9.4, y: 14.75), control2: CGPoint(x: 10, y: 13.65))
            p.addCurve(to: CGPoint(x: 11.05, y: 9.8), control1: CGPoint(x: 8.7, y: 11.1), control2: CGPoint(x: 9.45, y: 9.8))
            p.addLine(to: CGPoint(x: 12.2, y: 9.8))
            p.addCurve(to: CGPoint(x: 14.75, y: 7.25), control1: CGPoint(x: 13.85, y: 9.8), control2: CGPoint(x: 14.75, y: 8.85))
            p.addCurve(to: CGPoint(x: 8, y: 1.25), control1: CGPoint(x: 14.75, y: 3.9), control2: CGPoint(x: 11.55, y: 1.25))
            p.closeSubpath()
            for dot in [CGPoint(x: 4.2, y: 8.3), CGPoint(x: 6.45, y: 4.9), CGPoint(x: 10.6, y: 5.4)] {
                p.addEllipse(in: CGRect(x: dot.x - 0.46, y: dot.y - 0.46, width: 0.92, height: 0.92))
            }
        case .qc:
            p.move(to: CGPoint(x: 8, y: 1))
            p.addLine(to: CGPoint(x: 14, y: 3.5))
            p.addLine(to: CGPoint(x: 14, y: 7.45))
            p.addQuadCurve(to: CGPoint(x: 8, y: 15), control: CGPoint(x: 14, y: 12.4))
            p.addQuadCurve(to: CGPoint(x: 2, y: 7.45), control: CGPoint(x: 2, y: 12.4))
            p.addLine(to: CGPoint(x: 2, y: 3.5))
            p.closeSubpath()
            line(5.35, 7.85, 7.15, 9.65)
            p.addLine(to: CGPoint(x: 10.85, y: 5.95))
        case .planner:
            for y: CGFloat in [3, 8, 13] {
                line(1.6, y, 2.8, y)
                line(5.9, y, 14.4, y)
            }
        case .composer:
            // The point sits at the lower left. Keep clear space above the baseline.
            p.move(to: CGPoint(x: 1.5, y: 14.5))
            p.addLine(to: CGPoint(x: 2.5, y: 10.35))
            p.addLine(to: CGPoint(x: 10.85, y: 2))
            p.addQuadCurve(to: CGPoint(x: 13.4, y: 2), control: CGPoint(x: 12.15, y: 0.75))
            p.addLine(to: CGPoint(x: 14, y: 2.6))
            p.addQuadCurve(to: CGPoint(x: 14, y: 5.15), control: CGPoint(x: 15.25, y: 3.85))
            p.addLine(to: CGPoint(x: 5.65, y: 13.5))
            p.closeSubpath()
            line(9.55, 3.3, 12.7, 6.45)
            line(9.25, 14.5, 14.5, 14.5)
        case nil:
            p.addArc(center: CGPoint(x: 8, y: 8.75), radius: 6.6,
                     startAngle: .degrees(143), endAngle: .degrees(397), clockwise: false)
            line(8, 8.75, 10.9, 5.85)
            line(5.2, 13.65, 10.8, 13.65)
        }
        return p
    }
}
