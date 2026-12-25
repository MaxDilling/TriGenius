import SwiftUI

// MARK: - Planned vs Completed
//
// When this record originated from a plan, the planned section survives the
// ingest fold — so we can show target vs achieved side by side. Deltas are
// neutral (over/under target is not framed as good or bad).

struct PlannedComparisonCard: View {
    let record: WorkoutRecord

    private var family: SportFamily { SportFamily(sportKey: record.sport) }

    /// Where a TSS that isn't the sport's own calculation comes from.
    private var tssSource: String {
        record.hasEnteredTSS ? " (entered)" : family == .strength ? " (HR)" : ""
    }

    private struct Metric: Identifiable {
        let id = UUID()
        let label: String
        let planned: String
        let completed: String
        let delta: String?
    }

    private var metrics: [Metric] {
        guard record.isPlanned else { return [] }
        var rows: [Metric] = []

        let plannedMinutes = record.plannedDurationMinutes
        if plannedMinutes > 0, record.durationMinutes > 0 {
            rows.append(.init(label: "Duration",
                              planned: durationHM(plannedMinutes),
                              completed: durationHM(record.durationMinutes),
                              delta: signedDuration(record.durationMinutes - plannedMinutes)))
        }

        if let planned = record.plannedDistance, planned.meters > 0, record.distanceKm > 0 {
            let plannedKm = planned.meters / 1000
            let prefix = planned.source == .fixed ? "" : "~"
            rows.append(.init(label: "Distance",
                              planned: prefix + family.distanceLabel(plannedKm),
                              completed: family.distanceLabel(record.distanceKm),
                              delta: signedKm(record.distanceKm - plannedKm)))
        }

        let plan = record.plannedLoad, done = record.trainingLoad
        let target = plan.strengthPoints, actual = done.strengthPoints
        if target > 0, actual > 0 {
            rows.append(.init(label: "Points",
                              planned: "\(Int(target.rounded()))",
                              completed: "\(Int(actual.rounded()))",
                              delta: signedInt(actual - target)))
            return rows
        }
        // Points on one side, TSS on the other: two units, so no difference.
        if target > 0 || actual > 0 {
            if plan.strength > 0, done.strength > 0 {
                let prefix = record.isEstimatedTSS ? "~" : ""
                rows.append(.init(label: "Load",
                                  planned: target > 0 ? "\(Int(target.rounded())) points"
                                      : "\(prefix)\(Int(plan.strengthTSS.rounded())) TSS",
                                  completed: actual > 0 ? "\(Int(actual.rounded())) points"
                                      : "\(Int(done.strength.rounded())) TSS\(tssSource)",
                                  delta: nil))
            }
            return rows
        }

        let targetTSS = record.resolvedTargetTSS
        if targetTSS > 0, let actualTSS = record.tss {
            let prefix = record.isEstimatedTSS ? "~" : ""
            rows.append(.init(label: "TSS",
                              planned: prefix + "\(Int(targetTSS.rounded()))",
                              completed: "\(Int(actualTSS.rounded()))" + tssSource,
                              delta: signedInt(actualTSS - targetTSS)))
        }
        return rows
    }

    @ViewBuilder
    var body: some View {
        let rows = metrics
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                Grid(alignment: .leading, horizontalSpacing: Theme.Spacing.m,
                     verticalSpacing: Theme.Spacing.s) {
                    GridRow {
                        Text("")
                        Text("Planned").gridColumnAlignment(.trailing)
                        Text("Completed").gridColumnAlignment(.trailing)
                        Text("Δ").gridColumnAlignment(.trailing)
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    ForEach(rows) { row in
                        Divider().gridCellColumns(4)
                        GridRow {
                            Text(row.label).font(.subheadline)
                            Text(row.planned)
                                .font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                            Text(row.completed)
                                .font(.subheadline.weight(.semibold)).monospacedDigit()
                            Text(row.delta ?? "—")
                                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .cardTitle("Planned vs Completed", systemImage: "arrow.left.arrow.right")
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardSurface()
        }
    }

    // Signed deltas — `nil` when the difference rounds away to nothing.
    private func signedDuration(_ minutes: Double) -> String? {
        guard abs(minutes) >= 0.5 else { return nil }
        return (minutes >= 0 ? "+" : "−") + durationHM(abs(minutes))
    }
    private func signedKm(_ km: Double) -> String? {
        guard abs(km) >= 0.01 else { return nil }
        return (km >= 0 ? "+" : "−") + family.distanceLabel(abs(km))
    }
    private func signedInt(_ value: Double) -> String? {
        let rounded = Int(value.rounded())
        guard rounded != 0 else { return nil }
        return (rounded > 0 ? "+" : "−") + "\(abs(rounded))"
    }
}
