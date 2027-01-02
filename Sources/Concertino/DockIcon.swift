import AppKit

enum DockIcon: String, CaseIterable {
    case original, multicolor

    static let preferenceKey = "concertino.dockIcon"

    func title(_ language: AppLanguage) -> String {
        switch self {
        case .original: language.text("Original Dock icon")
        case .multicolor: language.text("Multicolor")
        }
    }

    @MainActor private static let colorArtwork: NSImageRep? = {
        guard let url = AppResources.bundle.url(forResource: "ConcertinoColor", withExtension: "svg",
                                                subdirectory: "Marks"),
              let image = NSImage(contentsOf: url), image.isValid, image.size.width == image.size.height
        else { return nil }
        return image.representations.first
    }()

    // AppKit has already fitted the ICNS to the system icon grid and applied
    // its mask, edge and shadow. Keep that exact image across repeated toggles.
    @MainActor private static let colorIcon: NSImage? = {
        guard let original = NSApp?.applicationIconImage else { return nil }
        return multicolorImage(over: original)
    }()

    @MainActor static func multicolorImage(over original: NSImage) -> NSImage? {
        guard let vector = colorArtwork,
              let bitmap = original.cgImage(forProposedRect: nil, context: nil, hints: nil),
              bitmap.width == bitmap.height, bitmap.width > 0 else { return nil }
        let pixels = NSBitmapImageRep(cgImage: bitmap)
        let side = bitmap.width
        guard let edge = (0..<(side / 2)).first(where: {
            (pixels.colorAt(x: $0, y: side / 2)?.alphaComponent ?? 0) >= 0.5
        }) else { return nil }
        let tile = CGFloat(side - 2 * edge) / CGFloat(side)
        let scale = min(1, tile / ScoreMark.tileFraction)
        let base = NSImage(cgImage: bitmap, size: original.size)
        return NSImage(size: base.size, flipped: false) { rect in
            base.draw(in: rect, from: .zero, operation: .copy, fraction: 1)
            // Extend a clear strip of the original paper underneath the notes.
            // The strip and the artwork are both well inside the rounded edge.
            let paper = CGRect(x: base.size.width * 0.23, y: base.size.height * 0.16,
                               width: base.size.width * 0.01, height: base.size.height * 0.68)
            base.draw(in: rect.insetBy(dx: rect.width * 0.24, dy: rect.height * 0.16),
                      from: paper, operation: .copy, fraction: 1)
            return vector.draw(in: rect.insetBy(dx: rect.width * (1 - scale) / 2,
                                                dy: rect.height * (1 - scale) / 2))
        }
    }

    // The same transparent SVG uses the app icon's canvas. Map its resting
    // notes into the sidebar viewport so changing colors never moves the mark.
    @MainActor private static let colorSidebar = colorArtwork.map { vector in
        NSImage(size: ScoreMark.sidebarImage.size, flipped: false) { rect in
            let sidebar = ScoreMark.Placement.sidebar.viewport
            let icon = ScoreMark.Placement.appIcon.viewport
            let scale = min(rect.width / sidebar.width, rect.height / sidebar.height)
            let side = icon.width * scale / ScoreMark.tileFraction
            return vector.draw(in: CGRect(x: rect.midX + (icon.midX - sidebar.midX) * scale - side / 2,
                                          y: rect.midY + (sidebar.midY - icon.midY) * scale - side / 2,
                                          width: side, height: side))
        }
    }

    @MainActor static var choices: [Self] { colorArtwork == nil ? [.original] : allCases }

    @MainActor static func restored(from defaults: UserDefaults) -> Self {
        guard let raw = defaults.string(forKey: preferenceKey), let icon = Self(rawValue: raw),
              icon != .original, choices.contains(icon) else { return .original }
        return icon
    }

    // nil asks AppKit to restore the bundled icon, including all its sizes.
    @MainActor var overrideImage: NSImage? { self == .multicolor ? Self.colorIcon : nil }
    @MainActor var sidebarImage: NSImage {
        if self == .multicolor, let image = Self.colorSidebar { return image }
        return ScoreMark.sidebarImage
    }
}
