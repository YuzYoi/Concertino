import SwiftUI

/// The room list has a stable symbol of its own. Individual rooms retain their chosen motifs.
struct GroupRailMark: View {
    @AppStorage(ScoreTheme.preferenceKey) private var theme = ScoreTheme.music
    @Environment(\.colorGroupAvatars) private var colored

    var body: some View {
        let artwork = GroupRailArt.mark(theme: theme, colored: colored)
        Canvas { context, size in
            context.scaleBy(x: size.width / 36, y: size.height / 36)
            for layer in artwork.layers {
                let paint: GraphicsContext.Shading
                if let rgb = layer.rgb {
                    paint = .color(Color(.sRGB, red: Double(rgb >> 16) / 255,
                                         green: Double(rgb >> 8 & 255) / 255, blue: Double(rgb & 255) / 255))
                } else {
                    paint = .foreground
                }
                context.fill(Path(layer.path), with: paint)
            }
        }
    }
}

/// Paths use a 36-unit grid for the 18 pt rail. Ink borrows the surrounding button's foreground.
@MainActor
private struct GroupRailArt {
    struct Layer {
        let path: CGPath
        let rgb: UInt32?
    }
    private(set) var layers: [Layer] = []
    let colored: Bool
    private var transform = CGAffineTransform.identity

    private static let music = GroupRailArt(theme: .music, colored: false)
    private static let band = GroupRailArt(theme: .music, colored: true)
    private static let mystery = GroupRailArt(theme: .mystery, colored: false)
    private static let detective = GroupRailArt(theme: .mystery, colored: true)

    static func mark(theme: ScoreTheme, colored: Bool) -> Self {
        switch theme {
        case .music: colored ? band : music
        case .mystery: colored ? detective : mystery
        }
    }

    private init(theme: ScoreTheme, colored: Bool) {
        self.colored = colored
        switch theme {
        case .music: guitar()
        case .mystery: glasses()
        }
    }

    private mutating func fill(_ path: CGPath, _ rgb: UInt32? = nil) {
        var matrix = transform
        if let path = path.copy(using: &matrix) {
            layers.append(Layer(path: path, rgb: colored ? rgb : nil))
        }
    }

