import SwiftUI
import ConcertinoCore

enum DetailLayout {
    static let pageInset: CGFloat = 24
    static let pageTopInset: CGFloat = 18
    static let pageTitleHeight: CGFloat = 34
    static let pageSpacing: CGFloat = 14
    // The refresh control and the network actions share a trailing centerline.
    static let trailingControlCenter: CGFloat = 28
    static let networkControlSize = DesignTokens.iconButtonSize

    // Inset the open side of the back chevron a little for optical balance.
    // With the compact rail, leave the toggle its own independent hit area.
    static func titleLeading(back: Bool, toggleLeading: CGFloat?) -> CGFloat {
        let edge = pageInset - (back ? DesignTokens.iconButtonSize / 2 - 4 : 0)
        guard let toggleLeading else { return edge }
        let toggleEnd = toggleLeading + DesignTokens.iconButtonSize
        return max(edge, toggleEnd + (back ? 8 : 12) - DesignTokens.railCompactWidth - Hairline.thickness)
    }

    // Center the divider and controls around the native traffic lights. In full
    // screen the native toolbar retracts, so use the compact window height.
    static func titleBarHeight(controlsCenterY: CGFloat, fullScreen: Bool) -> CGFloat {
        guard !fullScreen, (18...26).contains(controlsCenterY) else { return 40 }
        return 2 * controlsCenterY
    }
}

struct DetailPageTitle: View {
    let title: String
    let icon: AppIconSource
    var iconStyle: HierarchicalShapeStyle = .secondary

    init(title: String, symbol: String, iconStyle: HierarchicalShapeStyle = .secondary) {
        self.title = title
        self.icon = .symbol(symbol)
        self.iconStyle = iconStyle
    }

    init(title: String, agent: Agent, iconStyle: HierarchicalShapeStyle = .primary) {
        self.title = title
        self.icon = .agent(agent)
        self.iconStyle = iconStyle
    }

    var body: some View {
        HStack(spacing: 10) {
            OpticalIcon(
                source: icon,
                symbolSize: DesignTokens.pageTitleSymbolSize,
                agentSize: DesignTokens.pageTitleAgentSize,
                weight: .medium,
                boxSize: 24
            )
            .foregroundStyle(iconStyle)
            Text(verbatim: title)
                .font(AppTypography.pageTitle)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
        }
    }
}

enum Surface {
    static let paper = Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 0.13, alpha: 1) : .white })
    static let rail = Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 0.095, alpha: 1) : NSColor(white: 0.972, alpha: 1) })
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

struct HeaderIconMenu<Content: View, Label: View>: View {
    @ViewBuilder let content: () -> Content
    @ViewBuilder let label: () -> Label
    #if compiler(>=6.2)
    @Environment(\.locale) private var locale
    @Environment(\.appLanguage) private var language
    @EnvironmentObject private var store: AppStore
    @ViewState private var anchor = NSView()
    #endif

    init(@ViewBuilder content: @escaping () -> Content, @ViewBuilder label: @escaping () -> Label) {
        self.content = content
        self.label = label
    }

    var body: some View {
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            HeaderIconButton(action: openMenu, label: label)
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
            .menuStyle(.button).menuIndicator(.hidden).buttonStyle(DetailIconStyle())
    }

    #if compiler(>=6.2)
    @available(macOS 26, *)
    private func openMenu() {
        guard anchor.window != nil else { return }
        let menu = NSHostingMenu(rootView: content()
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
    var symbol = "magnifyingglass"
    var prompt: String?
    @Binding var text: String
    @FocusState.Binding var focused: Bool

    var body: some View {
        let field = HStack(spacing: 7) {
            Image(systemName: symbol)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 15)
                .accessibilityHidden(true)
            TextField("", text: $text, prompt: prompt.map { Text(verbatim: lang.text($0)).foregroundColor(.secondary) })
                .textFieldStyle(.plain).focused($focused).accessibilityLabel(lang.text(label))
            if !text.isEmpty {
                Button { text = ""; focused = true } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel(lang.text("Clear search"))
            }
        }.font(.system(size: 12.5))
            .padding(.horizontal, 10).frame(height: DesignTokens.iconButtonSize).help(lang.text(label))
        field
            .background { FieldSurface() }
            .overlay {
                if focused {
                    Capsule().strokeBorder(Color.accentColor, lineWidth: 1.5).allowsHitTesting(false)
                }
            }
    }
}

private struct RailIconButton: View {
    let icon: AppIconSource
    let label: String
    var badgeColor: Color? = nil
    var selected = false
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var hovered = false

