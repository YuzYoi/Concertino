import SwiftUI
import ConcertinoCore

// Let AppKit resolve ⌘F and ⌘⇧F together, even when a text field has focus.
enum SessionCommand: String, CaseIterable {
    case titles = "Search titles", messages = "Search chat history", link = "Open Session Link"

    func available(in layout: WorkspaceLayout) -> Bool {
        switch self {
        case .titles: !layout.agents.isEmpty && (layout.shows(.projects, on: .sidebar) || layout.shows(.chats, on: .sidebar))
        case .messages: !layout.agents.isEmpty
        case .link: true
        }
    }

    func menuTitle(in lang: AppLanguage) -> String {
        lang.text(rawValue) + (self == .titles ? "" : "…")
    }

    @MainActor func menuItem(lang: AppLanguage, action: Selector) -> NSMenuItem {
        // AppKit keeps Shift in charactersIgnoringModifiers for letter keys.
        let key = switch self { case .titles: "f"; case .messages: "F"; case .link: "l" }
        let item = NSMenuItem(title: menuTitle(in: lang), action: action, keyEquivalent: key)
        if self == .messages { item.keyEquivalentModifierMask = [.command, .shift] }
        item.representedObject = self
        return item
    }
}

struct DetailLayout: EnvironmentKey, Equatable {
    static let defaultValue = DetailLayout(viewport: .zero)
    static let pageInset: CGFloat = 24
    // Use both dimensions. A short, wide display should keep the compact
    // spacing. Only publish changes at whole-point steps during live resizing.
    let extra: CGFloat
    let dashboardWidth: CGFloat
    let readerTypography: TranscriptTypography
    let breathingRoom: CGFloat
    var topInset: CGFloat { 18 }
    var gap: CGFloat { 14 + (extra / 2).rounded() }

    init(viewport: CGSize, windowWidth: CGFloat = 0) {
        dashboardWidth = DesignTokens.dashboardWidth(in: windowWidth)
        readerTypography = TranscriptTypography(windowWidth: windowWidth)
        breathingRoom = max(0, min(32, ((viewport.height - 640) / 8).rounded()))
        let widthRoom = (viewport.width - 760) / 40
        let heightRoom = (viewport.height - DesignTokens.minimumWindowSize.height) / 20
        extra = max(0, min(8, widthRoom, heightRoom).rounded(.down))
    }

    // The refresh control and the network actions share a trailing centerline.
    static let trailingControlCenter: CGFloat = 28
    static let networkControlSize = DesignTokens.iconButtonSize

    // Resolve any page width limit before sizing its cards. The usage pages
    // take the full detail pane, including the two standard insets.
    static func pageWidth(in pane: CGFloat, limit: CGFloat) -> CGFloat {
        min(pane, limit + 2 * pageInset)
    }

    static func contentWidth(in pane: CGFloat) -> CGFloat {
        max(0, pane - 2 * pageInset)
    }

    static func cardContentWidth(in pane: CGFloat) -> CGFloat {
        max(0, contentWidth(in: pane) - 2 * DesignTokens.cardPadding)
    }

    // A narrow reader uses the same margins as the other pages. Above 900 pt
    // the transcript keeps three quarters of every additional point of space.
    static func readerInset(in pane: CGFloat) -> CGFloat {
        pageInset + max(0, pane - 900) / 8
    }

    // Center the divider and controls around the native traffic lights. In full
    // screen the native toolbar retracts, so use the compact window height.
    static func titleBarHeight(controlsCenterY: CGFloat, fullScreen: Bool) -> CGFloat {
        guard !fullScreen, (18...26).contains(controlsCenterY) else { return 40 }
        return 2 * controlsCenterY
    }
}

extension EnvironmentValues {
    var detailLayout: DetailLayout {
        get { self[DetailLayout.self] }
        set { self[DetailLayout.self] = newValue }
    }
}

enum Surface {
    static let paper = Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 0.13, alpha: 1) : .white })
    static let selection = Color.primary.opacity(0.072)
    static let rule = Color.primary.opacity(0.06)
}

struct HeaderIconButton<Label: View>: View {
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        Button(action: action) {
            label().font(.system(size: DesignTokens.headerIconSize, weight: .medium))
        }
        .buttonStyle(DetailIconStyle())
    }
}

struct HeaderAddButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        HeaderIconButton(action: action) { Image(systemName: "plus") }
            .help(title).accessibilityLabel(title)
    }
}

struct HeaderIconMenu<Content: View, Label: View, Style: ButtonStyle>: View {
    let style: Style
    @ViewBuilder let content: () -> Content
    @ViewBuilder let label: () -> Label
    #if compiler(>=6.2)
    @Environment(\.locale) private var locale
    @Environment(\.appLanguage) private var language
    @EnvironmentObject private var store: AppStore
    @ViewState private var anchor = NSView()
    #endif

    init(style: Style = DetailIconStyle(), @ViewBuilder content: @escaping () -> Content,
         @ViewBuilder label: @escaping () -> Label) {
        self.style = style
        self.content = content
        self.label = label
    }

    var body: some View {
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            Button(action: openMenu) {
                label().font(.system(size: DesignTokens.headerIconSize, weight: .medium))
            }
            .buttonStyle(style)
            .background { MenuAnchor(view: anchor).allowsHitTesting(false).accessibilityHidden(true) }
            .accessibilityAction(.showMenu, openMenu)
        } else {
            legacyMenu
        }
        #else
        legacyMenu
        #endif
    }

    private var legacyMenu: some View {
        Menu(content: content, label: label)
            .menuStyle(.button).menuIndicator(.hidden).buttonStyle(style)
    }

    #if compiler(>=6.2)
    @available(macOS 26, *)
    private func openMenu() {
        guard anchor.window != nil else { return }
        let menu = NSHostingMenu(rootView: content()
            .environment(\.colorAgentIcons, store.colorAgentIcons)
            .environment(\.colorGroupAvatars, store.colorGroupAvatars)
            .environment(\.locale, locale).environment(\.appLanguage, language).environmentObject(store))
        let below = anchor.isFlipped ? anchor.bounds.maxY + 3 : anchor.bounds.minY - 3
        menu.popUp(positioning: nil, at: NSPoint(x: anchor.bounds.minX, y: below), in: anchor)
    }

    private struct MenuAnchor: NSViewRepresentable {
        let view: NSView
        func makeNSView(context: Context) -> NSView { view }
        func updateNSView(_ view: NSView, context: Context) {}
    }
    #endif
}