    private mutating func stroke(_ path: CGPath, _ width: CGFloat, _ rgb: UInt32 = 0x282338) {
        fill(path.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 2), rgb)
    }

    private func line(_ x: CGFloat, _ y: CGFloat, _ a: CGFloat, _ b: CGFloat) -> CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: x, y: y))
        path.addLine(to: CGPoint(x: a, y: b))
        return path
    }

    private func oval(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGPath {
        CGPath(ellipseIn: CGRect(x: x, y: y, width: w, height: h), transform: nil)
    }

    private func path(_ build: (CGMutablePath) -> Void) -> CGPath {
        let path = CGMutablePath()
        build(path)
        return path
    }

    private mutating func guitar() {
        transform = CGAffineTransform(translationX: 2.2, y: 1.5).scaledBy(x: 0.93, y: 0.93)
        let bubble = path {
            $0.start(5.2, 2.4)
            $0.line(10.7, 2.4)
            $0.cubic(15.4, 2.4, 15.4, 10.5, 10.7, 10.5)
            $0.line(9, 10.5)
            $0.line(5.3, 13.3)
            $0.line(5.5, 10.5)
            $0.cubic(0.4, 10.5, 0.4, 2.4, 5.2, 2.4)
            $0.closeSubpath()
        }
        if colored {
            fill(bubble, 0xFF95B5)
            stroke(path { $0.start(4.6, 3.8); $0.quad(5.1, 3.5, 8.6, 3.6) }, 0.8, 0xFFD6E0)
        }
        stroke(bubble, colored ? 1.25 : 2.1)
        for x: CGFloat in [5, 8, 11] { fill(oval(x - 0.85, 5.6, 1.7, 1.7), 0x5B2749) }

        let flag = path {
            $0.start(29.6, 29.6)
            $0.line(29.6, 20.5)
            $0.cubic(30.3, 22.3, 34.3, 22.8, 33.3, 26.1)
        }
        stroke(flag, 2.2, 0x337AB4)
        fill(oval(23.9, 26.9, 6.8, 5.4), 0x438ECC)
        if colored {
            stroke(path { $0.start(25.2, 29.2); $0.quad(25.5, 28.4, 27.2, 28.2) }, 0.9, 0xB5EBFC)
        }

        transform = transform.translatedBy(x: 11.6, y: 24.3).rotated(by: .pi / 4)
        let body = path {
            $0.start(-2, -6.4)
            $0.cubic(-11, -6.4, -4.3, -1.9, -7.1, 1.3)
            $0.cubic(-10.3, 5.1, -7.1, 10.4, 0, 10.4)
            $0.cubic(7.3, 10.4, 9.7, 5.1, 6.6, 1.4)
            $0.cubic(4.5, -1.1, 7.4, -3.2, 6, -5.8)
            $0.cubic(5.1, -3.5, 2.9, -2.7, 2, -3.7)
        }
        let neck = path {
            $0.start(-2, -6.4)
            $0.line(-1.8, -23.3)
            $0.line(-2.6, -24.8)
            $0.line(-2.6, -29)
            $0.quad(0, -28, 2.6, -29)
            $0.line(2.6, -24.8)
            $0.line(1.8, -23.3)
            $0.line(2, -3.7)
        }
        if colored {
            fill(body, 0x383443)
            fill(path {
                $0.addPath(neck)
                $0.line(-2, -3.7)
            }, 0x865249)
            stroke(line(-6, 4.6, -5, 6.5), 1.3, 0x756B77)
            for y: CGFloat in [-20, -16, -12, -8] { stroke(line(-1.7, y, 1.7, y), 0.8, 0xF9CD8E) }
            stroke(line(-1.56, -23.3, 1.56, -23.3), 1.2, 0xFFE1A7)
            fill(oval(3.8, 3.1, 1.8, 1.8), 0xFFC35E)
        }
        stroke(body, colored ? 1.3 : 2.25)
        if colored { stroke(body, 0.66, 0xFFCA70) }
        stroke(neck, colored ? 1.2 : 1.95, 0x453448)
        if colored {
            stroke(line(-1.95, -2.5, 1.95, -2.5), 1.75, 0xF4C164)
            for x: CGFloat in [-0.55, 0.55] {
                stroke(line(x, -23.2, x, -2.5), 0.4, 0xF9D697)
            }
        }
        for x: CGFloat in [-1, 1] {
            stroke(line(2.6 * x, -27.5, 3.5 * x, -27.5), 1.6, 0xD49438)
            stroke(line(2.6 * x, -24.7, 3.5 * x, -24.7), 1.6, 0xD49438)
        }
        stroke(line(-2.3, 0.4, 2.3, 0.4), 2.1, 0xEFAD4A)
        stroke(line(-2.3, 4, 2.3, 4), 1.65, 0xFFE09F)
    }

    private mutating func glasses() {
        let bridge = path {
            $0.start(14.9, 8.9)
            $0.quad(18, 6.1, 21.1, 8.9)
        }
        stroke(bridge, 2.2, 0x42465C)
        let lens = path {
            $0.start(3.5, 4.3)
            $0.cubic(6.7, 3.8, 11.3, 3.9, 14.3, 4.9)
            $0.cubic(16.1, 5.4, 14.8, 12.2, 13.3, 13.9)
            $0.cubic(11.7, 15.7, 6.7, 15.4, 5, 13.8)
            $0.cubic(3.3, 12.2, 2, 4.6, 3.5, 4.3)
            $0.closeSubpath()
        }
        let ribbon = path {
            $0.start(15.05, 23.65)
            $0.cubic(13, 21.3, 7.2, 18.9, 5.8, 19.7)
            $0.cubic(4.3, 20.5, 5.6, 24.1, 6.2, 25.4)
            $0.cubic(5.9, 27.6, 4.4, 31.5, 5.7, 31.8)
            $0.cubic(7.5, 32.3, 12.2, 31.2, 15.05, 28.55)
        }
        for reflected in [false, true] {
            transform = reflected ? CGAffineTransform(translationX: 36, y: 0).scaledBy(x: -1, y: 1) : .identity
            if colored {
                fill(lens, 0xA6D7EB)
                fill(path {
                    $0.start(3.5, 5.1)
                    $0.quad(8, 4.1, 13.7, 5.5)
                    $0.line(7.7, 14.3)
                    $0.quad(3.3, 14.2, 3.5, 5.1)
                }, 0xD8F2FF)
            }
            stroke(lens, colored ? 2.15 : 2.3, 0x343549)
            if colored {
                stroke(path { $0.start(4.4, 4.6); $0.quad(8.1, 4.1, 12.9, 4.9) }, 0.85, 0x7788A4)
            }
            stroke(line(2.2, 6.3, 2.9, 6.3), 2.45)
            if colored { fill(oval(1.5, 5.6, 1.6, 1.6), 0xF3B154) }
            if colored {
                fill(ribbon, 0xED3141)
                fill(path {
                    $0.start(6.2, 24.5)
                    $0.quad(9.1, 28.6, 15.05, 26.4)
                    $0.line(15.05, 28.55)
                    $0.quad(9.3, 32.5, 5.7, 31.4)
                    $0.line(6.1, 26.1)
                }, 0xBD1C36)
                stroke(path { $0.start(6.8, 21.1); $0.quad(8.1, 20.9, 10.1, 22) }, 1.2, 0xFF9390)
            }
            stroke(ribbon, colored ? 1.35 : 2.1)
            stroke(path { $0.start(15.05, 26.8); $0.quad(14, 25.5, 11.1, 25.2) }, colored ? 1.2 : 1.7, 0x821632)
        }
        transform = .identity
        stroke(line(6.6, 9.9, 8.4, 7.6), 1.5, 0xFFFFFF)
        stroke(line(23.8, 10.1, 25.6, 7.8), 1.5, 0xFFFFFF)
        let knot = CGPath(roundedRect: CGRect(x: 15.1, y: 22.2, width: 5.8, height: 7.7),
                          cornerWidth: 1.9, cornerHeight: 1.9, transform: nil)
        if colored {
            fill(knot, 0xE42238)
            stroke(path { $0.start(16.5, 24.5); $0.quad(16.5, 23.6, 18.2, 23.6) }, 1.1, 0xFF8992)
        }
        stroke(knot, colored ? 1.4 : 2)
    }
}

private extension CGMutablePath {
    func start(_ x: CGFloat, _ y: CGFloat) { move(to: CGPoint(x: x, y: y)) }
    func line(_ x: CGFloat, _ y: CGFloat) { addLine(to: CGPoint(x: x, y: y)) }
    func quad(_ a: CGFloat, _ b: CGFloat, _ x: CGFloat, _ y: CGFloat) {
        addQuadCurve(to: CGPoint(x: x, y: y), control: CGPoint(x: a, y: b))
    }
    func cubic(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat, _ x: CGFloat, _ y: CGFloat) {
        addCurve(to: CGPoint(x: x, y: y), control1: CGPoint(x: a, y: b), control2: CGPoint(x: c, y: d))
    }
}