    var body: some View {
        Button(action: action) {
            OpticalIcon(
                source: icon,
                symbolSize: DesignTokens.railSymbolSize,
                agentSize: DesignTokens.railAgentSize,
                weight: .medium,
                boxSize: 18
            )
            .foregroundStyle(selected ? Color.primary : .secondary)
            .frame(width: 36, height: 32)
            .overlay(alignment: .topTrailing) {
                if let badgeColor {
                    Circle().fill(badgeColor).frame(width: 6, height: 6)
                        .offset(x: -5, y: 5)
                }
            }
            .background {
                RoundedRectangle(cornerRadius: DesignTokens.controlRadius, style: .continuous)
                    .fill(selected ? Surface.selection : hovered ? Color.primary.opacity(0.05) : .clear)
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

private struct CompactProjectBadge: View {
    let project: Project
    let selected: Bool
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var hovered = false

    private var monogram: String {
        let trimmed = project.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return "P" }
        return String(first).uppercased()
    }

    var body: some View {
        Button(action: action) {
            Text(verbatim: monogram)
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundStyle(selected ? Color.primary : .secondary)
                .frame(width: 26, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(selected ? Surface.selection : Color.primary.opacity(hovered ? 0.09 : 0.05))
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(selected ? Color.primary.opacity(0.22) : Color.primary.opacity(0.08), lineWidth: 1)
                }
                .overlay(alignment: .bottomTrailing) {
                    Circle().fill(.green).frame(width: 6, height: 6)
                        .offset(x: 1, y: 1)
                }
                .frame(width: 36, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: selected)
        .help("\(project.name)\n\(displayPath(project.path))")
        .accessibilityLabel(project.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct RailButton<Content: View>: View {
    let icon: AppIconSource
    var connected = false
    var selected = false
    let action: () -> Void
    @ViewBuilder let content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var hovered = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                OpticalIcon(
                    source: icon,
                    symbolSize: DesignTokens.railSymbolSize,
                    agentSize: DesignTokens.railAgentSize,
                    weight: .medium,
                    boxSize: 18
                )
                .foregroundStyle(selected ? Color.primary : .secondary)
                .overlay(alignment: .bottomTrailing) {
                    if connected {
                        Circle().fill(.green).frame(width: 6, height: 6)
                            .background(Circle().stroke(Surface.paper, lineWidth: 2))
                            .offset(x: 1, y: 1)
                    }
                }
                content()
                Spacer(minLength: 0)
            }
            .font(.system(size: 13)).padding(.horizontal, 10).frame(minHeight: 33)
            .background {
                RoundedRectangle(cornerRadius: 8)
                    .fill(selected ? Surface.selection : hovered ? Color.primary.opacity(0.04) : .clear)
                    .animation(reduceMotion ? nil : AppMotion.hover, value: selected)
                    .animation(reduceMotion ? nil : AppMotion.hover, value: hovered)
            }
            .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hovered = $0 }
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct SidebarFooter: View {
    let compact: Bool
    let openSettings: () -> Void
    @Environment(\.appLanguage) private var lang

    private var quit: some View {
        let title = lang.text("Quit Concertino")
        return HeaderIconButton { NSApp.terminate(nil) } label: {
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
                RailIconButton(icon: .symbol("gearshape"), label: lang.text("Settings"), action: openSettings)
            }
            .padding(.bottom, 10)
        } else {
            HStack(spacing: 12) {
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
    let railWidth: CGFloat
    let detailWidth: CGFloat
    let chatWidth: CGFloat?

    init(windowWidth: CGFloat, sidebar: Bool) {
        let divider = Hairline.thickness
        railWidth = sidebar ? DesignTokens.railExpandedWidth : DesignTokens.railCompactWidth
        detailWidth = max(0, windowWidth - railWidth - divider)

        // Keep the transcript and split navigation independent of sidebar animation.
        // Only the middle list absorbs the space freed on the left.
        let expanded = windowWidth - DesignTokens.railExpandedWidth - divider
        let list = min(340, max(DesignTokens.masterListWidth, expanded * 0.27))
        chatWidth = expanded >= DesignTokens.splitDetailBreakpoint ? expanded - list - divider : nil
    }
}

struct LibraryView: View {
    enum Page: Hashable {
        case root(Route?)
        case session(String, depth: Int)

        var quotaAgents: Set<Agent> {
            switch self {
            case .root(.overview): Set(Agent.allCases)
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
    @ViewState private var enteringLink = false
    @ViewState private var enteredLink = ""
    @ViewState private var sidebar = true
    @ViewState private var showProjectsPopover = false
    @ViewState private var refreshSpinStart = -TimeInterval.infinity
    private var layout: WorkspaceLayout { store.layout(hasServers: !vps.servers.isEmpty) }
    private var showActiveHandoff: Bool { layout.shows(.handoffs, on: .overview) && store.hasActiveAgentLoop }
    private var canSearch: Bool { !store.detectedAgents.isEmpty &&
        (layout.shows(.projects, on: .sidebar) || layout.shows(.chats, on: .sidebar)) }
    @ViewState private var ipRevision = 0
    @ViewState private var overviewRevision = 0
    @ViewState private var overviewIP = OverviewIPv4()
    @ViewState private var ipMeasurements = IPMeasurements()
    @ObservedObject var vps: VPSStore
    @FocusState private var searchFocus: Bool
    private let railWidth = DesignTokens.railExpandedWidth
    private let compactRailWidth = DesignTokens.railCompactWidth
    private let toggleWidth = DesignTokens.iconButtonSize
    private var collapsedToggleLeading: CGFloat { store.isFullScreen ? 14 : 84 }
    private var headerHeight: CGFloat {
        DetailLayout.titleBarHeight(controlsCenterY: windowControlsCenterY, fullScreen: store.isFullScreen)
    }
    private static let refreshSpinDuration: TimeInterval = 0.56

    private var searchQuery: String { canSearch ? searching.trimmingCharacters(in: .whitespacesAndNewlines) : "" }
    private var projects: [Project] {
        let query = searchQuery
        return store.library.projects.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) || $0.path.localizedCaseInsensitiveContains(query) }
    }
    private func focusSearch() {
        setSidebar(true)
        searchFocus = true
    }
    private func setSidebar(_ visible: Bool) {
        guard sidebar != visible else { return }
        if !visible {
            searchFocus = false
            showProjectsPopover = false
        }
        withAnimation(reduceMotion ? nil : AppMotion.sidebar) {
            sidebar = visible
        }
    }
    private var page: Page {
        store.trail.last.map { .session($0, depth: store.trail.count) } ?? .root(store.route)
    }

    private func refresh() {
        let now = ProcessInfo.processInfo.systemUptime
        if !reduceMotion, now - refreshSpinStart >= Self.refreshSpinDuration { refreshSpinStart = now }
        switch page {
        case .root(.ip): ipRevision += 1
        case .root(.overview):
            overviewRevision += 1
            store.refreshFromUserAction(quotas: page.quotaAgents)
        case .root(.appActivity): store.appActivity.checkpoint()
        case .root(.vpn), .root(.vps): return // Each card owns its network actions.
        default: store.refreshFromUserAction(quotas: page.quotaAgents)
        }
    }

    private var refreshDisabled: Bool {
        switch page {
        case .root(.ip): return ipMeasurements.checking || ipMeasurements.loadTest != nil
        case .root(.overview) where overviewIP.checking && layout.shows(.network(.ip), on: .overview): return true
        case .root(.vpn), .root(.vps): return true
        default:
            let agents = page.quotaAgents
            return store.loading || (agents.contains(.codex) && store.refreshingCodexQuota)
                || (agents.contains(.antigravity) && store.refreshingGeminiQuota)
        }
    }

    private var refreshGlyph: some View {
        Image(systemName: "arrow.clockwise")
            .font(.system(size: DesignTokens.headerIconSize, weight: .medium))
            // Center the circular stroke inside the button before rotating it.
            .offset(y: -1)
            .frame(width: 18, height: 18)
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
    private var rail: some View {
        let matchingProjects = layout.shows(.projects, on: .sidebar) ? projects : []
        let query = searchQuery
        let matchingSessions = store.searchSessions(query)
        let showsChats = layout.shows(.chats, on: .sidebar) && (query.isEmpty || lang.text("Standalone").localizedCaseInsensitiveContains(query))

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Image(nsImage: ScoreMark.sidebarImage)
                    .renderingMode(.template)
                    .foregroundStyle(.primary)
                    .accessibilityHidden(true)
                Text("Concertino").font(.system(size: 16, weight: .medium))
            }
            .padding(.horizontal, 17)
            .frame(height: store.isFullScreen ? headerHeight : nil)
            .padding(.top, store.isFullScreen ? 0 : headerHeight + 12)
            .padding(.bottom, 12)
            if canSearch {
                LibrarySearchField(label: "Search all projects and sessions", prompt: "Search", text: $searching, focused: $searchFocus)
                    .padding(.horizontal, 11).padding(.bottom, 10)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    if query.isEmpty {
                        RailButton(icon: .symbol(UsageOverview.symbol), connected: showActiveHandoff,
                                   selected: store.route == .overview, action: { store.select(.overview) }) {
                            HStack(spacing: 6) {
                                Text(lang.text("Overview"))
                                if showActiveHandoff {
                                    let active = store.agentLoops.filter(\.phase.isActive).count
                                    Text(verbatim: String(active))
                                        .font(.caption2).monospacedDigit()
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .padding(.top, 2)
                        if layout.shows(.appActivity, on: .sidebar) {
                            RailButton(icon: .symbol("clock"), selected: store.route == .appActivity,
                                       action: { store.select(.appActivity) }) {
                                Text(lang.text("Time"))
                            }
                        }
                        if layout.shows(.insights, on: .sidebar) {
                            RailButton(icon: .symbol(InsightsView.symbol), selected: store.route == .insights,
                                       action: { store.select(.insights) }) { Text(lang.text("Insights")) }
                        }
                        if !layout.agents(on: .sidebar).isEmpty { section("Usage") }
                        ForEach(layout.agents(on: .sidebar), id: \.self) { agent in
                            RailButton(icon: .agent(agent), selected: store.route == .profile(agent) && store.trail.isEmpty,
                                       action: { store.select(.profile(agent)) }) {
                                Text(agent.name)
                            }
                        }
                    }
                    if !matchingProjects.isEmpty || showsChats { section("Projects") }
                    ForEach(matchingProjects) { project in
                        let connected = store.isProjectConnected(project.path)
                        RailButton(icon: .symbol("folder"), connected: connected, selected: store.route == .project(project.path),
                                   action: { store.select(.project(project.path)) }) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(project.name).lineLimit(1)
                                if store.duplicateProjectNames.contains(project.name) {
                                    Text(displayPath(project.path)).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                                }
                            }
                        }.help(displayPath(project.path))
                            .accessibilityValue(connected ? lang.text("Connected") : "")
                    }
                    if showsChats {
                        RailButton(icon: .symbol("bubble.left.and.bubble.right"), selected: store.route == .chats,
                                   action: { store.select(.chats) }) {
                            Text(lang.text("Standalone"))
                        }
                    }
                    if query.isEmpty && !layout.networks(on: .sidebar).isEmpty {
                        section("Network")
                        ForEach(layout.networks(on: .sidebar), id: \.self) { destination in
                            RailButton(icon: .symbol(destination.symbol), selected: store.route == destination.route,
                                       action: { store.select(destination.route) }) {
                                Text(verbatim: destination.rawValue)
                            }
                        }
                    }
                    if !matchingSessions.isEmpty {
                        section("Sessions")
                        ForEach(matchingSessions) { session in
                            let title = session.title == "Untitled session" ? lang.text("Untitled session") : session.title
                            let context = store.searchResultContext(for: session, in: lang)
                            RailButton(icon: .agent(session.agent), action: { store.openSearchResult(session) }) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: title).lineLimit(1)
                                    Text(verbatim: context).font(.caption).foregroundStyle(.secondary)
                                        .lineLimit(1).truncationMode(.middle)
                                }
                                .padding(.vertical, 4)
                            }
                            .help(title + "\n" + session.clientName + " · " + context + "\n" + lang.timestamp(session.updated))
                        }
                    }
                    if !query.isEmpty && !showsChats && matchingProjects.isEmpty && matchingSessions.isEmpty {
                        Text(lang.text("No matching results")).font(.caption).foregroundStyle(.secondary)
                            .padding(.horizontal, 10).padding(.top, 21)
                    }
                }.padding(.horizontal, 8).padding(.bottom, 14)
            }
            .overlay(alignment: .bottom) {
                LinearGradient(colors: [Surface.rail.opacity(0), Surface.rail], startPoint: .top, endPoint: .bottom)
                    .frame(height: 14).allowsHitTesting(false).accessibilityHidden(true)
            }
            Hairline().padding(.horizontal, 14)
            SidebarFooter(compact: false) { store.openProductPage(.settings) }
        }.frame(width: railWidth)
    }

    private var compactRail: some View {
        let connectedProjects = store.library.projects
            .filter { store.isProjectConnected($0.path) }
            .prefix(5)
        let projectSelected: Bool = {
            if case .project = store.route { return true }
            return false
        }()
        return VStack(spacing: 4) {
            ScrollView(.vertical) {
                VStack(spacing: 4) {
                    if canSearch {
                        RailIconButton(icon: .symbol("magnifyingglass"),
                                       label: lang.text("Search all projects and sessions"), action: focusSearch)
                    }
                    RailIconButton(icon: .symbol(UsageOverview.symbol),
                                   label: lang.text("Overview"),
                                   badgeColor: showActiveHandoff ? .green : nil,
                                   selected: store.route == .overview && store.trail.isEmpty) {
                        store.select(.overview)
                    }
                    if layout.shows(.appActivity, on: .sidebar) {
                        RailIconButton(icon: .symbol("clock"), label: lang.text("Time"),
                                       selected: store.route == .appActivity) {
                            store.select(.appActivity)
                        }
                    }
                    if layout.shows(.insights, on: .sidebar) {
                        RailIconButton(icon: .symbol(InsightsView.symbol), label: lang.text("Insights"),
                                       selected: store.route == .insights) { store.select(.insights) }
                    }
                    ForEach(layout.agents(on: .sidebar), id: \.self) { agent in
                        RailIconButton(icon: .agent(agent),
                                       label: agent.name,
                                       selected: store.route == .profile(agent) && store.trail.isEmpty) {
                            store.select(.profile(agent))
                        }
                    }
                    if layout.shows(.projects, on: .sidebar) || layout.shows(.chats, on: .sidebar) {
                        Hairline().frame(width: 20).padding(.vertical, 4)
                    }
                    if layout.shows(.projects, on: .sidebar) {
                        RailIconButton(icon: .symbol("folder"),
                                       label: lang.text("All projects"),
                                       selected: projectSelected && !connectedProjects.contains(where: { store.route == .project($0.path) })) {
                            showProjectsPopover.toggle()
                        }
                        .popover(isPresented: $showProjectsPopover, arrowEdge: .trailing) {
                            projectsPopover
                        }
                        ForEach(Array(connectedProjects)) { project in
                            CompactProjectBadge(project: project, selected: store.route == .project(project.path)) {
                                store.select(.project(project.path))
                            }
                        }
                    }
                    if layout.shows(.chats, on: .sidebar) {
                        RailIconButton(icon: .symbol("bubble.left.and.bubble.right"),
                                       label: lang.text("Standalone"),
                                       selected: store.route == .chats && store.trail.isEmpty) {
                            store.select(.chats)
                        }
                    }
                    if !layout.networks(on: .sidebar).isEmpty {
                        Hairline().frame(width: 20).padding(.vertical, 4)
                    }
                    ForEach(layout.networks(on: .sidebar), id: \.self) { destination in
                        RailIconButton(icon: .symbol(destination.symbol),
                                       label: destination.rawValue,
                                       selected: store.route == destination.route) {
                            store.select(destination.route)
                        }
                    }
                }
                .padding(.top, 10)
                .padding(.horizontal, 6)
            }
            .scrollIndicators(.never)
            SidebarFooter(compact: true) { store.openProductPage(.settings) }
        }
        .frame(width: compactRailWidth)
    }

    private var projectsPopover: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(lang.text("Projects")).font(AppTypography.sectionTitle).padding(.horizontal, 8).padding(.top, 4)
            if store.library.projects.isEmpty {
                Text(lang.text("No projects yet"))
                    .font(.callout).foregroundStyle(.secondary)
                    .padding(.horizontal, 8).padding(.vertical, 6)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(store.library.projects) { project in
                            let connected = store.isProjectConnected(project.path)
                            RailButton(icon: .symbol("folder"), connected: connected,
                                       selected: store.route == .project(project.path)) {
                                showProjectsPopover = false
                                store.select(.project(project.path))
                            } content: {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(project.name).lineLimit(1)
                                    Text(displayPath(project.path))
                                        .font(.caption2).foregroundStyle(.secondary)
                                        .lineLimit(1).truncationMode(.head)
                                }
                            }
                        }
                    }
                }
                .frame(maxHeight: 320)
            }
        }
        .padding(10)
        .frame(width: 260)
    }

