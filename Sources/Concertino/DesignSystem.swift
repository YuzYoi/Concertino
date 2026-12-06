import SwiftUI
import ConcertinoCore

enum DesignTokens {
    static let defaultWindowSize = NSSize(width: 1080, height: 720)
    static let minimumWindowSize = NSSize(width: 720, height: 520)

    static let railExpandedWidth: CGFloat = 220
    static let railCompactWidth: CGFloat = 54
    static let masterListWidth: CGFloat = 290
    static let splitDetailBreakpoint: CGFloat = 680
    static let twoColumnBreakpoint: CGFloat = 720
    static let profileTwoColumnBreakpoint: CGFloat = 780
    static let networkTwoColumnBreakpoint: CGFloat = 820
    static let contentMaxWidth: CGFloat = 1440

    static let cardRadius: CGFloat = 14
    static let cardPadding: CGFloat = 15
    static let controlRadius: CGFloat = 8

    static let headerIconSize: CGFloat = 13.5
    static let railSymbolSize: CGFloat = 14.5
    static let railAgentSize: CGFloat = 15.5
    static let pageTitleSymbolSize: CGFloat = 20
    static let pageTitleAgentSize: CGFloat = 22
    static let chevronSize: CGFloat = 10
}

/// Renders either an SF Symbol at native optical stroke weight (never stretched via .resizable())
/// or an Agent vector mark scaled cleanly to match.
enum AppIconSource {
    case symbol(String)
    case agent(Agent)
}

struct OpticalIcon: View {
    let source: AppIconSource
    var symbolSize: CGFloat
    var agentSize: CGFloat
    var weight: Font.Weight = .medium
    var boxSize: CGFloat

    var body: some View {
        Group {
            switch source {
            case .symbol(let name):
                Image(systemName: name)
                    .font(.system(size: symbolSize, weight: weight))
            case .agent(let agent):
                AgentIcon(agent: agent, size: agentSize)
            }
        }
        .frame(width: boxSize, height: boxSize)
        .accessibilityHidden(true)
    }
}

extension Surface {
    static let canvas = Color(nsColor: NSColor(name: nil) {
        $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.075, green: 0.078, blue: 0.090, alpha: 1)
            : NSColor(srgbRed: 0.953, green: 0.958, blue: 0.968, alpha: 1)
    })
    static let card = Color(nsColor: NSColor(name: nil) {
        $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.125, green: 0.130, blue: 0.148, alpha: 1)
            : NSColor.white
    })
    static let cardBorder = Color.primary.opacity(0.08)
    static let innerTile = Color(nsColor: NSColor(name: nil) {
        $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 1.0, alpha: 0.055)
            : NSColor(srgbRed: 0.958, green: 0.963, blue: 0.974, alpha: 1)
    })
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

/// Elevated Bento card with deliberate canvas contrast, soft inner specular rim,
/// and optional subtle semantic ambient wash inspired by Apple Keynote feature tiles.
struct SectionCard<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    var padding: CGFloat = DesignTokens.cardPadding
    var accentTint: Color? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DesignTokens.cardRadius, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            content()
        }
        .padding(padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack {
                shape.fill(Surface.card)
                if let accentTint {
                    shape.fill(
                        LinearGradient(
                            colors: [
                                accentTint.opacity(colorScheme == .dark ? 0.13 : 0.075),
                                accentTint.opacity(colorScheme == .dark ? 0.03 : 0.015),
                                .clear
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                }
            }
        }
        .overlay {
            shape.strokeBorder(
                LinearGradient(
                    colors: colorScheme == .dark
                        ? [Color.white.opacity(0.13), Color.white.opacity(0.05)]
                        : [Color.black.opacity(0.055), Color.black.opacity(0.08)],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: 0.8
            )
        }
        .shadow(
            color: colorScheme == .dark ? .black.opacity(0.22) : .black.opacity(0.045),
            radius: colorScheme == .dark ? 6 : 8,
            y: colorScheme == .dark ? 2 : 3
        )
        .shadow(
            color: colorScheme == .dark ? .clear : .black.opacity(0.03),
            radius: 1.5,
            y: 0.75
        )
    }
}

/// Soft-tinted rounded-square icon pill for Bento tile headers.
struct BentoIconBadge<Icon: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    let tint: Color
    var size: CGFloat = 26
    @ViewBuilder let icon: () -> Icon

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.29, style: .continuous)
        icon()
            .frame(width: size, height: size)
            .background(tint.opacity(colorScheme == .dark ? 0.20 : 0.12), in: shape)
            .overlay {
                shape.strokeBorder(tint.opacity(colorScheme == .dark ? 0.28 : 0.18), lineWidth: 0.6)
            }
    }
}
