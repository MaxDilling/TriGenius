import SwiftUI

/// A swim's per-lap intervals and its cleaned lengths (Garmin per-length data).
struct SwimSection: View {
    let details: [String: Any]

    var body: some View {
        let swim = details["swimming"] as? [String: Any]
        if let intervals = swim?["intervals"] as? [[String: Any]], !intervals.isEmpty {
            swimIntervalsCard(intervals)
        }
        if let cleaned = cleanedLengths {
            swimLengthsCard(cleaned)
        }
    }

    /// The same cleaning as ingest (`TSSScoring`), re-run on the stored lengths —
    /// deterministic, so the rows shown always match the scored distance.
    private var cleanedLengths: SwimCleanResult? {
        guard let swim = details["swimming"] as? [String: Any],
              let pool = Coerce.double(swim["pool_length_m"]), pool > 0,
              let raw = swim["lengths"] as? [[String: Any]], !raw.isEmpty else { return nil }
        return SwimLengthCleaner.clean(SwimLengthCleaner.lengths(from: raw), poolLengthMeters: pool)
    }

    private func swimIntervalsCard(_ intervals: [[String: Any]]) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Grid(alignment: .trailing, horizontalSpacing: Theme.Spacing.m, verticalSpacing: Theme.Spacing.xs) {
                GridRow {
                    Text("#").gridColumnAlignment(.leading)
                    Text("Dist")
                    Text("Time")
                    Text("Pace")
                    Text("SWOLF")
                    Text("Strokes")
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                ForEach(Array(intervals.enumerated()), id: \.offset) { _, interval in
                    let isRest = (interval["is_rest"] as? Bool) ?? false
                    GridRow {
                        Text(isRest ? "Rest" : "\(Coerce.int(interval["interval"]) ?? 0)")
                            .gridColumnAlignment(.leading)
                        Text(isRest ? "–" : "\(Int(Coerce.double(interval["distance_m"]) ?? 0)) m")
                        Text(Coerce.string(interval["time_formatted"]) ?? "–")
                        Text(Coerce.string(interval["avg_pace_per_100m"]) ?? "–")
                        Text(Coerce.int(interval["swolf"]).map(String.init) ?? "–")
                        Text(isRest ? "–" : "\(Coerce.int(interval["total_strokes"]) ?? 0)")
                    }
                    .font(.caption.monospacedDigit())
                    .opacity(isRest ? 0.5 : 1)
                }
            }
        }
        .cardTitle("Intervals")
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }

    private func swimLengthsCard(_ cleaned: SwimCleanResult) -> some View {
        DisclosureGroup {
            Grid(alignment: .trailing, horizontalSpacing: Theme.Spacing.m, verticalSpacing: Theme.Spacing.xs) {
                GridRow {
                    Text("#").gridColumnAlignment(.leading)
                    Text("Time")
                    Text("Pace")
                    Text("Strokes")
                    Text("")
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                ForEach(Array(cleaned.lengths.enumerated()), id: \.offset) { index, length in
                    GridRow {
                        Text("\(index + 1)").gridColumnAlignment(.leading)
                        Text(MMSS.tenths(length.durationSeconds))
                        Text(length.distanceMeters > 0
                             ? MMSS.format(length.durationSeconds / length.distanceMeters * 100) : "–")
                        Text("\(length.strokes)")
                        if length.absorbedFragment {
                            Image(systemName: "arrow.triangle.merge")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .help("Rejoined a wrongly-split length")
                        } else if length.splitFromMerged {
                            Image(systemName: "arrow.triangle.branch")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .help("Split from a length that missed a wall-turn")
                        } else {
                            Text("")
                        }
                    }
                    .font(.caption.monospacedDigit())
                }
            }
            .padding(.top, Theme.Spacing.s)
        } label: {
            Text("Lengths (\(cleaned.cleanedLengthCount))").font(.headline)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }
}
