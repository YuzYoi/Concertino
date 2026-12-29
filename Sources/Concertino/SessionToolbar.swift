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
    @ViewState private var showingLinks = false
    @ViewState private var showingChildren = false

    private var children: [Session] { store.childrenBySession[session.id] ?? [] }
    private var parent: Session? { session.parentSessionID.flatMap { store.sessionsByID[$0] } }
    private var pairs: [IndexedSessionPair] { store.linked(to: session) }
    private var canLink: Bool { store.canCollaborate && session.canPairForReading }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: session.displayTitle(in: lang))
                .font(.system(size: 21)).lineLimit(2)
                .textSelection(.enabled).help(session.displayTitle(in: lang))
            SessionMetadata(session: session)
            HStack(spacing: 4) {
                if !children.isEmpty || (parent?.agent == session.agent && parent?.id != session.id) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 16) { folder.fixedSize(); relationships }
                        VStack(alignment: .leading, spacing: 5) { folder; relationships }
                    }.font(.callout)
                } else {
                    folder
                }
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
                    Image(systemName: "doc.on.doc")
                }
                .help(lang.text("Copy session link")).accessibilityLabel(lang.text("Copy session link"))
                if canLink || !pairs.isEmpty { linkButton }
            }
        }
    }

    private var linkButton: some View {
        let label = pairs.isEmpty ? lang.text("Link sessions")
            : lang.text("Linked sessions") + " · " + lang.number(pairs.count)
        return HeaderIconButton {
            if pairs.isEmpty { link() }
            else { showingLinks.toggle() }
        } label: {
            Image(systemName: "link")
                .overlay(alignment: .topTrailing) {
                    if !pairs.isEmpty {
                        Circle().fill(Color.accentColor).frame(width: 5, height: 5)
                            .offset(x: 4, y: -2).allowsHitTesting(false)
                    }
                }
        }
        .help(label).accessibilityLabel(label)
        .popover(isPresented: $showingLinks) { linkedList }
        .onChange(of: pairs.isEmpty) { _, empty in if empty { showingLinks = false } }
    }

    @ViewBuilder private var folder: some View {
        if let path = project ?? session.roots.first {
            let title = ProjectItemLabel(title: displayPath(path), hasMenu: session.roots.count > 1)
                .font(.callout).foregroundStyle(.secondary)
            if session.roots.count > 1 {
                Menu {
                    ForEach(session.roots, id: \.self) { root in
                        Button(displayPath(root)) { store.select(.project(root)) }
                            .disabled(store.projectsByPath[root]?.agents.contains(session.agent) != true)
                    }
                } label: { title }
                .menuStyle(.button).menuIndicator(.hidden)
                .buttonStyle(TextActionStyle(color: .secondary))
                .help(displayPath(path))
            } else if store.projectsByPath[path]?.agents.contains(session.agent) == true {
                Button { store.select(.project(path)) } label: { title }.buttonStyle(.plain).help(displayPath(path))
            } else { title.help(displayPath(path)) }
        }
    }

    private var relationships: some View {
        HStack(spacing: 12) {
            if let parent, parent.agent == session.agent, parent.id != session.id {
                Button { store.showLinked(parent, from: session) } label: {
                    HStack(spacing: RailGlyph.labelSpacing) {
                        RailGlyph(icon: .symbol("arrow.turn.up.left"))
                        Text(lang.text("Parent session"))
                    }
                }.help(parent.displayTitle(in: lang))
            }
            if !children.isEmpty {
                Button { showingChildren.toggle() } label: {
                    HStack(spacing: RailGlyph.labelSpacing) {
                        RailGlyph(icon: .symbol(CardIcon.Kind.subagents.symbolName))
                        Text(lang.text("Subagents") + " · " + lang.number(children.count))
                    }
                }
                .popover(isPresented: $showingChildren) { childList }
            }
        }
        .buttonStyle(TextActionStyle(color: .secondary)).lineLimit(1).fixedSize()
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
                                        .font(.callout).lineLimit(1).truncationMode(.middle)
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
            let links = pairs
            ViewThatFits(in: .vertical) {
                if links.count <= 8 {
                    linkedRows(links).fixedSize(horizontal: false, vertical: true)
                }
                DetailScrollView { linkedRows(links) }.frame(height: 310)
            }
            .frame(maxHeight: 310, alignment: .top)
            .fixedSize(horizontal: false, vertical: true)
        }.padding(14).frame(width: 360)
    }

    private func linkedRows(_ pairs: [IndexedSessionPair]) -> some View {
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
                    let status = SessionContinuation(pair: pair, connections: store.desktopConnections,
                                                     links: store.projectLinks, turns: store.agentLoops)
                    if let key = status.title {
                        SessionContinuationLabel(status: status, title: lang.text(key))
                            .padding(.leading, 10)
                    }
                }
            }
        }
    }
}
