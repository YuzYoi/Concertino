import SwiftUI
import ConcertinoCore

/// Explain a specific pair using the existing local snapshots. This never
/// calls a tool, authorizes a client or dispatches a conversation.
enum SessionContinuation: Equatable {
    case desktop, cli, checking, busy, syncing, readingOnly
    case retry(String), sourceUnknown, differentProject
    case project(String, String), client(String, ProjectLinkStatus)

    init(pair: IndexedSessionPair, connections: [String: DesktopProjectConnection],
         links: [String: ProjectLinkStatus], turns: [AgentLoopRecord]) {
        guard !pair.readingOnly else { self = .readingOnly; return }
        guard let codex = pair.codex, let other = pair.antigravity else { self = .sourceUnknown; return }
        let shared = codex.roots.filter(other.roots.contains)
        guard !shared.isEmpty else { self = .differentProject; return }
        let related = turns.filter { turn in
            guard let target = turn.targetURI else { return false }
            return (turn.callerURI == codex.link.absoluteString && target == other.link.absoluteString) ||
                (turn.callerURI == other.link.absoluteString && target == codex.link.absoluteString)
        }
        if let active = related.first(where: { $0.phase.isActive }) {
            self = active.phase == .running ? .busy : .syncing
            return
        }
        if let last = related.max(by: { $0.updatedAt < $1.updatedAt }),
           last.phase == .deliveryUnconfirmed || last.phase == .awaitingRetry {
            self = .retry(last.requestID)
            return
        }

        // CLI is a one-way target. It doesn't require a Desktop sidecar and
        // must never advertise the reverse Desktop-only flow.
        if other.isAntigravityCLI {
            if let path = shared.first(where: {
                if case .hookIssue = links[$0] { return true }
                return false
            }), let link = links[path] { self = .client(path, link) }
            else { self = .cli }
            return
        }
        guard other.isAntigravityDesktop, let project = other.projectID, !project.isEmpty else {
            self = .sourceUnknown
            return
        }
        var issue: Self?
        for path in shared {
            switch connections[path] {
            case .connected(let id) where id == project:
                if links[path] == .connected { self = .desktop; return }
                issue = links[path].map { .client(path, $0) } ?? .checking
            case .available(let id) where id == project, .recoverable(let id) where id == project:
                issue = issue ?? .project(path, "Connect a project")
            case .offline(let id) where id == project:
                issue = issue ?? .project(path, "Offline")
            case .update(let id) where id == project:
                issue = issue ?? .project(path, "Update required")
            case .missing, .conflict:
                issue = issue ?? .project(path, "Check Antigravity project")
            case nil:
                issue = issue ?? .checking
            default: continue
            }
        }
        self = issue ?? .differentProject
    }

    var title: String {
        switch self {
        case .readingOnly: "Navigation only"
        case .desktop: "Two-way handoff configured"
        case .cli: "Codex to CLI only"
        case .busy: "Turn in progress"
        case .syncing: "Syncing"
        case .retry: "Awaiting retry"
        case .checking: "Checking MCP configuration"
        case .sourceUnknown: "Session source unverified"
        case .differentProject: "Check Antigravity project"
        case .project(_, let title): title
        case .client(_, .hookIssue(let hook)): hook.issue?.title ?? "Unverified"
        case .client(_, .antigravityHookIssue(let hook)): hook.issue?.title ?? "Unverified"
        case .client(_, .otherBuild): "Other build"
        case .client: "Check MCP connections"
        }
    }

    var path: String? {
        switch self {
        case .project(let path, _), .client(let path, _): path
        default: nil
        }
    }

    var detail: String? {
        switch self {
        case .desktop: "Either agent can continue the linked chat on request. Approval may still be required."
        case .cli: "Only Codex can continue this Antigravity CLI chat. It does not open in the desktop app."
        case .retry: "Retry with the original request_id to avoid sending the prompt twice."
        case .sourceUnknown: "Refresh after Antigravity syncs the session source."
        case .differentProject: "Check that both chats belong to the same Antigravity project."
        case .client(_, .hookIssue(let hook)): hook.issue?.detail
        case .client(_, .antigravityHookIssue(let hook)): hook.issue?.detail
        case .client: "This project is enabled. Check the connection for each client in Settings → Concertino MCP."
        case .project: "Check the Antigravity connection for this folder."
        default: nil
        }
    }
}

struct SessionContinuationLabel: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @ViewState private var diagnosing = false
    let pair: IndexedSessionPair

    var body: some View {
        let status = SessionContinuation(pair: pair, connections: store.desktopConnections,
                                         links: store.projectLinks, turns: store.agentLoops)
        let title = lang.text(status.title)
        Group {
            if status == .desktop || status == .cli {
                Label(title, systemImage: status == .desktop ? "arrow.left.arrow.right" : "arrow.right")
                    .foregroundStyle(.secondary)
                    .help(lang.text(status.detail ?? ""))
                    .accessibilityHint(lang.text(status.detail ?? ""))
            } else if let detail = status.detail {
                Button { diagnosing.toggle() } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
                        Text(title)
                        Image(systemName: "chevron.forward").font(.caption2)
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(lang.text("Connection details"))
                .popover(isPresented: $diagnosing) {
                    diagnostics(status, detail: detail)
                }
            } else {
                SummaryLabel(text: title)
            }
        }
        .font(.callout)
    }

    private func diagnostics(_ status: SessionContinuation, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(lang.text(status.title)).font(AppTypography.sectionTitle)
            Text(lang.text(detail)).fixedSize(horizontal: false, vertical: true)
            if case .retry(let requestID) = status {
                Text(verbatim: requestID).font(.caption.monospaced()).textSelection(.enabled)
            }
            if status == .sourceUnknown || status == .differentProject {
                Button(lang.text("Refresh")) {
                    diagnosing = false
                    store.refreshLocalRecords()
                }
                .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 12))
                .disabled(store.loading)
            }
            if let path = status.path {
                Text(displayPath(path)).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                if case .project = status {
                    DesktopConnectionRow(path: path, agents: Agent.allCases)
                } else {
                    Button(lang.text("Settings")) {
                        diagnosing = false
                        store.openSettings(.general)
                    }
                    .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 12))
                }
            }
        }
        .font(.callout).frame(width: 290, alignment: .leading).padding(14)
    }
}
