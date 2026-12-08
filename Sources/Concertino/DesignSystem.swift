import SwiftUI
import ConcertinoCore

enum DesignTokens {
    static let defaultWindowSize = NSSize(width: 1080, height: 720)
    static let minimumWindowSize = NSSize(width: 780, height: 560)

    static let railExpandedWidth: CGFloat = 220
    static let railCompactWidth: CGFloat = 54
    static let masterListWidth: CGFloat = 290
    static let splitDetailBreakpoint: CGFloat = 680
    static let twoColumnBreakpoint: CGFloat = 700
    static let profileTwoColumnBreakpoint: CGFloat = 720
    static let networkTwoColumnBreakpoint: CGFloat = 800
    static let contentMaxWidth: CGFloat = 1120
    static let profileMaxWidth: CGFloat = 1020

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

/// Unified physical spring motion curves for silky 120fps ProMotion transitions.
enum AppMotion {
    static let sidebar = Animation.spring(response: 0.28, dampingFraction: 0.88)
    static let interactive = Animation.spring(response: 0.22, dampingFraction: 0.84)
    static let gauge = Animation.spring(response: 0.42, dampingFraction: 0.86)
    static let hover = Animation.easeOut(duration: 0.12)
    static let toast = Animation.spring(response: 0.28, dampingFraction: 0.84)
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
                Image(systemName: name).font(.system(size: symbolSize, weight: weight))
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
    var interactive = false

    var body: some View {
        Group {
            if reduceTransparency {
                shape.fill(Surface.card)
                    .overlay { shape.strokeBorder(Surface.cardBorder, lineWidth: 1) }
            } else {
                #if compiler(>=6.2)
                if #available(macOS 26, *) {
                    shape.fill(tint).glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
                } else { fallback }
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

extension View {
    /// Applies Liquid Glass directly to the view itself so macOS 26 renders foreground text
    /// cleanly inside the glass lens (never occluded by a background glass layer).
    @ViewBuilder
    func glassSurface<S: InsettableShape>(
        _ shape: S,
        tint: Color = .clear,
        shadowRadius: CGFloat = 0,
        interactive: Bool = false
    ) -> some View {
        self.modifier(GlassSurfaceModifier(shape: shape, tint: tint, shadowRadius: shadowRadius, interactive: interactive))
    }
}

private struct GlassSurfaceModifier<S: InsettableShape>: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let shape: S
    let tint: Color
    let shadowRadius: CGFloat
    let interactive: Bool

    func body(content: Content) -> some View {
        Group {
            if reduceTransparency {
                content
                    .background(Surface.card, in: shape)
                    .overlay { shape.strokeBorder(Surface.cardBorder, lineWidth: 1) }
            } else {
                #if compiler(>=6.2)
                if #available(macOS 26, *) {
                    let base = tint == .clear ? Glass.regular : Glass.regular.tint(tint)
                    content.glassEffect(interactive ? base.interactive() : base, in: shape)
                } else {
                    fallback(content)
                }
                #else
                fallback(content)
                #endif
            }
        }
        .shadow(color: shadowRadius > 0 ? .black.opacity(0.14) : .clear, radius: shadowRadius, y: shadowRadius > 0 ? 2 : 0)
    }

    private func fallback(_ content: Content) -> some View {
        content
            .background(.regularMaterial, in: shape)
            .background(tint, in: shape)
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
            GlassEffectContainer(spacing: spacing) { HStack(spacing: spacing, content: content) }
        } else {
            HStack(spacing: spacing, content: content)
        }
        #else
        HStack(spacing: spacing, content: content)
        #endif
    }
}

/// Curated mineral & editorial palette — restrained, high-taste adaptive hues
/// that feel calm and architectural in both Light and Dark appearances.
enum AppPalette {
    private static func dynamic(light: (CGFloat, CGFloat, CGFloat), dark: (CGFloat, CGFloat, CGFloat)) -> Color {
        Color(nsColor: NSColor(name: nil) {
            let c = $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: c.0 / 255, green: c.1 / 255, blue: c.2 / 255, alpha: 1)
        })
    }

