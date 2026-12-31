import ConcertinoCore
import SwiftUI

/// Selections are already excerpts from a rendered reply. Keep them as
/// selectable text, even if they contain example HTML or figure markers.
struct AnnotationQuotes: View {
    let selections: [ResponseAnnotations.Selection]
    let terms: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(selections.indices, id: \.self) { index in
                let selection = selections[index]
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if selections.count > 1 {
                            Text(verbatim: "\(selection.number)").monospacedDigit()
                        }
                        Text(MessageHighlight.string(selection.text, terms: terms))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.callout).foregroundStyle(.secondary)
                    .padding(.leading, 9)
                    .overlay(alignment: .leading) { Capsule().fill(.tertiary).frame(width: 2) }
                    if let comment = selection.comment {
                        Text(MessageHighlight.string(comment, terms: terms))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .lineSpacing(2.5)
        .textSelection(.enabled)
    }
}

struct AnnotationReferences: View {
    @Environment(\.appLanguage) private var lang
    @ViewState private var presented = false
    let references: [ResponseAnnotations.Selection]

    var body: some View {
        let title = lang.text("View annotations")
        let numbers = references.map { String($0.number) }.joined(separator: ", ")
        Button { presented.toggle() } label: {
            HStack(spacing: 3) {
                Image(systemName: "quote.opening").font(.system(size: 9))
                Text(verbatim: numbers).monospacedDigit().lineLimit(1)
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 6, minimumHeight: 18, presented: presented))
        .help(title).accessibilityLabel(title).accessibilityValue(numbers)
        .popover(isPresented: $presented) { AnnotationPopover(references: references) }
    }
}

struct AnnotationPopover: View {
    let references: [ResponseAnnotations.Selection]

    var body: some View {
        DetailScrollView {
            AnnotationQuotes(selections: references, terms: [])
                .frame(maxWidth: .infinity, alignment: .leading).padding(14)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: 304).frame(maxHeight: 300).fixedSize(horizontal: false, vertical: true)
    }
}
