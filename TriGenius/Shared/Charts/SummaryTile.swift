import SwiftUI

// MARK: - Summary tile
//
// The one summary card — PMC values, the ramp rate, every physiological marker, on
// the dashboard, in Statistics and in chat. A title row in the metric's colour with
// the reading's date and a chevron (every tile opens its detail), the value over its
// unit, and a full-bleed sparkline footer. Hovering the sparkline moves the readout
// to the point under the pointer; a tap still opens the detail.

struct SummaryTile: View {
    struct Delta {
        let value: String
        let isRise: Bool
        let color: Color
    }

    let title: String
    let color: Color
    var date: Date?
    let value: String
    var unit = ""
    var delta: Delta?
    var status: String?
    /// The sparkline, already cut to the window the tile summarises.
    var series: [MetricPoint] = []
    /// A trend drawn over `series`, which then fades behind it.
    var trendLine: [MetricPoint]?
    /// A series to compare with, on the same dates, as a grey line behind `series`.
    var reference: [MetricPoint] = []
    /// The smallest value span the sparkline's height stands for.
    var minSpan = 0.0
    /// For a signed series (Form, ramp rate), whose sign is the reading: zero stays in
    /// view as a dotted line and the area fills toward it.
    var zeroLine = false
    /// A sparkline point as the readout shows it while the pointer hovers the line.
    let display: (MetricPoint) -> String

    @State private var hoverDate: Date?

    private var hovered: MetricPoint? {
        hoverDate.flatMap { date in series.first { $0.date == date } }
    }

    /// The narrowest tile whose title ("Fitness (CTL)") doesn't truncate — still two
    /// columns on the smallest iPhone.
    nonisolated static let compactMinWidth: CGFloat = 165
    /// Tiles flow into as many columns as fit.
    static func columns(wide: Bool) -> [GridItem] {
        [GridItem(.adaptive(minimum: wide ? 240 : compactMinWidth), spacing: Theme.Spacing.m)]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                CardHeader(title: title, color: color, date: hovered?.date ?? date)
                HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.xs) {
                    ShrinkingText(text: hovered.map(display) ?? value, scale: 0.7).font(.title.bold()).monospacedDigit()
                    Text(unit).font(.caption).foregroundStyle(.secondary).fixedSize()
                    Spacer(minLength: 0)
                    if let delta {
                        HStack(spacing: 1) {
                            Image(systemName: delta.isRise ? "arrow.up" : "arrow.down")
                            Text(delta.value)
                        }
                        .font(.caption2)
                        .foregroundStyle(delta.color)
                        .fixedSize()
                        // The delta is today's; it steps aside while an older reading shows.
                        .opacity(hovered == nil ? 1 : 0)
                    }
                }
                if let status {
                    Text(status).font(.caption).foregroundStyle(color)
                }
            }
            .padding([.top, .horizontal], Theme.Spacing.l)
            // Without a status line the sparkline takes that line's room, so every tile
            // is one height; in a grid row it stretches to the tallest.
            sparkline.frame(minHeight: status == nil ? 74 : 48, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .cardSurface(padding: 0)
        .clipShape(.rect(cornerRadius: Theme.Radius.l, style: .continuous))
    }

    /// Plain paths, not a `Chart`: a screen of tiles re-lays out every mark of every
    /// Chart on each frame of a window resize, where a path only re-strokes.
    @ViewBuilder
    private var sparkline: some View {
        if series.count >= 2, let first = series.first?.date, let last = series.last?.date, last > first {
            // Extra bottom buffer keeps the line floating above the card's lower
            // edge; the area still fills the gap beneath it.
            let domain = tightDomain(series + reference + (zeroLine ? [MetricPoint(date: first, value: 0)] : []),
                                     minSpan: minSpan, topPad: 0.15, bottomPad: 0.45)
            let span = last.timeIntervalSince(first)
            let unitY = { (value: Double) in (value - domain.lowerBound) / (domain.upperBound - domain.lowerBound) }
            let unit = { (p: MetricPoint) in CGPoint(x: p.date.timeIntervalSince(first) / span, y: unitY(p.value)) }
            let readings = series.map(unit)
            let zero = zeroLine ? unitY(0) : nil
            ZStack {
                SparkPath(points: readings, fillTo: zero ?? 0).fill(color.opacity(0.12))
                if let zero {
                    SparkPath(points: [CGPoint(x: 0, y: zero), CGPoint(x: 1, y: zero)])
                        .stroke(color.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                }
                SparkPath(points: reference.map(unit))
                    .stroke(Theme.Palette.plan.opacity(0.45), style: StrokeStyle(lineWidth: 2, lineJoin: .round))
                SparkPath(points: readings)
                    .stroke(color.opacity(trendLine == nil ? 1 : 0.35), style: StrokeStyle(lineWidth: 2, lineJoin: .round))
                if let trendLine {
                    SparkPath(points: trendLine.map(unit))
                        .stroke(color, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                }
                if let hovered {
                    let at = unit(hovered)
                    SparkPath(points: [CGPoint(x: at.x, y: 0), CGPoint(x: at.x, y: 1)])
                        .stroke(.secondary.opacity(0.6), lineWidth: 1)
                    SparkDot(at: at).fill(color)
                }
            }
            .horizontalScrubbing(Binding(
                get: { hoverDate.map { $0.timeIntervalSince(first) / span } },
                set: { fraction in
                    let date = fraction.flatMap { fraction in
                        let target = first.addingTimeInterval(fraction * span)
                        return series.min { abs($0.date.timeIntervalSince(target)) < abs($1.date.timeIntervalSince(target)) }?.date
                    }
                    if date != hoverDate { hoverDate = date }
                }
            ), touch: false)
        } else {
            // No trend to draw — keep the tile height with a quiet baseline.
            Rectangle()
                .fill(.secondary.opacity(0.12))
                .frame(height: 1)
                .frame(maxHeight: .infinity)
        }
    }
}

/// A sparkline through points in unit space (0…1 each way, y up); `fillTo` closes it
/// to that height as an area.
nonisolated struct SparkPath: Shape {
    let points: [CGPoint]
    var fillTo: CGFloat?

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard let first = points.first, let last = points.last else { return path }
        path.addLines(points.map(rect.point))
        if let fillTo {
            path.addLine(to: rect.point(CGPoint(x: last.x, y: fillTo)))
            path.addLine(to: rect.point(CGPoint(x: first.x, y: fillTo)))
            path.closeSubpath()
        }
        return path
    }
}

