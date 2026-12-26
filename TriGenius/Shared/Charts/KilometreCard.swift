import SwiftUI

/// A run's kilometres as a table: pace, how it compares with the whole run, climb and
/// heart rate.
struct KilometreCard: View {
    private struct Row: Identifiable {
        let id: Int
        /// The kilometre's number, or the length of an unfinished last one.
        let label: String
        let pace: String
        /// Speed over the whole run's, −1…1 of the widest difference among full kilometres.
        let deviation: Double
        let isFull: Bool
        let isFastest: Bool
        let elevation: Int?
        let heartRate: Int?
    }

    private let rows: [Row]

    /// A steady run's bars stay short: the scale never goes below 5 % of its speed.
    private static let leastScale = 0.05

    init(splits: [WorkoutAnalysis.Stretch]) {
        let parts = splits.compactMap { split -> (split: WorkoutAnalysis.Stretch, meters: Double, speed: Double)? in
            guard let meters = split.meters, meters > 0, split.seconds > 0 else { return nil }
            return (split, meters, meters / split.seconds)
        }
        let average = parts.reduce(0) { $0 + $1.meters } / max(parts.reduce(0) { $0 + $1.split.seconds }, 1)
        // A step ends between two readings, so a full kilometre may miss a metre.
        let isFull = parts.map { $0.meters > 995 }
        let full = zip(parts, isFull).filter(\.1).map(\.0.speed)
        let scale = max(full.map { abs($0 / average - 1) }.max() ?? 0, Self.leastScale)
        rows = parts.enumerated().map { i, part in
            Row(id: i,
                label: isFull[i] ? "\(i + 1)" : String(format: "%.2f", part.meters / 1000),
                pace: MMSS.pace(speed: part.speed, over: 1000) ?? "–",
                deviation: min(max((part.speed / average - 1) / scale, -1), 1),
                isFull: isFull[i],
                isFastest: isFull[i] && full.count > 1 && part.speed == full.max(),
                elevation: part.split.netElevation.map { Int($0.rounded()) },
                heartRate: part.split.heartRate.map { Int($0.rounded()) })
        }
    }

    var body: some View {
        let hasElevation = rows.contains { $0.elevation != nil }
        let hasHeartRate = rows.contains { $0.heartRate != nil }
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            Grid(alignment: .trailing, horizontalSpacing: Theme.Spacing.m, verticalSpacing: Theme.Spacing.s) {
                GridRow {
                    Text("km").gridColumnAlignment(.leading)
                    Text("Pace")
                    HStack {
                        Text("Slower")
                        Spacer(minLength: 0)
                        Text("Faster")
                    }
                    if hasElevation { Text("Elev") }
                    if hasHeartRate { Text("HR") }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                ForEach(rows) { row in
                    GridRow {
                        Text(row.label).foregroundStyle(.secondary)
                        Text(row.pace).fontWeight(row.isFastest ? .bold : .medium)
                        DeviationBar(value: row.deviation, isFull: row.isFull)
                        if hasElevation {
                            Text(row.elevation.map { $0 == 0 ? "0 m" : String(format: "%+d m", $0) } ?? "–")
                                .foregroundStyle(.secondary)
                        }
                        if hasHeartRate { Text(row.heartRate.map(String.init) ?? "–") }
                    }
                    .font(.subheadline.monospacedDigit())
                    .lineLimit(1)
                }
            }
            Text("Bars compare each kilometre with the pace of the whole run.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .cardTitle("Kilometres")
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }
}

/// A bar from the middle: right is faster, left slower. An unfinished kilometre is faded.
private struct DeviationBar: View {
    let value: Double
    let isFull: Bool

    var body: some View {
        GeometryReader { proxy in
            let half = proxy.size.width / 2
            let width = max(abs(value) * half, 1)
            Capsule()
                .fill(Theme.Palette.sport(.run).opacity(isFull ? 1 : 0.4))
                .frame(width: width, height: 8)
                .position(x: half + (value < 0 ? -width : width) / 2, y: proxy.size.height / 2)
            Rectangle()
                .fill(.separator)
                .frame(width: 1, height: proxy.size.height + Theme.Spacing.s)
                .position(x: half, y: proxy.size.height / 2)
        }
        .frame(minWidth: 60, maxWidth: .infinity)
    }
}
