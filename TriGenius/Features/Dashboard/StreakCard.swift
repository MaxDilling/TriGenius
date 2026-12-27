import SwiftUI

// MARK: - Weeks on plan
//
// The streak (`PlanStreak`) as a dashboard card and its page. The tone never scolds: a
// week that didn't work out is an empty circle, never a sentence.

struct StreakCard: View {
    let streak: PlanStreak
    /// As many weeks as fit the card, up to these.
    private static let shownWeeks = 12

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            CardHeader(title: DashboardSection.streak.displayName, color: Theme.Palette.streak)
            HStack(spacing: Theme.Spacing.m) {
                StreakReadout(streak: streak)
                Spacer(minLength: 0)
                StreakMascot(mood: streak.mood)
            }
            WeekStrip(weeks: streak.weeks.suffix(Self.shownWeeks))
        }
        .contentCard()
        .contentShape(.rect)
    }
}

/// The count over what the running week still needs.
private struct StreakReadout: View {
    let streak: PlanStreak

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if streak.count > 0 {
                HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.xs) {
                    Text(streak.count, format: .number)
                        .font(.title.bold()).monospacedDigit()
                        .contentTransition(.numericText(value: Double(streak.count)))
                    Text(streak.count == 1 ? "week" : "weeks").font(.headline).foregroundStyle(.secondary)
                }
            }
            Text(streak.thisWeek).font(.subheadline).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .animation(.snappy, value: streak.count)
    }
}

/// The latest weeks as circles, oldest first, as many as fit.
private struct WeekStrip: View {
    let weeks: ArraySlice<PlanStreak.Week>
    private static let cell: CGFloat = 44

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(weeks.suffix(12))
            row(weeks.suffix(9))
            row(weeks.suffix(7))
            row(weeks.suffix(5))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ weeks: ArraySlice<PlanStreak.Week>) -> some View {
        HStack(spacing: 0) {
            ForEach(weeks) { week in
                VStack(spacing: Theme.Spacing.xs) {
                    WeekMark(week: week)
                    Text(week.start, format: .dateTime.day().month(.abbreviated))
                        .font(.caption2).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                }
                .frame(minWidth: Self.cell, maxWidth: .infinity)
            }
        }
    }
}

/// One week: a full circle once it is kept, before that a ring filling up to what it needs.
private struct WeekMark: View {
    let week: PlanStreak.Week
    var size: CGFloat = 28

    var body: some View {
        ZStack {
            switch week.state {
            case .kept:
                Circle().fill(Theme.Palette.streak)
                Image(systemName: "checkmark").foregroundStyle(.white)
            case .open:
                ring
                Circle().inset(by: 1.5)
                    .trim(from: 0, to: week.needed > 0 ? min(week.done / week.needed, 1) : 0)
                    .stroke(Theme.Palette.streak, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            case .missed:
                ring
            case .paused:
                Image(systemName: week.isBreak ? "pause.fill" : "minus").foregroundStyle(.secondary)
            }
        }
        .font(.footnote.weight(.bold))
        .frame(width: size, height: size)
        .animation(.snappy, value: week)
    }

    private var ring: some View { Circle().strokeBorder(Color.appTertiaryBackground, lineWidth: 3) }
}

// MARK: - Wording

extension PlanStreak {
    /// What the running week holds and, while it is in reach, what it still needs.
    var thisWeek: String {
        guard let week = current else { return "" }
        let done = "\(Int(week.done.rounded())) of \(Int(week.goal.rounded())) points"
        switch week.state {
        case .paused where count == 0:
            return week.isBreak ? "This week is a break." : "Plan your sessions, and this week can start your streak."
        case .paused:
            return week.isBreak ? "This week is a break. Your streak waits for you."
                : "No goal this week. Your streak waits for you."
        case .kept:
            return "This week counts: \(done)."
        case .open where isInReach:
            return "\(done) this week, \(Int(week.missing.rounded(.up))) to go."
        case .open, .missed:
            return "\(done) this week."
        }
    }
}

// MARK: - Detail

struct StreakDetailView: View {
    let streak: PlanStreak

    var body: some View {
        // A week without a goal has nothing to tell, except the running one.
        let weeks = streak.weeks.reversed().filter { $0.goal > 0 || $0.isBreak || $0 == streak.current }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Theme.Spacing.l) {
                StreakReadout(streak: streak)
                LazyVStack(spacing: 0) {
                    ForEach(weeks) { week in
                        if week != weeks.first { Divider().padding(.leading, 60) }
                        row(week)
                    }
                }
                .contentCard(padding: 0)
                SectionHeading("About weeks on plan")
                Text("""
                    A week counts when you reach at least 80 % of its goal in points. All your training adds up, whatever the sport: a TSS is a point, a hard set of strength is three. A longer ride makes up for a missed run.

                    The goal is your season plan's for the week, or comes from your weekly hours when there is no plan. Planning more than that raises it. A recovery week has a smaller goal, so an easy week counts like any other, and rest days never cost you anything.

                    Weeks before your season plan are measured by the weekly hours you have set now. A week pinned to 0 in the season plan, for an illness or a holiday, pauses the streak. So does a week without a season plan, weekly hours or planned sessions.

                    Suggestions from Garmin Coach don't raise the goal, because they change every day.
                    """)
                    .font(.subheadline).foregroundStyle(.secondary)
                    .contentCard()
            }
            .padding(Theme.Spacing.l)
        }
        .background(Color.appBackground)
        .navigationTitle(DashboardSection.streak.displayName)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func row(_ week: PlanStreak.Week) -> some View {
        HStack(spacing: Theme.Spacing.l) {
            WeekMark(week: week)
            Text(week == streak.current ? "This week" : Self.range(week.start)).font(.subheadline.weight(.medium))
            Spacer(minLength: Theme.Spacing.s)
            Text(week.isBreak ? "Break" : week.goal == 0 ? "No goal" : "\(Int(week.done.rounded())) of \(Int(week.goal.rounded()))")
                .font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
        }
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.vertical, Theme.Spacing.m)
    }

    private static func range(_ start: Date) -> String {
        let end = Calendar.current.date(byAdding: .day, value: 6, to: start) ?? start
        let days = Date.IntervalFormatStyle.interval.day().month(.abbreviated)
        let isThisYear = Calendar.current.isDate(end, equalTo: .now, toGranularity: .year)
        return (start..<end).formatted(isThisYear ? days : days.year())
    }
}
