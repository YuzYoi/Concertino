import SwiftUI
import ConcertinoCore

enum DesignTokens {
    static let minimumWindowSize = NSSize(width: 970, height: 880)
    static let expandedWindowWidth: CGFloat = 780

    static func windowMinimum(in available: NSSize?) -> NSSize {
        guard let available, available.width > 0, available.height > 0 else { return minimumWindowSize }
        return NSSize(width: min(minimumWindowSize.width, available.width),
                      height: min(minimumWindowSize.height, available.height))
    }

    // Only the first window uses this aspect ratio. Larger saved windows
    // retain their dimensions. A short display must still show the footer.
    static func initialWindowSize(in available: NSSize?) -> NSSize {
        let minimum = windowMinimum(in: available)
        guard let available, available.width > 0, available.height > 0 else { return minimum }
        let reference = minimumWindowSize
        let margin: CGFloat = 75
        let scale = max(1, min(available.width / (reference.width + 2 * margin),
                               available.height / (reference.height + 2 * margin)))
        return NSSize(width: min(available.width, (reference.width * scale).rounded()),
                      height: min(available.height, (reference.height * scale).rounded()))
    }

    // Preserve the top left corner of a saved frame, including on secondary displays.
    static func restoredWindowFrame(_ frame: CGRect, in visible: CGRect) -> CGRect {
        guard !visible.isEmpty else { return frame }
        let minimum = windowMinimum(in: visible.size)
        let width = min(visible.width, max(minimum.width, frame.width))
        let height = min(visible.height, max(minimum.height, frame.height))
        let x = max(visible.minX, min(frame.minX, visible.maxX - width))
        let y = max(visible.minY, min(frame.maxY, visible.maxY) - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    static let railExpandedWidth: CGFloat = 220
    static let railCompactWidth: CGFloat = 54
    static let minimumConversationWidth: CGFloat = 384
    // Only bound a run of prose. A conversation also contains a toolbar,
    // outgoing messages, code, tables and a composer that can use more room.
    static let maximumParagraphWidth: CGFloat = 1320
    static let twoColumnBreakpoint: CGFloat = 700
    static let profileTwoColumnBreakpoint: CGFloat = 720
    // Three cards with at least 330 pt each, two gaps and the page insets.
    static let profileThreeColumnBreakpoint: CGFloat = 1080
    static let networkTwoColumnBreakpoint: CGFloat = 800
    static let standardDashboardWidth: CGFloat = 1080
    static let contentMaxWidth: CGFloat = 1240

    // Scale dashboards modestly on large displays. Use the whole window so
    // collapsing a sidebar on a wide screen doesn't move data between columns.
    static func dashboardWidth(in windowWidth: CGFloat) -> CGFloat {
        min(contentMaxWidth, max(standardDashboardWidth, (windowWidth * 5 / 8).rounded(.down)))
    }

    static let cardRadius: CGFloat = 14
    static let cardPadding: CGFloat = 15
    static let cardTitleSpacing: CGFloat = 8
    static let controlRadius: CGFloat = 8

    static let iconButtonSize: CGFloat = 30
    static let sessionMetadataHeight: CGFloat = 24
    static let headerIconSize: CGFloat = 13.5
    static let railSymbolSize: CGFloat = 14.5
    static let chevronSize: CGFloat = 10
}

enum AppTypography {
    static let sectionTitle = Font.body
    static let dialogTitle = Font.title2
    static func total(_ size: CGFloat) -> Font { .system(size: size, weight: .regular, design: .rounded) }
}

enum AppMotion {
    static let page = Animation.easeOut(duration: 0.17)
    // Remove the old text immediately. Even when a second selection arrives
    // mid-transition, the new page stays legible and its layout never slides.
    static var replacement: AnyTransition {
        let reveal = AnyTransition.modifier(active: Reveal(opacity: 0.88), identity: Reveal(opacity: 1))
        return .asymmetric(insertion: reveal.animation(.easeOut(duration: 0.11)), removal: .identity)
    }

    private struct Reveal: ViewModifier {
        let opacity: Double
        func body(content: Content) -> some View { content.opacity(opacity) }
    }

    static let branch = Animation.smooth(duration: 0.22)
    static let sidebar = Animation.easeInOut(duration: 0.23)
    static let interactive = Animation.spring(response: 0.22, dampingFraction: 0.84)
    static let gauge = Animation.smooth(duration: 0.36)
    static let hover = WorkspaceSymbol.hover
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
    var agentSize: AgentIcon.Size = .standard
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

/// Resolve at render time so an appearance update never replaces the live view tree.
struct PagePaint: ShapeStyle {
    let role: PagePalette
    let original: Color

    init(_ role: PagePalette, over original: Color) {
        self.role = role
        self.original = original
    }

    func resolve(in environment: EnvironmentValues) -> Color {
        environment.pageIvory ? PagePalette.color(role, dark: environment.colorScheme == .dark) : original
    }
}

extension Surface {
    static let windowColor = NSColor(name: nil) {
        $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.075, green: 0.078, blue: 0.090, alpha: 1)
            : .white
    }
    static let canvas = Color(nsColor: windowColor)
    static let page = PagePaint(.canvas, over: canvas)
    static let sheet = PagePaint(.panel, over: paper)
    static let rail = PagePaint(.rail, over: canvas)

    static func row(_ selected: Bool, _ hovered: Bool, opacity: Double = 0.04) -> some ShapeStyle {
        let base = selected ? selection : Color.primary.opacity(opacity)
        return PagePaint(selected ? .selected : .hover, over: base).opacity(selected || hovered ? 1 : 0)
    }
    static func cardColor(for appearance: NSAppearance, ivory: Bool = false) -> NSColor {
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if ivory { return NSColor(PagePalette.color(.panel, dark: dark)) }
        return dark ? NSColor(srgbRed: 0.125, green: 0.130, blue: 0.148, alpha: 1) : .white
    }
    static let card = Color(nsColor: NSColor(name: nil) { cardColor(for: $0) })
    static let cardBorder = Color.primary.opacity(0.08)
    static let innerTile = Color(nsColor: NSColor(name: nil) {
        $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 1.0, alpha: 0.055)
            : NSColor(srgbRed: 0.958, green: 0.963, blue: 0.974, alpha: 1)
    })
}

/// Text entry keeps its neutral surface when the insertion point appears.
struct FormFieldStyle: TextFieldStyle {
    func _body(configuration: TextField<Self._Label>) -> some View {
        configuration.textFieldStyle(.plain)
            .padding(.horizontal, 9).frame(minHeight: 28)
            .background(Surface.rule, in: RoundedRectangle(cornerRadius: 7))
    }
}

/// In ivory, only the sidebar search matches the selected row.
struct FieldSurface: View {
    @Environment(\.colorSchemeContrast) private var contrast
    var ivoryFill: PagePalette = .field
    static var sidebarSearch: Self { Self(ivoryFill: .selected) }

