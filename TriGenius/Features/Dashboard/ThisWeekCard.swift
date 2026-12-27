import SwiftUI

// MARK: - This week
//
// Where the athlete stands in the running week and what is missing: the streak with the
// squirrel, the rings, one sentence (`ThisWeek.Message`). Nothing else belongs on it: the
// figures behind are on the page it opens (`ThisWeekView`).

struct ThisWeekCard: View {
    let week: WeekTargets?
    let streak: PlanStreak
    let message: ThisWeek.Message
    /// Off, there is no streak and no squirrel.
    let isPlayful: Bool
    /// Opens the coach's sessions for the free days; nil without a coach to ask.
    let onPlan: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            NavigationLink { ThisWeekView() } label: {
                VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                    HStack(spacing: Theme.Spacing.s) {
                        Text(DashboardSection.thisWeek.displayName).font(.headline)
                        Spacer(minLength: 0)
                        if isPlayful { StreakBadge(streak: streak) }
                        Chevron()
                    }
                    if let week, !week.visibleFamilies.isEmpty { rings(week) }
                    if plan == nil { sentence }
                }
                .contentShape(.rect)
            }
            if let plan {
                Button(action: plan) {
                    HStack(spacing: Theme.Spacing.xs) {
                        sentence
                        Chevron()
                    }
                    .foregroundStyle(.tint)
                    .contentShape(.rect)
                }
            }
        }
        .buttonStyle(.plain)
        .contentCard()
    }

    private var plan: (() -> Void)? {
        if case .unplanned = message { onPlan } else { nil }
    }

    private var sentence: some View {
        Text(message.text()).font(.subheadline.weight(.medium)).fixedSize(horizontal: false, vertical: true)
    }

    private func rings(_ week: WeekTargets) -> some View {
        HStack(alignment: .top, spacing: Theme.Spacing.s) {
            ForEach(week.visibleFamilies) { family in
                WeekRing(family: family, goal: week.target(for: family).tss, projection: week.projection(for: family))
                    .frame(maxWidth: .infinity)
            }
        }
    }
}

private struct WeekRing: View {
    let family: SportFamily
    let goal: Double
    let projection: WeeklyProjection

    var body: some View {
        let done = WeeklyAmount(projection.actualTSS, of: family)
        VStack(spacing: Theme.Spacing.xs) {
            VolumeArcs(family: family, done: fraction(projection.actualTSS),
                       credited: fraction(projection.actualTSS + projection.creditedTSS),
                       planned: fraction(projection.projectedTSS + projection.projectedCreditTSS))
            VStack(spacing: 0) {
                Text((family == .strength && projection.isSetsEstimated ? "~" : "") + (goal > 0 ? "\(done.value)" : done.text))
                    .font(.subheadline.weight(.semibold))
                if goal > 0 { Text("/ \(WeeklyAmount(goal, of: family).text)").font(.caption2).foregroundStyle(.secondary) }
            }
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.8)
        }
    }

    private func fraction(_ points: Double) -> Double { goal > 0 ? min(points / goal, 1) : 0 }
}

/// "4 weeks" and the squirrel in its mood.
struct StreakBadge: View {
    let streak: PlanStreak
    var mascotWidth: CGFloat = 50

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            if streak.count > 0 {
                Text("\(streak.count) \(streak.count == 1 ? "week" : "weeks")")
                    .font(.subheadline.weight(.semibold)).monospacedDigit()
                    .foregroundStyle(Theme.Palette.streak)
                    .contentTransition(.numericText(value: Double(streak.count)))
                    .animation(.snappy, value: streak.count)
            }
            StreakMascot(mood: streak.mood, width: mascotWidth)
        }
    }
}
