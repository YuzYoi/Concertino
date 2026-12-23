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
                    }.buttonStyle(InlineActionStyle(minimumHeight: DesignTokens.sessionMetadataHeight))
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
                            GitLanes(row: row, columns: page.columns, selected: item.id == current)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: item.title).font(.body.weight(row.id == current ? .medium : .regular))
                                    .lineLimit(1)
                                HStack(spacing: 7) {
                                    if !item.refs.isEmpty {
                                        HStack(spacing: 3) {
                                            Image(systemName: "arrow.triangle.branch").imageScale(.small)
                                            Text(verbatim: item.refs.replacingOccurrences(of: "HEAD -> ", with: ""))
                                                .truncationMode(.middle)
                                        }
                                        .foregroundStyle(GitColors.lane(row.column)).layoutPriority(1)
                                    }
                                    if !item.author.isEmpty { Text(verbatim: item.author) }
                                    Spacer(minLength: 0)
                                    Text(verbatim: item.date.formatted(.dateTime.month(.abbreviated).day().locale(lang.locale)))
                                        .fixedSize()
                                }.font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }.frame(height: 47).padding(.horizontal, 7)
                    }
                    .buttonStyle(DetailRowStyle(selected: item.id == current))
                    .accessibilityAddTraits(item.id == current ? .isSelected : [])
                    .help([item.title, item.refs, item.author, item.shortID].filter { !$0.isEmpty }.joined(separator: "\n"))
                }
                if page.truncated || (page.hasMore && limit >= 1_000) {
                    Text(lang.text("Only the first %@ commits are shown.", lang.number(page.rows.count)))
                        .font(.caption).foregroundStyle(.secondary).padding(.top, 6)
                } else if page.hasMore {
                    Button(lang.text("Show more")) {
                        limit += 100
                        revision += 1
                    }.buttonStyle(InlineActionStyle()).disabled(loading).padding(.top, 6)
                }
            }
        }
    }
}

// Primer light and dark theme colors, scoped to the Git viewer.
private enum GitColors {
    static let blue = AppPalette.dynamic(light: (9, 105, 218), dark: (68, 147, 248))
    static let purple = AppPalette.dynamic(light: (130, 80, 223), dark: (171, 125, 248))
    static let green = AppPalette.dynamic(light: (26, 127, 55), dark: (63, 185, 80))
    static let ochre = AppPalette.dynamic(light: (154, 103, 0), dark: (210, 153, 34))
    static let added = AppPalette.dynamic(light: (218, 251, 225), dark: (26, 51, 37))
    static let deleted = AppPalette.dynamic(light: (255, 235, 233), dark: (52, 31, 36))
    private static let lanes = [blue, purple, ochre, green]
    static func lane(_ column: Int) -> Color { lanes[column % lanes.count] }

    private static let addedDot = AppPalette.dynamic(light: (74, 194, 107), dark: (86, 211, 100))
    private static let deletedDot = AppPalette.dynamic(light: (255, 129, 130), dark: (255, 123, 114))
    private static let modifiedDot = AppPalette.dynamic(light: (212, 167, 44), dark: (227, 179, 65))
    private static let renamedDot = AppPalette.dynamic(light: (84, 174, 255), dark: (121, 192, 255))

    static func status(_ change: ProjectGit.Change) -> Color {
        switch change {
        case .added: addedDot
        case .deleted: deletedDot
        case .modified: modifiedDot
        case .renamed: renamedDot
        case .type: .secondary
        }
    }
}

private struct GitLanes: View {
    let row: ProjectGit.Entry
    let columns: Int
    let selected: Bool

