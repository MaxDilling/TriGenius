import SwiftUI

// MARK: - Muscle volume detail
//
// This week's hard sets for all 17 muscles against the four-week average, and the
// push : pull balance.

struct MuscleVolumeDetailView: View {
    let volume: MuscleVolume

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                if !volume.balance.isEmpty || !volume.averageBalance.isEmpty {
                    PushPullBalance(volume: volume).contentCard()
                }
                VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                    MuscleVolumeChart(volume: volume)
                    if volume.unassignedSets > 0 {
                        Text("\(volume.unassignedSets) more hard \(volume.unassignedSets == 1 ? "set has" : "sets have") no known muscle. Name the exercise in the workout to count \(volume.unassignedSets == 1 ? "it" : "them").")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .contentCard()
                SectionHeading("About sets per muscle")
                Text("""
                    Each hard set counts as one for the muscles that do the main work and as half for those that assist, as Garmin's exercise catalog names them. Warm-ups and stretches don't count. A set works several muscles, so the rows add up to more than the sets you did.

                    The mark is your own average of the four full weeks before this one. It says what you are used to, not what you should do. This week is still running, so early in the week the bars are short.

                    Push : pull compares whole sets: presses, dips and raises against rows, pull-ups, curls and reverse flyes. Legs and core count for neither. Swimming already pulls a lot, which this doesn't see.

                    This is training volume\(TissueLoad.isShown ? ". When a muscle is ready again is what Tissue Load shows." : ", not when a muscle is ready again.")
                    """)
                    .font(.subheadline).foregroundStyle(.secondary)
                    .contentCard()
            }
            .padding(Theme.Spacing.l)
        }
        .background(Color.appBackground)
        .navigationTitle(StatCard.muscleVolume.title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}
