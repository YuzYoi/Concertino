import SwiftUI
import ConcertinoCore

/// One section per project, with the source of each outcome one click away.
struct WeeklyReview: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @ViewState private var expanded = Set<UsageProject>()
    let data: Insights

    var body: some View {
        let projects = data.week.filter { store.insightProject == nil || store.insightProject == $0.project }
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
                        outcome(result)
                    }
                    if group.results.count > 3 {
                        Button {
                            if showAll { expanded.remove(group.project) }
                            else { expanded.insert(group.project) }
                        } label: {
                            HStack(spacing: 5) {
                                Text(lang.text(showAll ? "Collapse" : "Show more"))
                                Image(systemName: showAll ? "chevron.up" : "chevron.down").font(.caption)
                            }.font(.callout).foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain).padding(.leading, 25).padding(.top, 8)
                    }
                }
            }.onChange(of: store.insightProject) { _, _ in expanded.removeAll() }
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