    var body: some View {
        Capsule().fill(PagePaint(ivoryFill, over: Color.primary.opacity(0.05)))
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
    @Environment(\.controlSize) private var size
    @Environment(\.pageIvory) private var ivory

    var body: some View {
        // The menu's translucent background can be as light as the normal dark thumb.
        let dark = size == .mini ? Color.white.opacity(0.19) : Color(white: 0.31)
        let thumb = scheme == .dark ? dark : .white
        let selected: Color = scheme == .dark ? Color(red: 0.375, green: 0.37, blue: 0.35)
                                             : PagePalette.color(.field, dark: false)
        Capsule().fill(ivory ? selected : thumb)
            .overlay {
                let edge = ivory ? Color.primary.opacity(0.14) : Surface.cardBorder
                Capsule().strokeBorder(contrast == .increased ? Color.secondary : edge,
                                       lineWidth: contrast == .increased ? 1 : 0.5)
            }
            .allowsHitTesting(false)
    }
}

/// Curated mineral & editorial palette — restrained, high-taste adaptive hues
/// that feel calm and architectural in both Light and Dark appearances.
enum AppPalette {
    static func dynamic(light: (CGFloat, CGFloat, CGFloat), dark: (CGFloat, CGFloat, CGFloat)) -> Color {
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
    static let outputOrange = dynamic(light: (255, 149, 0), dark: (255, 166, 42))
    static let amber   = dynamic(light: (212, 132, 34), dark: (242, 174, 82))
    static let coral   = dynamic(light: (210, 74, 82),  dark: (242, 116, 122))
}

/// One physical pixel on both Retina and standard displays.
struct Hairline: View {
    static let thickness: CGFloat = 0.5
    @Environment(\.pixelLength) private var pixel
    enum Axis { case horizontal, vertical }
    var axis: Axis = .horizontal
    var opacity: Double = 1.0

