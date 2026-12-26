import SwiftUI

/// Equal columns, as many as fit the width, that cells fill in order: one each, or as
/// many as their `gridWidth` needs. Lines break where they leave the least room empty, and
/// each is stretched to the full width. A line is as tall as its tallest cell, and every
/// cell of it is offered that height.
struct SpanGrid: Layout {
    /// The narrowest a column may get.
    var minColumn = SummaryTile.compactMinWidth
    var maxColumns = 4
    var spacing = Theme.Spacing.m
    /// Room a cell draws into beyond its place on every side, for what hangs over its
    /// edge: a lifted cell is clipped to its own bounds.
    var overhang: CGFloat = 0
    /// Off, every cell keeps its size wherever it is moved.
    var fillsLines = true

    /// A `gridWidth` that takes the whole line.
    static let fullWidth: CGFloat = 100_000

    /// An alignment guide rather than a layout value, which `reorderable()` drops.
    fileprivate enum LeastWidth: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { 0 }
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
        let columns = min(maxColumns, max(1, Int((width + spacing) / (minColumn + spacing))))
        let unit = (width - spacing * CGFloat(columns - 1)) / CGFloat(columns)
        let spans = subviews.map { subview in
            let least = subview.dimensions(in: .unspecified)[HorizontalAlignment(LeastWidth.self)]
            // The gap `reorderable()` keeps open for a lifted cell has no guide, only that
            // cell's fixed size.
            let fixed = subview.sizeThatFits(ProposedViewSize(width: unit + 2 * overhang, height: nil)).width - 2 * overhang
            return min(columns, max(1, Int(((least + spacing) / (unit + spacing)).rounded(.up)),
                                    Int(((fixed + spacing) / (unit + spacing)).rounded())))
        }
        var frames: [CGRect] = []
        var y: CGFloat = 0
        for line in Self.lines(spans, columns: columns, balanced: fillsLines) {
            let filled = fillsLines ? spans[line].reduce(0, +) : columns
            let unit = (width - spacing * CGFloat(filled - 1)) / CGFloat(filled)
            let widths = spans[line].map { unit * CGFloat($0) + spacing * CGFloat($0 - 1) }
            let height = zip(line, widths).map { index, width in
                subviews[index].sizeThatFits(ProposedViewSize(width: width + 2 * overhang, height: nil)).height - 2 * overhang
            }.max() ?? 0
            var x: CGFloat = 0
            for width in widths {
                frames.append(CGRect(x: x, y: y, width: width, height: height))
                x += width + spacing
            }
            y += height + spacing
        }
        return frames
    }

    /// The cells of each line: as many as fit, or, `balanced`, with the empty columns spread
    /// over the lines, so four tiles in three columns stand two by two.
    static func lines(_ spans: [Int], columns: Int, balanced: Bool) -> [Range<Int>] {
        // From the last cell back: the best line starting at each cell and its cost with
        // all that follow.
        var end = Array(repeating: spans.count, count: spans.count)
        var cost = Array(repeating: 0, count: spans.count + 1)
        for start in spans.indices.reversed() {
            var used = 0
            cost[start] = .max
            for last in start..<spans.count {
                used += spans[last]
                guard used <= columns else { break }
                let total = (columns - used) * (columns - used) + cost[last + 1]
                if !balanced || total <= cost[start] { (cost[start], end[start]) = (total, last + 1) }
            }
        }
        var lines: [Range<Int>] = []
        while let start = lines.last?.upperBound ?? spans.indices.first, start < spans.count {
            lines.append(start..<end[start])
        }
        return lines
    }
}

extension View {
    /// The least width this cell of a `SpanGrid` needs; it takes as many columns.
    func gridWidth(_ least: CGFloat) -> some View {
        alignmentGuide(HorizontalAlignment(SpanGrid.LeastWidth.self)) { _ in least }
    }
}