struct LibrarySearchField: View {
    @Environment(\.appLanguage) private var lang
    let label: String
    var prompt: String?
    @Binding var text: String
    @FocusState.Binding var focused: Bool
    var searchConversations: (() -> Void)?
    var isSidebar = false

    private var magnifier: some View {
        Image(systemName: WorkspaceSymbol.search)
            .font(.system(size: isSidebar ? DesignTokens.headerIconSize : 12.5, weight: .medium))
    }

    @ViewBuilder private var searchIcon: some View {
        if let searchConversations {
            HeaderIconMenu(style: InlineActionStyle(inset: 9, minimumHeight: DesignTokens.iconButtonSize)) {
                Button(SessionCommand.messages.menuTitle(in: lang), action: searchConversations)
            } label: {
                HStack(spacing: 2) {
                    magnifier
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .medium))
                }
                .foregroundStyle(.secondary)
            }
            .accessibilityLabel(lang.text(SessionCommand.messages.rawValue))
            .help(lang.text("Search chat text, filenames or paths") + (isSidebar ? " ⇧⌘F" : ""))
        } else {
            magnifier
                .foregroundStyle(.secondary)
                .frame(width: 15)
                .accessibilityHidden(true)
        }
    }

    var body: some View {
        let field = HStack(spacing: searchConversations == nil ? 7 : 5) {
            searchIcon
            TextField("", text: $text, prompt: prompt.map { Text(verbatim: lang.text($0)).foregroundColor(.secondary) })
                .textFieldStyle(.plain).focused($focused).accessibilityLabel(lang.text(label)).help(lang.text(label))
            if !text.isEmpty {
                Button { text = ""; focused = true } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel(lang.text("Clear search"))
            }
        }.font(.system(size: 12.5))
            .padding(.leading, searchConversations == nil ? 10 : 0)
            .padding(.trailing, 10).frame(height: DesignTokens.iconButtonSize)
        field
            .background { isSidebar ? FieldSurface.sidebarSearch : FieldSurface() }
    }
}

/// The two sidebar layouts share optical sizes. In particular, the paired
/// bubbles are much wider than a square symbol at the same SF font size.
struct RailGlyph: View {
    static let side = WorkspaceSymbol.side
    static let labelSpacing: CGFloat = 7
    let icon: AppIconSource
    var open = false

    private var symbolSize: CGFloat {
        switch icon {
        case .symbol("bubble.left.and.bubble.right"), .symbol(CardIcon.Kind.subagents.symbolName): 12.5
        case .symbol("arrow.turn.up.left"): 13
        case .symbol("magnifyingglass"), .symbol("gearshape"): DesignTokens.headerIconSize
        default: DesignTokens.railSymbolSize
        }
    }

    var body: some View {
        if case .symbol("folder") = icon {
            ProjectFolderGlyph(open: open)
        } else {
            // The Antigravity artwork has more internal whitespace than the Codex mark.
            let padded = if case .agent(.antigravity) = icon { true } else { false }
            OpticalIcon(source: icon, symbolSize: symbolSize, agentSize: padded ? .rail : .standard,
                        weight: .medium, boxSize: Self.side)
        }
    }
}

/// Group and project names keep the same metrics as the sidebar selection changes.
struct RailEntryLabel<Icon: View>: View {
    let title: String
    var truncation: Text.TruncationMode = .tail
    @ViewBuilder let icon: () -> Icon

    var body: some View {
        HStack(spacing: 10) {
            icon().frame(width: RailGlyph.side)
            Text(verbatim: title)
                .font(.system(size: 13, weight: .regular))
                .lineLimit(1).truncationMode(truncation)
        }
        .padding(.leading, 10)
    }
}

/// Match project paths and pickers to the outline in the sidebar, including
/// the hinge and the spacing reserved for a selected folder.
struct ProjectItemLabel: View {
    let title: String
    var open = false
    var hasMenu = false

    var body: some View {
        HStack(spacing: RailGlyph.labelSpacing) {
            RailGlyph(icon: .symbol("folder"), open: open)
            Text(verbatim: title).lineLimit(1).truncationMode(.middle)
            if hasMenu {
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .medium))
                    .accessibilityHidden(true)
            }
        }
    }
}

struct RailIconButton: View {
    let icon: AppIconSource
    let label: String
    var badgeColor: Color? = nil
    var selected = false
    var presented = false
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var hovered = false

