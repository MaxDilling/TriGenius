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
        Group {
            if wide.isWide, let week, hasRings {
                ViewThatFits(in: .horizontal) {
                    row(week)
                    stack
                }
            } else {
                stack
            }
        }
        .buttonStyle(.plain)
        .contentCard()
    }

    /// The rings under the title, the sentence under them.
    private var stack: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            weekLink {
                VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                    header
                    if let week, hasRings { rings(week) }
                    if plan == nil { sentence }
                }
            }
            if let plan { planButton(plan) }
        }
    }

    /// The sentence and the rings side by side, where the card has the width.
    @ViewBuilder private func row(_ week: WeekTargets) -> some View {
        if let plan {
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                weekLink { header }
                HStack(spacing: Theme.Spacing.l) {
                    besideRings(planButton(plan))
                    weekLink { compactRings(week) }
                }
            }
        } else {
            weekLink {
                VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                    header
                    HStack(spacing: Theme.Spacing.l) {
                        besideRings(sentence)
                        compactRings(week)
                    }
                }
            }
        }
    }

    /// The sentence wraps in the width the rings leave: its ideal width, which decides
    /// whether the row fits, is not that of its single line.
    private func besideRings(_ content: some View) -> some View {
        content.frame(idealWidth: 240, maxWidth: .infinity, alignment: .leading)
    }

    private func weekLink(@ViewBuilder _ label: () -> some View) -> some View {
        NavigationLink { ThisWeekView() } label: { label().contentShape(.rect) }
    }

    private func planButton(_ plan: @escaping () -> Void) -> some View {
        Button(action: plan) {
            HStack(spacing: Theme.Spacing.xs) {
                sentence
                Chevron()
            }
            .foregroundStyle(.tint)
            .contentShape(.rect)
        }
    }

    private var header: some View {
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
                ring(family, in: week).frame(maxWidth: .infinity)
            }
        }
    }

    private func compactRings(_ week: WeekTargets) -> some View {
        HStack(alignment: .top, spacing: Theme.Spacing.xl) {
            ForEach(week.visibleFamilies) { ring($0, in: week).frame(minWidth: 76) }
        }
        .fixedSize()
    }

    private func ring(_ family: SportFamily, in week: WeekTargets) -> some View {
        WeekRing(family: family, goal: week.target(for: family).tss, projection: week.projection(for: family), isWide: wide.isWide)
    }
}

private struct WeekRing: View {
    let family: SportFamily
    let goal: Double
    let projection: WeeklyProjection
    let isWide: Bool

    var body: some View {
        let done = WeeklyAmount(projection.actualTSS, of: family)
        VStack(spacing: isWide ? Theme.Spacing.s + Theme.Spacing.xs : Theme.Spacing.s) {
            VolumeArcs(family: family, done: fraction(projection.actualTSS),
                       credited: fraction(projection.actualTSS + projection.creditedTSS),
                       planned: fraction(projection.projectedTSS + projection.projectedCreditTSS),
                       // Fixed like the ring: a text style is smaller on the Mac.
                       iconFont: isWide ? .system(size: 28) : .title3)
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
