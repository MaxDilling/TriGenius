import SwiftUI

// MARK: - Strength joins the season plan
//
// The one offer to an athlete who trains strength without a share of the week: how much of
// it strength should get, what that does to the plan's own numbers, one tap. On the season
// plan's page, where it can be put away, and in Settings → Sports & Targets, where it stays.

struct StrengthInPlanCard: View {
    static let dismissedKey = "strength_in_plan_dismissed"

    var onDismiss: (() -> Void)?

    @EnvironmentObject private var memory: CoachMemory
    @State private var share: Double
    private let params: ATPParams?
    private let goal: Double?

    init(onDismiss: (() -> Void)? = nil) {
        self.onDismiss = onDismiss
        let store = TrainingDataStore.shared, today = Date.now
        let structure = store.coachWeeklyStructure()
        let since = Calendar.current.date(byAdding: .day, value: -StrengthInPlan.proposalDays, to: today) ?? today
        _share = State(initialValue: StrengthInPlan.proposedShare(store.dailyLoad(from: since, to: today),
                                                                  enduranceSports: Self.enduranceSports(structure)))
        params = store.atpParams()
        let start = Calendar.current.startOfDay(for: today)
        goal = params?.methodology == .targetCTL ? store.atpEvents().first { $0.date >= start && $0.targetCTL != nil }?.targetCTL : nil
    }

    private static func enduranceSports(_ structure: WeeklyStructure) -> Int { SportFamily.triathlon.filter(structure.trains).count }
    private var enduranceSports: Int { Self.enduranceSports(memory.weeklyStructure) }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            Label(params == nil ? "Strength can have a weekly goal" : "Your season plan can now include strength",
                  systemImage: SportFamily.strength.icon)
                .font(.headline)
            if enduranceSports > 0 {
                VStack(spacing: Theme.Spacing.xs) {
                    HStack {
                        Text("Strength's share of your week")
                        Spacer()
                        Text(share, format: .percent.precision(.fractionLength(0)))
                            .fontWeight(.semibold).monospacedDigit()
                    }
                    .font(.subheadline)
                    Slider(value: $share, in: StrengthInPlan.range(enduranceSports: enduranceSports), step: StrengthInPlan.step)
                }
            }
            Text(effect).font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Theme.Spacing.l) {
                Button("Include strength") { withAnimation { memory.includeStrength(share: share) } }
                    .buttonStyle(.borderedProminent)
                if let onDismiss { Button("Not now", action: onDismiss).buttonStyle(.borderless) }
            }
        }
    }

    /// What the tap changes, in the plan's own numbers.
    private var effect: String {
        guard let params else {
            return enduranceSports > 0
                ? "Your weekly hours stay the same and are split over all your sports, so your endurance goals get smaller. Strength's goal counts hard sets."
                : "Your weekly hours become a goal in hard sets."
        }
        guard enduranceSports > 0 else { return "Your plan keeps its numbers and is reached with strength. Its weekly goal counts hard sets." }
        let scale = StrengthInPlan.scale(share: share)
        let ramp = StrengthInPlan.rampLimit(params.maxRampRate, share: share)
        let limit = ramp == params.maxRampRate ? "" : ", max ramp \(params.maxRampRate.formatted()) → \(ramp.formatted()) a week"
        let change: String, week: Double
        if let goal {
            (change, week) = ("Fitness goal \(Int(goal.rounded())) → \(Int(scale(goal)))", scale(goal) * 7)
        } else if params.methodology == .weeklyTSS {
            (change, week) = ("Average week \(Int(params.weeklyAverageTSS.rounded())) → \(Int(scale(params.weeklyAverageTSS))) points",
                              scale(params.weeklyAverageTSS))
        } else {
            return "The plan's goals grow by what strength adds\(limit). Endurance stays about the same. Strength's weekly goal counts hard sets."
        }
        return "\(change)\(limit). Endurance stays about the same. Strength is about \(StrengthPoints.sets(week * share)) hard sets in such a week."
    }
}
