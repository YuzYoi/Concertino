import AppKit
import CoreText

struct ScoreMark {
    static let period: TimeInterval = 3.2
    static let duration = 4 * period
    private static let startAngle: CGFloat = -1.2
    private static let restDepth = (1 + cos(startAngle)) / 2
    private static let opacityExponent = log(0.43) / log(smooth((1 - restDepth - 0.06) / (restDepth - 0.06)))

    enum Note: Int, CaseIterable {
        case half, quarter, eighth, sixteenth, dottedQuarter, whole
    }
    static let noteheadCenter = CGPoint(x: 17, y: 86)

    enum Placement {
        case sidebar, menuBar, ensemble, appIcon

        var viewport: CGRect {
            switch self {
            case .sidebar, .menuBar: CGRect(x: 16, y: 3, width: 64, height: 74)
            // Ensemble rotates the resting pair as one unit. Center the visible
            // notes, including the lighter half note, on the rotation axis.
            case .ensemble: CGRect(x: 9, y: 3, width: 64, height: 74)
            // The static pair has a different optical center than the full orbit.
            case .appIcon: CGRect(x: -2, y: -4, width: 88, height: 88)
            }
        }
    }

    private static let parts: [[Note]] = [
        [.sixteenth, .half, .eighth, .quarter],
        [.half, .quarter, .sixteenth, .dottedQuarter],
    ]
    private let outlines: [CGPath]
    private let downward: [CGPath]
    let trebleClef: CGPath?

    static func fontURL(in bundle: Bundle) -> URL? {
        bundle.url(forResource: "Bravura", withExtension: "otf", subdirectory: "Marks/Bravura")
    }

    static let shared: ScoreMark = {
        #if SWIFT_PACKAGE
        let url = fontURL(in: AppResources.bundle)
        #else
        let url = fontURL(in: .main)
        #endif
        guard let url, let mark = ScoreMark(fontURL: url) else {
            preconditionFailure("Missing packaged Bravura score glyphs")
        }
        return mark
    }()

    init?(fontURL: URL) {
        guard let provider = CGDataProvider(url: fontURL as CFURL), let face = CGFont(provider) else { return nil }
        let font = CTFontCreateWithGraphicsFont(face, CGFloat(face.unitsPerEm), nil, nil)
        let scale = 97.96732 / 1011
        func outline(_ code: UniChar, x: CGFloat, y: CGFloat) -> CGPath? {
            var character = code, glyph: CGGlyph = 0
            var transform = CGAffineTransform(a: scale, b: 0, c: 0, d: -scale, tx: x, ty: y)
            guard CTFontGetGlyphsForCharacters(font, &character, &glyph, 1) else { return nil }
            return CTFontCreatePathForGlyph(font, glyph, &transform)
        }
        // The stemless whole note is wider. Center the glyph on the same
        // data point as the head of a stemmed note.
        guard let whole = outline(0xe1d2, x: 0, y: 0) else { return nil }
        var center = CGAffineTransform(translationX: Self.noteheadCenter.x - whole.boundingBoxOfPath.midX,
                                       y: Self.noteheadCenter.y - whole.boundingBoxOfPath.midY)
        guard let centeredWhole = whole.copy(using: &center) else { return nil }
        // Bravura supplies both stem directions. Rotating a flagged note
        // would put its flag on the wrong side.
        func notes(stemDown: Bool) -> [CGPath]? {
            let notes = [UniChar(0xe1d3), 0xe1d5, 0xe1d7, 0xe1d9].compactMap {
                outline($0 + (stemDown ? 1 : 0), x: Self.noteheadCenter.x - 166 * scale, y: Self.noteheadCenter.y)
            }
            guard notes.count == 4, let dot = outline(0xe1e7, x: 43, y: 85) else { return nil }
            let dotted = CGMutablePath()
            dotted.addPath(notes[Note.quarter.rawValue])
            dotted.addPath(dot)
            return notes + [dotted, centeredWhole]
        }
        guard let up = notes(stemDown: false), let down = notes(stemDown: true) else { return nil }
        outlines = up
        downward = down
        trebleClef = outline(0xe050, x: 0, y: 0)
    }

    func outline(for note: Note, stemDown: Bool = false) -> CGPath {
        (stemDown ? downward : outlines)[note.rawValue]
    }

    /// A separate 18 pt activity mark. Rotate around each notehead so the
    /// two front notes lean apart while a quieter third voice sits behind.
    struct ActivityMark {
        let foreground, background: CGPath
        let opacity: CGFloat = 0.32
    }

