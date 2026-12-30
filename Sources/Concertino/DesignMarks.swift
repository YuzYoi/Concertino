import SwiftUI
#if os(iOS)
import CoreText
#endif

/// Only the background palette follows the page choice. Logos and charts
/// keep the user's own colors in either appearance, on both devices.
enum PagePalette: Sendable {
    case canvas, rail, panel, field, sidebarSearch, selected, hover, ink, muted, rule, track, accent, reply

    // The preview chips keep enough contrast to distinguish the two papers, even at 19 pt.
    static func swatch(ivory: Bool) -> Color {
        ivory ? Color(.sRGB, red: 245 / 255, green: 233 / 255, blue: 205 / 255) : .white
    }

    static func color(_ surface: Self, dark: Bool) -> Color {
        let rgb: UInt32 = switch surface {
        case .canvas, .rail: dark ? 0x1C1C1A : 0xFFFDF7
        case .panel: dark ? 0x262623 : 0xFFFBF2
        case .field: dark ? 0x2A2A27 : 0xFFFEFB
        // Halfway between the rail and selection in sRGB.
        case .sidebarSearch: dark ? 0x2C2B27 : 0xF5F1E7
        case .selected: dark ? 0x3C3A34 : 0xEBE5D7
        case .hover: dark ? 0x302F2B : 0xF3F0E7
        case .ink: dark ? 0xF5F2E9 : 0x272623
        case .muted: dark ? 0xBCB9AD : 0x646159
        case .rule: dark ? 0x393833 : 0xEBE7DD
        case .track: dark ? 0x45443F : 0xEBE7DC
        case .accent: dark ? 0xB5BDF7 : 0x505891
        case .reply: dark ? 0x292926 : 0xF4F1E9
        }
        return Color(.sRGB, red: Double(rgb >> 16) / 255, green: Double(rgb >> 8 & 255) / 255, blue: Double(rgb & 255) / 255)
    }
}

private struct GroupAvatarColor: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var colorGroupAvatars: Bool {
        get { self[GroupAvatarColor.self] }
        set { self[GroupAvatarColor.self] = newValue }
    }
}

private struct PageIvoryKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var pageIvory: Bool {
        get { self[PageIvoryKey.self] }
        set { self[PageIvoryKey.self] = newValue }
    }
}

extension ScoreTheme {
    // Keep the theme controls monochrome even when the avatars use color.
    @MainActor var pickerPath: Path {
        var drawing = ScoreDrawing()
        switch self {
        case .music: drawing.violin()
        case .mystery: drawing.fedora()
        }
        var path = drawing.ink.path
        path.addPath(drawing.trim.path)
        let rotated = path.applying(CGAffineTransform(rotationAngle: drawing.angle * .pi / 180))
        let box = rotated.boundingRect
        return rotated.offsetBy(dx: 16 - box.midX, dy: 16 - box.midY)
    }
}

struct SharedChartMark: View {
    let grid: Bool

    var body: some View {
        if !grid {
            StaffPickerIcon()
        } else {
            // Solid cells distinguish the heatmap from the outlined Overview icon.
            Path { path in
                for y: CGFloat in [0, 7] {
                    for x: CGFloat in [0, 7] {
                        path.addRoundedRect(in: CGRect(x: x, y: y, width: 6, height: 6),
                                            cornerSize: CGSize(width: 1.3, height: 1.3), style: .continuous)
                    }
                }
            }
            .fill().frame(width: 13, height: 13)
        }
    }
}

private struct StaffPickerIcon: View {
    private let spacing: CGFloat = 2.6
    // End the five lines just outside the clef, including its open counters.
    private static let gaps: [(CGFloat, CGFloat)] = [
        (8.3, 13.55), (6.7, 13.15), (5.4, 14.25), (4.8, 14.95), (5.3, 13.95)
    ]

    #if os(iOS)
    private static let clef: CGPath? = {
        guard let url = Bundle.main.url(forResource: "Bravura", withExtension: "otf"),
              let provider = CGDataProvider(url: url as CFURL), let font = CGFont(provider) else { return nil }
        let face = CTFontCreateWithGraphicsFont(font, 100, nil, nil)
        var code: UniChar = 0xe050, glyph: CGGlyph = 0
        var flip = CGAffineTransform(scaleX: 1, y: -1)
        guard CTFontGetGlyphsForCharacters(face, &code, &glyph, 1) else { return nil }
        return CTFontCreatePathForGlyph(face, glyph, &flip)
    }()
    #else
    private static let clef = ScoreMark.shared.trebleClef
    #endif

    var body: some View {
        if let glyph = Self.clef, glyph.boundingBoxOfPath.height > 0 {
            // Tilt the vector paths before rasterization at the original mark's angle.
            let tilt = CGAffineTransform(translationX: 10, y: 10)
                .rotated(by: -.pi / 15).translatedBy(x: -10, y: -10)
            let bounds = glyph.boundingBoxOfPath
            let scale = 7.024 * spacing / bounds.height
            let placement = tilt.translatedBy(x: 10 - bounds.midX * scale, y: 10 + 0.94 * spacing)
                .scaledBy(x: scale, y: scale)
            ZStack {
                Path { path in
                    for (index, gap) in Self.gaps.enumerated() {
                        let y = 10 + CGFloat(index - 2) * spacing
                        path.move(to: CGPoint(x: 0.6, y: y))
                        path.addLine(to: CGPoint(x: gap.0, y: y))
                        path.move(to: CGPoint(x: gap.1, y: y))
                        path.addLine(to: CGPoint(x: 19.4, y: y))
                    }
                }
                .applying(tilt)
                .stroke(style: StrokeStyle(lineWidth: 0.85, lineCap: .round))
                .opacity(0.79)
                Path(glyph).applying(placement).fill()
            }
            .frame(width: 20, height: 20)
        } else {
            Image(systemName: "music.note").font(.system(size: 14))
        }
    }
}
