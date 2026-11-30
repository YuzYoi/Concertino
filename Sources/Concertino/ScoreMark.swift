import AppKit

enum ScoreMark {
    // One continuous outline keeps the head, stem and flag joined at menu-bar size.
    private static let note: CGPath = {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 47, y: 33))
        path.addLine(to: CGPoint(x: 47, y: 86))
        path.addQuadCurve(to: CGPoint(x: 50, y: 90), control: CGPoint(x: 47, y: 90))
        path.addQuadCurve(to: CGPoint(x: 54, y: 86), control: CGPoint(x: 52.5, y: 90))
        path.addCurve(to: CGPoint(x: 68, y: 69), control1: CGPoint(x: 57, y: 79), control2: CGPoint(x: 63, y: 74))
        path.addCurve(to: CGPoint(x: 66, y: 37), control1: CGPoint(x: 78, y: 59), control2: CGPoint(x: 77, y: 48))
        path.addQuadCurve(to: CGPoint(x: 63, y: 40), control: CGPoint(x: 61.5, y: 33))
        path.addCurve(to: CGPoint(x: 54, y: 65), control1: CGPoint(x: 71, y: 53), control2: CGPoint(x: 68, y: 60))
        path.addLine(to: CGPoint(x: 54, y: 25))
        path.addCurve(to: CGPoint(x: 36, y: 10), control1: CGPoint(x: 54, y: 17), control2: CGPoint(x: 46, y: 10))
        path.addCurve(to: CGPoint(x: 24, y: 20), control1: CGPoint(x: 28, y: 9), control2: CGPoint(x: 22, y: 13))
        path.addCurve(to: CGPoint(x: 47, y: 33), control1: CGPoint(x: 25, y: 28), control2: CGPoint(x: 37, y: 35))
        path.closeSubpath()
        return path
    }()

    private static func drawStaff(in context: CGContext, ink: CGColor, phase: CGFloat) {
        let progress = phase * phase * (3 - 2 * phase)
        let center = -38 + 176 * progress
        guard let clear = ink.copy(alpha: 0), let line = ink.copy(alpha: ink.alpha * 0.72),
              let gradient = CGGradient(colorsSpace: nil, colors: [clear, line, line, clear] as CFArray,
                                        locations: [0, 0.28, 0.72, 1]) else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.setLineWidth(2.3)
        context.setLineCap(.round)
        for line in -2...2 {
            let near = 46 + CGFloat(line) * 10
            let far = 52 + CGFloat(line) * 7
            context.move(to: CGPoint(x: 7, y: near))
            context.addCurve(to: CGPoint(x: 93, y: far),
                             control1: CGPoint(x: 33, y: near - 12 + 7 * progress),
                             control2: CGPoint(x: 64, y: far + 12 - 7 * progress))
        }
        context.replacePathWithStrokedPath()
        context.clip()
        context.drawLinearGradient(gradient, start: CGPoint(x: center - 45, y: 50),
                                   end: CGPoint(x: center + 45, y: 50), options: [])
    }

    static func draw(in rect: CGRect, context: CGContext, ink: CGColor, tile: Bool, phase: CGFloat = 0) {
        context.saveGState()
        defer { context.restoreGState() }
        let side = min(rect.width, rect.height)
        context.translateBy(x: rect.midX - side / 2, y: rect.midY - side / 2)
        context.scaleBy(x: side / 100, y: side / 100)
        if tile {
            let box = CGRect(x: 4, y: 4, width: 92, height: 92)
            let tilePath = CGPath(roundedRect: box, cornerWidth: 21, cornerHeight: 21, transform: nil)
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.addPath(tilePath)
            context.fillPath()
            context.setStrokeColor(CGColor(gray: 0.88, alpha: 1))
            context.setLineWidth(0.65)
            context.addPath(tilePath)
            context.strokePath()
            context.translateBy(x: 10, y: 10)
            context.scaleBy(x: 0.80, y: 0.80)
        }
        if phase > 0 && phase < 1 {
            drawStaff(in: context, ink: ink, phase: phase)
        }
        context.setFillColor(ink)
        context.addPath(note)
        context.fillPath()
    }

    static func image(size: NSSize, white: Bool = false, tile: Bool = false, phase: CGFloat = 0) -> NSImage {
        let image = NSImage(size: size, flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let ink = white ? NSColor.white : tile ? .black : .labelColor
            draw(in: rect, context: context, ink: ink.cgColor, tile: tile, phase: phase)
            return true
        }
        image.isTemplate = false
        return image
    }
}
