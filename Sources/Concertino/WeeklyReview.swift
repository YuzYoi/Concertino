import SwiftUI
import ConcertinoCore

/// A digest of results explicitly reported by the agents. A receipt alone,
/// a quota change or a successful network check never counts as an outcome.
struct WeeklyReview: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @ViewState private var limit = 12
    let data: Insights

    var body: some View {
        let results = data.outcomes.filter { store.insightProject == nil || store.insightProject == $0.project }
        if results.isEmpty {
            Text(lang.text("No completed work found in this week’s replies."))
                .foregroundStyle(.secondary).padding(.top, 18)
        } else {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(results.prefix(limit)) { result in
                    if result.id != results.first?.id { Hairline() }
                    Button {
                        store.openInLibrary(result.reply.sessionID, rememberRoute: true, reply: result.reply)
                    } label: {
                        HStack(alignment: .top, spacing: 12) {
                            PersonalAppIcon(app: result.agent == .codex ? .chatGPT : .antigravity)
                                .frame(width: 20, height: 20).accessibilityLabel(result.agent.name)
                            VStack(alignment: .leading, spacing: 6) {
                                Text(verbatim: result.reply.preview).font(.body).lineSpacing(2)
                                    .fixedSize(horizontal: false, vertical: true)
                                HStack(spacing: 6) {
                                    if store.insightProject == nil {
                                        Text(verbatim: store.insightTitle(result.project, in: lang)).truncationMode(.middle)
                                    }
                                    if let title = store.sessionsByID[result.reply.sessionID]?.title {
                                        if store.insightProject == nil { Text("·") }
                                        Text(verbatim: title)
                                    }
                                }.lineLimit(1).font(.callout).foregroundStyle(.secondary)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            Text(verbatim: lang.usageDates(result.reply.date...result.reply.date))
                                .font(.callout).foregroundStyle(.secondary).fixedSize()
                        }.padding(.vertical, 14).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
                if results.count > limit {
                    Button(lang.text("Show more")) { limit += 12 }.buttonStyle(InlineActionStyle(appearance: .tinted))
                }
            }
            .padding(.bottom, -10)
            .onChange(of: store.insightProject) { _, _ in limit = 12 }
        }
    }
}
