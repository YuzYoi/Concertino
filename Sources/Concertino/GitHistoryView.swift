import SwiftUI

/// Check for a .git marker off the main thread. Git itself runs only when
/// the user opens the sheet, never as part of rendering a conversation.
struct GitHistoryButton: View {
    @Environment(\.appLanguage) private var lang
    let paths: [String]
    var labeled = false
    @ViewState private var repositories: [ProjectGit] = []
    @ViewState private var opened: ProjectGit?

    var body: some View {
        let available = repositories.filter { paths.contains($0.path) }
        HStack(spacing: 0) {
            if let first = available.first {
                if available.count > 1 {
                    Menu {
                        ForEach(available) { repository in
                            Button(displayPath(repository.path)) { opened = repository }
                        }
                    } label: { Image(systemName: "arrow.triangle.branch") }
                    .menuStyle(.button).menuIndicator(.hidden).buttonStyle(DetailIconStyle())
                } else if labeled {
                    Button { opened = first } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.triangle.branch")
                            Text(verbatim: "Git")
                        }.font(.callout).foregroundStyle(.secondary).fixedSize()
                    }.buttonStyle(InlineActionStyle())
                } else {
                    HeaderIconButton(action: { opened = first }) { Image(systemName: "arrow.triangle.branch") }
                }
            }
        }
        .help(lang.text("Git history")).accessibilityLabel(lang.text("Git history"))
        .task(id: paths) {
            var seen = Set<String>()
            let unique = paths.filter { seen.insert($0).inserted }
            let found = await Task.detached(priority: .utility) {
                unique.map(ProjectGit.init(path:)).filter(\.isRepository)
            }.value
            guard !Task.isCancelled else { return }
            repositories = found
        }
        .sheet(item: $opened) { GitHistorySheet(repository: $0) }
    }
}

struct GitHistorySheet: View {
    @Environment(\.appLanguage) private var lang
    @Environment(\.dismiss) private var dismiss
    let repository: ProjectGit
    @ViewState private var page: ProjectGit.Page?
    @ViewState private var selected: String?
    @ViewState private var loading = true
    @ViewState private var limit = 100
    @ViewState private var revision = 0

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                Text(lang.text("Git history")).font(AppTypography.dialogTitle).fixedSize()
                    .accessibilityAddTraits(.isHeader)
                Text(verbatim: URL(fileURLWithPath: repository.path).lastPathComponent)
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    .help(repository.path)
                Spacer(minLength: 4)
                if loading { ProgressView().controlSize(.small) }
                HeaderIconButton(action: { revision += 1 }) { Image(systemName: "arrow.clockwise") }
                    .disabled(loading).keyboardShortcut("r")
                    .accessibilityLabel(lang.text("Refresh")).help(lang.text("Refresh"))
                HeaderIconButton(action: { dismiss() }) { Image(systemName: "xmark") }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel(lang.text("Close")).help(lang.text("Close"))
            }
            Hairline()
            Group {
                if let page, let current = page.rows.first(where: { $0.id == selected }) ?? page.rows.first {
                    HStack(alignment: .top, spacing: 12) {
                        log(page, current: current.id).frame(width: 326)
                        Hairline(axis: .vertical)
                        GitCommitView(repository: repository, commit: current.commit)
                            .id(current.id).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                } else if !loading {
                    Text(lang.text(page == nil ? "Could not read this Git repository." : "No commits yet."))
                        .foregroundStyle(.secondary)
                } else { Color.clear }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(20)
        .frame(width: 736, height: 468)
        .background(Surface.paper)
        .task(id: revision) {
            loading = true
            let next = await repository.history(limit: limit)
            guard !Task.isCancelled else { return }
            page = next
            if next?.rows.contains(where: { $0.id == selected }) != true { selected = next?.rows.first?.id }
            loading = false
        }
    }

    private func log(_ page: ProjectGit.Page, current: String) -> some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(page.rows) { row in
                    let item = row.commit
                    Button { selected = item.id } label: {
                        HStack(spacing: 6) {
                            GitLanes(row: row, columns: page.columns)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: item.title).font(.body.weight(row.id == current ? .medium : .regular))
                                    .lineLimit(1)
                                HStack(spacing: 7) {
                                    Text(verbatim: item.shortID).monospaced().fixedSize()
                                    if !item.refs.isEmpty {
                                        Text(verbatim: item.refs.replacingOccurrences(of: "HEAD -> ", with: "HEAD → "))
                                            .foregroundStyle(AppPalette.cobalt)
                                    } else { Text(verbatim: item.author) }
                                    Spacer(minLength: 0)
                                    Text(verbatim: item.date.formatted(.dateTime.month(.abbreviated).day().locale(lang.locale)))
                                        .fixedSize()
                                }.font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }.frame(height: 50).padding(.horizontal, 8)
                    }
                    .buttonStyle(DetailRowStyle(selected: item.id == current))
                    .accessibilityAddTraits(item.id == current ? .isSelected : [])
                    .help([item.title, item.refs, item.author].filter { !$0.isEmpty }.joined(separator: "\n"))
                }
                if page.hasMore, limit < 1_000 {
                    Button(lang.text("Show more")) {
                        limit += 100
                        revision += 1
                    }.buttonStyle(InlineActionStyle()).disabled(loading).padding(.top, 6)
                }
            }
        }
    }
}

private struct GitLanes: View {
    let row: ProjectGit.Entry
    let columns: Int