    var body: some View {
        Rectangle()
            .fill(PagePaint(.rule, over: Surface.rule).opacity(opacity))
            .frame(
                width: axis == .vertical ? pixel : nil,
                height: axis == .horizontal ? pixel : nil
            )
    }
}

/// Keep color on the data and state indicators. A single inset line
/// separates the cards even when both the page and the card are white.
struct CardSurface: View {
    var nested = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.pixelLength) private var pixel

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: nested ? 10 : DesignTokens.cardRadius, style: .continuous)
        let ink: Color = scheme == .dark ? .white : .black
        let opacity = contrast == .increased ? 0.35 : (nested ? 0.09 : 0.14)
        shape.fill(PagePaint(.canvas, over: Surface.card))
            .overlay { shape.strokeBorder(ink.opacity(opacity), lineWidth: pixel) }
    }
}

struct SectionCard<Content: View>: View {
    var padding: CGFloat = DesignTokens.cardPadding
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content() }
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { CardSurface() }
    }
}

/// The dial and hands use the same ink, with a lighter stroke at small sizes.
struct TimeGlyph: View {
    var side: CGFloat = RailGlyph.side

    var body: some View {
        let scale = side / RailGlyph.side
        let line = max(1, 1.25 * scale)
        let inset = scale + line / 2
        Path { path in
            path.addEllipse(in: CGRect(x: 0, y: 0, width: side, height: side).insetBy(dx: inset, dy: inset))
            path.move(to: CGPoint(x: side / 2, y: 4.5 * scale))
            path.addLine(to: CGPoint(x: side / 2, y: side / 2))
            path.addLine(to: CGPoint(x: 12.25 * scale, y: 11 * scale))
        }
        .stroke(.primary, style: StrokeStyle(lineWidth: line, lineCap: .round, lineJoin: .round))
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }
}

/// Keep the label column fixed. Open outlines need more room than a
/// solid logo, and the globe has considerably more detail than the dial.
enum OverviewCardIcon: View {
    case client(Agent), time, projects(open: Bool), network

    private static let outlineSide: CGFloat = 17

    var body: some View {
        Group {
            switch self {
            case .client(let agent): RailGlyph(icon: .agent(agent))
            case .time: TimeGlyph(side: Self.outlineSide)
            case .projects(let open): ProjectFolderGlyph(open: open, side: Self.outlineSide)
            case .network: CardIcon(kind: .network, color: .primary)
            }
        }
        .frame(width: RailGlyph.side, height: RailGlyph.side)
        .foregroundStyle(.primary)
        .accessibilityHidden(true)
    }
}

struct CardIcon: View {
    enum Kind: CaseIterable {
        case network, vpn, connection, profiles, nodes, subagents
        case windows, breakdown, rhythm, traffic, latency

        var symbolName: String {
            switch self {
            case .network: NetworkTab.symbol
            case .connection: "shield.lefthalf.filled"
            case .nodes: "point.3.connected.trianglepath.dotted"
            case .subagents: "person.2"
            case .profiles: "square.stack"
            case .vpn: "airplane.departure"
            case .windows: "gauge.with.needle"
            case .breakdown: "chart.pie"
            case .rhythm: "chart.bar.xaxis"
            case .traffic: "waveform"
            case .latency: "stopwatch"
            }
        }
    }

