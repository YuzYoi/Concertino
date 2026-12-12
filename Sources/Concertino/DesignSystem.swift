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

enum AppMotion {
    static let page = Animation.easeOut(duration: 0.17)
    static let branch = Animation.smooth(duration: 0.22)
    static let sidebar = Animation.spring(response: 0.28, dampingFraction: 0.88)
    static let interactive = Animation.spring(response: 0.22, dampingFraction: 0.84)
    static let gauge = Animation.smooth(duration: 0.36)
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

/// Keep text fields distinct from floating controls without a second layer of glass.
struct FieldSurface: View {
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Capsule().fill(Color.primary.opacity(0.05))
            .overlay {
                if contrast == .increased {
                    Capsule().strokeBorder(Color.secondary, lineWidth: 1)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct SelectionThumb: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Capsule().fill(scheme == .dark ? Color(white: 0.31) : .white)
            .overlay {
                Capsule().strokeBorder(contrast == .increased ? Color.secondary : Surface.cardBorder, lineWidth: 0.75)
            }
            .allowsHitTesting(false)
    }
}

/// Reserve glass for the toolbar, transient feedback and settings menus.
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

/// Group adjacent toolbar controls so the system composites the glass once.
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

/// Keep content on a quiet, opaque surface. Only controls float above it.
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
                        .shadow(color: .black.opacity(dark ? 0.08 : 0.024), radius: 4, y: 1)
                    if let accentTint {
                        shape.fill(
                            LinearGradient(
                                colors: [
                                    accentTint.opacity(dark ? 0.048 : 0.023),
                                    accentTint.opacity(dark ? 0.009 : 0.003),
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
    }
}

/// Optically hinted SF Symbols card header icon using uniform 13.5pt medium weight
/// and hierarchical rendering so every card header shares crisp native macOS refinement.
struct CardIcon: View {
    enum Kind {
        case projects, links, handoffs, ip, vps, vpn
        case windows, topSessions, recent, breakdown, rhythm

        var symbolName: String {
            switch self {
            case .projects: "folder"
            case .links: "link"
            case .handoffs: "arrow.left.arrow.right"
            case .ip: "globe"
            case .vps: "server.rack"
            case .vpn: "network"
            case .windows: "gauge.with.needle"
            case .topSessions: "flame"
            case .recent: "clock"
            case .breakdown: "chart.pie"
            case .rhythm: "waveform"
            }
        }
    }

    let kind: Kind
    let color: Color

    var body: some View {
        Image(systemName: kind.symbolName)
            .symbolRenderingMode(.hierarchical)
            .font(.system(size: 13.5, weight: .medium))
            .foregroundStyle(color)
            .frame(width: 18, height: 18)
            .accessibilityHidden(true)
    }
}

/// A read-only value alongside a heading. Color is confined to the mark.
struct SummaryLabel: View {
    let text: String
    var dot: Color? = nil
    var symbol: String? = nil
    var tint: Color = .secondary

    var body: some View {
        HStack(spacing: 5) {
            if let dot {
                Circle().fill(dot).frame(width: 6, height: 6).accessibilityHidden(true)
            } else if let symbol {
                Image(systemName: symbol).font(.caption.weight(.medium)).foregroundStyle(tint)
                    .accessibilityHidden(true)
            }
            Text(verbatim: text).font(.callout).foregroundStyle(.secondary).lineLimit(1).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }
}

/// Keep list rows visually separate from persistent selection and glass controls.
struct DetailRowStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let active = enabled && (hovering || configuration.isPressed)
        configuration.label
            .contentShape(Rectangle())
            .background {
                RoundedRectangle(cornerRadius: DesignTokens.controlRadius, style: .continuous)
                    .fill(Color.primary.opacity(active ? (configuration.isPressed ? 0.095 : 0.045) : 0))
                    .animation(reduceMotion ? nil : AppMotion.hover, value: active)
            }
            .onHover { hovering = $0 }
    }
}

/// A toolbar may float above content. Actions within a card use a quiet
/// persistent tint or just a hover highlight.
struct InlineActionStyle: ButtonStyle {
    enum Appearance { case plain, tinted, toolbar }

    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @ViewState private var hovered = false
    var appearance: Appearance = .plain
    var inset: CGFloat = 5

    func makeBody(configuration: Configuration) -> some View {
        let active = enabled && (hovered || configuration.isPressed)
        let resting = appearance == .tinted ? (contrast == .increased ? 0.1 : 0.055) : 0
        return configuration.label
            .padding(.horizontal, inset)
            .frame(minWidth: 24, minHeight: appearance == .plain ? 24 : 28)
            .contentShape(Capsule())
            .background {
                if appearance == .toolbar {
                    GlassSurface(shape: Capsule(), tint: .primary.opacity(0.045), interactive: true)
                        .allowsHitTesting(false)
                }
                Capsule()
                    .fill(Color.primary.opacity(active ? (configuration.isPressed ? 0.16 : 0.095) : resting))
                    .animation(reduceMotion ? nil : AppMotion.hover, value: active)
                    .allowsHitTesting(false)
            }
            .opacity(enabled ? 1 : 0.5)
            .onHover { hovered = $0 }
    }
}

/// A status and its info symbol share one keyboard stop and one click target.
struct InfoButton<Details: View>: View {
    @Environment(\.isEnabled) private var enabled
    @ViewState private var presented = false
    let label: String
    var status: (text: String, dot: Color)? = nil
    @ViewBuilder let details: () -> Details

    var body: some View {
        Button { presented.toggle() } label: {
            HStack(spacing: 2) {
                if let status {
                    Circle().fill(status.dot).frame(width: 7, height: 7).padding(.trailing, 3)
                    Text(verbatim: status.text).font(.body)
                }
                Image(systemName: "info.circle")
                    .font(.system(size: 14, weight: .regular))
                    .frame(width: 28, height: 28)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(DetailIconStyle(presented: presented))
        .accessibilityLabel(label)
        .help(label)
        .popover(isPresented: $presented, content: details)
        .onChange(of: enabled) { _, value in if !value { presented = false } }
    }
}

struct DetailIconStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var hovered = false
    var presented = false

    func makeBody(configuration: Configuration) -> some View {
        let active = enabled && (hovered || presented || configuration.isPressed)
        return configuration.label
            .foregroundStyle(active ? Color.primary : Color.secondary)
            .background(alignment: .trailing) {
                Circle()
                    .fill(Color.primary.opacity(active ? (configuration.isPressed ? 0.16 : 0.075) : 0))
                    .frame(width: 24, height: 24).padding(.trailing, 2)
                    .allowsHitTesting(false)
            }
            .opacity(enabled ? 1 : 0.45)
            .onHover { hovered = $0 }
            .animation(reduceMotion ? nil : AppMotion.hover, value: active)
    }
}

struct CardHelpButton: View {
    let label: String
    let message: String

    var body: some View {
        InfoButton(label: label) {
            Text(verbatim: message)
                .font(.callout).lineSpacing(2)
                .frame(width: 232, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(12)
        }
    }
}

struct ExpandListButton: View {
    @Environment(\.appLanguage) private var lang
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var expanded: Bool
    let hiddenCount: Int

    var body: some View {
        Button {
            withAnimation(reduceMotion ? nil : AppMotion.interactive) { expanded.toggle() }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .accessibilityHidden(true)
                Text(expanded ? lang.text("Show less") : lang.text("Show %@ more", lang.number(hiddenCount)))
                    .font(.callout)
            }
            .foregroundStyle(Color.accentColor)
        }
        .buttonStyle(InlineActionStyle())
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
        let current = expired ? nil : quota
        let fraction = current.map { max(0, min(1, $0.remainingPercent / 100.0)) } ?? 0
        let lastKnown = current?.isLastKnown(at: now, cached: cached) == true
        let ringColor: Color = current == nil || lastKnown ? .secondary : tint
        let tooltip: String = {
            guard let quota else { return lang.text("Unavailable") }
            var parts = [quota.remainingLabel(in: lang, at: now, cached: lastKnown), quota.observationLabel(in: lang)]
            if let reset = quota.resets {
                parts.append(lang.text(expired ? "Window ended %@" : "Resets %@", lang.timestamp(reset)))
            }
            if case let .projection(forecast) = QuotaForecast(quota, at: now, cached: cached) {
                parts.append(lang.text(forecast.pace))
            }
            return parts.joined(separator: "\n")
        }()

        VStack(spacing: 6) {
            ZStack {
                Circle().stroke(Color.primary.opacity(0.08), lineWidth: lineWidth)
                if current != nil {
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
                Text(verbatim: current.map { lang.percent($0.remainingPercent) } ?? "–")
                    .contentTransition(reduceMotion || current == nil ? .identity : .numericText(value: current?.remainingPercent ?? 0))
                    .animation(reduceMotion ? nil : AppMotion.gauge, value: current?.remainingPercent)
                    .font(.system(size: diameter * 0.25, weight: .semibold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(current == nil || lastKnown ? Color.secondary : .primary)
                    .lineLimit(1).minimumScaleFactor(0.75)
            }
            .frame(width: diameter, height: diameter)

            VStack(spacing: 2) {
                HStack(spacing: 3) {
                    if lastKnown { Image(systemName: "clock").foregroundStyle(.secondary) }
                    Text(verbatim: label)
                }
                .font(.callout.weight(.medium)).lineLimit(1)
                Group {
                    if expired {
                        Text(lang.text("Window ended"))
                    } else if let reset = current?.resets {
                        ViewThatFits(in: .horizontal) {
                            Text(lang.text("Resets %@", lang.timestamp(reset))).fixedSize()
                            Text(lang.text("Resets %@", lang.compactDateOrTime(reset, relativeTo: now)))
                                .minimumScaleFactor(0.85)
                        }
                    } else {
                        Text(" ").hidden()
                    }
                }
                .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .frame(minWidth: diameter + 16, maxWidth: .infinity)
        .help(tooltip)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(tooltip)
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
                    } else {
                        Text(lang.text("Last 7 Days")).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .font(.subheadline)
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
