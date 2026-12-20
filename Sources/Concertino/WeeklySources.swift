import SwiftUI
import ConcertinoCore

struct LocalCommit: Equatable, Sendable {
    let revision: String
    let title: String
    let changes: String

    static func accepts(_ value: String) -> Bool {
        ((7...40).contains(value.utf8.count) || value.utf8.count == 64) &&
            value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) || (65...70).contains($0) }
    }

    /// Only invoked by the user in the sources panel. No ancestor discovery,
    /// network fetch, shell, pager, signing program, external diff or checkout.
    static func read(_ value: String, at path: String) async -> Self? {
        let prefix = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard accepts(prefix), path.hasPrefix("/"), !path.utf8.contains(0) else { return nil }
        let args = ["-i", "PATH=/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM=1", "GIT_CONFIG_GLOBAL=/dev/null",
                    "GIT_TERMINAL_PROMPT=0", "GIT_NO_LAZY_FETCH=1", "GIT_ALLOW_PROTOCOL=", "GIT_OPTIONAL_LOCKS=0",
                    "/usr/bin/git", "--no-pager", "--no-replace-objects", "-C", path, "--git-dir=.git", "--work-tree=.",
                    "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null", "-c", "log.showSignature=false"]
        guard let (code, ids) = await VPSDiagnostics.run("/usr/bin/env", args + ["rev-parse", "--disambiguate=" + prefix], timeout: 3),
              code == 0, !Task.isCancelled else { return nil }
        let hash = ids.trimmingCharacters(in: .whitespacesAndNewlines)
        guard [40, 64].contains(hash.utf8.count), accepts(hash), hash.hasPrefix(prefix) else { return nil }
        let show = ["show", "--no-color", "--no-show-signature", "--no-ext-diff", "--no-textconv", "--no-renames",
                    "--format=%H%x00%s%x00", "--stat", "--patch", "--unified=2", hash + "^{commit}", "--"]
        guard let (status, output) = await VPSDiagnostics.run("/usr/bin/env", args + show, timeout: 5),
              status == 0, !Task.isCancelled else { return nil }
        let parts = output.prefix(32_001).split(separator: "\0", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == hash else { return nil }
        let changes = String(parts[2].prefix(24_000)).trimmingCharacters(in: .whitespacesAndNewlines)
        return Self(revision: hash, title: String(parts[1].prefix(240)),
                    changes: changes + (parts[2].count > 24_000 ? "\n…" : ""))
    }
}

struct WeeklySource: Sendable {
    let reply: MessageAddress
    let request: MessageAddress?
    let candidate: String?

    init?(session: Session, outcome: SessionReply, messages: [Message]) {
        guard session.id == outcome.sessionID, let id = outcome.messageID(in: messages),
              let index = messages.firstIndex(where: { $0.id == id }) else { return nil }
        let answer = messages[index]
        reply = MessageAddress(session: session, message: answer)
        request = messages[..<index].last(where: \.isUser).map { MessageAddress(session: session, message: $0) }
        candidate = Self.candidate(in: answer.text)
    }

    /// A reference in prose is just a suggestion. It must be verified and explicitly linked.
    static func candidate(in text: String) -> String? {
        let values = Set(text.prefix(12_000).split { !$0.isLetter && !$0.isNumber && $0 != "_" }.compactMap { word -> String? in
            guard LocalCommit.accepts(String(word)), word.contains(where: \.isLetter), word.contains(where: \.isNumber) else { return nil }
            return word.lowercased()
        })
        return values.count == 1 ? values.first : nil
    }
}

struct WeeklySourcesPanel: View {
    let result: WeeklyResult
    let reviews: [String]
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = NotebookModel()
    @ViewState private var source: WeeklySource?
    @ViewState private var revision = ""
    @ViewState private var commit: LocalCommit?
    @ViewState private var lookup: String?
    @ViewState private var failed = false

    private var session: Session? { store.sessionsByID[result.reply.sessionID] }
    private var path: String? {
        guard let path = result.project.path, session?.roots.contains(path) == true,
              store.projectsByPath[path]?.sessions.contains(where: { $0.id == result.reply.sessionID }) == true else { return nil }
        return path
    }
    private var saved: String? { model.book?.revisions[result.id] }

