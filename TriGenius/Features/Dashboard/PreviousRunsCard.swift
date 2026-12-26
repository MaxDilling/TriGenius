import SwiftUI

/// The times a workout's template was done before it, latest first: how a repeated
/// session develops. Empty for a workout without a template or the first time.
struct PreviousRunsCard: View {
    let workout: WorkoutRecord

    var body: some View {
        let runs = TrainingDataStore.shared.previousRuns(of: workout)
        if !runs.isEmpty { card(runs) }
    }

    private func card(_ runs: [WorkoutRecord]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(runs.enumerated()), id: \.element.id) { index, run in
                if index > 0 { Divider() }
                NavigationLink { TrainingDetailView(record: run) } label: { row(run) }
                    .buttonStyle(.plain)
            }
        }
        .cardTitle("Previous Times", systemImage: "repeat")
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }

    private func row(_ run: WorkoutRecord) -> some View {
        HStack(spacing: Theme.Spacing.m) {
            Text(run.date.formatted(.dateTime.day().month(.abbreviated)))
                .font(.subheadline.weight(.medium))
            Spacer()
            Text(summary(run))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
            Chevron()
        }
        .padding(.vertical, Theme.Spacing.s)
        .contentShape(.rect)
    }

    private func summary(_ run: WorkoutRecord) -> String {
        var parts: [String] = []
        if run.distanceKm > 0 { parts.append(String(format: "%.1f km", run.distanceKm)) }
        if run.durationMinutes > 0 { parts.append(durationHM(run.durationMinutes)) }
        if let load = run.trainingLoad.label() { parts.append(load) }
        return parts.joined(separator: " · ")
    }
}
