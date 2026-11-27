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
    @Environment(\.appLanguage) private var lang
    let windowControlsCenterY: CGFloat
    let scoreMotion: ScoreMotion
    @EnvironmentObject private var store: AppStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var searching = ""
    @ViewState private var enteringLink = false
    @ViewState private var enteredLink = ""
    @ViewState private var sidebar = true
    @ViewState private var refreshAngle = 0.0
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
    private var pageAnimation: Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.20)
    }

    private func refresh() {
        if !reduceMotion {
            withAnimation(.easeInOut(duration: 0.48)) { refreshAngle += 360 }
        }
        store.refresh()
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
                SidebarScore(motion: scoreMotion)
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
                        Image(systemName: "arrow.clockwise").rotationEffect(.degrees(refreshAngle))
                            .frame(width: 24, height: 26)
                    }
                    .keyboardShortcut("r").buttonStyle(HeaderIconStyle()).disabled(store.loading).help(lang.text("Refresh usage") + " ⌘R").accessibilityLabel(lang.text("Refresh usage"))
                }.animation(pageAnimation, value: store.trail.isEmpty)
                    .padding(.leading, sidebar ? 20 : collapsedToggleLeading + toggleWidth + 10)
                    .padding(.trailing, 18).frame(height: 2 * windowControlsCenterY)
                    .frame(height: headerHeight, alignment: .top)
                ZStack {
                    detail
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .id(store.route)
                        .transition(.opacity)
                }
                .animation(pageAnimation, value: store.route)
                .clipped()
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

    private var detail: some View {
        let trail = store.trail
        let session = trail.last.flatMap { id in store.library.sessions.first { $0.id == id } }
        let underlay = AnyTransition.offset(x: -12).combined(with: .opacity)
        return ZStack {
            if !store.ready {
                ProgressView(lang.text("Reading local records…")).controlSize(.small)
            } else {
                if session == nil { rootPage.transition(underlay) }
                // A level enters from the right. Its page recedes left when a deeper level opens.
                ForEach(trail.indices, id: \.self) { level in
                    ZStack {
                        if level == trail.indices.last, let session {
                            SessionDetail(session: session).id(session.id).transition(underlay)
                        }
                    }
                    .transition(.offset(x: 16).combined(with: .opacity))
                    .zIndex(Double(level + 1))
                }
            }
        }.animation(pageAnimation, value: trail)
    }

    @ViewBuilder private var rootPage: some View {
        switch store.route {
        case .profile(let agent): ProfileView(agent: agent)
        case .project(let path):
            if let project = store.library.projects.first(where: { $0.path == path }) { ProjectView(project: project) }
        case nil: ContentUnavailableView(lang.text("Select an agent or project"), systemImage: "sidebar.left")
        }
    }
}
