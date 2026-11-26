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

struct LibrarySearchField: View {
    let label: String
    @Binding var text: String
    @FocusState.Binding var focused: Bool

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField("", text: $text)
                .textFieldStyle(.plain).focused($focused).accessibilityLabel(label)
            if !text.isEmpty {
                Button { text = ""; focused = true } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Clear search")
            }
        }.font(.system(size: 12)).libraryControlSurface()
    }
}

struct RailButton<Content: View>: View {
    var selected = false
    let action: () -> Void
    @ViewBuilder let content: () -> Content
    @State private var hovered = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) { content(); Spacer(minLength: 0) }
                .font(.system(size: 13)).padding(.horizontal, 10).frame(minHeight: 33)
                .background(selected ? Surface.selection : hovered ? Color.primary.opacity(0.04) : .clear,
                            in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hovered = $0 }
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct LibraryView: View {
    @EnvironmentObject private var store: AppStore
    @State private var searching = ""
    @State private var sidebar = true
    @FocusState private var searchFocus: Bool

    private var projects: [Project] {
        store.library.projects.filter { searching.isEmpty || $0.name.localizedCaseInsensitiveContains(searching) || $0.path.localizedCaseInsensitiveContains(searching) }
    }
    private var results: [Session] {
        guard !searching.isEmpty else { return [] }
        let ids = Set(store.library.projects.flatMap { $0.sessions.map(\.id) })
        return Array(store.library.sessions.lazy.filter { ids.contains($0.id) && $0.title.localizedCaseInsensitiveContains(searching) }.prefix(24))
    }
    private var sidebarToggle: some View {
        Button { sidebar.toggle() } label: { Image(systemName: "sidebar.left").frame(width: 24, height: 26) }
            .buttonStyle(.plain).foregroundStyle(.secondary).help(sidebar ? "Hide sidebar" : "Show sidebar")
            .accessibilityLabel(sidebar ? "Hide sidebar" : "Show sidebar")
    }
    private var rail: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack { Spacer(); sidebarToggle }.frame(height: 44).padding(.horizontal, 12)
            HStack(spacing: 8) {
                Image(nsImage: ScoreMark.image(size: NSSize(width: 22, height: 22)))
                Text("Concertino").font(.system(size: 16, weight: .semibold))
            }.padding(.horizontal, 17).padding(.top, 7).padding(.bottom, 16)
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
                    if projects.isEmpty { Text(searching.isEmpty ? "No current local projects" : "No matching projects").font(.caption).foregroundStyle(.secondary).padding(.horizontal, 10) }
                    if !results.isEmpty {
                        section("Sessions")
                        ForEach(results) { session in
                            RailButton(action: { store.show(session) }) { Image(systemName: "bubble.left"); Text(session.title).lineLimit(1) }
                        }
                    }
                }.padding(.horizontal, 8)
            }
            Spacer(minLength: 0)
        }.frame(width: 214).background(Surface.rail.opacity(0.19))
    }
    private func section(_ title: String) -> some View {
        Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            .padding(.horizontal, 10).padding(.top, 21).padding(.bottom, 5)
    }
    private var crumb: String {
        if !store.trail.isEmpty { return "Sessions" }
        switch store.route { case .project: return "Projects"; default: return "Usage" }
    }
    var body: some View {
        HStack(spacing: 0) {
            if sidebar { rail; Rectangle().fill(Surface.rule).frame(width: 1) }
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    if !sidebar { sidebarToggle }
                    if !store.trail.isEmpty {
                        Button { store.back() } label: { Image(systemName: "chevron.backward") }
                            .keyboardShortcut("[", modifiers: .command).buttonStyle(.plain).help("Back")
                    }
                    Text(crumb).font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                    Spacer()
                    Button { store.refresh() } label: { Image(systemName: "arrow.clockwise").frame(width: 24, height: 26) }
                        .buttonStyle(.plain).foregroundStyle(.secondary).disabled(store.loading).help("Refresh usage ⌘R").accessibilityLabel("Refresh usage")
                }.padding(.leading, sidebar ? 20 : 82).padding(.trailing, 18).frame(height: 45)
                Group {
                    if !store.ready { ProgressView("Reading local records…").controlSize(.small) }
                    else if let id = store.trail.last, let session = store.library.sessions.first(where: { $0.id == id }) {
                        SessionDetail(session: session).id(session.id)
                    } else {
                        switch store.route {
                        case .profile(let agent): ProfileView(agent: agent).id(agent)
                        case .project(let path):
                            if let project = store.library.projects.first(where: { $0.path == path }) { ProjectView(project: project).id(path) }
                        case nil: ContentUnavailableView("Select an agent or project", systemImage: "sidebar.left")
                        }
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }.background(Surface.paper.opacity(0.88))
        }
        .background { NativeGlass().allowsHitTesting(false).accessibilityHidden(true) }
        .ignoresSafeArea(.container, edges: .top)
        .sheet(isPresented: $store.settingsPresented) { SettingsView() }
        .background {
            Button("") { sidebar = true; searchFocus = true }.keyboardShortcut("f").hidden()
        }
        .alert("Concertino", isPresented: Binding(get: { store.alert != nil }, set: { if !$0 { store.alert = nil } })) {
            Button("OK") { store.alert = nil }
        } message: { Text(store.alert ?? "") }
        .overlay(alignment: .bottom) {
            if let toast = store.toast {
                Label(toast, systemImage: "checkmark").padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule()).padding(.bottom, 14)
            }
        }
    }
}
