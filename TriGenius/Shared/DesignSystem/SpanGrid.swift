import SwiftUI

/// Equal columns that cells fill in order, each taking its `gridSpan` of them and
/// wrapping once it no longer fits the line. A line is as tall as its tallest cell,
/// and every cell of it is offered that height.
struct SpanGrid: Layout {
    /// nil: as many tiles as fit side by side, the last cell of a short line taking the
    /// rest of it.
    let columns: Int?
    let spacing: CGFloat
    /// Room a cell draws into beyond its place on every side, for what hangs over its
    /// edge: a lifted cell is clipped to its own bounds.
    var overhang: CGFloat = 0
    /// Off, every cell keeps its size wherever it is moved.
    var fillsLines = true

    /// The whole line, however many columns it has.
    static let fullSpan = 1000

    /// An alignment guide rather than a layout value, which `reorderable()` drops.
    fileprivate enum Span: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { 1 }
    }

    /// The cells' frames per width, until a cell changes.
    typealias Cache = [CGFloat: [CGRect]]

    func makeCache(subviews: Subviews) -> Cache { [:] }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions().width
        return CGSize(width: width, height: frames(width: width, subviews, &cache).map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        for (subview, frame) in zip(subviews, frames(width: bounds.width, subviews, &cache)) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX - overhang, y: bounds.minY + frame.minY - overhang),
                          proposal: ProposedViewSize(frame.insetBy(dx: -overhang, dy: -overhang).size))
        }
    }

    private func frames(width: CGFloat, _ subviews: Subviews, _ cache: inout Cache) -> [CGRect] {
        if let known = cache[width] { return known }
        let frames = frames(width: width, subviews)
        cache[width] = frames
        return frames
    }

    private func frames(width: CGFloat, _ subviews: Subviews) -> [CGRect] {
        let columns = self.columns ?? max(1, Int((width + spacing) / (SummaryTile.compactMinWidth + spacing)))
        let unit = (width - spacing * CGFloat(columns - 1)) / CGFloat(columns)
        var frames: [CGRect] = []
        var line: [(subview: LayoutSubview, span: Int)] = []
        var y: CGFloat = 0
        func closeLine() {
            guard !line.isEmpty else { return }
            if self.columns == nil, fillsLines { line[line.count - 1].span += columns - line.map(\.span).reduce(0, +) }
            let widths = line.map { unit * CGFloat($0.span) + spacing * CGFloat($0.span - 1) }
            let height = zip(line, widths).map { cell, width in
                cell.subview.sizeThatFits(ProposedViewSize(width: width + 2 * overhang, height: nil)).height - 2 * overhang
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
            // The gap `reorderable()` keeps open for a lifted cell has no guide, only that
            // cell's fixed size.
            let least = subview.sizeThatFits(ProposedViewSize(width: unit + 2 * overhang, height: nil)).width - 2 * overhang
            let span = min(max(Int(subview.dimensions(in: .unspecified)[HorizontalAlignment(Span.self)]),
                               Int(((least + spacing) / (unit + spacing)).rounded())), columns)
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
