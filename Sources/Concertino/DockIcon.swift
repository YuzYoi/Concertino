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

    @MainActor private static let colorIcon = colorArtwork.map { vector in
        NSImage(size: vector.size, flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            ScoreMark.drawTile(in: rect, context: context)
            return vector.draw(in: rect)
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

    // The live application icon may already be tinted. Use the same mark and
    // frame as PackageApp for the original option, regardless of selection.
    @MainActor private static let originalPreview = NSImage(size: NSSize(width: 36, height: 36), flipped: false) { rect in
        guard let context = NSGraphicsContext.current?.cgContext else { return false }
        ScoreMark.shared.draw(in: rect, context: context, ink: CGColor(gray: 0.035, alpha: 1), placement: .appIcon)
        return true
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
    @MainActor var preview: NSImage { overrideImage ?? Self.originalPreview }
}
