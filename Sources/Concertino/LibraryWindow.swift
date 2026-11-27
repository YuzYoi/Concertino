import SwiftUI
import ConcertinoCore

enum Surface {
    static let paper = Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 0.13, alpha: 1) : .white })
    static let rail = Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 0.095, alpha: 1) : NSColor(white: 0.972, alpha: 1) })
    static let selection = Color.primary.opacity(0.072)
    static let rule = Color.primary.opacity(0.09)
}

extension View {
    func libraryControlSurface() -> some View {
        padding(.horizontal, 9).frame(height: 30)
            .background(Surface.selection.opacity(0.55), in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct HeaderIconStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @ViewState private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let active = enabled && (hovered || configuration.isPressed)
        configuration.label
            .foregroundStyle(active ? Color.primary : Color.secondary)
            .background {
                if active {
                    Circle().fill(Color.primary.opacity(configuration.isPressed ? 0.11 : 0.06))
                        .frame(width: 28, height: 28)
                        .shadow(color: .black.opacity(0.06), radius: 0.8, y: 0.4)
                }
            }
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
    }
}

struct LibrarySearchField: View {
    @Environment(\.appLanguage) private var lang
    let label: String
    @Binding var text: String
    @FocusState.Binding var focused: Bool

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField("", text: $text)
                .textFieldStyle(.plain).focused($focused).accessibilityLabel(lang.text(label))
            if !text.isEmpty {
                Button { text = ""; focused = true } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel(lang.text("Clear search"))
            }
        }.font(.system(size: 12)).libraryControlSurface()
    }
}