    static let emerald = dynamic(light: (18, 214, 138), dark: (42, 238, 162))
    static let sky     = dynamic(light: (74, 150, 240), dark: (106, 176, 255))
    static let cobalt  = dynamic(light: (62, 118, 224), dark: (114, 164, 252))
    static let iris    = dynamic(light: (98, 102, 206), dark: (146, 150, 246))
    static let ocean   = dynamic(light: (48, 152, 172), dark: (94, 198, 216))
    static let amber   = dynamic(light: (212, 132, 34), dark: (242, 174, 82))
    static let coral   = dynamic(light: (210, 74, 82),  dark: (242, 116, 122))
}

/// Crisp 0.5pt hairline separator that keeps chrome and cards whisper-clean.
struct Hairline: View {
    enum Axis { case horizontal, vertical }
    var axis: Axis = .horizontal
    var opacity: Double = 1.0

    var body: some View {
        Rectangle()
            .fill(Surface.rule.opacity(opacity))
            .frame(
                width: axis == .vertical ? 0.5 : nil,
                height: axis == .horizontal ? 0.5 : nil
            )
    }
}

/// Elevated Bento card with deliberate canvas contrast, single-pass ambient shadow,
/// and optional semantic ambient wash inspired by Apple Keynote feature tiles.
struct SectionCard<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    var padding: CGFloat = DesignTokens.cardPadding
    var accentTint: Color? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        let dark = colorScheme == .dark
        let shape = RoundedRectangle(cornerRadius: DesignTokens.cardRadius, style: .continuous)
        VStack(alignment: .leading, spacing: 0) { content() }
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                ZStack {
                    shape.fill(Surface.card)
                    if let accentTint {
                        shape.fill(
                            LinearGradient(
                                colors: [
                                    accentTint.opacity(dark ? 0.08 : 0.038),
                                    accentTint.opacity(dark ? 0.015 : 0.006),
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
                    dark ? Color.white.opacity(0.085) : Color.black.opacity(0.048),
                    lineWidth: 0.5
                )
            }
            .shadow(
                color: dark ? .black.opacity(0.20) : .black.opacity(0.036),
                radius: 6,
                y: 2
            )
    }
}

/// Unified, minimalist geometric icon family drawn on a single 16×16 grid with identical
/// 1.45pt round-cap / round-join stroke weight and 2–3-stroke simplicity across every card.
struct CardIcon: View {
    enum Kind {
        case projects, links, handoffs, ip, vps, vpn
        case windows, topSessions, recent, breakdown, rhythm
    }

    let kind: Kind
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            let s = min(size.width, size.height) / 16.0
            var path = Path()
            switch kind {
            case .projects:
                // Clean minimalist folder
                path.move(to: CGPoint(x: 2.0 * s, y: 4.5 * s))
                path.addLine(to: CGPoint(x: 6.2 * s, y: 4.5 * s))
                path.addLine(to: CGPoint(x: 7.7 * s, y: 6.2 * s))
                path.addLine(to: CGPoint(x: 13.4 * s, y: 6.2 * s))
                path.addQuadCurve(to: CGPoint(x: 14.4 * s, y: 7.2 * s), control: CGPoint(x: 14.4 * s, y: 6.2 * s))
                path.addLine(to: CGPoint(x: 14.4 * s, y: 12.2 * s))
                path.addQuadCurve(to: CGPoint(x: 13.0 * s, y: 13.5 * s), control: CGPoint(x: 14.4 * s, y: 13.5 * s))
                path.addLine(to: CGPoint(x: 3.0 * s, y: 13.5 * s))
                path.addQuadCurve(to: CGPoint(x: 1.6 * s, y: 12.2 * s), control: CGPoint(x: 1.6 * s, y: 13.5 * s))
                path.addLine(to: CGPoint(x: 1.6 * s, y: 5.8 * s))
                path.addQuadCurve(to: CGPoint(x: 2.0 * s, y: 4.5 * s), control: CGPoint(x: 1.6 * s, y: 4.5 * s))

            case .links:
                // Two interlocking minimalist capsules
                path.addRoundedRect(in: CGRect(x: 1.6 * s, y: 5.8 * s, width: 7.4 * s, height: 4.4 * s), cornerSize: CGSize(width: 2.2 * s, height: 2.2 * s))
                path.addRoundedRect(in: CGRect(x: 7.0 * s, y: 5.8 * s, width: 7.4 * s, height: 4.4 * s), cornerSize: CGSize(width: 2.2 * s, height: 2.2 * s))

            case .handoffs:
                // Two balanced opposing swap arrows
                path.move(to: CGPoint(x: 2.4 * s, y: 6.0 * s))
                path.addLine(to: CGPoint(x: 13.6 * s, y: 6.0 * s))
                path.move(to: CGPoint(x: 10.8 * s, y: 3.4 * s))
                path.addLine(to: CGPoint(x: 13.6 * s, y: 6.0 * s))
                path.addLine(to: CGPoint(x: 10.8 * s, y: 8.6 * s))

                path.move(to: CGPoint(x: 13.6 * s, y: 10.6 * s))
                path.addLine(to: CGPoint(x: 2.4 * s, y: 10.6 * s))
                path.move(to: CGPoint(x: 5.2 * s, y: 8.0 * s))
                path.addLine(to: CGPoint(x: 2.4 * s, y: 10.6 * s))
                path.addLine(to: CGPoint(x: 5.2 * s, y: 13.2 * s))

            case .ip:
                // Minimalist 3-stroke globe (circle + equator + meridian)
                path.addEllipse(in: CGRect(x: 2.0 * s, y: 2.0 * s, width: 12.0 * s, height: 12.0 * s))
                path.addEllipse(in: CGRect(x: 5.3 * s, y: 2.0 * s, width: 5.4 * s, height: 12.0 * s))
                path.move(to: CGPoint(x: 2.2 * s, y: 8.0 * s))
                path.addLine(to: CGPoint(x: 13.8 * s, y: 8.0 * s))

            case .vps:
                // Minimalist 2-tier rounded server stack
                path.addRoundedRect(in: CGRect(x: 2.0 * s, y: 2.8 * s, width: 12.0 * s, height: 4.2 * s), cornerSize: CGSize(width: 1.6 * s, height: 1.6 * s))
                path.addRoundedRect(in: CGRect(x: 2.0 * s, y: 9.0 * s, width: 12.0 * s, height: 4.2 * s), cornerSize: CGSize(width: 1.6 * s, height: 1.6 * s))

            case .vpn:
                // Minimalist shield outline
                path.move(to: CGPoint(x: 8.0 * s, y: 2.0 * s))
                path.addLine(to: CGPoint(x: 13.4 * s, y: 4.2 * s))
                path.addLine(to: CGPoint(x: 13.4 * s, y: 8.2 * s))
                path.addQuadCurve(to: CGPoint(x: 8.0 * s, y: 14.0 * s), control: CGPoint(x: 13.4 * s, y: 11.8 * s))
                path.addQuadCurve(to: CGPoint(x: 2.6 * s, y: 8.2 * s), control: CGPoint(x: 2.6 * s, y: 11.8 * s))
                path.addLine(to: CGPoint(x: 2.6 * s, y: 4.2 * s))
                path.closeSubpath()

            case .windows:
                // Minimalist open dial arc + clean needle
                path.addArc(center: CGPoint(x: 8.0 * s, y: 9.0 * s), radius: 5.8 * s,
                            startAngle: .degrees(145), endAngle: .degrees(35), clockwise: false)
                path.move(to: CGPoint(x: 8.0 * s, y: 9.0 * s))
                path.addLine(to: CGPoint(x: 11.2 * s, y: 5.8 * s))

            case .topSessions:
                // Minimalist 3-bar ascending ranking
                path.move(to: CGPoint(x: 3.2 * s, y: 13.2 * s))
                path.addLine(to: CGPoint(x: 3.2 * s, y: 8.4 * s))
                path.move(to: CGPoint(x: 8.0 * s, y: 13.2 * s))
                path.addLine(to: CGPoint(x: 8.0 * s, y: 3.0 * s))
                path.move(to: CGPoint(x: 12.8 * s, y: 13.2 * s))
                path.addLine(to: CGPoint(x: 12.8 * s, y: 6.2 * s))

            case .recent:
                // Minimalist clock (circle + L hand)
                path.addEllipse(in: CGRect(x: 2.0 * s, y: 2.0 * s, width: 12.0 * s, height: 12.0 * s))
                path.move(to: CGPoint(x: 8.0 * s, y: 4.8 * s))
                path.addLine(to: CGPoint(x: 8.0 * s, y: 8.2 * s))
                path.addLine(to: CGPoint(x: 10.6 * s, y: 9.8 * s))

            case .breakdown:
                // Minimalist donut / pie slice
                path.addEllipse(in: CGRect(x: 2.0 * s, y: 2.0 * s, width: 12.0 * s, height: 12.0 * s))
                path.move(to: CGPoint(x: 8.0 * s, y: 2.2 * s))
                path.addLine(to: CGPoint(x: 8.0 * s, y: 8.0 * s))
                path.addLine(to: CGPoint(x: 13.8 * s, y: 8.0 * s))

            case .rhythm:
                // Minimalist pulse / activity wave
                path.move(to: CGPoint(x: 1.8 * s, y: 8.6 * s))
                path.addLine(to: CGPoint(x: 4.6 * s, y: 8.6 * s))
                path.addLine(to: CGPoint(x: 6.6 * s, y: 3.6 * s))
                path.addLine(to: CGPoint(x: 9.6 * s, y: 12.4 * s))
                path.addLine(to: CGPoint(x: 11.4 * s, y: 8.6 * s))
                path.addLine(to: CGPoint(x: 14.2 * s, y: 8.6 * s))
            }
            ctx.stroke(path, with: .color(color),
                       style: StrokeStyle(lineWidth: 1.45, lineCap: .round, lineJoin: .round))
        }
        .frame(width: 16, height: 16)
        .frame(width: 18, height: 18)
        .accessibilityHidden(true)
    }
}