    static let activity: ActivityMark = {
        let front = CGMutablePath()
        let back = CGMutablePath()
        func add(_ note: Note, to path: CGMutablePath, x: CGFloat, y: CGFloat, tilt: CGFloat, size: CGFloat) {
            let position = CGAffineTransform(translationX: x, y: y)
                .rotated(by: tilt * .pi / 180)
                .scaledBy(x: size / 100, y: size / 100)
                .translatedBy(x: -noteheadCenter.x, y: -noteheadCenter.y)
            path.addPath(shared.outline(for: note), transform: position)
        }
        add(.eighth, to: back, x: 8.78, y: 8.26, tilt: -4, size: 8.16)
        add(.sixteenth, to: front, x: 3.99, y: 14.81, tilt: -11, size: 11.5)
        add(.quarter, to: front, x: 11.78, y: 12.36, tilt: 9, size: 10.5)
        return ActivityMark(foreground: front, background: back)
    }()

    private struct Voice {
        let angle, scale, depth, opacity: CGFloat
        let path: CGPath
    }

    private static func smooth(_ value: CGFloat) -> CGFloat {
        let t = min(1, max(0, value))
        return t * t * (3 - 2 * t)
    }

    private static func position(_ a: CGFloat) -> CGPoint {
        CGPoint(x: 48 + 0.64 * (24 * sin(a) + 5 * cos(a)), y: 36 + 0.64 * (-12 * sin(a) + 5 * cos(a)))
    }

    private static func noteScale(_ depth: CGFloat) -> CGFloat {
        0.4265 + (0.5 - 0.353) / cos(startAngle) * (depth - 0.5)
    }

