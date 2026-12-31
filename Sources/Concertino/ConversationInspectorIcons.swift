import SwiftUI

struct InspectorMark: View {
    var active: Bool
    var body: some View {
        Path { path in
            for y: CGFloat in [5.5, 12.5] {
                path.addEllipse(in: CGRect(x: 2.9, y: y - 1.9, width: 3.8, height: 3.8))
                path.move(to: CGPoint(x: 9.45, y: y))
                path.addLine(to: CGPoint(x: 15.1, y: y))
            }
        }
        .stroke(style: StrokeStyle(lineWidth: 1.13, lineCap: .round))
        .frame(width: 18, height: 18)
        .foregroundStyle(active ? Color.primary : Color.primary.opacity(0.64))
    }
}
/// Both signs share the same outer silhouette. The three hollow nodes
/// touch the centerline at their rims, so the stem never crosses a node.
struct RepositoryMark: Shape {
    enum Kind { case branch, request }
    let kind: Kind
    func path(in rect: CGRect) -> Path {
        let point = CGFloat(1.72)
        let top = CGFloat(4.5)
        let bottom = CGFloat(13.5)
        let stem = CGFloat(4.75)
        let end = CGFloat(13.25)
        let other: CGFloat = kind == .branch ? top : 10.75
        var result = Path()
        func node(_ x: CGFloat, _ y: CGFloat) {
            result.addEllipse(in: CGRect(x: x - point, y: y - point, width: 2 * point, height: 2 * point))
        }
        node(stem, top)
        node(stem, bottom)
        node(end, other)
        result.move(to: CGPoint(x: stem, y: top + point))
        result.addLine(to: CGPoint(x: stem, y: bottom - point))
        switch kind {
        case .branch:
            result.move(to: CGPoint(x: stem, y: 11.5))
            result.addCurve(
                to: CGPoint(x: 7.55, y: 9), control1: CGPoint(x: stem, y: 9.75), control2: CGPoint(x: 5.7, y: 9))
            result.addLine(to: CGPoint(x: 10.6, y: 9))
            result.addCurve(
                to: CGPoint(x: end, y: top + point), control1: CGPoint(x: 12.5, y: 9),
                control2: CGPoint(x: end, y: 8.15))
        case .request:
            result.move(to: CGPoint(x: 5.6, y: top + 1.52))
            result.addCurve(
                to: CGPoint(x: end - point, y: other), control1: CGPoint(x: 6.6, y: 8.65),
                control2: CGPoint(x: 8.45, y: 10.75))
        }
        let s = min(rect.width, rect.height) / 18
        return result.applying(
            CGAffineTransform(translationX: rect.midX - s * 9, y: rect.midY - s * 9).scaledBy(x: s, y: s))
    }
}
struct RepositoryGlyph: View {
    let kind: RepositoryMark.Kind
    var body: some View {
        RepositoryMark(kind: kind).stroke(style: StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round))
            .frame(width: RailGlyph.side, height: RailGlyph.side).accessibilityHidden(true)
    }
}
