import SwiftUI

struct MessageTable: View {
    let table: MessageDocument.Table
    let terms: [String]
    let typography: TranscriptTypography

    var body: some View {
        ViewThatFits(in: .horizontal) {
            grid(overflow: false)
            ScrollView(.horizontal) { grid(overflow: true) }
        }
        .padding(.vertical, 5)
    }

    private func grid(overflow: Bool) -> some View {
        MessageTableLayout(columns: table.columns.count, overflow: overflow) {
            ForEach(table.rows.indices, id: \.self) { row in
                ForEach(table.columns.indices, id: \.self) { column in
                    let align = table.columns[column].alignment
                    Text(MessageHighlight.marked(table.rows[row][column], terms: terms))
                        .font(typography.callout.weight(row == 0 ? .medium : .regular))
                        .lineSpacing(2 + typography.increase)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity,
                               alignment: align == .right ? .trailing : align == .center ? .center : .leading)
                }
            }
            Hairline()
        }
    }
}

/// A horizontal scroll view proposes an unconstrained width. Measuring rows
/// there, then wrapping the cells at placement, can leave only one line of
/// space for a whole paragraph. Resolve the columns before measuring any row.
private struct MessageTableLayout: Layout {
    let columns: Int
    let overflow: Bool
    private let gap: CGFloat = 14
    private let rowGap: CGFloat = 10

    func makeCache(subviews: Subviews) -> [CGFloat] {
        var widths = Array(repeating: CGFloat(0), count: columns)
        for (index, cell) in subviews.dropLast().enumerated() {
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
        var space = max(minimum.reduce(0, +), width - CGFloat(columns - 1) * gap)
        var result = minimum
        for (offset, index) in natural.indices.sorted(by: { natural[$0] < natural[$1] }).enumerated() {
            let share = floor(space / CGFloat(columns - offset))
            result[index] = max(minimum[index], min(natural[index], share))
            space -= result[index]
        }
        return result
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGFloat]) -> CGSize {
        arrange(at: nil, widths: widths(for: proposal.width, natural: cache), subviews: subviews)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGFloat]) {
        _ = arrange(at: bounds.origin, widths: widths(for: bounds.width, natural: cache), subviews: subviews)
    }

    private func arrange(at origin: CGPoint?, widths: [CGFloat], subviews: Subviews) -> CGSize {
        let width = widths.reduce(0, +) + gap * CGFloat(columns - 1)
        var y: CGFloat = 0
        let rows = (subviews.count - 1) / columns
        for row in 0..<rows {
            var x: CGFloat = 0, height: CGFloat = 0
            for column in widths.indices {
                let cell = subviews[row * columns + column]
                let proposal = ProposedViewSize(width: widths[column], height: nil)
                height = max(height, ceil(cell.sizeThatFits(proposal).height))
                if let origin {
                    cell.place(at: CGPoint(x: origin.x + x, y: origin.y + y), anchor: .topLeading, proposal: proposal)
                }
                x += widths[column] + gap
            }
            y += height
            if row == 0, let origin {
                subviews.last?.place(at: CGPoint(x: origin.x, y: origin.y + y + rowGap / 2), anchor: .topLeading,
                                     proposal: ProposedViewSize(width: width, height: nil))
            }
            if row + 1 < rows { y += rowGap }
        }
        return CGSize(width: width, height: y)
    }
}