    var body: some View {
        Canvas { context, size in
            func x(_ i: Int) -> CGFloat {
                8 + CGFloat(i) * (size.width - 16) / CGFloat(max(1, columns - 1))
            }
            let middle = size.height / 2
            func branch(_ from: Int, _ to: Int, start: CGFloat, end: CGFloat) {
                var line = Path()
                line.move(to: CGPoint(x: x(from), y: start))
                if start == 0 { line.addLine(to: CGPoint(x: x(from), y: middle)) }
                let bend = (middle + end) / 2
                line.addCurve(to: CGPoint(x: x(to), y: end),
                              control1: CGPoint(x: x(from), y: bend), control2: CGPoint(x: x(to), y: bend))
                let lane = GitColors.lane(max(from, to))
                context.stroke(line, with: .color(lane.opacity(0.76)), lineWidth: 1.5)
            }
            for edge in row.through { branch(edge.from, edge.to, start: 0, end: size.height) }
            if row.incoming { branch(row.column, row.column, start: 0, end: middle) }
            for parent in row.outgoing { branch(row.column, parent, start: middle, end: size.height) }
            let radius: CGFloat = selected ? 4 : 3
            let dot = CGRect(x: x(row.column) - radius, y: middle - radius, width: radius * 2, height: radius * 2)
            let tint = GitColors.lane(row.column)
            if selected {
                context.fill(Path(ellipseIn: dot), with: .color(tint))
                context.stroke(Path(ellipseIn: dot.insetBy(dx: -2, dy: -2)), with: .color(tint.opacity(0.28)), lineWidth: 2)
            } else {
                context.fill(Path(ellipseIn: dot), with: .color(Surface.paper))
                context.stroke(Path(ellipseIn: dot), with: .color(columns > 0 ? tint : .secondary), lineWidth: 1.6)
            }
        }
        .frame(width: min(86, 16 + CGFloat(max(0, columns - 1)) * 13))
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
    @ViewState private var raw = false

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
            Text(verbatim: commit.title).font(.system(size: 15, weight: .semibold)).lineLimit(3).help(commit.title).textSelection(.enabled)
            if !commit.author.isEmpty {
                Text(verbatim: commit.author).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            if commit.parents.count > 1 {
                Text(lang.text("Compared with %@ before the merge", String(commit.parents[0].prefix(8))))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Hairline().padding(.vertical, 3)
            if let file {
                HStack {
                    Button { self.file = nil } label: {
                        Label(lang.text("Changed files"), systemImage: "chevron.backward")
                    }.buttonStyle(TextActionStyle()).font(.callout)
                    Spacer()
                    let title = lang.text(raw ? "Show formatted changes" : "Show raw diff")
                    HeaderIconButton(action: { raw.toggle() }) {
                        Image(systemName: raw ? "text.alignleft" : "chevron.left.forwardslash.chevron.right")
                    }
                    .help(title).accessibilityLabel(title)
                }
                GitPatchView(repository: repository, commit: commit, file: file, raw: raw)
                    .id(file.id)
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
                                    GitFileRow(file: item)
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

private struct GitFileRow: View {
    @Environment(\.appLanguage) private var lang
    let file: ProjectGit.File

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "doc").font(.body).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: file.name).lineLimit(1).truncationMode(.middle)
                if let name = file.oldName {
                    Text(lang.text("Previously %@", name))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                } else if !file.directory.isEmpty {
                    Text(verbatim: file.directory)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer(minLength: 4)
            HStack(spacing: 5) {
                Circle().fill(GitColors.status(file.change)).frame(width: 5, height: 5)
                Text(lang.text(file.change.title)).font(.callout).foregroundStyle(.secondary)
            }.fixedSize()
            Image(systemName: "chevron.forward").font(.caption2).foregroundStyle(.secondary)
        }
        .frame(height: 45).padding(.horizontal, 5)
    }
}

private struct GitPatchView: View {
    @Environment(\.appLanguage) private var lang
    let repository: ProjectGit
    let commit: ProjectGit.Commit
    let file: ProjectGit.File
    let raw: Bool
    @ViewState private var patch: ProjectGit.Patch?
    @ViewState private var loading = true

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: file.name).font(AppTypography.sectionTitle).lineLimit(1).truncationMode(.middle)
                .help(file.label)
            if !file.directory.isEmpty {
                Text(verbatim: file.directory).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).help(file.path)
            }
            if let patch {
                if patch.truncated {
                    Text(lang.text("Only the beginning of this diff is shown.")).font(.caption).foregroundStyle(.secondary)
                }
                if raw {
                    original(patch)
                } else if patch.binary {
                    Text(lang.text("Binary file. No text diff available.")).foregroundStyle(.secondary)
                } else if patch.renameOnly {
                    Text(verbatim: file.label).font(.callout).textSelection(.enabled).lineLimit(3).help(file.label)
                    Text(lang.text("File contents unchanged.")).font(.callout).foregroundStyle(.secondary)
                } else if !patch.lines.isEmpty {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(patch.lines) { GitPatchLine(line: $0) }
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                } else {
                    original(patch)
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

    private func original(_ patch: ProjectGit.Patch) -> some View {
        ScrollView([.vertical, .horizontal]) {
            Text(verbatim: patch.raw).font(.system(.caption, design: .monospaced))
                .textSelection(.enabled).fixedSize()
        }
    }
}

private struct GitPatchLine: View {
    let line: ProjectGit.Patch.Line

    private var style: (marker: String, color: Color) {
        switch line.kind {
        case .addition: ("+", GitColors.added)
        case .deletion: ("−", GitColors.deleted)
        case .header: ("", Surface.innerTile)
        case .context: ("", .clear)
        }
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: style.marker).fontWeight(.semibold).frame(width: 11)
            Text(verbatim: line.text.isEmpty ? " " : line.text).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 11.5, design: .monospaced))
        .padding(.horizontal, 6).padding(.vertical, 5)
        .background(style.color)
    }
}