    @ViewState private var editingCommit = false
    @ViewState private var resolving = true

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            LibraryPanelHeader(title: "Sources and changes")
            if let session {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        OpticalIcon(source: .agent(session.agent), symbolSize: 13, weight: .regular, boxSize: 16)
                        Text(verbatim: session.clientName)
                        Spacer()
                        Text(verbatim: lang.timestamp(result.reply.date))
                    }.font(.callout).foregroundStyle(.secondary)
                    Text(verbatim: result.reply.preview)
                        .lineLimit(3).lineSpacing(2).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Hairline()
                VStack(spacing: 0) {
                    HStack(spacing: 16) {
                        Text(lang.text("Conversation"))
                        Spacer()
                        if resolving {
                            ProgressView().controlSize(.small)
                        } else if let source {
                            if let request = source.request {
                                action(lang.text("Question")) { dismiss(); store.openMessage(request) }
                            }
                            action(lang.text("Reply")) { dismiss(); store.openMessage(source.reply) }
                        } else {
                            action(lang.text("Open conversation")) { open(session) }
                                .help(session.displayTitle(in: lang))
                        }
                    }.frame(minHeight: 34).help(session.displayTitle(in: lang))
                    if let path {
                        reviewLinks(path)
                        HStack {
                            Text(lang.text("Git changes"))
                            Spacer()
                            let value = saved.map { String($0.prefix(10)) } ?? lang.text("Link commit")
                            action(value, symbol: editingCommit ? "chevron.up" : "chevron.down") {
                                editingCommit.toggle()
                                if !editingCommit { lookup = nil }
                            }
                        }.frame(minHeight: 34)
                    }
                }
                if editingCommit, let path { changes(path) }
            } else {
                Text(lang.text("Source unavailable")).foregroundStyle(.secondary)
            }
        }
        .padding(22).frame(width: 504, alignment: .leading).background(Surface.paper)
        .interactiveDismissDisabled(model.busy)
        .task {
            defer { resolving = false }
            guard let session else { return }
            if let path {
                await model.load(path)
                if let saved { revision = saved }
            }
            if !result.reply.isSummary {
                let reply = result.reply
                source = await Task.detached(priority: .userInitiated) {
                    guard let messages = try? LocalIndex.messages(for: session) else { return nil as WeeklySource? }
                    return WeeklySource(session: session, outcome: reply, messages: messages)
                }.value
            }
            if revision.isEmpty { revision = source?.candidate ?? WeeklySource.candidate(in: result.reply.preview) ?? "" }
        }
        .task(id: lookup) {
            guard let lookup, let project = path else { return }
            let found = await LocalCommit.read(lookup, at: project)
            guard !Task.isCancelled, self.lookup == lookup, project == path else { return }
            commit = found
            failed = found == nil
            self.lookup = nil
        }
    }

    private func action(_ title: String, symbol: String = "chevron.right", perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            HStack(spacing: 5) {
                Text(verbatim: title).lineLimit(1)
                Image(systemName: symbol).font(.caption2).accessibilityHidden(true)
            }.frame(minHeight: 24)
        }.buttonStyle(TextActionStyle(color: .secondary))
    }

    private func open(_ session: Session) {
        dismiss()
        store.openInLibrary(session.id, rememberRoute: true)
    }

    @ViewBuilder private func reviewLinks(_ path: String) -> some View {
        let matches = reviews.compactMap { store.sessionsByID[$0] }.filter { $0.roots.contains(path) }
        if let first = matches.first {
            HStack {
                Text(lang.text("Independent review"))
                Spacer()
                if matches.count == 1 {
                    action(first.clientName) { open(first) }.help(first.displayTitle(in: lang))
                } else {
                    InlineValueMenu(title: lang.text("Independent review"), value: lang.number(matches.count)) {
                        ForEach(matches) { item in
                            Button(item.displayTitle(in: lang)) { open(item) }
                        }
                    }
                }
            }.frame(minHeight: 34)
        }
    }

    @ViewBuilder private func changes(_ path: String) -> some View {
        HStack {
            Text(verbatim: store.projectLabel(for: path)).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(.secondary).help(path)
            Spacer()
            if saved != nil {
                Button(lang.text("Unlink")) {
                    Task { _ = await model.save(.commit(result: result.id, revision: nil)) }
                }.buttonStyle(TextActionStyle()).disabled(model.busy).fixedSize()
            }
        }.font(.callout)
        if let failure = model.failure {
            HStack {
                Text(lang.text(failure)).foregroundStyle(.secondary)
                Button(lang.text("Reload")) { Task { await model.load(path) } }.buttonStyle(TextActionStyle())
            }
        }
        HStack {
            TextField(lang.text("Commit hash"), text: $revision)
                .textFieldStyle(.plain).padding(.horizontal, 10).frame(height: 30)
                .background(Surface.selection, in: Capsule())
                .onChange(of: revision) { lookup = nil; commit = nil; failed = false }
            if lookup != nil { ProgressView().controlSize(.small) }
            Button(lang.text("View changes")) { lookup = revision }
                .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 12))
                .disabled(lookup != nil || !LocalCommit.accepts(revision.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        if failed {
            Text(lang.text("No unique local commit found in this project.")).foregroundStyle(.secondary)
        } else if let commit {
            HStack {
                Text(verbatim: commit.title).lineLimit(2)
                Spacer()
                if saved != commit.revision {
                    Button(lang.text(saved == nil ? "Link commit" : "Replace link")) {
                        Task { _ = await model.save(.commit(result: result.id, revision: commit.revision)) }
                    }.buttonStyle(InlineActionStyle(appearance: .tinted, inset: 12))
                        .disabled(model.busy || model.book == nil).fixedSize()
                }
            }
            DetailScrollView {
                Text(verbatim: commit.changes).font(.system(.caption, design: .monospaced))
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: 100)
        }
    }
}
