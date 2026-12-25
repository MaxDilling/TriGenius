import SwiftUI

/// Equal columns that cells fill in order, each taking its `gridSpan` of them and
/// wrapping once it no longer fits the line. A line is as tall as its tallest cell,
/// and every cell of it is offered that height.
struct SpanGrid: Layout {
    /// nil: as many tiles as fit side by side, the last cell of a short line taking the
    /// rest of it.
    let columns: Int?
    let spacing: CGFloat

    /// The whole line, however many columns it has.
    static let fullSpan = 1000

    /// An alignment guide rather than a layout value, which `reorderable()` drops.
    fileprivate enum Span: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { 1 }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions().width
        return CGSize(width: width, height: frames(width: width, subviews).map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, frames(width: bounds.width, subviews)) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          proposal: ProposedViewSize(frame.size))
        }
    }

    private func frames(width: CGFloat, _ subviews: Subviews) -> [CGRect] {
        let columns = self.columns ?? max(1, Int((width + spacing) / (SummaryTile.compactMinWidth + spacing)))
        let unit = (width - spacing * CGFloat(columns - 1)) / CGFloat(columns)
        var frames: [CGRect] = []
        var line: [(subview: LayoutSubview, span: Int)] = []
        var y: CGFloat = 0
        func closeLine() {
            guard !line.isEmpty else { return }
            if self.columns == nil { line[line.count - 1].span += columns - line.map(\.span).reduce(0, +) }
            let widths = line.map { unit * CGFloat($0.span) + spacing * CGFloat($0.span - 1) }
            let height = zip(line, widths).map { cell, width in
                cell.subview.sizeThatFits(ProposedViewSize(width: width, height: nil)).height
            }.max() ?? 0
            var x: CGFloat = 0
            for width in widths {
                frames.append(CGRect(x: x, y: y, width: width, height: height))
                x += width + spacing
            }
            y += height + spacing
            line = []
        }
        for subview in subviews {
            let span = min(Int(subview.dimensions(in: .unspecified)[HorizontalAlignment(Span.self)]), columns)
            if line.map(\.span).reduce(0, +) + span > columns { closeLine() }
            line.append((subview, span))
        }
        closeLine()
        return frames
    }
}

extension View {
    /// How many columns this cell of a `SpanGrid` takes.
    func gridSpan(_ columns: Int) -> some View {
        alignmentGuide(HorizontalAlignment(SpanGrid.Span.self)) { _ in CGFloat(columns) }
    }
}
