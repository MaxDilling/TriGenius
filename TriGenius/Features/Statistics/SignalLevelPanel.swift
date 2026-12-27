import SwiftUI
import Charts

// MARK: - Signal level panel
//
// A recovery signal's readout, chart and figures: its average over the range its
// readings usually fall in. The line takes a colour only where the level clearly moved.

struct SignalLevelPanel: View {
    /// One span for every recovery signal, tiles included.
    static let averageKey = "recovery.average_days"

    let metric: PerformanceMetric
    /// The range's single readings.
    let readings: [MetricPoint]
    let level: SignalLevel
    let range: TimeRange

    @AppStorage(averageKey) private var averageDays = SignalLevel.days
    @State private var scrubDate: Date?

    /// Single readings only fit a short range; a longer one shows them where they are all
    /// there is.
    private var showsReadings: Bool {
        (range.months ?? .max) <= 3 || level.line.count < 2
    }

    /// What the scrub moves along.
    private var curve: [MetricPoint] { level.line.isEmpty ? readings : level.line }

    var body: some View {
        readout
        chart
        stats
    }

    private var readout: some View {
        let scrubbed = scrubDate.flatMap { date in curve.first { $0.date == date } }
        let reading = scrubbed.map { point in readings.first { $0.date == point.date } } ?? readings.last
        return VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            ReadoutHeader(color: metric.accent, value: (scrubbed ?? curve.last).map(metric.display), unit: metric.unit) {
                Spacer()
                // The change spans the range; it steps aside while one day shows.
                change.opacity(scrubbed == nil ? 1 : 0)
            }
            if let reading {
                HStack(spacing: Theme.Spacing.s) {
                    averageMenu
                    Text(level.line.isEmpty ? "Not enough days yet · \(metric.reading(reading))" : metric.reading(reading))
                        .foregroundStyle(.secondary)
                }
                .font(.subheadline)
            }
        }
    }

    private var averageMenu: some View {
        Menu {
            Picker("Average over", selection: $averageDays) {
                ForEach(SignalLevel.averageDays, id: \.self) { Text("\($0) days").tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: Theme.Spacing.xs) {
                Text("\(averageDays)-day average")
                Image(systemName: "chevron.down").font(.caption.weight(.semibold))
            }
            .font(.subheadline.weight(.semibold))
        }
        .menuIndicator(.hidden)
    }

    @ViewBuilder
    private var change: some View {
        if let change = level.change {
            HStack(spacing: 2) {
                if level.isReal {
                    Image(systemName: change.isRise ? "arrow.up" : "arrow.down")
                    Text(metric.format(abs(change.recent - change.before)))
                } else {
                    Text("No clear change")
                }
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(level.isReal ? metric.color(isRise: change.isRise) : .secondary)
        }
    }

    @ViewBuilder
    private var chart: some View {
        // Single readings stretch the scale only where they are drawn.
        let framed = level.line + (showsReadings ? readings : [])
            + (level.usual.map { [$0.lowerBound, $0.upperBound] } ?? []).map { MetricPoint(date: .now, value: $0) }
        if curve.count >= 2, let axis = metric.axis(framed), let first = readings.first?.date, let last = readings.last?.date {
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                Chart {
                    if let usual = level.usual {
                        RectangleMark(yStart: .value("Usual low", usual.lowerBound), yEnd: .value("Usual high", usual.upperBound))
                            .foregroundStyle(metric.accent.opacity(0.12))
                    }
                    if showsReadings {
                        ForEach(readings) { p in
                            PointMark(x: .value("Date", p.date), y: .value("Value", p.value))
                                .symbolSize(16)
                                .foregroundStyle(metric.accent.opacity(0.35))
                        }
                    }
                    ForEach(level.stretches) { stretch in
                        ForEach(stretch.points) { p in
                            LineMark(x: .value("Date", p.date), y: .value("Value", p.value),
                                     series: .value("Stretch", stretch.id))
                                .foregroundStyle(stretch.isRise.map(metric.color) ?? .secondary)
                                .lineStyle(StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                        }
                    }
                    if let scrubDate { ScrubRule(scrubDate) }
                }
                .chartScrubbing($scrubDate) { curve.nearest(to: $0, \.date)?.date }
                .chartXScale(domain: first...last)
                .metricAxes(metric, axis)
                if !level.line.isEmpty {
                    Text("The line is your \(averageDays)-day average, grey while your level holds and coloured where it clearly moved, judged over four weeks. The shaded band is your usual range.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        } else {
            NoTrendText()
        }
    }

    @ViewBuilder
    private var stats: some View {
        let values = readings.map(\.value)
        if let lo = values.min(), let hi = values.max() {
            let span = { (lo: Double, hi: Double) in "\(metric.format(lo)) – \(metric.format(hi))" }
            StatStrip(stats: (level.usual.map { [("Usual range", span($0.lowerBound, $0.upperBound))] } ?? [])
                      + [("Low / High", span(lo, hi)), ("Days", "\(readings.count)")])
        }
    }
}
