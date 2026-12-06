import SwiftUI

enum DesignTokens {
    static let defaultWindowSize = NSSize(width: 1080, height: 720)
    static let minimumWindowSize = NSSize(width: 720, height: 520)

    static let railExpandedWidth: CGFloat = 220
    static let railCompactWidth: CGFloat = 82
    static let masterListWidth: CGFloat = 290
    static let splitDetailBreakpoint: CGFloat = 680
    static let twoColumnBreakpoint: CGFloat = 720
    static let profileTwoColumnBreakpoint: CGFloat = 780
    static let networkTwoColumnBreakpoint: CGFloat = 820
    static let contentMaxWidth: CGFloat = 1040

    static let cardRadius: CGFloat = 11
    static let cardPadding: CGFloat = 14
    static let controlRadius: CGFloat = 8
}

extension Surface {
    static let canvas = Color(nsColor: .windowBackgroundColor)
    static let card = Color(nsColor: .controlBackgroundColor)
    static let cardBorder = Color.primary.opacity(0.08)
}

/// Unified floating glass surface used for L3 floating controls (search bar, toast,
/// hover tooltips, settings pills, and floating pickers) across the entire app.
struct GlassSurface<S: InsettableShape>: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let shape: S
    var tint: Color = .clear
    var shadowRadius: CGFloat = 0

    var body: some View {
        Group {
            if reduceTransparency {
                shape.fill(Surface.card)
                    .overlay { shape.strokeBorder(Surface.cardBorder, lineWidth: 1) }
            } else {
                #if compiler(>=6.2)
                if #available(macOS 26, *) {
                    shape.fill(tint)
                        .glassEffect(.regular, in: shape)
                } else {
                    fallback
                }
                #else
                fallback
                #endif
            }
        }
        .shadow(color: shadowRadius > 0 ? .black.opacity(0.14) : .clear, radius: shadowRadius, y: shadowRadius > 0 ? 2 : 0)
    }

    private var fallback: some View {
        shape.fill(.regularMaterial)
            .overlay { shape.fill(tint) }
            .overlay { shape.strokeBorder(Color.primary.opacity(0.11), lineWidth: 0.75) }
    }
}

/// Groups adjacent L3 glass controls so macOS 26 Liquid Glass merges them seamlessly.
struct GlassControlGroup<Content: View>: View {
    var spacing: CGFloat = 8
    @ViewBuilder let content: () -> Content

    var body: some View {
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            GlassEffectContainer(spacing: spacing) {
                HStack(spacing: spacing, content: content)
            }
        } else {
            HStack(spacing: spacing, content: content)
        }
        #else
        HStack(spacing: spacing, content: content)
        #endif
    }
}

/// Unified L2 content card for dashboard summaries, usage blocks, network diagnostics, and live loops.
struct SectionCard<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    var padding: CGFloat = DesignTokens.cardPadding
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content()
        }
        .padding(padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: DesignTokens.cardRadius, style: .continuous)
                .fill(colorScheme == .dark ? Color.white.opacity(0.045) : Surface.paper)
        )
        .overlay {
            RoundedRectangle(cornerRadius: DesignTokens.cardRadius, style: .continuous)
                .strokeBorder(colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.07), lineWidth: 1)
        }
        .shadow(color: colorScheme == .dark ? .clear : .black.opacity(0.03), radius: 3, y: 1)
    }
}
