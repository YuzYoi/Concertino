import SwiftUI
import ConcertinoCore

// All data marks, including the embedded diagram, start at the saved sRGB
// swatch. Keep the hue when a near-black or near-white mark would disappear.
extension ProfileAccent {
    static func markRGB(_ rgb: Int, dark: Bool) -> Int {
        let color = Color.Resolved(red: Float((rgb >> 16) & 255) / 255,
                                   green: Float((rgb >> 8) & 255) / 255,
                                   blue: Float(rgb & 255) / 255)
        let lightest = max(color.red, color.green, color.blue)
        let darkest = min(color.red, color.green, color.blue)
        // Neutral accents need more separation from the canvas. A saturated
        // green or sky blue is already conspicuous in either appearance.
        let neutral = max(0, 1 - 2 * (lightest - darkest))
        let target: Float = dark ? 0.14 + 0.16 * neutral : 0.79 - 0.23 * neutral
        guard dark ? color.chartLuminance < target : color.chartLuminance > target else { return rgb }
        return color.adjusted(to: target, lighter: dark).profileRGB
    }
}

extension Color.Resolved {
    var chartLuminance: Float { 0.2126 * linearRed + 0.7152 * linearGreen + 0.0722 * linearBlue }

    var profileRGB: Int {
        func byte(_ value: Float) -> Int { Int((max(0, min(1, value)) * 255).rounded()) }
        return byte(red) << 16 | byte(green) << 8 | byte(blue)
    }

    func adjusted(to limit: Float, lighter: Bool) -> Color.Resolved {
        // Preserve hue when adjusting lightness. Limit chroma amplification
        // so a one-channel rounding difference near black stays near gray.
        let minimum = min(red, green, blue)
        let maximum = max(red, green, blue)
        let original = (minimum + maximum) / 2
        let span = min(original, 1 - original)
        func at(_ level: Float) -> Color.Resolved {
            let scale = span > 0 ? min(2, min(level, 1 - level) / span) : 0
            func channel(_ c: Float) -> Float { min(1, max(0, level + (c - original) * scale)) }
            return Color.Resolved(red: channel(red), green: channel(green), blue: channel(blue))
        }
        var readable: Float = lighter ? 1 : 0
        var faint = original
        for _ in 0..<10 {
            let middle = (faint + readable) / 2
            let y = at(middle).chartLuminance
            if lighter ? y >= limit : y <= limit { readable = middle } else { faint = middle }
        }
        return at(readable)
    }

    func mixed(toward end: Float, amount: Float) -> Color {
        func blend(_ x: Float) -> Double { Double(x + (end - x) * amount) }
        return Color(.sRGB, red: blend(red), green: blend(green), blue: blend(blue))
    }
}

extension Color {
    func chartTint(in environment: EnvironmentValues) -> Color {
        let rgb = resolve(in: environment).profileRGB
        let mark = ProfileAccent.markRGB(rgb, dark: environment.colorScheme == .dark)
        return mark == rgb ? self : Color(profileRGB: mark)
    }

    func glyphInk(in environment: EnvironmentValues) -> Color {
        resolve(in: environment).chartLuminance > 0.25 ? .black : .white
    }
}

/// Keep the saved color intact whenever it can be read on the editor surface.
/// Only the effort label needs a contrast floor. Outgoing messages use the
/// original color mixed with the conversation background.
struct EffortTint: ShapeStyle {
    let color: Color

    func resolve(in environment: EnvironmentValues) -> Color {
        let rgb = color.resolve(in: environment)
        let light = environment.colorScheme == .light
        let highContrast = environment.colorSchemeContrast == .increased
        let limit: Float = light ? (highContrast ? 0.08 : 0.24) : (highContrast ? 0.57 : 0.24)
        let luminance = rgb.chartLuminance
        guard light ? luminance > limit : luminance < limit else { return color }
        return Color(rgb.adjusted(to: limit, lighter: !light))
    }
}

struct MessageBubbleTint: ShapeStyle {
    let color: Color

    func resolve(in environment: EnvironmentValues) -> Color {
        let light = environment.colorScheme == .light
        let level = color.resolve(in: environment).chartLuminance
        // White on paper and black on dark surfaces still need a visible bubble.
        if light ? level > 0.93 : level < 0.012 { return Color.primary.opacity(light ? 0.06 : 0.09) }
        return color.opacity(light ? 0.095 : 0.16)
    }
}
