import AppKit
import CoreText

enum ScoreMark {
    // Use the system music glyph's vector outline so the clef stays monochrome at status-item size.
    static let clef: CGPath? = {
        let font = CTFontCreateWithName("AppleSymbols" as CFString, 96, nil)
        let text = NSAttributedString(string: "𝄞", attributes: [.font: font])
        let runs = CTLineGetGlyphRuns(CTLineCreateWithAttributedString(text)) as! [CTRun]
        guard let run = runs.first, CTRunGetGlyphCount(run) > 0 else { return nil }
        let attributes = CTRunGetAttributes(run) as NSDictionary
        let face = (attributes[kCTFontAttributeName] as! CTFont)
        var glyph: CGGlyph = 0
        CTRunGetGlyphs(run, CFRange(location: 0, length: 1), &glyph)
        return CTFontCreatePathForGlyph(face, glyph, nil)
    }()

    static func draw(in rect: CGRect, context: CGContext, ink: CGColor, tile: Bool) {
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
            context.translateBy(x: 16, y: 16)
            context.scaleBy(x: 0.68, y: 0.68)
        }
        context.translateBy(x: 50, y: 50)
        context.rotate(by: 12 * .pi / 180)
        context.translateBy(x: -50, y: -50)
        // Bravura uses a 0.13-space staff stroke and a 7.024-space G clef.
        // At status-item size, open the stroke slightly for optical legibility.
        let space: CGFloat = 11.4, gLine: CGFloat = 40
        context.setStrokeColor(ink)
        context.setFillColor(ink)
        context.setLineWidth(space * (side <= 32 ? 0.23 : 0.13))
        context.setLineCap(.round)
        for i in 0..<5 {
            let y = gLine + CGFloat(i - 1) * space
            context.move(to: CGPoint(x: 7, y: y))
            context.addLine(to: CGPoint(x: 93, y: y))
        }
        context.strokePath()
        if let path = clef {
            let box = path.boundingBoxOfPath
            let sx = 2.684 * space / box.width, sy = 7.024 * space / box.height
            // Slide up the sloping staff. The small optical lift stays inside the G-line stroke.
            let left = 23 + 0.65 * space
            context.translateBy(x: left - box.minX * sx, y: gLine + 0.06 * space - 2.632 * space - box.minY * sy)
            context.scaleBy(x: sx, y: sy)
            context.addPath(path)
            context.fillPath()
        }
    }

    static func image(size: NSSize, white: Bool = false, tile: Bool = false) -> NSImage {
        let image = NSImage(size: size, flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let ink = white ? NSColor.white : tile ? .black : .labelColor
            draw(in: rect, context: context, ink: ink.cgColor, tile: tile)
            return true
        }
        image.isTemplate = false
        return image
    }
}
