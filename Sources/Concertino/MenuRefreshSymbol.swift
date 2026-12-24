import AppKit

/// One menu glyph for SwiftUI and the embedded Ensemble view. Bake its mask
/// during packaging so headless MCP clients need no graphics context.
enum MenuRefreshSymbol {
    static let name = "arrow.clockwise"
    static let pointSize: CGFloat = 12.5
    static let fileName = "MenuRefresh.png"

    static func templatePNG() -> Data? {
        let side = 14, pixels = side * 4
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .regular)
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(config),
              let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                  colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        bitmap.size = NSSize(width: side, height: side)
        guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        // Leave half a point above the alignment box for the arrowhead.
        let center = bitmap.size.width / 2
        let origin = NSPoint(x: center - image.alignmentRect.midX, y: center - image.alignmentRect.midY - 0.5)
        image.draw(in: NSRect(origin: origin, size: image.size))
        return bitmap.representation(using: .png, properties: [:])
    }
}
