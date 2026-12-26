import SwiftUI

// MARK: - Trend card
//
// One trend in words and as a picture, as in Apple Health: a sentence, the single days
// or weeks in grey, and the two averages it compares as bars across them, the recent
// one in the metric's colour. The colour says which metric it is, never good or bad.

struct TrendCard: View {
    let trend: Trend
    let title: String
    let color: Color
    let sentence: String
    /// An average as the card shows it, with its unit.
    let format: (Double) -> String
    /// Columns from zero for amounts, which add up; dots for levels, whose distance to zero
    /// says nothing.
    let isAmount: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            CardHeader(title: title, color: color)
            Text(sentence).font(.body.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
            plot.frame(height: 84)
            HStack(alignment: .top) {
                average(trend.change.before, "\(trend.periods.before) \(unit) before", .leading, .secondary)
                Spacer(minLength: Theme.Spacing.s)
                average(trend.change.recent, "Last \(trend.periods.recent) \(unit)", .trailing, color)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .contentCard()
    }

    private func average(_ value: Double, _ name: String, _ alignment: HorizontalAlignment, _ color: Color) -> some View {
        VStack(alignment: alignment, spacing: 2) {
            Text(format(value)).font(.headline).monospacedDigit().foregroundStyle(color)
            Text(name).font(.caption).foregroundStyle(.secondary)
        }
    }

    private var unit: String {
        if case .volume = trend.subject { "weeks" } else { "days" }
    }

    private var plot: some View {
        Canvas { context, size in
            let values = trend.values
            let recorded = values.compactMap(\.self)
            guard let top = recorded.max(), let bottom = recorded.min(), top > 0 else { return }
            let floor = isAmount ? 0 : bottom - max((top - bottom) * 0.1, 0.5)
            let ceiling = isAmount ? top : top + max((top - bottom) * 0.1, 0.5)
            let slot = size.width / Double(values.count)
            func y(_ value: Double) -> Double { size.height * (1 - (value - floor) / (ceiling - floor)) }

            let grey = Color.secondary.opacity(0.3)
            for (index, value) in values.enumerated() {
                guard let value else { continue }
                let middle = (Double(index) + 0.5) * slot
                if isAmount {
                    let width = slot * 0.62
                    let column = CGRect(x: middle - width / 2, y: y(value), width: width, height: size.height - y(value))
                    context.fill(Path(roundedRect: column, cornerRadius: min(width / 4, 3)), with: .color(grey))
                } else {
                    context.fill(Path(ellipseIn: CGRect(x: middle - 3.5, y: y(value) - 3.5, width: 7, height: 7)), with: .color(grey))
                }
            }
            func line(_ value: Double, over slots: Range<Int>, _ color: Color) {
                let inset = slot * 0.19 + 2
                context.stroke(Path { path in
                    path.move(to: CGPoint(x: Double(slots.lowerBound) * slot + inset, y: y(value)))
                    path.addLine(to: CGPoint(x: Double(slots.upperBound) * slot - inset, y: y(value)))
                }, with: .color(color), style: StrokeStyle(lineWidth: 4, lineCap: .round))
            }
            line(trend.change.before, over: 0..<trend.periods.before, .gray)
            line(trend.change.recent, over: trend.periods.before..<trend.periods.count, color)
        }
    }
}