    let kind: Kind
    let color: Color

    var body: some View {
        Image(systemName: kind.symbolName)
            .symbolRenderingMode([.network, .windows, .breakdown, .rhythm].contains(kind) ? .monochrome : .hierarchical)
            .font(.system(size: kind == .network ? DesignTokens.railSymbolSize : DesignTokens.headerIconSize,
                          weight: kind == .network ? .light : .medium))
            .foregroundStyle(color)
            .frame(width: RailGlyph.side, height: RailGlyph.side)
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

/// Keep row hover distinct from persistent selection.
struct DetailRowStyle: ButtonStyle {
    var selected = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let active = enabled && (hovering || configuration.isPressed)
        configuration.label
            .contentShape(Rectangle())
            .background {
                RoundedRectangle(cornerRadius: DesignTokens.controlRadius, style: .continuous)
                    .fill(selected ? Surface.innerTile : Color.primary.opacity(active ? (configuration.isPressed ? 0.095 : 0.045) : 0))
                    .animation(reduceMotion ? nil : AppMotion.hover, value: active)
            }
            .onHover { hovering = $0 }
    }
}

/// Text-only chart choices have the same hit area and feedback across pages.
struct ChartModeButton: View {
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(verbatim: title)
                .font(.callout)
                .foregroundStyle(selected ? .primary : .secondary)
        }
        .buttonStyle(InlineActionStyle(inset: 6))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Independent text buttons, with the same keyboard navigation as a segmented picker.
struct ChartModePicker<Mode: Hashable>: View {
    @Environment(\.layoutDirection) private var direction
    @FocusState private var focused: Mode?
    @Binding var selection: Mode
    let modes: [Mode]
    let label: String
    let title: (Mode) -> String

    var body: some View {
        HStack(spacing: 1) {
            ForEach(modes, id: \.self) { mode in
                ChartModeButton(title: title(mode), selected: selection == mode) {
                    if selection != mode { selection = mode }
                }
                .focused($focused, equals: mode)
            }
        }
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
        .accessibilityValue(title(selection))
        .onMoveCommand { move in
            guard let focused, let index = modes.firstIndex(of: focused),
                  move == .left || move == .right else { return }
            let forward = (move == .right) == (direction == .leftToRight)
            let next = index + (forward ? 1 : -1)
            guard modes.indices.contains(next) else { return }
            self.focused = modes[next]
            selection = modes[next]
        }
    }
}

/// NSSwitch loses its on color in a non-key menu window. Use the same
/// indicator for live switches. Leave checkboxes and menu selections native.
struct AppSwitchStyle: ToggleStyle {
    var labeled = false
    @Environment(\.controlSize) private var size
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    func makeBody(configuration: Configuration) -> some View {
        let mini = size == .mini
        let on = configuration.isOn
        let height: CGFloat = mini ? 16 : 20
        let inset: CGFloat = mini ? 1.5 : 2
        let diameter = height - 2 * inset
        return Button { configuration.isOn.toggle() } label: {
            HStack(spacing: mini ? 4 : 12) {
                if labeled {
                    configuration.label.fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                Capsule()
                    .fill(on ? Color(nsColor: .systemBlue) : Color.primary.opacity(contrast == .increased ? 0.38 : 0.16))
                    .frame(width: mini ? 26 : 34, height: height)
                    .overlay(alignment: on ? .trailing : .leading) {
                        Circle().fill(.white)
                            .frame(width: diameter, height: diameter)
                            .shadow(color: .black.opacity(0.18), radius: 1, y: 0.5)
                            .padding(inset)
                    }
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: on)
                    // Keep the original hit target and align labeled switches with the row's trailing edge.
                    .frame(width: mini ? 28 : 40, alignment: labeled ? .trailing : .center)
            }
            .frame(minHeight: mini ? 28 : (labeled ? 30 : 26))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.65)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
        }
    }
}