    var body: some View {
        Button(action: action) {
            RailGlyph(icon: icon, open: selected || presented || hovered)
                .foregroundStyle(selected || presented ? Color.primary : .secondary)
                .frame(width: 36, height: 32)
                .overlay(alignment: .topTrailing) {
                    if let badgeColor {
                        Circle().fill(badgeColor).frame(width: 6, height: 6)
                            .offset(x: -5, y: 5)
                    }
                }
                .background {
                    Circle()
                        .fill(Surface.row(selected, hovered && !presented, opacity: 0.05))
                        .frame(width: 32, height: 32)
                        .animation(reduceMotion ? nil : AppMotion.hover, value: selected)
                        .animation(reduceMotion ? nil : AppMotion.hover, value: hovered)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct RailButton<Content: View>: View {
    let icon: AppIconSource
    var connected = false
    var selected = false
    var fillsRow = true
    let action: () -> Void
    @ViewBuilder let content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var hovered = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                RailGlyph(icon: icon, open: selected || hovered)
                    .foregroundStyle(selected ? Color.primary : .secondary)
                    .overlay(alignment: .bottomTrailing) {
                        if connected {
                            Circle().fill(.green).frame(width: 6, height: 6)
                                .background(Circle().stroke(Surface.rail, lineWidth: 2))
                                .offset(x: 1, y: 1)
                        }
                    }
                content()
                if fillsRow { Spacer(minLength: 0) }
            }
            .font(.system(size: 13)).padding(.horizontal, 10).frame(minHeight: 33)
            .background {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Surface.row(selected, hovered))
                    .animation(reduceMotion ? nil : AppMotion.hover, value: selected)
                    .animation(reduceMotion ? nil : AppMotion.hover, value: hovered)
            }
            .contentShape(RoundedRectangle(cornerRadius: fillsRow ? 0 : 8))
        }.buttonStyle(.plain).onHover { hovered = $0 }
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct SidebarUpdateButton: View {
    static let fill = Color(red: 0.09, green: 0.388, blue: 0.87)
    let open: () -> Void
    @Environment(\.appLanguage) private var lang
    @ViewState private var hovered = false

    private var downloadMark: some View {
        Path { path in
            path.move(to: CGPoint(x: 7, y: 0.75))
            path.addLine(to: CGPoint(x: 7, y: 9))
            path.move(to: CGPoint(x: 3.5, y: 5.5))
            path.addLine(to: CGPoint(x: 7, y: 9))
            path.addLine(to: CGPoint(x: 10.5, y: 5.5))
            path.move(to: CGPoint(x: 0.75, y: 9))
            path.addLine(to: CGPoint(x: 0.75, y: 11.25))
            path.addQuadCurve(to: CGPoint(x: 2.75, y: 13.25), control: CGPoint(x: 0.75, y: 13.25))
            path.addLine(to: CGPoint(x: 11.25, y: 13.25))
            path.addQuadCurve(to: CGPoint(x: 13.25, y: 11.25), control: CGPoint(x: 13.25, y: 13.25))
            path.addLine(to: CGPoint(x: 13.25, y: 9))
        }
        .stroke(style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        .frame(width: 14, height: 14)
    }

    var body: some View {
        Button(action: open) {
            HStack(spacing: 4) {
                downloadMark.scaleEffect(0.8).frame(width: 12)
                Text(lang.text("New")).font(.system(size: 11, weight: .medium))
            }
            .fixedSize()
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background { Capsule().fill(Self.fill).brightness(hovered ? -0.065 : 0) }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(lang.text("Update available"))
        .accessibilityLabel(lang.text("Update available"))
    }
}

struct SidebarFooter: View {
    let compact: Bool
    let openSettings: () -> Void
    @Environment(\.appLanguage) private var lang

    private var quit: some View {
        let title = lang.text("Quit Concertino")
        return HeaderIconButton { QuitConfirmation.request(in: lang) } label: {
            Image(systemName: "power")
        }
        .help(title + " ⌘Q")
        .accessibilityLabel(title)
    }

    var body: some View {
        if compact {
            // Keep Settings at its familiar bottom position when the rail collapses.
            VStack(spacing: 8) {
                quit
                HeaderIconButton(action: openSettings) {
                    Image(systemName: "gearshape")
                }
                .help(lang.text("Settings"))
                .accessibilityLabel(lang.text("Settings"))
            }
            .padding(.bottom, 11)
        } else {
            HStack(spacing: 8) {
                RailButton(icon: .symbol("gearshape"), action: openSettings) {
                    Text(lang.text("Settings"))
                }
                quit
            }
            .padding(.leading, 8)
            .padding(.trailing, DetailLayout.trailingControlCenter - DesignTokens.iconButtonSize / 2)
            .padding(.top, 6).padding(.bottom, 11)
        }
    }
}


struct LibraryColumns {
    private let pixel: CGFloat
    let expanded: CGFloat
    let railWidth: CGFloat
    let detailWidth: CGFloat
    let dashboardWidth: CGFloat

    // Change navigation content only after the other layout has faded away.
    // The mark stays outside both layouts, including when a toggle reverses.
    private var labelThreshold: CGFloat { expanded * 0.8 }
    var showsLabels: Bool { railWidth >= labelThreshold }
    var navigationOpacity: Double {
        let end = showsLabels ? expanded : DesignTokens.railCompactWidth
        return (railWidth - labelThreshold) / (end - labelThreshold)
    }

    // Reserve the traffic lights' space even while the title bar is reappearing.
    var toggleLeading: CGFloat {
        max(84, railWidth - DetailLayout.trailingControlCenter - DesignTokens.iconButtonSize / 2)
    }

    var dashboardPageWidth: CGFloat {
        DetailLayout.pageWidth(in: detailWidth, limit: dashboardWidth)
    }

    func gutter(for page: LibraryView.Page) -> CGFloat {
        if case .root(.profile) = page { return 0 }
        let margin: CGFloat
        if page.isReader {
            margin = DetailLayout.readerInset(in: detailWidth) - DetailLayout.pageInset
        } else {
            margin = (detailWidth - dashboardPageWidth) / 2
        }
        return (margin / pixel).rounded() * pixel
    }

    func titleLeading(back: Bool, toggleLeading: CGFloat, gutter: CGFloat = 0) -> CGFloat {
        let edge = gutter + DetailLayout.pageInset - (back ? DesignTokens.iconButtonSize / 2 - 4 : 0)
        let toggleEnd = toggleLeading + DesignTokens.iconButtonSize
        return max(edge, toggleEnd + (back ? 8 : 12) - railWidth - pixel)
    }

    init(windowWidth: CGFloat, rail: CGFloat, pixel: CGFloat, expanded: CGFloat = DesignTokens.railExpandedWidth) {
        self.expanded = expanded
        func aligned(_ width: CGFloat) -> CGFloat { (width / pixel).rounded() * pixel }
        self.pixel = pixel
        dashboardWidth = DesignTokens.dashboardWidth(in: windowWidth)
        railWidth = min(expanded, max(DesignTokens.railCompactWidth, aligned(rail)))
        detailWidth = max(0, windowWidth - railWidth - pixel)
    }
}

/// The native traffic lights span both panes when the sidebar is compact.
/// Give the entire title bar one uninterrupted, opaque background.
struct LibraryPanes<Sidebar: View, Header: View, Detail: View>: View {
    @Environment(\.pixelLength) private var pixel
    let railWidth: CGFloat
    let headerHeight: CGFloat
    @ViewBuilder let sidebar: () -> Sidebar
    @ViewBuilder let header: () -> Header
    @ViewBuilder let detail: () -> Detail

    var body: some View {
        HStack(spacing: 0) {
            sidebar().frame(width: railWidth, alignment: .topLeading).clipped()
                .background {
                    Rectangle().fill(Surface.rail)
                        .padding(.top, railWidth <= DesignTokens.railCompactWidth ? headerHeight + pixel : 0)
                }
            Hairline(axis: .vertical).padding(.top, headerHeight + pixel)
            VStack(spacing: 0) {
                header().frame(height: headerHeight).padding(.bottom, pixel)
                detail().frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
            }
            .frame(minWidth: 0, maxWidth: .infinity).clipped()
        }
        .overlay(alignment: .top) {
            Hairline().padding(.top, headerHeight).allowsHitTesting(false)
        }
        .background(Surface.page)
    }
}

/// Interpolate a single width. An independently animated scroll document can
/// otherwise settle between backing pixels even when its clip view is aligned.
private struct LibrarySplit<Content: View>: View, Animatable {
    var animatableData: CGFloat
    let windowWidth: CGFloat
    let expanded: CGFloat
    @ViewBuilder let content: (LibraryColumns) -> Content
    @Environment(\.pixelLength) private var pixel

    var body: some View {
        content(LibraryColumns(windowWidth: windowWidth, rail: animatableData, pixel: pixel, expanded: expanded))
            .animation(nil, value: animatableData)
    }
}

// Keep the stateful transcript out of the per-frame layout calculation.
// Recreating its initial reading state makes the lazy stack re-estimate rows.
private struct SingleSessionPage: View {
    let session: Session

    var body: some View { SessionDetail(session: session) }
}

struct LibraryView: View {
    enum Page: Hashable {
        case root(Route)
        case session(String, depth: Int)

        var isReader: Bool {
            switch self {
            case .session, .root(.project), .root(.chats): true
            default: false
            }
        }

        var usesConversationActions: Bool {
            if case .root(.groups) = self { return true }
            return isReader
        }

        var quotaAgents: Set<Agent> {
            switch self {
            case .root(.groups): Set(Agent.allCases)
            case .root(.profile(let agent)): [agent]
            default: []
            }
        }
    }

    @Environment(\.appLanguage) private var lang
    let windowControlsCenterY: CGFloat
    @EnvironmentObject private var store: AppStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var searching = ""
    @ViewState private var projectsFolded = false
    @ViewState private var matchingProjectsFolded = false
    @ViewState private var toolsFolded = false
    @ViewState private var enteringLink = false
    @ViewState private var enteredLink = ""
    @ViewState private var sidebarChoice: Bool?
    @ViewState private var inspectorChoice = InspectorLayout.Choice()
    @ViewState private var inspectorTarget: InspectorTarget?
    @ViewState private var inspectorRefresh = 0
    @ViewState private var compactWindow = false
    private var sidebar: Bool {
        sidebarChoice ?? (!compactWindow || searchFocus || !searching.isEmpty)
    }
    @ViewState private var popoverFolders = Set<String>()
    @ViewState private var showProjectsPopover = false
    @ViewState private var showGroupsPopover = false
    @ViewState private var showChatsPopover = false
    @ViewState private var refreshSpinStart = -TimeInterval.infinity
    private var layout: WorkspaceLayout { store.layout(hasServers: !vps.servers.isEmpty) }

    private var canSearch: Bool { SessionCommand.titles.available(in: layout) }
    @ViewState private var ipRevision = 0
    @ViewState private var ipMeasurements = IPMeasurements()
    @ObservedObject var vps: VPSStore
    @FocusState private var searchFocus: Bool
    @Environment(\.pixelLength) private var railPixel
    @ViewState private var draggingWidth: CGFloat?
    private let compactRailWidth = DesignTokens.railCompactWidth
    private let toggleWidth = DesignTokens.iconButtonSize
    private var headerHeight: CGFloat {
        DetailLayout.titleBarHeight(controlsCenterY: windowControlsCenterY, fullScreen: store.isFullScreen)
    }
    private static let refreshSpinDuration: TimeInterval = 0.56

    private var searchQuery: String { canSearch ? searching.trimmingCharacters(in: .whitespacesAndNewlines) : "" }
    private var projects: [Project] {
        let query = searchQuery
        return store.tree.projects.filter { project in
            if query.isEmpty || store.tree.label(project.path).localizedCaseInsensitiveContains(query) { return true }
            return (store.tree.sources[project.path] ?? []).contains { path in
                path.localizedCaseInsensitiveContains(query) || Agent.allCases.contains { agent in
                    store.library.originalNames[agent]?[path]?.contains(where: { $0.localizedCaseInsensitiveContains(query) }) == true
                }
            }
        }
    }
    private func focusSearch() {
        setSidebar(true)
        searchFocus = true
    }

    private func searchMessages() {
        store.messageSearch = MessageSearchRequest(text: searchQuery)
    }

    private func setSidebar(_ visible: Bool) {
        guard sidebar != visible else { return }
        if !visible { searchFocus = false }
        showProjectsPopover = false
        showChatsPopover = false
        showGroupsPopover = false
        withAnimation(reduceMotion ? nil : AppMotion.sidebar) {
            sidebarChoice = visible
        }
    }

    private var currentRoute: Route { store.route ?? store.homeRoute }

    private var page: Page {
        store.trail.last.map { .session($0, depth: store.trail.count) } ?? .root(currentRoute)
    }

    private func refresh() {
        let now = ProcessInfo.processInfo.systemUptime
        if !reduceMotion, now - refreshSpinStart >= Self.refreshSpinDuration { refreshSpinStart = now }
        switch page {
        case .root(.network) where store.networkTab == .ip: ipRevision += 1
        case .root(.insights) where store.insightTab == .statistics: store.appActivity.checkpoint()
        case .root(.network): return // Each card owns its network actions.
        default: store.refreshFromUserAction(quotas: page.quotaAgents)
        }
    }

    private var refreshDisabled: Bool {
        switch page {
        case .root(.network) where store.networkTab == .ip: return ipMeasurements.checking || ipMeasurements.loadTest != nil
        case .root(.insights) where store.insightTab == .statistics: return false
        case .root(.network): return true
        default:
            let agents = page.quotaAgents
            return store.loading || (agents.contains(.codex) && store.refreshingCodexQuota)
                || (agents.contains(.antigravity) && store.refreshingGeminiQuota)
        }
    }

    private var refreshGlyph: some View {
        RefreshGlyph(placement: .toolbar)
            .keyframeAnimator(initialValue: 0.0, trigger: refreshSpinStart) { arrow, angle in
                arrow.rotationEffect(.degrees(angle))
            } keyframes: { _ in
                MoveKeyframe(0.0)
                LinearKeyframe(360.0, duration: Self.refreshSpinDuration,
                               timingCurve: .bezier(startControlPoint: .init(x: 0.52, y: 0),
                                                    endControlPoint: .init(x: 0.26, y: 1)))
            }
    }

    private var sidebarToggle: some View {
        HeaderIconButton { setSidebar(!sidebar) } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 2.2).strokeBorder(lineWidth: 1.1)
                Path { path in
                    path.move(to: CGPoint(x: 5.4, y: 0.8))
                    path.addLine(to: CGPoint(x: 5.4, y: 11.2))
                }.stroke(lineWidth: 1)
                Path { path in
                    for y in [3.5, 6.0, 8.5] {
                        path.move(to: CGPoint(x: 2.0, y: y))
                        path.addLine(to: CGPoint(x: 3.6, y: y))
                    }
                }.stroke(style: StrokeStyle(lineWidth: 0.85, lineCap: .round))
                    .opacity(sidebar ? 0 : 1)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: sidebar)
            }
                .frame(width: 15, height: 12)
        }
        .help(lang.text(sidebar ? "Hide sidebar" : "Show sidebar"))
        .accessibilityLabel(lang.text(sidebar ? "Hide sidebar" : "Show sidebar"))
        .frame(width: toggleWidth, height: headerHeight)
    }

