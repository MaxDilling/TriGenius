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

    private var wide = WideLayout()

    init(week: WeekTargets?, streak: PlanStreak, message: ThisWeek.Message, isPlayful: Bool, onPlan: (() -> Void)?) {
        self.week = week
        self.streak = streak
        self.message = message
        self.isPlayful = isPlayful
        self.onPlan = onPlan
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            NavigationLink { ThisWeekView() } label: {
                VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                    HStack(spacing: Theme.Spacing.s) {
                        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s) {
                            Text(DashboardSection.thisWeek.displayName).font(.headline)
                            if hasRings { Text("Training Points").font(.subheadline).foregroundStyle(.secondary) }
                        }
                        .lineLimit(1)
                        Spacer(minLength: 0)
                        if isPlayful { StreakCount(streak: streak) }
                        Chevron()
                    }
                    .padding(.top, -Theme.Spacing.titleTuck)
                    if let week, hasRings { rings(week) }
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

    private var hasRings: Bool { week?.visibleFamilies.isEmpty == false }

    private var plan: (() -> Void)? {
        if case .unplanned = message { onPlan } else { nil }
    }

    private var sentence: some View {
        HStack(spacing: wide.isWide ? Theme.Spacing.m : Theme.Spacing.s) {
            if isPlayful { StreakMascot(mood: streak.mood(), width: wide.isWide ? 84 : 50, facesLeft: false) }
            Text(message.text()).font((wide.isWide ? Font.body : .subheadline).weight(.medium)).fixedSize(horizontal: false, vertical: true)
        }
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
        VStack(spacing: Theme.Spacing.s) {
            VolumeArcs(family: family, done: fraction(projection.actualTSS),
                       credited: fraction(projection.actualTSS + projection.creditedTSS),
                       planned: fraction(projection.projectedTSS + projection.projectedCreditTSS))
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text((family == .strength && projection.isSetsEstimated ? "~" : "") + "\(done.value)").fontWeight(.semibold)
                if goal > 0 { Text("/\(WeeklyAmount(goal, of: family).value)").foregroundStyle(.secondary) }
                // The card's title names the points; strength counts in sets.
                if family == .strength { Text(" \(done.unit)").font(.caption2).foregroundStyle(.secondary) }
            }
            .font(.subheadline)
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.8)
        }
    }

    private func fraction(_ points: Double) -> Double { goal > 0 ? min(points / goal, 1) : 0 }
}

/// "4 weeks", nothing before the first one.
struct StreakCount: View {
    let streak: PlanStreak

    var body: some View {
        if streak.count > 0 {
            Text("\(streak.count) \(streak.count == 1 ? "week" : "weeks")")
                .font(.subheadline.weight(.semibold)).monospacedDigit().lineLimit(1)
                .foregroundStyle(Theme.Palette.streak)
                .contentTransition(.numericText(value: Double(streak.count)))
                .animation(.snappy, value: streak.count)
        }
    }
}