/// The hovered reading's dot, at a unit-space point.
nonisolated struct SparkDot: Shape {
    let at: CGPoint

    func path(in rect: CGRect) -> Path {
        let center = rect.point(at)
        return Path(ellipseIn: CGRect(x: center.x - 3, y: center.y - 3, width: 6, height: 6))
    }
}

nonisolated private extension CGRect {
    /// A unit-space point (y up) in this rect.
    func point(_ unit: CGPoint) -> CGPoint {
        CGPoint(x: minX + unit.x * width, y: maxY - unit.y * height)
    }
}

/// One line that gets smaller when its card is too narrow for it. `minimumScaleFactor`
/// alone also shrinks what fits.
private struct ShrinkingText: View {
    let text: String
    let scale: CGFloat

    var body: some View {
        ViewThatFits(in: .horizontal) {
            Text(text)
            Text(text).minimumScaleFactor(scale)
        }
        .lineLimit(1)
    }
}

/// A card's title row: the name in its colour, the date of the reading, a chevron.
struct CardHeader: View {
    let title: String
    let color: Color
    var date: Date?

    var body: some View {
        HStack(spacing: Theme.Spacing.xs) {
            ShrinkingText(text: title, scale: 0.8).font(.headline).foregroundStyle(color).layoutPriority(1)
            Spacer(minLength: Theme.Spacing.xs)
            if let date, let label = Self.label(date) {
                Text(label).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Chevron()
        }
        .padding(.top, -Theme.Spacing.titleTuck)
    }

    /// Today's reading is the default and carries no label.
    private static func label(_ date: Date) -> String? {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return nil }
        if cal.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(.dateTime.day().month(.abbreviated))
    }
}