    // Never share the window controls' row, even when they retract in full screen.
    private func sidebarBrand(_ sizes: LibraryColumns) -> some View {
        HStack(spacing: 4) {
            Image(nsImage: ScoreMark.sidebarImage)
                .renderingMode(.template)
                .foregroundStyle(.primary)
                .accessibilityHidden(true)
            if sizes.showsLabels {
                Text("Concertino").font(.system(size: 16, weight: .medium))
                    .fixedSize()
                    .opacity(sizes.navigationOpacity)
                if store.updateChecks.showsBadge {
                    SidebarUpdateButton { store.openProductPage(.updates) }
                        .padding(.leading, 5)
                        .opacity(sizes.navigationOpacity)
                        .allowsHitTesting(sidebar)
                }
            }
        }
        .fixedSize()
        .padding(.leading, 17)
        .padding(.top, headerHeight + 12)
        .padding(.bottom, 12)
    }

    @ViewBuilder private func toolButton(_ route: Route, symbol: String, compact: Bool) -> some View {
        let title = lang.text(route.sectionTitle)
        let selected = page == .root(route)
        if compact {
            RailIconButton(icon: .symbol(symbol), label: title, selected: selected) { store.select(route) }
        } else {
            RailButton(icon: .symbol(symbol), selected: selected, action: { store.select(route) }) {
                Text(title)
            }
        }
    }

