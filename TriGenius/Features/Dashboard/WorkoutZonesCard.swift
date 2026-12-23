import SwiftUI

// MARK: - Zones — time-in-zone distribution, per metric this workout recorded
//
// A metric with a stream chart carries its bar in that chart's card; this
// card holds the rest — a workout stored without streams, a race's totals.
// It waits for the charts to load, so a bar never shows here first and then
// moves.

struct WorkoutZonesCard: View {
    let details: [String: Any]
    var charted: [WorkoutStreamModel] = []
    let chartsLoaded: Bool

    var body: some View {
        let inCharts = Set(charted.compactMap { $0.zoneDistribution?.metric })
        let zones: [ZoneMetric: [Double]] = !chartsLoaded ? [:]
            : ZoneMetric.allCases.filter { !inCharts.contains($0) }.reduce(into: [:]) {
                $0[$1] = ZoneDistribution.zoneSeconds(details: details, metric: $1)
            }
        // The bounds this workout was actually bucketed against, not today's.
        let bounds: [ZoneMetric: [Double]] = ZoneMetric.allCases.reduce(into: [:]) {
            $0[$1] = ZoneDistribution.zoneBounds(details: details, metric: $1)
        }
        if !ZoneDistributionStack.isEmpty(zones) {
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                ZoneDistributionStack(seconds: zones, bounds: bounds)
            }
            .cardTitle("Time in zone")
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardSurface()
        }
    }
}
