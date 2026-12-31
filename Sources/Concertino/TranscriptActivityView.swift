import ConcertinoCore
import SwiftUI

/// Short, read-only activity between chat bubbles. Neither the activity
/// nor a tool's output belongs to the message's quote/copy actions.
struct TranscriptActivityView: View {
    let step: TranscriptActivity.Step
    @Environment(\.appLanguage) private var lang

    private var symbol: String {
        if step.files + step.searches + step.listings > 0 { return "book" }
        if step.commands > 0 { return "terminal" }
        if step.compacted { return "arrow.down.right.and.arrow.up.left" }
        if step.thought { return "ellipsis.bubble" }
        return "cpu"
    }

    static func summary(_ step: TranscriptActivity.Step, in lang: AppLanguage) -> String {
        var parts = [String]()
        if let model = step.model, let title = model.title ?? model.model {
            let effort = model.effort.map { " (" + lang.replyEffort($0) + ")" } ?? ""
            parts.append(ReplySummary.displayName(title) + effort)
        }
        if step.thought {
            if let ms = step.thoughtMilliseconds, ms >= 1000 {
                parts.append(lang.text("Thought for %@", lang.duration(Double(ms) / 1000, compact: true)))
            } else {
                parts.append(lang.text("Thought"))
            }
        }
        if step.compacted { parts.append(lang.text("Context compacted")) }
        var actions = [String]()
        func action(_ count: Int, _ one: String, _ many: String) {
            guard count > 0 else { return }
            let label = lang.text(count == 1 ? one : many, lang.number(count))
            actions.append(!actions.isEmpty && lang == .english ? label.lowercased() : label)
        }
        action(step.files, "Read %@ file", "Read %@ files")
        action(step.searches, "Searched files %@ time", "Searched files %@ times")
        action(step.listings, "Listed files %@ time", "Listed files %@ times")
        action(step.commands, "Ran %@ command", "Ran %@ commands")
        if !actions.isEmpty { parts.append(actions.joined(separator: lang == .english ? ", " : "，")) }
        return parts.joined(separator: "  ·  ")
    }

    var body: some View {
        let summary = Self.summary(step, in: lang)
        VStack(alignment: .leading, spacing: 8) {
            if !summary.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Image(systemName: symbol).accessibilityHidden(true)
                    Text(verbatim: summary).fixedSize(horizontal: false, vertical: true)
                }
                .font(.callout).foregroundStyle(.secondary)
                .accessibilityElement(children: .combine)
            }
            if !step.pictures.isEmpty { MessageAttachments(files: step.pictures, terms: []) }
        }
    }
}
