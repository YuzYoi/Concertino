import SwiftUI

struct MessageTable: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    let table: MessageDocument.Table
    let terms: [String]
    let typography: TranscriptTypography

    var body: some View {
        ViewThatFits(in: .horizontal) {
            grid(overflow: false)
            ScrollView(.horizontal) { grid(overflow: true) }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        }
        .padding(.vertical, 2)
    }

    private func grid(overflow: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: DesignTokens.controlRadius, style: .continuous)
        return MessageTableLayout(columns: table.columns.count, rows: table.rows.count, overflow: overflow) {
            ForEach(table.rows.indices, id: \.self) { row in
                Rectangle().fill(Color.primary.opacity(row == 0 ? 0.055 : row.isMultiple(of: 2) ? 0.023 : 0))
                    .accessibilityHidden(true).allowsHitTesting(false)
            }
            ForEach(table.rows.indices, id: \.self) { row in
                ForEach(table.columns.indices, id: \.self) { column in
                    let align = table.columns[column].alignment
                    Text(MessageHighlight.prose(table.rows[row][column], terms: terms))
                        .font(typography.callout.weight(row == 0 ? .semibold : .regular))
                        .monospacedDigit().accessibilityAddTraits(row == 0 ? .isHeader : [])
                        .lineSpacing(2 + typography.increase)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity,
                               alignment: align == .right ? .trailing : align == .center ? .center : .leading)
                }
            }
            Button { store.copy(table.tabSeparatedText, feedback: "Copied") } label: {
                Image(systemName: "doc.on.doc").font(.caption).foregroundStyle(.secondary)
            }
            .buttonStyle(InlineActionStyle(inset: 4, minimumHeight: 22, minimumWidth: 22))
            .help(lang.text("Copy table")).accessibilityLabel(lang.text("Copy table"))
        }
        .clipShape(shape)
        .overlay { shape.strokeBorder(Surface.rule).allowsHitTesting(false) }
    }
}

/// A horizontal scroll view proposes an unconstrained width. Measuring rows
/// there, then wrapping the cells at placement, can leave only one line of
/// space for a whole paragraph. Resolve the columns before measuring any row.
private struct MessageTableLayout: Layout {
    let columns: Int
    let rows: Int
    let overflow: Bool
    private let gap: CGFloat = 16
    private let inset: CGFloat = 10
    private let copyWidth: CGFloat = 24
    private var margins: CGFloat { 2 * inset + copyWidth + gap * CGFloat(columns - 1) }

    func makeCache(subviews: Subviews) -> [CGFloat] {
        var widths = Array(repeating: CGFloat(0), count: columns)
        for (index, cell) in subviews.dropFirst(rows).dropLast().enumerated() {
            let column = index % columns
            widths[column] = max(widths[column], ceil(cell.sizeThatFits(.unspecified).width))
        }
        return widths
    }

    // Keep short labels compact and share the remaining width between
    // verbose columns. Only genuinely wide tables scroll sideways.
    private func widths(for width: CGFloat?, natural: [CGFloat]) -> [CGFloat] {
        let minimum = natural.map { min(76, max(30, $0)) }
        if overflow { return natural.map { min(235, max(30, $0)) } }
        guard let width, width.isFinite else { return minimum }
        var space = max(minimum.reduce(0, +), width - margins)
        var result = minimum
        for (offset, index) in natural.indices.sorted(by: { natural[$0] < natural[$1] }).enumerated() {
            let share = floor(space / CGFloat(columns - offset))
            result[index] = max(minimum[index], min(natural[index], share))
            space -= result[index]
        }
        // Leave some breathing room when every cell already fits, without
        // separating short labels across the entire width of a large window.
        let extra = min(16, floor(space / CGFloat(columns)))
        if extra > 0 { return result.map { $0 + extra } }
        return result
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGFloat]) -> CGSize {
        arrange(at: nil, widths: widths(for: proposal.width, natural: cache), subviews: subviews)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGFloat]) {
        _ = arrange(at: bounds.origin, widths: widths(for: bounds.width, natural: cache), subviews: subviews)
    }

    private func arrange(at origin: CGPoint?, widths: [CGFloat], subviews: Subviews) -> CGSize {
        let width = widths.reduce(0, +) + margins
        var y: CGFloat = 0
        for row in 0..<rows {
            var x: CGFloat = inset, height: CGFloat = row == 0 ? 18 : 0
            for column in widths.indices {
                let cell = subviews[rows + row * columns + column]
                let proposal = ProposedViewSize(width: widths[column], height: nil)
                height = max(height, ceil(cell.sizeThatFits(proposal).height))
                if let origin {
                    cell.place(at: CGPoint(x: origin.x + x, y: origin.y + y + 7), anchor: .topLeading, proposal: proposal)
                }
                x += widths[column] + gap
            }
            let rowHeight = height + 14
            if let origin {
                subviews[row].place(at: CGPoint(x: origin.x, y: origin.y + y), anchor: .topLeading,
                                    proposal: ProposedViewSize(width: width, height: rowHeight))
                if row == 0 {
                    subviews.last?.place(at: CGPoint(x: origin.x + width - 16, y: origin.y + rowHeight / 2),
                                         anchor: .center, proposal: .unspecified)
                }
            }
            y += rowHeight
        }
        return CGSize(width: width, height: y)
    }
}