/// Shared compact Liquid Glass status pill used in Overview and Usage headers.
struct SummaryPill: View {
    let text: String
    var dot: Color? = nil
    var symbol: String? = nil
    var tint: Color = .secondary

    var body: some View {
        HStack(spacing: 5) {
            if let dot {
                Circle().fill(dot).frame(width: 6, height: 6)
            } else if let symbol {
                Image(systemName: symbol).font(.system(size: 10, weight: .semibold)).foregroundStyle(tint)
            }
            Text(verbatim: text).font(.caption.weight(.medium)).foregroundStyle(.primary.opacity(0.84)).lineLimit(1)
        }
        .padding(.horizontal, 10).padding(.vertical, 4.5)
        .glassSurface(Capsule(), tint: tint.opacity(0.12))
    }
}

/// Shared interactive Liquid Glass show-more / show-less capsule toggle for Bento lists.
struct ExpandPillButton: View {
    @Environment(\.appLanguage) private var lang
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var expanded: Bool
    let hiddenCount: Int

    var body: some View {
        Button {
            withAnimation(reduceMotion ? nil : AppMotion.interactive) { expanded.toggle() }
        } label: {
            HStack(spacing: 4) {
                Text(expanded ? lang.text("Show less") : lang.text("Show %@ more", lang.number(hiddenCount)))
                    .font(.caption.weight(.medium))
                Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10).padding(.vertical, 4.5)
            .glassSurface(Capsule(), interactive: true)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// Shared project Bento tile used in both Overview and Usage pages.
struct ProjectBentoTile: View {
    @Environment(\.appLanguage) private var lang
    let project: Project
    let connected: Bool
    let activeCount: Int
    var showAgents = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(connected ? AppPalette.emerald : Color.secondary.opacity(0.32))
                        .frame(width: 7, height: 7)
                    Spacer(minLength: 4)
                    if showAgents {
                        HStack(spacing: 4) {
                            ForEach(Agent.allCases.filter { project.agents.contains($0) }, id: \.self) { agent in
                                AgentIcon(agent: agent, size: 12)
                            }
                        }
                    } else {
                        Image(systemName: "chevron.forward")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: project.name)
                        .font(.callout.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                    Text(lang.text("%@ active", lang.number(activeCount)))
                        .font(.caption2).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                }
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(connected ? AppPalette.emerald.opacity(0.06) : Surface.innerTile)
            )
            .overlay {
                if connected {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(AppPalette.emerald.opacity(0.18), lineWidth: 0.5)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(displayPath(project.path))
    }
}

/// Shared Circular Quota Ring Gauge used across Overview and Usage pages.
struct QuotaRingTile: View {
    @Environment(\.appLanguage) private var lang
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let label: String
    let quota: Quota?
    let tint: Color
    let now: Date
    let cached: Bool
    var diameter: CGFloat = 52
    var lineWidth: CGFloat = 6

    var body: some View {
        let expired = quota?.hasEnded(at: now) ?? false
        let fraction = quota.map { max(0, min(1, $0.remainingPercent / 100.0)) } ?? 0
        let ringColor: Color = (quota == nil || expired || cached) ? .secondary : tint
        let tooltip: String = {
            guard let quota else { return lang.text("Unavailable") }
            var parts = [quota.remainingLabel(in: lang, at: now, cached: cached), quota.observationLabel(in: lang)]
            if let reset = quota.resets {
                parts.append(lang.text(expired ? "Window ended %@" : "Resets %@", lang.timestamp(reset)))
            }
            return parts.joined(separator: "\n")
        }()

        VStack(spacing: 6) {
            ZStack {
                Circle().stroke(Color.primary.opacity(0.08), lineWidth: lineWidth)
                if quota != nil {
                    Circle()
                        .trim(from: 0, to: fraction)
                        .stroke(
                            AngularGradient(
                                colors: [ringColor.opacity(0.75), ringColor],
                                center: .center,
                                startAngle: .degrees(0),
                                endAngle: .degrees(360 * max(0.05, fraction))
                            ),
                            style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                        )
                        .rotationEffect(.degrees(-90))
                        .animation(reduceMotion ? nil : AppMotion.gauge, value: fraction)
                }
                Text(verbatim: quota.map { lang.percent($0.remainingPercent) } ?? "–")
                    .font(.system(size: diameter * 0.25, weight: .semibold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(quota == nil ? Color.secondary : .primary)
                    .lineLimit(1).minimumScaleFactor(0.75)
            }
            .frame(width: diameter, height: diameter)

            if !label.isEmpty {
                VStack(spacing: 1) {
                    Text(verbatim: label)
                        .font(.caption2.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                    if let reset = quota?.resets {
                        Text(lang.timestamp(reset))
                            .font(.system(size: 9.5)).foregroundStyle(.secondary)
                            .lineLimit(1).allowsTightening(true).minimumScaleFactor(0.75)
                    } else {
                        Text(" ").font(.system(size: 9.5)).hidden()
                    }
                }
            }
        }
        .frame(minWidth: label.isEmpty ? diameter : diameter + 16, maxWidth: label.isEmpty ? nil : .infinity)
        .help(tooltip)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(quota?.remainingLabel(in: lang, at: now, cached: cached) ?? lang.text("Unavailable"))
    }
}

/// Shared 7-Day Visual Bar Chart used in Overview (compact) and Usage pages (interactive).
struct SevenDayBarChart: View {
    @Environment(\.appLanguage) private var lang
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let activity: TokenActivity
    let tint: Color
    var barWidth: CGFloat? = 11
    var maxHeight: CGFloat = 30
    var spacing: CGFloat = 5
    var showDayLabels = false
    var interactive = false

    @ViewState private var hoveredIndex: Int?
    @ViewState private var selectedIndex: Int?

    var body: some View {
        let days = Array(activity.dates.filter { $0 <= activity.today }.suffix(7))
        let values = days.map { activity.tokens[$0, default: 0] }
        let total = max(1, values.reduce(0, +))
        let peak = max(1, values.max() ?? 1)
        let activeIndex = hoveredIndex ?? selectedIndex

        VStack(alignment: .leading, spacing: interactive ? 6 : 0) {
            if interactive {
                HStack(spacing: 6) {
                    if let idx = activeIndex, days.indices.contains(idx) {
                        let day = days[idx]
                        let count = values[idx]
                        let share = Double(count) / Double(total) * 100
                        HStack(spacing: 5) {
                            Text(day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().locale(lang.locale)))
                                .foregroundStyle(.secondary)
                            Text(verbatim: "·").foregroundStyle(.tertiary)
                            Text(verbatim: count.formatted(.number.notation(.compactName).locale(lang.locale)))
                                .fontWeight(.semibold).foregroundStyle(.primary).monospacedDigit()
                            if count > 0 {
                                Text(verbatim: "(\(lang.percent(share)))")
                                    .foregroundStyle(.secondary).monospacedDigit()
                            }
                        }
                        .padding(.horizontal, 8).padding(.vertical, 2.5)
                        .glassSurface(Capsule(), tint: tint.opacity(0.12))
                    } else {
                        Text(lang.text("Last 7 Days")).foregroundStyle(.tertiary)
                    }
                    Spacer(minLength: 0)
                }
                .font(.caption2)
                .frame(height: 20)
                .animation(reduceMotion ? nil : AppMotion.hover, value: activeIndex)
            }

            HStack(alignment: .bottom, spacing: spacing) {
                ForEach(Array(zip(days, values).enumerated()), id: \.offset) { index, item in
                    dayBar(index: index, day: item.0, count: item.1, peak: peak,
                           isToday: index == values.count - 1, activeIndex: activeIndex)
                }
            }
            .frame(height: showDayLabels ? maxHeight + 16 : maxHeight, alignment: .bottom)
            .animation(reduceMotion ? nil : AppMotion.hover, value: activeIndex)
        }
        .accessibilityHidden(!interactive)
    }

    private func dayBar(index: Int, day: Date, count: Int, peak: Int, isToday: Bool, activeIndex: Int?) -> some View {
        let ratio = count == 0 ? 0.14 : max(0.20, CGFloat(count) / CGFloat(peak))
        let isActive = activeIndex == index
        let dimmed = activeIndex != nil && !isActive
        let radius = barWidth.map { min(4, $0 * 0.28) } ?? 4
        let topColor: Color = count == 0
            ? Color.primary.opacity(isActive ? 0.16 : 0.07)
            : tint.opacity(isActive ? 1.0 : (dimmed ? 0.30 : (isToday ? 0.92 : 0.66)))
        let bottomColor: Color = count == 0
            ? Color.primary.opacity(isActive ? 0.12 : 0.07)
            : tint.opacity(isActive ? 0.72 : (dimmed ? 0.18 : (isToday ? 0.62 : 0.36)))
        let labelColor: Color = isActive ? tint : (isToday ? .primary : .secondary.opacity(0.65))

        return VStack(spacing: 4) {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(LinearGradient(colors: [topColor, bottomColor], startPoint: .top, endPoint: .bottom))
                .frame(width: barWidth, height: max(4, maxHeight * ratio))
                .frame(maxWidth: barWidth == nil ? .infinity : nil)
            if showDayLabels {
                Text(day.formatted(.dateTime.weekday(.narrow).locale(lang.locale)))
                    .font(.system(size: 9.5, weight: (isActive || isToday) ? .semibold : .regular))
                    .foregroundStyle(labelColor)
                    .lineLimit(1)
            }
        }
        .frame(maxHeight: .infinity, alignment: .bottom)
        .contentShape(Rectangle())
        .onHover { hovering in
            guard interactive else { return }
            if hovering { hoveredIndex = index }
            else if hoveredIndex == index { hoveredIndex = nil }
        }
        .onTapGesture {
            guard interactive else { return }
            selectedIndex = (selectedIndex == index) ? nil : index
        }
    }
}
