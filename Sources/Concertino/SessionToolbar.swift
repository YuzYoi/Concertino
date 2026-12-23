import ConcertinoCore
import SwiftUI

/// Keep the reading area independent of the number of links, projects and
/// subagents. Lists live in their own popovers, anchored to the active session.
struct SessionToolbar: View {
    @Environment(\.appLanguage) private var lang
    @EnvironmentObject private var store: AppStore
    let session: Session
    let project: String?
    let link: () -> Void
    let handoff: () -> Void
    @ViewState private var showingLinks = false
    @ViewState private var showingChildren = false

    private var children: [Session] { store.childrenBySession[session.id] ?? [] }
    private var parent: Session? { session.parentSessionID.flatMap { store.sessionsByID[$0] } }
    private var pairs: [IndexedSessionPair] { store.linked(to: session) }
    private var canLink: Bool { store.canCollaborate && session.canPairForReading }
    private var canHandOff: Bool { canLink && session.canLink && project != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SessionMetadata(session: session)
            Text(session.displayTitle(in: lang))
                .font(.system(size: 21, weight: .medium)).lineLimit(2)
                .textSelection(.enabled).help(session.displayTitle(in: lang))
            HStack(spacing: 8) {
                folder
                Spacer(minLength: 0)
                HeaderIconButton { store.libraryEditor = .move(session.id) } label: {
                    Image(systemName: "arrow.forward.folder")
                }
                .accessibilityLabel(lang.text("Move session…")).help(lang.text("Move session…"))
                GitHistoryButton(paths: project.map { [$0] } ?? session.roots)
                if let destination = session.desktopDestination(in: lang) {
                    HeaderIconButton { NSWorkspace.shared.open(destination.url) } label: {
                        Image(systemName: "arrow.up.forward.square")
                    }
                    .help(destination.title).accessibilityLabel(destination.title)
                }
                HeaderIconButton { store.copy(session.link.absoluteString, feedback: "Session link copied") } label: {
                    Image(systemName: "link")
                }
                .help(lang.text("Copy session link")).accessibilityLabel(lang.text("Copy session link"))
            }
            if canLink || !pairs.isEmpty || !children.isEmpty || parent != nil {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        relationships.fixedSize()
                        Spacer(minLength: 0)
                        actions.fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 6) { relationships; actions }
                }
                .font(.callout)
            }
        }
    }

    @ViewBuilder private var folder: some View {
        if let path = project ?? session.roots.first {
            let title = Label(displayPath(path), systemImage: "folder")
                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            if session.roots.count > 1 {
                Menu {
                    ForEach(session.roots, id: \.self) { root in
                        Button(displayPath(root)) { store.select(.project(root)) }
                            .disabled(store.projectsByPath[root]?.agents.contains(session.agent) != true)
                    }
                } label: { title }.menuStyle(.borderlessButton).fixedSize(horizontal: false, vertical: true)
            } else if store.projectsByPath[path]?.agents.contains(session.agent) == true {
                Button { store.select(.project(path)) } label: { title }.buttonStyle(.plain).help(displayPath(path))
            } else { title.help(displayPath(path)) }
        }
    }

    private var relationships: some View {
        HStack(spacing: 12) {
            if let parent, parent.agent == session.agent, parent.id != session.id {
                Button { store.showLinked(parent, from: session) } label: {
                    Label(lang.text("Parent session"), systemImage: "arrow.turn.up.left")
                }.help(parent.displayTitle(in: lang))
            }
            if !pairs.isEmpty {
                Button { showingLinks.toggle() } label: {
                    Label(lang.text("Linked sessions") + " · " + lang.number(pairs.count), systemImage: "link")
                }
                .popover(isPresented: $showingLinks) { linkedList }
            }
            if !children.isEmpty {
                Button { showingChildren.toggle() } label: {
                    Label(lang.text("Subagents") + " · " + lang.number(children.count),
                          systemImage: CardIcon.Kind.subagents.symbolName)
                }
                .popover(isPresented: $showingChildren) { childList }
            }
        }
        .buttonStyle(TextActionStyle(color: .secondary)).lineLimit(1).fixedSize()
    }

    private var actions: some View {
        HStack(spacing: 8) {
            if canHandOff {
                Button(lang.text("Plan a handoff"), action: handoff)
            }
            if canLink && pairs.isEmpty {
                Button(lang.text("Link"), action: link)
            }
        }
        .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 10, minimumHeight: 26))
    }

    private var childList: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(lang.text("Subagents")).font(AppTypography.sectionTitle)
            DetailScrollView {
                LazyVStack(spacing: 3) {
                    ForEach(children) { child in
                        Button {
                            showingChildren = false
                            store.showLinked(child, from: session)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(child.agent == .antigravity ? child.displayTitle(in: lang) : child.childRole(in: lang))
                                        .font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    Text(lang.timestamp(child.updated)).foregroundStyle(.secondary).font(.caption)
                                }
                                if child.agent != .antigravity || child.title != Session.untitledTitle {
                                    Text(child.agent == .antigravity ? child.childRole(in: lang) : child.displayTitle(in: lang))
                                        .lineLimit(1).foregroundStyle(.secondary)
                                }
                            }
                            .padding(8).contentShape(Rectangle())
                        }.buttonStyle(DetailRowStyle())
                    }
                }
            }
            .frame(height: min(306, CGFloat(children.count) * 56))
        }.padding(14).frame(width: 350)
    }

    private var linkedList: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(lang.text("Linked sessions")).font(AppTypography.sectionTitle)
                Spacer()
                if canLink {
                    Button(lang.text("Link")) {
                        showingLinks = false
                        link()
                    }.buttonStyle(InlineActionStyle(appearance: .tinted, inset: 10, minimumHeight: 26))
                }
            }
            DetailScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(pairs, id: \.id) { pair in
                        HStack(spacing: 8) {
                            if let other = session.agent == .codex ? pair.antigravity : pair.codex {
                                Button {
                                    showingLinks = false
                                    store.showLinked(other, from: session)
                                } label: { SessionRow(session: other, compact: true) }.buttonStyle(DetailRowStyle())
                            } else {
                                let codex = session.agent == .antigravity
                                UnavailableLinkedSession(id: codex ? pair.codexID : pair.antigravityID,
                                                         agent: codex ? .codex : .antigravity)
                            }
                            UnlinkSessionButton { store.unlink(pair.id) }
                        }.contextMenu { Button(lang.text("Unlink session")) { store.unlink(pair.id) } }
                        if pair.codex != nil && pair.antigravity != nil {
                            SessionContinuationLabel(pair: pair).padding(.leading, 10)
                        }
                    }
                }
            }.frame(height: min(310, CGFloat(pairs.count) * 88))
        }.padding(14).frame(width: 360)
    }
}
