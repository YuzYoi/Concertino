import SwiftUI

/// Optical drawings use a 32-unit square with round terminals. The small set
/// omits hairlines and opens narrow spaces instead of shrinking a large icon.
struct ScoreDrawing {
    static let count = 12
    private enum Size: Int, CaseIterable { case small, compact, regular, large }
    private let size: Size
    var small: Bool { size == .small }
    var compact: Bool { small || size == .compact }
    var large: Bool { size == .large }
    var ink = Stroke()
    var trim = Stroke()
    var detail = Stroke()
    var angle: Double = 0

    private init(_ index: Int, _ size: Size, mystery: Bool) {
        self.size = size
        if mystery { clue(index) } else { instrument(index) }
    }

    // Every row reuses the same immutable geometry, including its miniature.
    private static let musicSet = library(mystery: false)
    private static let mysterySet = library(mystery: true)

    private static func library(mystery: Bool) -> [[Self]] {
        Size.allCases.map { size in
            (0..<count).map { Self($0, size, mystery: mystery) }
        }
    }

    static func artwork(_ index: Int, size: CGFloat, mystery: Bool) -> Self {
        let level: Size
        switch size {
        case ..<20: level = .small
        case ..<26: level = .compact
        case ..<36: level = .regular
        default: level = .large
        }
        return (mystery ? mysterySet : musicSet)[level.rawValue][index]
    }

    /// Cubic and quadratic controls precede the endpoint. Ovals use their
    /// center and radii, so concentric rings share exactly the same center.
    struct Stroke {
        private(set) var path = Path()
        mutating func move(_ x: CGFloat, _ y: CGFloat) { path.move(to: CGPoint(x: x, y: y)) }
        mutating func to(_ x: CGFloat, _ y: CGFloat) { path.addLine(to: CGPoint(x: x, y: y)) }
        mutating func close() { path.closeSubpath() }
        mutating func line(_ x: CGFloat, _ y: CGFloat, _ x2: CGFloat, _ y2: CGFloat) {
            move(x, y)
            to(x2, y2)
        }
        mutating func quad(_ a: CGFloat, _ b: CGFloat, _ x: CGFloat, _ y: CGFloat) {
            path.addQuadCurve(to: CGPoint(x: x, y: y), control: CGPoint(x: a, y: b))
        }
        mutating func curve(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat, _ x: CGFloat, _ y: CGFloat) {
            path.addCurve(to: CGPoint(x: x, y: y), control1: CGPoint(x: a, y: b), control2: CGPoint(x: c, y: d))
        }
        mutating func oval(_ x: CGFloat, _ y: CGFloat, _ rx: CGFloat, _ ry: CGFloat) {
            path.addEllipse(in: CGRect(x: x - rx, y: y - ry, width: rx * 2, height: ry * 2))
        }
        mutating func ring(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) { oval(x, y, radius, radius) }
        mutating func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ corner: CGFloat) {
            path.addRoundedRect(in: CGRect(x: x, y: y, width: w, height: h),
                                cornerSize: CGSize(width: corner, height: corner))
        }
    }
}

struct ScoreGlyph: View {
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.displayScale) private var displayScale
    let index: Int
    let size: CGFloat
    var mystery = false

    var body: some View {
        let drawing = ScoreDrawing.artwork((0..<ScoreDrawing.count).contains(index) ? index : 0, size: size, mystery: mystery)
        let weight: CGFloat = contrast == .increased ? 1.18 : 1
        // Keep the three strokes as vector shapes. An offscreen Canvas per
        // tiny header motif adds a large transient surface during navigation.
        let side = max(1, (size * displayScale).rounded()) / displayScale
        let width = (0.68 + side * 0.019) / (side / 32) * weight
        ZStack(alignment: .topLeading) {
            drawing.detail.path.stroke(Color.primary, style: StrokeStyle(lineWidth: width * 0.70, lineCap: .round, lineJoin: .round))
            drawing.ink.path.stroke(Color.primary, style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
            drawing.trim.path.stroke(Color.primary, style: StrokeStyle(lineWidth: width * 0.87, lineCap: .round, lineJoin: .round))
        }
        .frame(width: 32, height: 32)
        .scaleEffect(side / 32)
        .rotationEffect(.degrees(drawing.angle))
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