    private func voice(_ part: Int, time: TimeInterval) -> Voice {
        let turn = time / Self.period + Self.startAngle / (2 * .pi) + CGFloat(part) * 0.5
        let angle = turn * 2 * .pi
        let depth = (1 + cos(angle)) / 2
        let depthOpacity = pow(Self.smooth((depth - 0.06) / (Self.restDepth - 0.06)), Self.opacityExponent)
        // Change glyphs at the back of the orbit. Keep only a fraction of a frame transparent
        // on either side of the swap, then bring the incoming gray note back into view.
        let passage = floor(turn + 0.5)
        let offset = turn - passage
        let secondsFromSwap = (0.5 - abs(offset)) * Self.period
        let reveal = Self.smooth((secondsFromSwap - 0.012) / (offset < 0 ? 0.12 : 0.16))
        let faintness = max(0, 1 - depthOpacity / 0.43)
        let opacity = depthOpacity + 0.205 * faintness * faintness * reveal
        let scale = Self.noteScale(depth)
        let position = Self.position(angle)
        let sequence = Self.parts[part]
        // Each new note enters on the far side of the orbit, while this voice is fully transparent.
        let note = sequence[Int(passage) % sequence.count]
        var transform = CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
                                          tx: position.x - 32.37438 * scale, ty: position.y - 48.98366 * scale)
        return Voice(angle: angle, scale: scale, depth: depth, opacity: opacity,
                     path: outline(for: note).copy(using: &transform)!)
    }

    private static func trail(in context: CGContext, angle: CGFloat, from: CGFloat, to: CGFloat) {
        for step in 0...16 {
            let a = angle - (from + (to - from) * CGFloat(step) / 16)
            let center = position(a), scale = noteScale((1 + cos(a)) / 2)
            let head = CGPoint(x: center.x + (noteheadCenter.x - 32.37438) * scale, y: center.y + (noteheadCenter.y - 48.98366) * scale)
            if step == 0 { context.move(to: head) } else { context.addLine(to: head) }
        }
        context.strokePath()
    }

    func draw(in rect: CGRect, context: CGContext, ink: CGColor, placement: Placement = .sidebar, time: TimeInterval = 0) {
        context.saveGState()
        defer { context.restoreGState() }
        // Only the tiny menu bar template needs a stroke. The page title uses the original outlines.
        let compact = placement == .menuBar
        var canvas = rect
        if placement == .appIcon {
            let side = min(rect.width, rect.height)
            let box = CGRect(x: rect.midX - side * 0.46, y: rect.midY - side * 0.46,
                             width: side * 0.92, height: side * 0.92)
            let background = CGPath(roundedRect: box, cornerWidth: side * 0.21, cornerHeight: side * 0.21, transform: nil)
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.setStrokeColor(CGColor(gray: 0.88, alpha: 1))
            context.setLineWidth(side * 0.0065)
            context.addPath(background)
            context.drawPath(using: .fillStroke)
            canvas = box
        }
        let viewport = placement.viewport
        let fit = min(canvas.width / viewport.width, canvas.height / viewport.height)
        context.translateBy(x: canvas.midX, y: canvas.midY)
        context.scaleBy(x: fit, y: -fit)
        context.translateBy(x: -viewport.midX, y: -viewport.midY)
        let elapsed = max(0, time).truncatingRemainder(dividingBy: Self.duration)
        let voices = [voice(0, time: elapsed), voice(1, time: elapsed)].sorted { $0.depth < $1.depth }
        context.setFillColor(ink)
        context.setStrokeColor(ink)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        for v in voices where v.opacity > 0 {
            context.setAlpha((compact ? 0.54 : 0.34) * v.opacity)
            context.setLineWidth(compact ? 3.6 : 2)
            Self.trail(in: context, angle: v.angle, from: 1.55, to: 1.16)
            context.setAlpha((compact ? 0.75 : 0.55) * v.opacity)
            context.setLineWidth(compact ? 3.8 : 2.2)
            Self.trail(in: context, angle: v.angle, from: 0.99, to: 0.55)
        }
        // Cut a small clearance in the trails around each note, including its fading silhouette.
        context.setBlendMode(.destinationOut)
        for v in voices where v.opacity > 0 {
            context.setAlpha(v.opacity)
            context.setLineWidth(9 * v.scale)
            context.addPath(v.path)
            context.drawPath(using: .fillStroke)
        }
        context.endTransparencyLayer()
        for v in voices where v.opacity > 0 {
            context.setAlpha(compact ? sqrt(v.opacity) : v.opacity)
            if compact { context.setLineWidth(0.38 / fit) }
            context.addPath(v.path)
            context.drawPath(using: compact ? .fillStroke : .fill)
        }
    }

    enum Badge: String {
        case system = "S", tun = "T"

        fileprivate var outline: CGPath? {
            let font = NSFont.systemFont(ofSize: 8, weight: .bold) as CTFont
            var character = rawValue.utf16.first!, glyph = CGGlyph()
            guard CTFontGetGlyphsForCharacters(font, &character, &glyph, 1) else { return nil }
            return CTFontCreatePathForGlyph(font, glyph, nil)
        }
    }

    // Keep the status item a constant width. Knock out the letter and a
    // narrow clearance so AppKit can tint the entire template in either theme.
    func menuBarImage(badge: Badge?) -> NSImage {
        let letter = badge?.outline
        let image = NSImage(size: NSSize(width: 24, height: 18), flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let ink = CGColor(gray: 0, alpha: 1)
            context.saveGState()
            defer { context.restoreGState() }
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            defer { context.endTransparencyLayer() }
            let center = letter == nil ? rect.midX + 1.5 : rect.minX + 8.75
            let mark = CGRect(x: center - 10, y: rect.midY - 10, width: 20, height: 20)
            draw(in: mark, context: context, ink: ink, placement: .menuBar)
            if let letter {
                let box = CGRect(x: rect.maxX - 10, y: rect.minY, width: 10, height: 9)
                let shape = CGPath(roundedRect: box, cornerWidth: 2.5, cornerHeight: 2.5, transform: nil)
                context.setBlendMode(.clear)
                context.setLineWidth(2)
                context.addPath(shape)
                context.strokePath()
                context.setBlendMode(.normal)
                context.setFillColor(ink)
                context.addPath(shape)
                context.fillPath()
                let bounds = letter.boundingBoxOfPath
                context.translateBy(x: box.midX - bounds.midX, y: box.midY - bounds.midY)
                context.setBlendMode(.clear)
                context.addPath(letter)
                context.fillPath()
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    @MainActor static let sidebarImage = shared.image(size: NSSize(width: 26, height: 26), placement: .sidebar)
    @MainActor static let ensembleImage = shared.image(size: NSSize(width: 30, height: 30), placement: .ensemble)

    private func image(size: NSSize, placement: Placement) -> NSImage {
        let image = NSImage(size: size, flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            draw(in: rect, context: context, ink: CGColor(gray: 0, alpha: 1), placement: placement)
            return true
        }
        image.isTemplate = true
        return image
    }
}