/// A Y-axis domain tightened to the data's own min/max (plus a margin on each
/// side), so even small progressions fill the chart's height instead of
/// flattening against `.automatic`'s round-number padding. A series spanning less
/// than `minSpan` is framed as if it spanned that much, centred.
func tightDomain(_ points: [MetricPoint], minSpan: Double = 0,
                 topPad: Double = 0.18, bottomPad: Double = 0.18) -> ClosedRange<Double> {
    let values = points.map(\.value)
    guard var lo = values.min(), var hi = values.max() else { return 0...1 }
    if hi - lo < minSpan {
        let mid = (lo + hi) / 2
        (lo, hi) = (mid - minSpan / 2, mid + minSpan / 2)
    }
    let range = hi - lo
    // A flat series has no range to scale by — fall back to a small synthetic span.
    let unit = range > 0 ? range : max(abs(hi) * 0.28, 1)
    return (lo - unit * bottomPad)...(hi + unit * topPad)
}

// MARK: - PMC tiles

/// One of the CTL / ATL / TSB / ramp-rate tiles (`StatCard.pmcTiles`): colours,
/// rounding and status wording live here. `range` is the sparkline window and the
/// one the Fitness & Form detail opens at.
struct PMCTile: View {
    let card: StatCard
    let result: PMCResult
    let range: TimeRange
    /// The season plan, whose max ramp rate gives the ramp tile its status.
    let plan: ATPPlan?

    var body: some View {
        if let s = result.snapshot {
            switch card {
            case .ctl where s.showsStrength:
                NavigationLink { PMCDetailView(result: result, range: range) } label: {
                    FitnessCard(title: card.title, result: result, range: range, delta: result.delta(daysAgo: 7) { $0.ctl })
                }
                .buttonStyle(.plain)
            case .ctl: tile(Theme.Palette.fitness, s.ctl, fitnessStatus(delta: result.delta(daysAgo: 7) { $0.ctl })) { $0.ctl }
            case .atl: tile(Theme.Palette.fatigue, s.atl, s.atl > s.ctl ? "High load" : "Moderate load") { $0.atl }
            case .tsb: tile(Theme.Palette.form, s.tsb, formStatus(tsb: s.tsb), zeroLine: true) { $0.tsb }
            default:
                let ramp = RampRate.weeklySeries(points: result.counted(by: plan).points, weeks: range.weeks(first: result.points.first?.date))
                if let week = ramp.last {
                    rampTile(week, series: ramp)
                }
            }
        }
    }

    private func rampTile(_ week: RampWeek, series: [RampWeek]) -> some View {
        let format: (Double) -> String = { $0.formatted(.number.precision(.fractionLength(1)).sign(strategy: .always())) }
        return NavigationLink { PMCDetailView(result: result, range: range) } label: {
            SummaryTile(title: card.title, color: Theme.Palette.fitness,
                        value: format(week.delta),
                        unit: result.hidesStrength(from: plan) ? "endurance/wk" : "CTL/wk",
                        status: (plan?.maxRampRate).map { week.delta > $0 ? "Above your max ramp" : "Within your max ramp" },
                        series: series.map { MetricPoint(date: $0.weekStart, value: $0.delta) },
                        zeroLine: true) { format($0.value) }
        }
        .buttonStyle(.plain)
    }

    private func tile(_ color: Color, _ value: Double, _ status: String,
                      zeroLine: Bool = false, _ metric: @escaping (PMCPoint) -> Double) -> some View {
        let delta = result.delta(daysAgo: 7, metric)
        return NavigationLink { PMCDetailView(result: result, range: range) } label: {
            SummaryTile(title: card.title, color: color, value: "\(Int(value.rounded()))",
                        delta: delta == 0 ? nil : .init(value: "\(abs(delta))", isRise: delta > 0, color: color),
                        status: status,
                        series: result.points.filter { range.contains($0.date) }
                            .map { MetricPoint(date: $0.date, value: metric($0)) },
                        zeroLine: zeroLine) { "\(Int($0.value.rounded()))" }
        }
        .buttonStyle(.plain)
    }

    private func fitnessStatus(delta: Int) -> String {
        if delta > 1 { return "Productive build" }
        if delta < -1 { return "Declining" }
        return "Maintaining"
    }

    private func formStatus(tsb: Double) -> String {
        switch tsb {
        case ..<(-30):  return "Overreaching"
        case ..<(-10):  return "Optimal training"
        case ..<5:      return "Grey zone"
        case ..<20:     return "Fresh"
        default:        return "Very fresh"
        }
    }
}