/// Paint only behind the label. Its existing hit target and alignment stay
/// unchanged even when the button already includes padding, as in the footer.
struct TextActionHighlight: View {
    var hovered: Bool
    var pressed = false
    var labelInset: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let opacity = pressed ? 0.115 : 0.065
        let base = Color.primary.opacity(contrast == .increased ? opacity * 1.6 : opacity)
        RoundedRectangle(cornerRadius: DesignTokens.controlRadius, style: .continuous)
            .fill(PagePaint(pressed ? .selected : .hover, over: base))
            .opacity(pressed || hovered ? 1 : 0)
            .frame(height: 24)
            .padding(.horizontal, labelInset - 6)
            .allowsHitTesting(false)
            .animation(reduceMotion ? nil : AppMotion.hover, value: pressed || hovered)
    }
}

struct TextActionStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @ViewState private var hovering = false
    var color: Color = .primary
    var labelInset: CGFloat = 0
    var presented = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .foregroundStyle(color)
            .background {
                TextActionHighlight(hovered: enabled && (hovering || presented),
                                    pressed: enabled && configuration.isPressed, labelInset: labelInset)
            }
            .onHover { hovering = $0 }
    }
}

/// The same in-place menu for a single value in a line of text or a toolbar.
struct InlineValueMenu<Items: View>: View {
    let title: String
    let value: String
    var locked = false
    @ViewBuilder let items: () -> Items

    var body: some View {
        Menu(content: items) {
            HStack(spacing: 5) {
                Text(verbatim: value).lineLimit(1).truncationMode(.middle)
                if !locked {
                    Image(systemName: "chevron.down").font(.caption2).foregroundStyle(.secondary)
                        .fixedSize().accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 4).frame(minHeight: 26)
        }
        .menuStyle(.button).menuIndicator(.hidden)
        .buttonStyle(TextActionStyle(labelInset: 4))
        .disabled(locked).accessibilityLabel(title).accessibilityValue(value)
    }
}

/// Text actions share the same resting, hover and pressed treatment throughout the app.
struct InlineActionStyle: ButtonStyle {
    enum Appearance { case plain, tinted, primary }

    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @ViewState private var hovered = false
    var appearance: Appearance = .plain
    var inset: CGFloat = 6
    var minimumHeight: CGFloat?
    var minimumWidth: CGFloat = 28
    var presented = false