struct RailButton<Content: View>: View {
    var selected = false
    let action: () -> Void
    @ViewBuilder let content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var hovered = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) { content(); Spacer(minLength: 0) }
                .font(.system(size: 13)).padding(.horizontal, 10).frame(minHeight: 33)
                .background {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(selected ? Surface.selection : hovered ? Color.primary.opacity(0.04) : .clear)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: selected)
                }
                .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hovered = $0 }
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct LibraryView: View {
    private enum Page: Hashable {
        case root(Route?)
        case session(String, depth: Int)

        var depth: Int {
            if case .session(_, let depth) = self { return depth }
            return 0
        }
    }

    private struct PageTurn: Equatable {
        static let duration = 0.24
        let from: Page
        let to: Page
        let entersFromRight: Bool
        let start: TimeInterval

        var elapsed: TimeInterval { ProcessInfo.processInfo.systemUptime - start }
        var fraction: Double { min(1, max(0, elapsed / Self.duration)) }
    }

    @Environment(\.appLanguage) private var lang
    let windowControlsCenterY: CGFloat
    @EnvironmentObject private var store: AppStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var searching = ""
    @ViewState private var enteringLink = false
    @ViewState private var enteredLink = ""
    @ViewState private var sidebar = true
    @ViewState private var refreshTurn = 0
    @ViewState private var displayedPage: Page?
    @ViewState private var turn: PageTurn?
    @FocusState private var searchFocus: Bool
    private let railWidth: CGFloat = 214
    private let toggleWidth: CGFloat = 24
    private let collapsedToggleLeading: CGFloat = 82
    private let headerHeight: CGFloat = 45

    private var projects: [Project] {
        store.library.projects.filter { searching.isEmpty || $0.name.localizedCaseInsensitiveContains(searching) || $0.path.localizedCaseInsensitiveContains(searching) }
    }
    private var results: [Session] {
        guard !searching.isEmpty else { return [] }
        let ids = Set(store.library.projects.flatMap { $0.sessions.map(\.id) })
        return Array(store.library.sessions.lazy.filter { ids.contains($0.id) && $0.title.localizedCaseInsensitiveContains(searching) }.prefix(24))
    }
    private func setSidebar(_ visible: Bool) {
        if !visible { searchFocus = false }
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.25)) { sidebar = visible }
    }
    private var page: Page {
        store.trail.last.map { .session($0, depth: store.trail.count) } ?? .root(store.route)
    }

    private func refresh() {
        if !reduceMotion { refreshTurn += 1 }
        store.refresh()
    }

    private var refreshGlyph: some View {
        Image(systemName: "arrow.clockwise")
            .frame(width: 18, height: 18)
            .keyframeAnimator(initialValue: 0.0, trigger: refreshTurn) { arrow, angle in
                // The arrowhead extends above the circular stroke.
                arrow.rotationEffect(.degrees(angle), anchor: UnitPoint(x: 0.49, y: 0.56))
            } keyframes: { _ in
                LinearKeyframe(Double(refreshTurn) * 360, duration: 0.56,
                               timingCurve: .bezier(startControlPoint: .init(x: 0.52, y: 0),
                                                    endControlPoint: .init(x: 0.26, y: 1)))
            }
    }

    private var sidebarToggle: some View {
        Button { setSidebar(!sidebar) } label: {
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
            }
                .frame(width: 15, height: 12)
                .frame(width: toggleWidth, height: 2 * windowControlsCenterY)
                .contentShape(Rectangle())
        }
        .buttonStyle(HeaderIconStyle()).help(lang.text(sidebar ? "Hide sidebar" : "Show sidebar"))
        .accessibilityLabel(lang.text(sidebar ? "Hide sidebar" : "Show sidebar"))
    }
    private var rail: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                SidebarScore()
                Text("Concertino").font(.system(size: 16, weight: .semibold))
            }.padding(.horizontal, 17).padding(.top, 51).padding(.bottom, 16)
            LibrarySearchField(label: "Search projects or sessions", text: $searching, focused: $searchFocus)
                .padding(.horizontal, 11)
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    if searching.isEmpty {
                        section("Usage")
                        ForEach(Agent.allCases, id: \.self) { agent in
                            RailButton(selected: store.route == .profile(agent) && store.trail.isEmpty,
                                       action: { store.select(.profile(agent)) }) {
                                AgentIcon(agent: agent, size: 18); Text(agent.name)
                            }
                        }
                    }
                    section("Projects")
                    ForEach(projects) { project in
                        RailButton(selected: store.route == .project(project.path), action: { store.select(.project(project.path)) }) {
                            Image(systemName: "folder").frame(width: 18)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(project.name).lineLimit(1)
                                if store.library.projects.contains(where: { $0.name == project.name && $0.path != project.path }) {
                                    Text(displayPath(project.path)).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                                }
                            }
                        }.help(displayPath(project.path))
                    }
                    if projects.isEmpty { Text(lang.text(searching.isEmpty ? "No current local projects" : "No matching projects")).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 10) }
                    if !results.isEmpty {
                        section("Sessions")
                        ForEach(results) { session in
                            RailButton(action: { store.show(session) }) { Image(systemName: "bubble.left"); Text(session.title).lineLimit(1) }
                        }
                    }
                }.padding(.horizontal, 8)
            }
            RailButton(action: { store.settingsPresented = true }) {
                Image(systemName: "gearshape").frame(width: 18).accessibilityHidden(true)
                Text(lang.text("Settings"))
            }
            .padding(.horizontal, 8).padding(.top, 6).padding(.bottom, 11)
        }.frame(width: railWidth).background(Surface.rail.opacity(0.19))
    }
    private func section(_ title: String) -> some View {
        Text(lang.text(title)).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            .padding(.horizontal, 10).padding(.top, 21).padding(.bottom, 5)
    }
    private var crumb: String {
        if !store.trail.isEmpty { return "Sessions" }
        switch store.route { case .project: return "Projects"; default: return "Usage" }
    }
    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 0) {
                rail
                Rectangle().fill(Surface.rule).frame(width: 1)
            }
            .frame(width: sidebar ? railWidth + 1 : 0, alignment: .trailing)
            .clipped()
            .disabled(!sidebar)
            .accessibilityHidden(!sidebar)
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    if !store.trail.isEmpty {
                        Button(action: store.back) {
                            Image(systemName: "chevron.backward").frame(width: 24, height: 26)
                        }
                        .keyboardShortcut("[", modifiers: .command).buttonStyle(HeaderIconStyle())
                        .help(lang.text("Back")).accessibilityLabel(lang.text("Back"))
                    }
                    Text(lang.text(crumb)).font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                    Spacer()
                    Button(action: refresh) {
                        refreshGlyph.frame(width: 24, height: 26)
                    }
                    .keyboardShortcut("r").buttonStyle(HeaderIconStyle()).disabled(store.loading).help(lang.text("Refresh usage") + " ⌘R").accessibilityLabel(lang.text("Refresh usage"))
                }.padding(.leading, sidebar ? 20 : collapsedToggleLeading + toggleWidth + 10)
                    .padding(.trailing, 18).frame(height: 2 * windowControlsCenterY)
                    .frame(height: headerHeight, alignment: .top)
                detailPane
            }.background(Surface.paper.opacity(0.88))
        }
        .overlay(alignment: .topLeading) {
            sidebarToggle.offset(x: sidebar ? railWidth - 12 - toggleWidth : collapsedToggleLeading)
        }
        .background { NativeGlass().allowsHitTesting(false).accessibilityHidden(true) }
        .ignoresSafeArea(.container, edges: .top)
        .sheet(isPresented: $store.settingsPresented) { SettingsView() }
        .background {
            Button("") { setSidebar(true); searchFocus = true }.keyboardShortcut("f").hidden()
            Button("") { store.settingsPresented = true }.keyboardShortcut(",").hidden()
            Button("") { enteredLink = ""; enteringLink = true }.keyboardShortcut("l").hidden()
        }
        .alert(lang.text("Open Session Link"), isPresented: $enteringLink) {
            TextField("concertino://session/…", text: $enteredLink)
            Button(lang.text("Open")) {
                if let url = URL(string: enteredLink.trimmingCharacters(in: .whitespacesAndNewlines)) {
                    store.receive(url)
                } else { store.alert = "This Concertino session link is invalid." }
            }
            Button(lang.text("Cancel"), role: .cancel) {}
        }
        .alert("Concertino", isPresented: Binding(get: { store.alert != nil }, set: { if !$0 { store.alert = nil } })) {
            Button(lang.text("OK")) { store.alert = nil }
        } message: { Text(lang.text(store.alert ?? "")) }
        .overlay(alignment: .bottom) {
            if let toast = store.toast {
                Label(lang.text(toast), systemImage: "checkmark").padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule()).padding(.bottom, 14)
            }
        }
    }

    private var detailPane: some View {
        let layers = turn.map { [$0.from, $0.to] } ?? [displayedPage ?? page]
        return TimelineView(.animation(paused: turn == nil)) { _ in
            let t = turn?.fraction ?? 1
            let eased = t * t * (3 - 2 * t)
            let boundary = turn?.entersFromRight == true ? 1 - eased : eased
            ZStack {
                ForEach(layers, id: \.self) { layer in
                    let trailing = turn.map { (layer == $0.to) == $0.entersFromRight } ?? false
                    detail(for: layer)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipShape(PageSlice(boundary: boundary, trailing: trailing), style: FillStyle(antialiased: false))
                        .allowsHitTesting(layer == page)
                        .accessibilityHidden(layer != page)
                }
            }
        }
        .onChange(of: page, initial: true) { _, target in navigate(to: target) }
        .onChange(of: reduceMotion) { _, _ in navigate(to: page) }
        .task(id: turn) { [turn] in
            guard let turn else { return }
            do { try await Task.sleep(for: .seconds(max(0, PageTurn.duration - turn.elapsed))) }
            catch { return }
            guard self.turn == turn else { return }
            displayedPage = turn.to
            self.turn = nil
            navigate(to: page)
        }
    }

    private func navigate(to target: Page) {
        guard store.ready, !reduceMotion, let displayedPage else {
            self.displayedPage = target
            turn = nil
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        if let turn {
            // Retrace the same boundary on reversal. Other clicks resolve to the latest page at completion.
            if target == turn.from {
                self.turn = PageTurn(from: turn.to, to: target, entersFromRight: !turn.entersFromRight,
                                     start: now - (1 - turn.fraction) * PageTurn.duration)
            }
        } else if displayedPage != target {
            turn = PageTurn(from: displayedPage, to: target, entersFromRight: target.depth > displayedPage.depth, start: now)
        }
    }

    @ViewBuilder private func detail(for layer: Page) -> some View {
        if !store.ready {
            ProgressView(lang.text("Reading local records…")).controlSize(.small)
        } else {
            switch layer {
            case .session(let id, _):
                if let session = store.library.sessions.first(where: { $0.id == id }) {
                    SessionDetail(session: session)
                } else { rootPage(store.route) }
            case .root(let route): rootPage(route)
            }
        }
    }

    @ViewBuilder private func rootPage(_ route: Route?) -> some View {
        switch route {
        case .profile(let agent): ProfileView(agent: agent)
        case .project(let path):
            if let project = store.library.projects.first(where: { $0.path == path }) { ProjectView(project: project) }
        case nil: ContentUnavailableView(lang.text("Select an agent or project"), systemImage: "sidebar.left")
        }
    }
}

private struct PageSlice: Shape {
    let boundary: CGFloat
    let trailing: Bool

    func path(in rect: CGRect) -> Path {
        let halves = rect.divided(atDistance: rect.width * boundary, from: .minXEdge)
        return Path(trailing ? halves.remainder : halves.slice)
    }
}
