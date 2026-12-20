import SwiftUI
import ConcertinoCore

/// One section per project, with the source of each outcome one click away.
struct WeeklyReview: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @ViewState private var expanded = Set<UsageProject>()
    @ViewState private var selected: WeeklyResult?
    let data: Insights

    var body: some View {
        let projects = data.weeklyProjects(matching: store.insightProject)
        if projects.isEmpty {
            Text(lang.text("No completed work in the last 7 days."))
                .foregroundStyle(.secondary).padding(.top, 18)
        } else {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(projects) { group in
                    if group.id != projects.first?.id { Hairline().padding(.top, 16) }
                    header(group.project)
                    let showAll = expanded.contains(group.project)
                    ForEach(group.results.prefix(showAll ? group.results.count : 3)) { result in
                        HStack(alignment: .top, spacing: 8) {
                            outcome(result)
                            HeaderIconButton { selected = result } label: { Image(systemName: "list.bullet.clipboard") }
                                .help(lang.text("Sources and changes")).accessibilityLabel(lang.text("Sources and changes"))
                        }
                    }
                    if group.results.count > 3 {
                        Button {
                            if showAll { expanded.remove(group.project) }
                            else { expanded.insert(group.project) }
                        } label: {
                            HStack(spacing: 5) {
                                Text(showAll ? lang.text("Collapse") : lang.text("Show %@ more", lang.number(group.results.count - 3)))
                                Image(systemName: showAll ? "chevron.up" : "chevron.down").font(.caption)
                            }.font(.callout).foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain).padding(.leading, 25).padding(.top, 8)
                    }
                }
            }.onChange(of: store.insightProject) { _, _ in expanded.removeAll() }
            .sheet(item: $selected) { result in
                WeeklySourcesPanel(result: result, reviews: data.relatedReviews[result.reply.sessionID] ?? [])
                    .environmentObject(store).environment(\.appLanguage, lang)
            }
        }
    }

    private func header(_ project: UsageProject) -> some View {
        HStack(spacing: 9) {
            Image(systemName: project == .chats ? "bubble.left.and.bubble.right" : "folder")
                .foregroundStyle(.secondary).frame(width: 16)
            Text(verbatim: store.insightTitle(project, in: lang))
                .font(.system(size: 15, weight: .medium)).lineLimit(1).truncationMode(.middle)
        }.accessibilityAddTraits(.isHeader).padding(.top, 19).padding(.bottom, 6)
    }

    private func outcome(_ result: WeeklyResult) -> some View {
        let source = [result.agent.name, result.reply.topic ?? SessionReply.meaningfulTitle(store.sessionsByID[result.reply.sessionID]?.title),
                      lang.usageDates(result.reply.date...result.reply.date)].compactMap { $0 }.joined(separator: " · ")
        return Button {
            store.openInLibrary(result.reply.sessionID, rememberRoute: true, reply: result.reply)
        } label: {
            HStack(alignment: .top, spacing: 9) {
                Circle().fill(Color.secondary.opacity(0.6)).frame(width: 4, height: 4)
                    .frame(width: 16, height: 17).accessibilityHidden(true)
                Text(verbatim: result.reply.preview).font(.body).lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.padding(.vertical, 6).padding(.horizontal, 8)
        }.buttonStyle(DetailRowStyle()).padding(.horizontal, -8).help(source).accessibilityHint(source)
    }
}

/// Copy only the filtered, completed outcomes. Folder names never include a
/// parent path, even if the app had to disambiguate projects with the same name.
extension Insights {
    func weeklyMarkdown(matching selection: UsageProject?, in lang: AppLanguage,
                        includeSessionLinks: Bool = false) -> String? {
        let groups = weeklyProjects(matching: selection)
        guard !groups.isEmpty else { return nil }

        func title(_ project: UsageProject) -> String {
            switch project {
            case .project(let path):
                let name = (path as NSString).lastPathComponent
                guard !name.contains("/"), !name.contains("\\"),
                      let label = SessionReply.meaningfulTitle(name) else { return lang.text("Project") }
                return label
            case .chats: return lang.text("Standalone")
            case .unidentified: return lang.text("Unidentified")
            }
        }

        // Keep literal project names and replies from becoming Markdown links,
        // images, inline HTML or checklist items in the receiving application.
        func literal(_ text: String) -> String {
            var value = ""
            for item in text {
                if "\\*_{}[]<>#!|~".contains(item) { value.append("\\") }
                value.append(item)
            }
            return value
        }

        let labels = groups.map { title($0.project) }
        let counts = Dictionary(grouping: labels, by: { $0 }).mapValues(\.count)
        var numbers: [String: Int] = [:]
        var lines = ["# " + lang.text("Weekly review") + " · " + lang.usageDates(dates[0]...asOf)]
        for (group, label) in zip(groups, labels) {
            numbers[label, default: 0] += 1
            let suffix = (counts[label] ?? 0) > 1 ? " (\(numbers[label, default: 0]))" : ""
            lines.append("")
            lines.append("## " + literal(label) + suffix)
            for result in group.results {
                var line = "- " + literal(result.reply.preview)
                if includeSessionLinks, let url = URL(string: "concertino://session/" + result.reply.sessionID),
                   Session.id(from: url) == result.reply.sessionID {
                    line += " [\(result.agent.name)](\(url.absoluteString))"
                }
                lines.append(line)
            }
        }
        return lines.joined(separator: "\n")
    }
}

struct WeeklyCopy: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    let data: Insights
    let loading: Bool

    // The previous report can stay visible during a rescan. Don't put it on
    // the clipboard after a source change or a new work summary.
    private var current: Insights? {
        guard !loading, let latest = store.recentInsights, latest.asOf == data.asOf,
              latest.asOf == store.insightsAsOf, latest.agents == Set(store.detectedAgents) else { return nil }
        return latest
    }

    var body: some View {
        Menu {
            Button(lang.text("Copy as Markdown")) { copy(links: false) }
            Button(lang.text("Copy with session links")) { copy(links: true) }
        } label: {
            Label(lang.text("Copy weekly review"), systemImage: "doc.on.doc")
                .labelStyle(.iconOnly)
        } primaryAction: {
            copy(links: false)
        }
        .menuStyle(.button).buttonStyle(.borderless).fixedSize()
        .disabled(current?.weeklyProjects(matching: store.insightProject).isEmpty != false)
        .help(lang.text("Copy weekly review as Markdown"))
    }

    private func copy(links: Bool) {
        guard let text = current?.weeklyMarkdown(matching: store.insightProject, in: lang,
                                                 includeSessionLinks: links) else { return }
        store.copy(text, feedback: "Weekly review copied")
    }
}
