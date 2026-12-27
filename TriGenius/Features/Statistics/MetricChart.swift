import SwiftUI
import Charts

extension View {
    /// The frame of a metric's detail chart: its own ticks, marks cut off at the axes.
    func metricAxes(_ metric: PerformanceMetric, _ axis: MetricAxis.Axis) -> some View {
        chartYScale(domain: axis.domain)
            .chartYAxis {
                AxisMarks(values: axis.ticks) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let v = value.as(Double.self) { Text(metric.format(v)) }
                    }
                }
            }
            .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) }
            .chartPlotStyle { $0.clipped() }
            .frame(height: 240)
    }
}

/// Stands where a metric's chart would be.
struct NoTrendText: View {
    var body: some View {
        Text("Not enough data in this period to chart a trend.")
            .font(.subheadline).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 240)
    }
}