    func makeBody(configuration: Configuration) -> some View {
        let active = enabled && (hovered || presented || configuration.isPressed)
        let prominent = appearance == .primary
        let resting = appearance == .tinted ? (contrast == .increased ? 0.12 : 0.055) : 0
        let feedback = active ? (configuration.isPressed ? 0.16 : 0.095) : resting
        return configuration.label
            .foregroundStyle(prominent ? Color.white : Color.primary)
            .padding(.horizontal, inset)
            .frame(minWidth: minimumWidth, minHeight: minimumHeight ?? (appearance == .plain ? 26 : 30))
            .contentShape(Capsule())
            .background {
                Capsule()
                    .fill(prominent ? Color.accentColor : .clear)
                    .overlay { Capsule().fill((prominent ? Color.black : Color.primary).opacity(feedback)) }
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
                    .frame(width: DesignTokens.iconButtonSize, height: DesignTokens.iconButtonSize)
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

/// Align the curved stroke of the refresh symbol before rotating it.
/// The heavier toolbar symbol needs a little more lift than the menu glyph.
struct RefreshGlyph: View {
    enum Placement { case menu, toolbar }
    let placement: Placement
    @Environment(\.pixelLength) private var pixel

    var body: some View {
        let lift: CGFloat = placement == .toolbar ? 1.5 : 1
        Image(systemName: MenuRefreshSymbol.name)
            .offset(y: -(lift / pixel).rounded() * pixel)
            .frame(width: placement == .menu ? nil : 18, height: 18)
    }
}

struct DetailIconStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var hovered = false
    var presented = false
    var size: CGFloat = DesignTokens.iconButtonSize

    func makeBody(configuration: Configuration) -> some View {
        let active = enabled && (hovered || presented || configuration.isPressed)
        return configuration.label
            .frame(minWidth: size, minHeight: size)
            .contentShape(Rectangle())
            .foregroundStyle(active ? Color.primary : Color.secondary)
            .background(alignment: .trailing) {
                Circle()
                    .fill(Color.primary.opacity(active ? (configuration.isPressed ? 0.16 : 0.075) : 0))
                    .padding(1)
                    .frame(width: size, height: size)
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

/// Keep the name and the session count aligned. The source marks participate
/// in layout so a long translation never places them on top of the count.
struct ProjectBentoTile: View {
    @Environment(\.appLanguage) private var lang
    let project: Project
    let title: String
    let connected: Bool
    let sessionSummary: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    Text(verbatim: title)
                        .font(.body).lineLimit(1).truncationMode(.middle)
                    if connected {
                        Circle().fill(AppPalette.emerald).frame(width: 6, height: 6)
                            .accessibilityLabel(lang.text("Connected"))
                    }
                }
                HStack(spacing: 8) {
                    Text(sessionSummary)
                        .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.85)
                    HStack(spacing: 3) {
                        ForEach(Agent.allCases.filter { project.agents.contains($0) }, id: \.self) { agent in
                            AgentIcon(agent: agent, size: .inline)
                        }
                    }.fixedSize()
                }
            }
            .padding(.horizontal, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: OverviewDisclosure.previewHeight)
            .background { CardSurface(nested: true) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(displayPath(project.path))
    }
}

/// A horizontal fill shorter than its diameter would turn into a vertical
/// capsule. Keep the cap round during interpolation, down to the last dot.
struct UsageTrack: View {
    let fraction: Double
    let tint: Color
    var trackOpacity: Double = 0.08

    private struct Fill: Shape {
        var animatableData: Double

        func path(in rect: CGRect) -> Path {
            guard animatableData.isFinite, animatableData > 0, !rect.isEmpty else { return Path() }
            let width = min(rect.width, max(rect.height, rect.width * animatableData))
            let fill = CGRect(x: rect.minX, y: rect.minY, width: width, height: rect.height)
            return Capsule().path(in: fill)
        }
    }

    var body: some View {
        Fill(animatableData: fraction).fill(tint)
            .background { Capsule().fill(PagePaint(.track, over: Color.primary.opacity(trackOpacity))) }
            .frame(height: 5)
            .accessibilityHidden(true)
    }
}

/// A fixed-size allowance indicator shared by Overview, Usage and Network.
struct QuotaRing: View {
    @Environment(\.appLanguage) private var lang
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let percent: Double?
    let tint: Color
    let diameter: CGFloat
    let lineWidth: CGFloat
    var muted = false

    var body: some View {
        let fraction = max(0, min(1, (percent ?? 0) / 100))
        ZStack {
            Circle().stroke(Color.primary.opacity(0.08), lineWidth: lineWidth)
            if percent != nil {
                Circle()
                    .trim(from: 0, to: fraction)
                    .stroke(tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(reduceMotion ? nil : AppMotion.gauge, value: fraction)
            }
            Text(verbatim: percent.map(lang.quotaPercent) ?? "–")
                .contentTransition(reduceMotion || percent == nil ? .identity : .numericText(value: percent ?? 0))
                .animation(reduceMotion ? nil : AppMotion.gauge, value: percent)
                .font(.system(size: diameter * 0.25, design: .rounded)).monospacedDigit()
                .foregroundStyle(percent == nil || muted ? Color.secondary : .primary)
                .lineLimit(1).minimumScaleFactor(0.75)
        }
        .frame(width: diameter, height: diameter)
    }
}

struct QuotaRingTile: View {
    @Environment(\.appLanguage) private var lang
    let label: String
    let quota: Quota?
    let tint: Color
    let now: Date
    let cached: Bool
    let outlook: QuotaForecast?
    var diameter: CGFloat = 52
    var lineWidth: CGFloat = 6
    var labelSpacing: CGFloat = 6

    var body: some View {
        let expired = quota?.hasEnded(at: now) ?? false
        let current = expired ? nil : quota
        let lastKnown = current?.isLastKnown(at: now, cached: cached) == true
        let ringColor: Color = current == nil || lastKnown ? .secondary : tint
        let tooltip: String = {
            guard let quota else { return lang.text("Unavailable") }
            var parts = [quota.remainingLabel(in: lang, at: now, cached: lastKnown), quota.observationLabel(in: lang)]
            if let reset = quota.resets {
                parts.append(lang.text(expired ? "Window ended %@" : "Resets %@", lang.timestamp(reset)))
            }
            if case let .projection(forecast) = outlook {
                parts.append(lang.text(forecast.pace))
            }
            return parts.joined(separator: "\n")
        }()

        VStack(spacing: labelSpacing) {
            QuotaRing(percent: current?.remainingPercent, tint: ringColor, diameter: diameter,
                      lineWidth: lineWidth, muted: lastKnown)

            VStack(spacing: 2) {
                HStack(spacing: 3) {
                    if lastKnown { TimeGlyph(side: 14) }
                    Text(verbatim: label)
                }
                .font(.callout).lineLimit(1)
                Group {
                    if expired {
                        Text(lang.text("Window ended"))
                    } else if let reset = current?.resets {
                        let compact = lang.compactDateOrTime(reset, relativeTo: now)
                        ViewThatFits(in: .horizontal) {
                            Text(lang.text("Resets %@", lang.timestamp(reset))).fixedSize()
                            Text(lang.text("Resets %@", compact)).fixedSize()
                            Text(verbatim: compact)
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

/// One shape and scale for the small seven-day charts. Each caller keeps
/// its own units, availability and accessibility labels.
struct DailyUsageBar: View {
    @Environment(\.colorScheme) private var scheme
    let fraction: CGFloat
    let tint: Color
    let height: CGFloat
    var width: CGFloat?
    var today = false
    var active = false
    var dimmed = false

    var body: some View {
        let radius = width.map { min(4, $0 * 0.28) } ?? 4
        let top = fraction == 0 ? Color.primary.opacity(active ? 0.16 : 0.07)
            : tint.opacity(active ? 1 : dimmed ? 0.30 : today ? 0.92 : 0.66)
        let bottom = fraction == 0 ? Color.primary.opacity(active ? 0.12 : 0.07)
            : tint.opacity(active ? 0.72 : dimmed ? 0.18 : today ? 0.62 : scheme == .dark ? 0.54 : 0.36)
        let ratio = fraction == 0 ? 0.14 : max(0.20, fraction)
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom))
            .frame(width: width, height: max(4, height * ratio))
            .frame(maxWidth: width == nil ? .infinity : nil)
    }
}

/// Shared 7-Day Visual Bar Chart used in Overview (compact) and Usage pages (interactive).
struct SevenDayBarChart: View {
    @Environment(\.appLanguage) private var lang
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let minimumLabelScale: CGFloat = 0.82
    let intervals: [CombinedUsage.Interval]
    let tint: Color
    var barWidth: CGFloat? = 11
    var maxHeight: CGFloat = 30
    var spacing: CGFloat = 5
    var showDayLabels = false
    var interactive = false

    @ViewState private var hoveredIndex: Int?
    @ViewState private var selectedIndex: Int?

    // Use one decision for the entire week. A long localized label should never
    // move one bar, truncate a number or change its scale relative to its peers.
    static func valueLabels(_ intervals: [CombinedUsage.Interval], in lang: AppLanguage,
                            width: CGFloat, spacing: CGFloat) -> [String]? {
        guard !intervals.isEmpty else { return nil }
        let cell = (width - spacing * CGFloat(intervals.count - 1)) / CGFloat(intervals.count)
        let font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        let labels = intervals.map { $0.usage.overviewCount(in: lang) }
        return cell >= 28 && labels.allSatisfy {
            ceil(($0 as NSString).size(withAttributes: [.font: font]).width * minimumLabelScale) <= cell - 1
        } ? labels : nil
    }

    var body: some View {
        let total = WindowUsage(combining: intervals.map(\.usage))
        let peak = max(1, intervals.map(\.usage.count).max() ?? 1)
        let activeIndex = hoveredIndex ?? selectedIndex

        VStack(alignment: .leading, spacing: interactive ? 6 : 0) {
            if interactive {
                HStack(spacing: 6) {
                    if let idx = activeIndex, intervals.indices.contains(idx) {
                        let interval = intervals[idx]
                        let usage = interval.usage
                        HStack(spacing: 5) {
                            Text(verbatim: dayLabel(interval)).foregroundStyle(.secondary)
                            Text(verbatim: "·").foregroundStyle(.tertiary)
                            Text(verbatim: usage.unavailable ? lang.text("Unavailable") : usage.compact(in: lang))
                                .foregroundStyle(.primary).monospacedDigit()
                            if usage.count > 0, !total.lowerBound {
                                Text(verbatim: "(\(lang.usageShare(usage.count, total: total.count)))")
                                    .foregroundStyle(.secondary).monospacedDigit()
                            }
                        }
                    } else if !total.unavailable, let first = intervals.first, let last = intervals.last {
                        Text(verbatim: lang.usageDates(first.day...last.day)).foregroundStyle(.secondary)
                    } else {
                        Text(lang.text("Unavailable")).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .font(.subheadline)
                .lineLimit(1).minimumScaleFactor(0.8)
                .frame(height: 20)
                .animation(reduceMotion ? nil : AppMotion.hover, value: activeIndex)
            }

            Group {
                if interactive && showDayLabels && barWidth == nil {
                    GeometryReader { proxy in
                        let labels = Self.valueLabels(intervals, in: lang, width: proxy.size.width, spacing: spacing)
                        bars(peak: peak, activeIndex: activeIndex, labels: labels)
                    }
                } else {
                    bars(peak: peak, activeIndex: activeIndex, labels: nil)
                }
            }
            .frame(height: showDayLabels ? maxHeight + 18 : maxHeight, alignment: .bottom)
            .animation(reduceMotion ? nil : AppMotion.hover, value: activeIndex)
        }
        .accessibilityHidden(!interactive)
    }

    private func dayLabel(_ interval: CombinedUsage.Interval) -> String {
        interval.day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().locale(lang.locale))
    }

    private func bars(peak: Int, activeIndex: Int?, labels: [String]?) -> some View {
        HStack(alignment: .bottom, spacing: spacing) {
            ForEach(intervals.indices, id: \.self) { index in
                dayBar(index: index, interval: intervals[index], peak: peak,
                       isToday: index == intervals.count - 1, activeIndex: activeIndex, value: labels?[index])
            }
        }
    }

    private func dayBar(index: Int, interval: CombinedUsage.Interval, peak: Int, isToday: Bool,
                        activeIndex: Int?, value: String?) -> some View {
        let count = interval.usage.count
        let barHeight = maxHeight - (value == nil ? 0 : 16)
        let isActive = activeIndex == index
        let labelColor: Color = isActive ? tint : (isToday ? .primary : .secondary)

        return VStack(spacing: 4) {
            if let value {
                Text(verbatim: value).font(.system(size: 10)).monospacedDigit()
                    .foregroundStyle(isActive || isToday ? .primary : .secondary)
                    .lineLimit(1).minimumScaleFactor(Self.minimumLabelScale).frame(height: 12)
            }
            DailyUsageBar(fraction: CGFloat(count) / CGFloat(peak), tint: tint, height: barHeight,
                          width: barWidth, today: isToday, active: isActive, dimmed: activeIndex != nil && !isActive)
                .frame(maxWidth: showDayLabels ? 48 : nil)
            if showDayLabels {
                Text(interval.day.formatted(.dateTime.weekday(.narrow).locale(lang.locale)))
                    .font(.subheadline)
                    .foregroundStyle(labelColor)
                    .lineLimit(1)
            }
        }
        .frame(maxHeight: .infinity, alignment: .bottom)
        .frame(maxWidth: showDayLabels ? .infinity : nil)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(dayLabel(interval))
        .accessibilityValue(interval.usage.description(in: lang))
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
