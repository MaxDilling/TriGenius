import SwiftUI
import Charts

// MARK: - Running pace curve chart
//
// The best pace per distance (`PaceCurve.aggregate`) over a logarithmic or linear
// distance axis, the faster pace on top — `PowerCurveChart`'s counterpart, with the
// same readout in place of a tooltip. A dot marks each distance of the grid; the line
// between them is only a guide.

struct PaceCurveChart: View {
    let points: [PaceCurve.Point]
    var scale = CurveScale.log
    var height: CGFloat = 160

    @State private var scrub: Double?

    private static let color = Theme.Palette.sport(.run)

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            if let point = shown { readout(point) }
            chart
        }
    }

    /// The scrubbed distance, else the best 5 km, else the longest a run has reached.
    private var shown: PaceCurve.Point? {
        points.first { $0.meters == scrub ?? 5000 } ?? points.last
    }

    private func readout(_ point: PaceCurve.Point) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Circle().fill(Self.color).frame(width: 9, height: 9)
                Text(MMSS.elapsed(point.seconds)).font(.largeTitle.bold()).monospacedDigit()
                Spacer()
                Text("\(MMSS.format(point.secondsPerKm)) /km")
                    .font(.subheadline.weight(.semibold)).monospacedDigit().foregroundStyle(.secondary)
            }
            Text([PaceCurve.distanceLabel(point.meters),
                  point.date.formatted(.dateTime.day().month(.abbreviated).year()),
                  point.activityName].joined(separator: " · "))
                .font(.subheadline).foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    /// Paces are plotted negated: the faster one stands higher.
    private var chart: some View {
        let ticks = paceTicks
        return Chart {
            ForEach(points) { point in
                LineMark(x: .value("Distance", point.meters), y: .value("Pace", -point.secondsPerKm))
                    .interpolationMethod(.monotone)
                    .foregroundStyle(Self.color)
                PointMark(x: .value("Distance", point.meters), y: .value("Pace", -point.secondsPerKm))
                    .symbolSize(point.meters == scrub ? 90 : 24)
                    .foregroundStyle(Self.color)
            }
            if let scrub {
                RuleMark(x: .value("Scrub", scrub))
                    .foregroundStyle(.secondary.opacity(0.6))
                    .lineStyle(StrokeStyle(lineWidth: 1))
            }
        }
        .chartXScale(domain: xDomain, type: scale == .log ? .log : .linear)
        .chartYScale(domain: -(ticks.last ?? 1)...(-(ticks.first ?? 0)))
        .chartXAxis {
            AxisMarks(values: axisDistances) { value in
                let meters = value.as(Double.self) ?? 0
                AxisGridLine()
                // Centred on its line, except at the plot's edges.
                AxisValueLabel(anchor: meters == xDomain.lowerBound ? .topLeading
                                   : meters == xDomain.upperBound ? .topTrailing : .top) {
                    Text(Self.axisLabel(meters))
                }
            }
        }
        .chartYAxis {
            AxisMarks(values: ticks.map { -$0 }) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let pace = value.as(Double.self) { Text(MMSS.format(-pace)) }
                }
            }
        }
        .frame(height: height)
        .chartScrubbing($scrub) { nearest(to: $0)?.meters }
    }

    /// Two to four steps of a clock-round width around the paces, fastest first.
    private var paceTicks: [Double] {
        let paces = points.map(\.secondsPerKm)
        guard let fastest = paces.min(), let slowest = paces.max() else { return [] }
        for step in [15.0, 30, 60, 120, 300] {
            let first = (fastest / step).rounded(.down) * step
            let last = max((slowest / step).rounded(.up) * step, first + 2 * step)
            if last - first <= 4 * step { return Array(stride(from: first, through: last, by: step)) }
        }
        return [fastest, slowest]
    }

    /// A single distance still gets an axis to stand on.
    private var xDomain: ClosedRange<Double> {
        let last = points.last?.meters ?? 0
        return (points.first?.meters ?? 400)...max(last, 1000)
    }

    private var axisDistances: [Double] {
        switch scale {
        case .log:
            return [400.0, 1000, 5000, 10_000, 21_097.5, 42_195].filter { xDomain.contains($0) }
        case .linear:
            let step = [200.0, 1000, 2000, 5000].first { xDomain.upperBound / $0 <= 5 } ?? 10_000
            return Array(stride(from: step, through: xDomain.upperBound, by: step))
        }
    }

    private static func axisLabel(_ meters: Double) -> String {
        meters < 1000 ? "\(Int(meters)) m" : "\(Int(meters / 1000)) km"
    }

    /// Nearest grid point in the axis's own space — equal weight per axis pixel.
    private func nearest(to distance: Double) -> PaceCurve.Point? {
        func axis(_ meters: Double) -> Double { scale == .log ? log(max(meters, 1)) : meters }
        return points.min { abs(axis($0.meters) - axis(distance)) < abs(axis($1.meters) - axis(distance)) }
    }
}