    var body: some View {
        Canvas { context, size in
            func x(_ i: Int) -> CGFloat { 5 + CGFloat(i) * (size.width - 10) / CGFloat(max(1, columns - 1)) }
            func tint(_ column: Int) -> Color {
                [AppPalette.cobalt, AppPalette.ocean, AppPalette.iris, AppPalette.amber][column % 4]
            }
            let middle = size.height / 2
            func branch(_ from: Int, _ to: Int, start: CGFloat, end: CGFloat) {
                var line = Path()
                line.move(to: CGPoint(x: x(from), y: start))
                if start == 0 { line.addLine(to: CGPoint(x: x(from), y: middle)) }
                let bend = (middle + end) / 2
                line.addCurve(to: CGPoint(x: x(to), y: end),
                              control1: CGPoint(x: x(from), y: bend), control2: CGPoint(x: x(to), y: bend))
                context.stroke(line, with: .color(tint(to).opacity(0.7)), lineWidth: 1.5)
            }
            for edge in row.through { branch(edge.from, edge.to, start: 0, end: size.height) }
            if row.incoming { branch(row.column, row.column, start: 0, end: middle) }
            for parent in row.outgoing { branch(row.column, parent, start: middle, end: size.height) }
            let dot = Path(ellipseIn: CGRect(x: x(row.column) - 3.5, y: middle - 3.5, width: 7, height: 7))
            context.fill(dot, with: .color(tint(row.column)))
        }
        .frame(width: min(70, 10 + CGFloat(columns - 1) * 11))
        .accessibilityHidden(true)
    }
}

private struct GitCommitView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    let repository: ProjectGit
    let commit: ProjectGit.Commit
    @ViewState private var changes: ProjectGit.Changes?
    @ViewState private var loading = true
    @ViewState private var file: ProjectGit.File?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(verbatim: commit.shortID).font(.callout.monospaced()).foregroundStyle(.secondary)
                Button { store.copy(commit.id, feedback: "Copied") } label: {
                    Image(systemName: "doc.on.doc")
                }.buttonStyle(TextActionStyle(color: .secondary))
                    .accessibilityLabel(lang.text("Copy commit hash")).help(lang.text("Copy commit hash"))
                Spacer()
                Text(verbatim: lang.timestamp(commit.date)).font(.caption).foregroundStyle(.secondary)
            }
            Text(verbatim: commit.title).font(.headline).lineLimit(3).help(commit.title).textSelection(.enabled)
            if !commit.author.isEmpty {
                Text(verbatim: commit.author).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            if commit.parents.count > 1 {
                Text(lang.text("Compared with first parent %@", String(commit.parents[0].prefix(8))))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Hairline().padding(.vertical, 3)
            if let file {
                Button { self.file = nil } label: {
                    Label(lang.text("Changed files"), systemImage: "chevron.backward")
                }.buttonStyle(TextActionStyle()).font(.callout)
                GitPatchView(repository: repository, commit: commit, file: file)
            } else if let changes {
                if changes.files.isEmpty {
                    Text(lang.text("No file changes to preview.")).foregroundStyle(.secondary)
                } else {
                    HStack(spacing: 7) {
                        Text(lang.text("Changed files")).font(AppTypography.sectionTitle)
                        Text(verbatim: lang.number(changes.files.count) + (changes.truncated ? "+" : ""))
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 1) {
                            ForEach(changes.files) { item in
                                Button { file = item } label: {
                                    HStack(spacing: 6) {
                                        Text(verbatim: item.change.rawValue)
                                            .font(.callout.monospaced().weight(.medium))
                                            .foregroundStyle(item.change == .deleted ? AppPalette.coral :
                                                item.change == .added ? AppPalette.ocean : AppPalette.cobalt)
                                            .frame(width: 16)
                                        Text(verbatim: item.label).lineLimit(1).truncationMode(.middle)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        Image(systemName: "chevron.forward").font(.caption2).foregroundStyle(.secondary)
                                    }.frame(height: 30).padding(.horizontal, 5)
                                }
                                .buttonStyle(DetailRowStyle())
                                .accessibilityLabel(lang.text(item.change.title) + " " + item.label)
                                .help(lang.text(item.change.title) + " · " + item.label)
                            }
                        }
                    }
                }
            } else if loading { ProgressView().controlSize(.small) }
            else { Text(lang.text("Commit found. Could not load the changes.")).foregroundStyle(.secondary) }
        }
        .task {
            let result = await repository.changes(in: commit)
            guard !Task.isCancelled else { return }
            changes = result
            loading = false
        }
    }
}

private struct GitPatchView: View {
    @Environment(\.appLanguage) private var lang
    let repository: ProjectGit
    let commit: ProjectGit.Commit
    let file: ProjectGit.File
    @ViewState private var patch: String?
    @ViewState private var loading = true

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: file.label).font(AppTypography.sectionTitle).lineLimit(1).truncationMode(.middle)
                .help(file.label)
            if let patch {
                ScrollView([.vertical, .horizontal]) {
                    Text(verbatim: patch).font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled).fixedSize()
                }
            } else if loading { ProgressView().controlSize(.small) }
            else { Text(lang.text("Commit found. Could not load the changes.")).foregroundStyle(.secondary) }
        }
        .task(id: file.id) {
            let result = await repository.patch(for: file, in: commit)
            guard !Task.isCancelled else { return }
            patch = result
            loading = false
        }
    }
}