    @ViewBuilder private func railTools(compact: Bool) -> some View {
        toolButton(.insights, symbol: InsightsView.symbol, compact: compact)
        if layout.shows(.network, on: .sidebar) {
            toolButton(.network, symbol: NetworkTab.symbol, compact: compact)
        }
    }

    private var rail: some View {
        ScrollViewReader { scroll in
            expandedRail(scroll: scroll).onChange(of: toolsFolded) { _, folded in
                if !folded { scroll.scrollTo(RailSectionHeader.Section.tools) }
            }
        }
    }

    private func expandedRail(scroll: ScrollViewProxy) -> some View {
        let agents = layout.agents(on: .sidebar)
        let matchingProjects = layout.shows(.projects, on: .sidebar) ? projects : []
        let query = searchQuery
        let search = store.searchSessions(query)
        let showsChats = layout.shows(.chats, on: .sidebar) && (query.isEmpty || lang.text("Standalone").localizedCaseInsensitiveContains(query))

        return VStack(alignment: .leading, spacing: 0) {
            if canSearch {
                LibrarySearchField(label: "Search project names, paths, session titles or IDs", prompt: SessionCommand.titles.rawValue,
                                   text: $searching, focused: $searchFocus, searchConversations: searchMessages,
                                   isSidebar: true)
                    .padding(.horizontal, 11).padding(.bottom, 10)
                    .onChange(of: query) { matchingProjectsFolded = false }
                    .onSubmit(searchMessages)
                if !query.isEmpty {
                    Button(action: searchMessages) {
                        HStack(spacing: 7) {
                            Image(systemName: "text.magnifyingglass")
                            Text(lang.text(SessionCommand.messages.rawValue)).lineLimit(1)
                            Spacer()
                            Image(systemName: "return").font(.caption).foregroundStyle(.secondary)
                        }.font(.callout).padding(.horizontal, 9).frame(height: 28)
                    }
                    .buttonStyle(DetailRowStyle()).padding(.horizontal, 10).padding(.bottom, 5)
                }
            } else if SessionCommand.messages.available(in: layout) {
                // There is no title list to filter, but enabled sources are still searchable.
                Button(action: searchMessages) {
                    HStack(spacing: 7) {
                        RailGlyph(icon: .symbol("magnifyingglass"))
                        Text(lang.text(SessionCommand.messages.rawValue)).lineLimit(1).font(.system(size: 12.5))
                    }
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity, minHeight: DesignTokens.iconButtonSize, alignment: .leading)
                    .background { FieldSurface.sidebarSearch }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .padding(.horizontal, 11).padding(.bottom, 10)
            }
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 3) {
                    if query.isEmpty && !agents.isEmpty {
                        section("Usage", top: 6)
                        ForEach(agents, id: \.self) { agent in
                            RailButton(icon: .agent(agent), selected: page == .root(.profile(agent)),
                                       action: { store.select(.profile(agent)) }) {
                                Text(agent.name)
                            }
                        }
                    }
                    if query.isEmpty && layout.shows(.groups, on: .sidebar) {
                        GroupRail(shelf: store.groups, scroll: scroll)
                    }
                    if !matchingProjects.isEmpty || showsChats {
                        let folded = query.isEmpty ? $projectsFolded : $matchingProjectsFolded
                        RailSectionHeader(section: .projects, folded: folded)
                            .padding(.top, 9)
                        if !folded.wrappedValue {
                            ProjectTree(paths: matchingProjects.map(\.path) + (showsChats ? [""] : []))
                        }
                    }
                    if !search.rows.isEmpty {
                        section("Sessions")
                        ForEach(search.rows) { session in
                            searchResultRow(session)
                        }
                    }
                    if search.pending != nil {
                        DetailLoadingIndicator().padding(.horizontal, 10).padding(.top, 21)
                    } else if !query.isEmpty && !showsChats && matchingProjects.isEmpty && search.rows.isEmpty {
                        Text(lang.text("No matching results")).font(.caption).foregroundStyle(.secondary)
                            .padding(.horizontal, 10).padding(.top, 21)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        RailSectionHeader(section: .tools, folded: $toolsFolded)
                        if !toolsFolded { railTools(compact: false) }
                    }
                    .padding(.top, 9).padding(.bottom, 14)
                    .id(RailSectionHeader.Section.tools)
                }.padding(.horizontal, 8)
            }
            .scrollIndicators(.never)
            Hairline().padding(.horizontal, 14)
            SidebarFooter(compact: false) { store.openProductPage(.settings) }
        }
        .task(id: search.pending) {
            if let request = search.pending { await store.loadSessionSearch(request) }
        }
    }

    private func searchResultRow(_ session: Session) -> some View {
        TreeSessionRow(session: session, route: nil, selected: store.activeReaderID == session.id) {}
    }

    private var compactRail: some View {
        let projectSelected = store.route?.folderPath?.isEmpty == false
        return VStack(spacing: 4) {
            ScrollView(.vertical) {
                VStack(spacing: 4) {
                    if SessionCommand.messages.available(in: layout) {
                        RailIconButton(icon: .symbol("magnifyingglass"), label: lang.text(SessionCommand.messages.rawValue),
                                       action: searchMessages)
                        Hairline().frame(width: 20).padding(.vertical, 1)
                    }
                    ForEach(layout.agents(on: .sidebar), id: \.self) { agent in
                        RailIconButton(icon: .agent(agent),
                                       label: agent.name,
                                       selected: page == .root(.profile(agent))) {
                            store.select(.profile(agent))
                        }
                    }
                    if layout.shows(.groups, on: .sidebar) {
                        RailIconButton(icon: .groups, label: lang.text("Groups"),
                                       selected: store.route?.isGroup == true && store.trail.isEmpty,
                                       presented: showGroupsPopover) { showGroupsPopover.toggle() }
                            .popover(isPresented: $showGroupsPopover, arrowEdge: .trailing) {
                                GroupRail(shelf: store.groups, compact: true, close: { showGroupsPopover = false })
                                    .frame(width: 256).padding(10)
                            }
                    }
                    if layout.shows(.projects, on: .sidebar) {
                        RailIconButton(icon: .symbol("folder"),
                                       label: lang.text("All projects"),
                                       selected: projectSelected, presented: showProjectsPopover) {
                            if !showProjectsPopover { popoverFolders = store.initialProjectPopoverFolders() }
                            showProjectsPopover.toggle()
                        }
                        .popover(isPresented: $showProjectsPopover, arrowEdge: .trailing) {
                            railPopover(standalone: false)
                        }
                    }
                    if layout.shows(.chats, on: .sidebar) {
                        RailIconButton(icon: .symbol("bubble.left.and.bubble.right"),
                                       label: lang.text("Standalone"),
                                       selected: store.route == .chats && store.trail.isEmpty, presented: showChatsPopover) {
                            showChatsPopover.toggle()
                        }
                        .popover(isPresented: $showChatsPopover, arrowEdge: .trailing) {
                            railPopover(standalone: true)
                        }
                    }
                    railTools(compact: true)
                }
                .padding(.horizontal, 6)
            }
            .scrollIndicators(.never)
            SidebarFooter(compact: true) { store.openProductPage(.settings) }
        }
        .frame(width: compactRailWidth)
    }

    private func railPopover(standalone: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(lang.text(standalone ? "Standalone" : "Projects"))
                    .font(standalone ? AppTypography.sectionTitle : .system(size: 13))
                Spacer()
                if standalone {
                    TreeFilterMenu(scope: .standalone {
                        showChatsPopover = false
                        store.openListSearch(for: .chats)
                    })
                } else {
                    TreeFilterMenu(scope: .folders($popoverFolders))
                }
            }.padding(.horizontal, 8).padding(.top, 4)
            if standalone {
                let list = store.sessionList(for: .chats, treeFilter: store.treeFilter)
                railList(height: ProjectTreeLayout.sessionHeight(count: list.rows.count)) {
                    TreeSessionRows(path: "", list: list, inPopover: true) { showChatsPopover = false }
                }
            } else if store.tree.projects.isEmpty {
                Text(lang.text("No projects yet")).font(.callout).foregroundStyle(.secondary).padding(8)
            } else {
                let paths = store.tree.projects.map(\.path)
                let height = ProjectTreeLayout.popoverHeight(paths: paths, expanded: popoverFolders) { path in
                    store.sessionList(for: .folder(path), treeFilter: store.treeFilter).rows.count
                }
                ScrollViewReader { proxy in
                    railList(height: height) {
                        ProjectTree(paths: paths, popoverFolders: $popoverFolders) { showProjectsPopover = false }
                    }
                    .onAppear {
                        guard case .project(let path) = store.route, popoverFolders.contains(path),
                              let id = store.activeReaderID else { return }
                        proxy.scrollTo(TreeRowID(path: path, session: id))
                    }
                }
            }
        }
        .padding(10).frame(width: ProjectTreeLayout.popoverWidth)
    }

    private func railList(height: CGFloat, @ViewBuilder content: () -> some View) -> some View {
        DetailScrollView {
            LazyVStack(alignment: .leading, spacing: ProjectTreeLayout.gap, content: content)
        }.frame(height: height)
    }

    private func section(_ title: String, top: CGFloat = 16) -> some View {
        Text(lang.text(title)).font(.system(size: 11)).foregroundStyle(.secondary)
            .padding(.horizontal, 10).padding(.top, top).padding(.bottom, 4)
    }

    private var networkLoading: Bool {
        store.networkTab == .ip ? ipMeasurements.checking : store.networkTab.section == .proxy && vps.network.busy
    }

    private var showsPageSelector: Bool {
        (page == .root(.insights) && store.insightTabs.count > 1)
            || (page == .root(.network) && store.networkTab == store.networkTab.section)
    }

    @ViewBuilder private var pageSelector: some View {
        if page == .root(.insights) {
            DetailPageTabs(selection: $store.insightTab, modes: store.insightTabs, label: lang.text("Insights")) {
                lang.text($0.rawValue)
            }
        } else if page == .root(.network) {
            DetailPageTabs(selection: $store.networkTab, modes: NetworkTab.sections,
                           label: lang.text("Network"), loading: networkLoading) {
                lang.text($0.rawValue)
            }
        }
    }

    private var headerTitle: some View {
        HStack(spacing: 0) {
            if store.canGoBack {
                Button(action: store.back) {
                    Image(systemName: "chevron.backward")
                        .font(.system(size: 11.5))
                        .frame(width: DesignTokens.iconButtonSize, height: DesignTokens.iconButtonSize)
                        .foregroundStyle(.secondary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut("[", modifiers: .command)
                .help(lang.text("Back") + " ⌘[")
                .accessibilityLabel(lang.text("Back"))
            }
            if let folder = store.route?.folderPath, !folder.isEmpty {
                let title = store.treeLabel(folder)
                Text(verbatim: title)
                    .lineLimit(1).truncationMode(.middle)
                    .help(title + "\n" + displayPath(folder))
                    .accessibilityHint(lang.text("Working folder") + " · " + displayPath(folder))
            } else if case .root(.profile(let agent)) = page {
                Text(verbatim: lang.text("Usage") + " · " + agent.name)
                    .layoutPriority(1)
            } else {
                Text(lang.text(store.trail.isEmpty ? currentRoute.sectionTitle : "Sessions"))
            }
        }
        .font(.system(size: 13)).foregroundStyle(.primary)
        .lineLimit(1)
    }

    @ViewBuilder private func headerActions(_ inspector: InspectorLayout) -> some View {
        if page.usesConversationActions {
            if let target = inspectorTarget {
                let label = lang.text(inspector.visible ? "Hide conversation details" : "Show conversation details")
                HeaderIconButton {
                    guard inspectorTarget == target, target.isCurrent(in: store) else { return }
                    inspectorChoice.toggle(target, in: inspector)
                } label: {
                    InspectorMark(active: inspector.visible)
                }
                .help(label).accessibilityLabel(label)
            }
        } else if page == .root(.network), store.networkTab != .ip {
            switch store.networkTab {
            case .vps: AddVPSButton(store: vps)
            case .profiles: AddProfileMenu(proxy: vps.network)
            default: Color.clear.frame(width: DesignTokens.iconButtonSize, height: DesignTokens.iconButtonSize)
            }
        } else {
            HeaderIconButton(action: refresh) { refreshGlyph }
                .keyboardShortcut("r").disabled(refreshDisabled)
                .help(lang.text("Refresh") + " ⌘R").accessibilityLabel(lang.text("Refresh"))
        }
    }

    private func topHeaderBar(leadingInset: CGFloat, gutter: CGFloat, inspector: InspectorLayout) -> some View {
        HStack(spacing: 6) {
            headerTitle
                .padding(.leading, leadingInset)
                .frame(maxWidth: .infinity, alignment: .leading)
            if showsPageSelector { pageSelector }
            headerActions(inspector)
                .padding(.trailing, gutter + DetailLayout.trailingControlCenter - DetailLayout.networkControlSize / 2)
                .frame(maxWidth: showsPageSelector ? .infinity : nil, alignment: .trailing)
        }
    }

    private func columns(_ sizes: LibraryColumns, inspector: InspectorLayout) -> some View {
        let toggleX = sizes.toggleLeading
        let gutter = page.usesConversationActions ? 0 : sizes.gutter(for: page)
        let headerLeading = sizes.titleLeading(back: store.canGoBack, toggleLeading: toggleX, gutter: gutter)

        return LibraryPanes(railWidth: sizes.railWidth, headerHeight: headerHeight) {
            VStack(alignment: .leading, spacing: 0) {
                sidebarBrand(sizes)
                Group {
                    if sizes.showsLabels { rail.frame(width: sizes.expanded) } else { compactRail }
                }
                .frame(width: sizes.railWidth, alignment: .leading)
                .frame(maxHeight: .infinity, alignment: .topLeading)
                .opacity(sizes.navigationOpacity)
                .allowsHitTesting(sizes.showsLabels == sidebar)
                .transition(.identity)
            }
        } header: {
            topHeaderBar(leadingInset: headerLeading, gutter: gutter, inspector: inspector)
        } detail: {
            detailPane(sizes)
                .environment(\.conversationInspector, inspector)
                .onPreferenceChange(InspectorPreference.self) { next in
                    guard inspectorTarget != next else { return }
                    inspectorChoice.narrow = nil
                    inspectorTarget = next
                }
        }
        .overlay(alignment: .topLeading) { sidebarToggle.offset(x: toggleX) }
    }

    var body: some View {
        GeometryReader { window in
            let preferred = draggingWidth ?? store.sessionListWidth
            let natural = SidebarSizing(window: window.size.width, pixel: railPixel).width(preferred)
            let inspector = InspectorLayout(window: window.size.width, rail: sidebar ? natural : compactRailWidth,
                                            pixel: railPixel, target: page.usesConversationActions ? inspectorTarget : nil,
                                            choice: inspectorChoice, refreshID: inspectorRefresh)
            let minimum = inspector.minimumDetail(pixel: railPixel)
            let sizing = SidebarSizing(window: window.size.width, pixel: railPixel, minimumDetail: minimum)
            let expanded = sizing.width(preferred)
            LibrarySplit(animatableData: sidebar ? expanded : compactRailWidth,
                         windowWidth: window.size.width, expanded: expanded) { sizes in
                columns(sizes, inspector: inspector)
                    .environment(\.detailLayout, DetailLayout(
                        viewport: CGSize(width: sizes.detailWidth, height: window.size.height),
                        windowWidth: window.size.width
                    ))
            }
            .overlay(alignment: .leading) {
                if sidebar {
                    SidebarDivider(sizing: sizing, width: expanded,
                                   preferred: $store.sessionListWidth, dragging: $draggingWidth)
                        .padding(.top, headerHeight + railPixel)
                        .offset(x: expanded - 5)
                        .transition(.identity)
                }
            }
            .onChange(of: inspector.wide) { _, _ in inspectorChoice.narrow = nil }
            .onChange(of: window.size.width < DesignTokens.expandedWindowWidth, initial: true) { _, compact in
                compactWindow = compact
                if !compact && sidebarChoice == nil { showProjectsPopover = false }
            }
        }
        .background {
            // Register the existing window shortcut even when the toolbar
            // contains only the inspector. Key presses in native editors
            // don't necessarily bubble up to the SwiftUI reader.
            if page.usesConversationActions {
                Button {
                    guard page.usesConversationActions, store.productPage == nil,
                          store.groupEditor == nil, !refreshDisabled else { return }
                    inspectorRefresh &+= 1
                    refresh()
                } label: { Color.clear }
                .buttonStyle(.plain)
                .keyboardShortcut("r")
                .disabled(refreshDisabled || store.groupEditor != nil)
                .frame(width: 0, height: 0)
                .focusable(false)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .disabled(store.productPage != nil)
        .task { await store.groups.load() }
        .sheet(item: $store.groupEditor) { editor in
            GroupEditorSheet(shelf: store.groups, editor: editor)
                .environmentObject(store).environment(\.appLanguage, lang)
        }
        .allowsHitTesting(store.productPage == nil)
        .accessibilityHidden(store.productPage != nil)
        .overlay {
            if let info = store.productPage {
                ProductPanel(page: info)
                    .environment(vps.network)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : AppMotion.page, value: store.productPage != nil)
        .task(id: store.libraryVisible && store.canCollaborate ? store.library.projects.map(\.path) : []) {
            guard store.libraryVisible, store.canCollaborate, !store.library.projects.isEmpty else { return }
            var first = true
            while !Task.isCancelled {
                await store.refreshDesktopConnections(recheckHooks: first)
                first = false
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
        }
        .task(id: store.libraryVisible && store.canCollaborate) {
            guard store.libraryVisible, store.canCollaborate else { return }
            while !Task.isCancelled {
                await store.refreshAgentLoops()
                let delay: Duration = store.hasActiveAgentLoop ? .seconds(1) : .seconds(3)
                do { try await Task.sleep(for: delay) } catch { return }
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .onChange(of: store.libraryVisible) { _, visible in
            if !visible { showProjectsPopover = false; showChatsPopover = false; showGroupsPopover = false }
        }
        .onChange(of: store.productPage) { previous, current in
            if current != nil {
                searchFocus = false
                showProjectsPopover = false
            }
            if previous == .settings {
                if !canSearch { searching = "" }
                store.applyLayout(layout)
            }
        }
        .onReceive(store.sessionCommands) { command in
            switch command {
            case .titles: focusSearch()
            case .messages: searchMessages()
            case .link: enteredLink = ""; enteringLink = true
            }
        }
        .sheet(item: $store.libraryEditor) { editor in
            LibraryEditorView(editor: editor).environmentObject(store).environment(\.appLanguage, lang)
                .background(Surface.page)
        }
        .sheet(item: $store.messageSearch) { request in
            MessageSearchPanel(request).environmentObject(store).environment(\.appLanguage, lang)
        }
        .alert(lang.text("Open Session Link"), isPresented: $enteringLink) {
            TextField("concertino://session/…", text: $enteredLink)
            Button(lang.text("Open")) {
                let raw = enteredLink.trimmingCharacters(in: .whitespacesAndNewlines)
                Task { @MainActor in
                    if let url = URL(string: raw), !raw.isEmpty {
                        store.receive(url)
                    } else { store.alert = "This Concertino session link is invalid." }
                }
            }
            Button(lang.text("Cancel"), role: .cancel) {}
        }
        .alert("Concertino", isPresented: Binding(get: { store.alert != nil }, set: { if !$0 { store.alert = nil } })) {
            Button(lang.text("OK")) { store.alert = nil }
        } message: { Text(lang.text(store.alert ?? "")) }
        .overlay(alignment: .bottom) {
            ZStack {
                if let toast = store.toast {
                    Label(lang.text(toast), systemImage: "checkmark")
                        .font(.callout)
                        .padding(.horizontal, 15).padding(.vertical, 9)
                        .background {
                            Capsule().fill(Surface.sheet)
                                .overlay { Capsule().strokeBorder(Surface.cardBorder, lineWidth: 1) }
                                .shadow(color: .black.opacity(0.10), radius: 7, y: 2)
                        }
                        .padding(.bottom, 16)
                        .transition(reduceMotion ? .identity : .move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? nil : AppMotion.toast, value: store.toast)
        }
    }

    private func detailPane(_ sizes: LibraryColumns) -> some View {
        detail(for: page, sizes: sizes)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .id(page)
            .transition(reduceMotion ? .identity : AppMotion.replacement)
            .onAppear { store.syncSplitSelection(isSplit: true) }
    }

    @ViewBuilder private func detail(for layer: Page, sizes: LibraryColumns) -> some View {
        // The automatic home can change as local sources are discovered.
        let ready = store.ready || layer == .root(.network) || (layer == .root(.insights) && !store.usesHomeRoute)
        if !ready {
            ProgressView(lang.text("Reading local records…")).controlSize(.small)
        } else {
            switch layer {
            case .session(let id, _):
                if let session = store.sessionsByID[id] {
                    SingleSessionPage(session: session).frame(width: sizes.detailWidth)
                } else { rootPage(currentRoute, sizes: sizes) }
            case .root(let route): rootPage(route, sizes: sizes)
            }
        }
    }

    @ViewBuilder private func rootPage(_ route: Route, sizes: LibraryColumns) -> some View {
        let layoutWidth = sizes.dashboardPageWidth
        switch route {
        case .groups(let id):
            GroupWorkspace(shelf: store.groups, id: id).id(id).frame(width: sizes.detailWidth)
        case .chats: LibraryReader(route: .chats).frame(width: sizes.detailWidth)
        case .project(let path):
            LibraryReader(route: .project(path)).frame(width: sizes.detailWidth)
        case .network:
            NetworkPage(loading: networkLoading) {
                switch store.networkTab {
                case .ip:
                    NetworkIPView(measurements: ipMeasurements, journal: store.networkJournal,
                                  revision: ipRevision, visible: store.contentVisible,
                                  servers: vps.servers, availableWidth: layoutWidth)
                case .vps:
                    NetworkVPSView(store: vps, traffic: vps.traffic, visible: store.contentVisible, availableWidth: layoutWidth)
                case .proxy, .profiles, .rules:
                    NetworkVPNView(store: vps, preferences: store.workspace.vpn,
                                   visible: store.contentVisible, availableWidth: layoutWidth)
                }
            }
            .frame(width: sizes.detailWidth)
        case .insights: InsightsView(vps: vps).frame(width: sizes.detailWidth)
        case .profile(let agent):
            ProfileView(agent: agent, availableWidth: sizes.detailWidth).frame(width: sizes.detailWidth)
        }
    }
}