    private func section(_ title: String) -> some View {
        Text(lang.text(title)).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            .padding(.horizontal, 10).padding(.top, 16).padding(.bottom, 4)
    }
    private var crumb: String {
        store.trail.isEmpty ? (store.route?.sectionTitle ?? "Overview") : "Sessions"
    }

    private func topHeaderBar(leadingInset: CGFloat) -> some View {
        HStack(spacing: 0) {
            if store.canGoBack {
                HeaderIconButton(action: store.back) {
                    Image(systemName: "chevron.backward")
                        .font(.system(size: DesignTokens.headerIconSize, weight: .medium))
                }
                .keyboardShortcut("[", modifiers: .command)
                .help(lang.text("Back") + " ⌘[").accessibilityLabel(lang.text("Back"))
            }
            if store.backLeadsToOverview {
                Button(action: store.back) {
                    Text(lang.text("Overview"))
                        .font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                Image(systemName: "chevron.forward")
                    .font(.system(size: 10, weight: .medium)).foregroundStyle(.tertiary)
                    .padding(.horizontal, 6)
                    .accessibilityHidden(true)
            }
            Text(lang.text(crumb)).font(.body).foregroundStyle(.secondary)
            Spacer()
            if page != .root(.vpn), page != .root(.vps) {
                HeaderIconButton(action: refresh) { refreshGlyph }
                    .keyboardShortcut("r").disabled(refreshDisabled)
                    .help(lang.text("Refresh") + " ⌘R").accessibilityLabel(lang.text("Refresh"))
            }
        }
        .padding(.leading, leadingInset)
        .padding(.trailing, DetailLayout.trailingControlCenter - DetailLayout.networkControlSize / 2)
        .frame(height: headerHeight)
    }

    private func columns(windowWidth: CGFloat) -> some View {
        let sizes = LibraryColumns(windowWidth: windowWidth, sidebar: sidebar)
        let headerLeading = DetailLayout.titleLeading(back: store.canGoBack, toggleLeading: sidebar ? nil : collapsedToggleLeading)

        return HStack(spacing: 0) {
            ZStack(alignment: .topLeading) {
                if sidebar {
                    rail
                        .frame(width: railWidth, alignment: .leading)
                        .frame(maxHeight: .infinity, alignment: .topLeading)
                        .transition(reduceMotion ? .identity : .opacity)
                } else {
                    VStack(spacing: 0) {
                        Color.clear.frame(height: headerHeight)
                        Hairline()
                        compactRail
                            .frame(maxHeight: .infinity, alignment: .top)
                            .background(Color.primary.opacity(0.015))
                    }
                    .frame(width: compactRailWidth)
                    .background(Surface.canvas)
                    .transition(reduceMotion ? .identity : .opacity)
                }
            }
            .frame(width: sizes.railWidth)
            .clipped()

            Hairline(axis: .vertical, opacity: sidebar ? 1 : 0.75)
                .padding(.top, sidebar ? 0 : headerHeight)
                .background(sidebar ? Color.clear : Surface.canvas)

            VStack(spacing: 0) {
                topHeaderBar(leadingInset: headerLeading)
                Hairline()
                detailPane(sizes)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
            }
            .frame(width: sizes.detailWidth)
            .background(Surface.canvas)
            .clipped()
        }
    }

    var body: some View {
        GeometryReader { window in columns(windowWidth: window.size.width) }
        .overlay(alignment: .topLeading) {
            sidebarToggle.offset(x: sidebar ? railWidth - DetailLayout.trailingControlCenter - toggleWidth / 2 : collapsedToggleLeading)
        }
        .background(Surface.rail)
        .disabled(store.productPage != nil)
        .allowsHitTesting(store.productPage == nil)
        .accessibilityHidden(store.productPage != nil)
        .overlay {
            if let info = store.productPage {
                ProductPanel(page: info, hasServers: !vps.servers.isEmpty)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : AppMotion.page, value: store.productPage != nil)
        .onChange(of: store.workspace.vpn, initial: true) { _, value in vps.vpn = value }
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
        .background {
            if store.productPage == nil {
                if canSearch { Button("", action: focusSearch).keyboardShortcut("f").hidden() }
                Button("") { enteredLink = ""; enteringLink = true }.keyboardShortcut("l").hidden()
            }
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
                            Capsule().fill(Surface.paper)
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

    private var pageTransition: AnyTransition {
        guard !reduceMotion else { return .identity }
        let delta: CGFloat
        switch store.navigationDirection {
        case .forward: delta = 6
        case .back: delta = -6
        case .lateral: return .opacity
        }
        return .asymmetric(insertion: .opacity.combined(with: .offset(x: delta)).animation(AppMotion.pageIn),
                           removal: .opacity.animation(AppMotion.pageOut))
    }

    private func detailPane(_ sizes: LibraryColumns) -> some View {
        let overview = page == .root(.overview)
        return ZStack {
            // Keep the native scroll view and its expanded cards at their
            // original positions until Back or a new sidebar selection.
            if overview || store.keepsWorkOverview {
                detail(for: .root(.overview), sizes: sizes)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(overview)
                    .accessibilityHidden(!overview)
                    .opacity(overview ? 1 : 0)
                    .animation(reduceMotion ? nil : (overview ? AppMotion.pageIn : AppMotion.pageOut), value: overview)
                    .transition(pageTransition)
            }
            if !overview {
                detail(for: page, sizes: sizes)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .id(page)
                    .transition(pageTransition)
            }
        }
        .animation(reduceMotion ? nil : AppMotion.page, value: page)
        .onChange(of: sizes.chatWidth != nil, initial: true) { _, isSplit in
            store.syncSplitSelection(isSplit: isSplit)
        }
    }

    @ViewBuilder private func detail(for layer: Page, sizes: LibraryColumns) -> some View {
        if !store.ready && layer != .root(.ip) && layer != .root(.vpn) && layer != .root(.vps) && layer != .root(.appActivity)
            && !(layer == .root(.overview) && store.startupUsage != nil) {
            ProgressView(lang.text("Reading local records…")).controlSize(.small)
        } else {
            switch layer {
            case .session(let id, _):
                if let session = store.sessionsByID[id] {
                    SessionDetail(session: session)
                } else { rootPage(store.route, sizes: sizes) }
            case .root(let route): rootPage(route, sizes: sizes)
            }
        }
    }

    @ViewBuilder private func rootPage(_ route: Route?, sizes: LibraryColumns) -> some View {
        let width = sizes.detailWidth
        switch route {
        case .ip: NetworkIPView(measurements: ipMeasurements, journal: store.networkJournal,
                                revision: ipRevision, visible: store.contentVisible,
                                servers: vps.servers, availableWidth: width)
        case .vpn: NetworkVPNView(advisor: vps.advisor, preferences: store.workspace.vpn, visible: store.contentVisible)
        case .vps: NetworkVPSView(store: vps, traffic: vps.traffic, visible: store.contentVisible, availableWidth: width)
        case .overview: UsageOverview(availableWidth: width, overviewIP: overviewIP, revision: overviewRevision, vps: vps)
        case .appActivity: AppActivityView(monitor: store.appActivity)
        case .insights: InsightsView(vps: vps)
        case .profile(let agent): ProfileView(agent: agent, availableWidth: width)
        case .chats: SessionListView(project: nil, chatWidth: sizes.chatWidth)
        case .project(let path):
            if let project = store.projectsByPath[path] {
                SessionListView(project: project, chatWidth: sizes.chatWidth)
            } else {
                ContentUnavailableView(lang.text("Select an agent or project"), systemImage: "sidebar.left")
            }
        case nil: ContentUnavailableView(lang.text("Select an agent or project"), systemImage: "sidebar.left")
        }
    }
}
