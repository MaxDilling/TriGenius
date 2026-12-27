import Foundation

// MARK: - Plan streak
//
// The training weeks in which the athlete reached at least 80 % of the week's goal, counted
// back from today. In points over all sports, so an hour more on the bike makes up for a
// missed run. Weeks rather than days, so a rest day never counts against anyone.
//
// Where a week's goal comes from is `WeeklyTargets.goal`'s; what the store keeps of past
// weeks decides how far back it can judge (docs/analytics.md).

nonisolated struct PlanStreak: Equatable, Sendable {

    struct Week: Equatable, Identifiable, Sendable {
        enum State: Equatable, Sendable {
            /// Enough of the goal reached; the running week gets there before it ends.
            case kept
            /// Not decided yet: the running week, or the last one until its end is synced.
            case open
            case missed
            /// Neither counts nor ends the streak: pinned to 0, or without a goal.
            case paused
        }

        let start: Date
        /// In points; 0 without one.
        let goal: Double
        let done: Double
        /// Pinned to 0 in the season plan.
        let isBreak: Bool
        let state: State
        var id: Date { start }

        /// What makes the week count.
        var needed: Double { goal * PlanStreak.share }
        /// Points still to do until the week counts.
        var missing: Double { max(0, needed - done) }
    }

    /// The part of a week's goal that makes it count.
    static let share = 0.8

    /// Every week from the first one with a goal to the running one.
    let weeks: [Week]
    /// The weeks kept since the last missed one.
    let count: Int
    /// Whether the sessions planned for today and the rest of the week are enough to keep it.
    let isInReach: Bool
    /// Strength is part of the weeks, so their sums are in points; without it they are TSS.
    let hasStrength: Bool

    var unit: String { hasStrength ? "points" : "TSS" }

    /// The running week.
    var current: Week? { weeks.last }

    /// The most weeks kept without a missed one between them, among those starting in `season`.
    func longest(in season: Season) -> Int {
        var run = 0, longest = 0
        for week in weeks where season.contains(week.start) {
            if week.state == .kept { run += 1 } else if week.state == .missed { run = 0 }
            longest = max(longest, run)
        }
        return longest
    }

    /// `goals` and `done` are points by the week's Monday, `breaks` the weeks pinned to 0,
    /// `ahead` the points still planned from today to the week's end, `isSynced` whether
    /// every source was read after the last week ended.
    init(goals: [Date: Double], done: [Date: Double], breaks: Set<Date>, ahead: Double, isSynced: Bool,
         hasStrength: Bool = false, today: Date, calendar: Calendar = .current) {
        func week(_ date: Date, plus weeks: Int = 0) -> Date {
            let start = TrainingVolume.weekStart(of: date, calendar: calendar)
            return calendar.date(byAdding: .weekOfYear, value: weeks, to: start) ?? start
        }
        let running = week(today), last = week(today, plus: -1)
        var weeks: [Week] = []
        var start = min(goals.keys.min() ?? running, running)
        while start <= running {
            let goal = goals[start] ?? 0, points = done[start] ?? 0
            let isBreak = breaks.contains(start)
            let state: Week.State = if isBreak || goal <= 0 { .paused }
                else if points >= goal * Self.share { .kept }
                else if start == running || (start == last && !isSynced) { .open }
                else { .missed }
            weeks.append(Week(start: start, goal: goal, done: points, isBreak: isBreak, state: state))
            start = week(start, plus: 1)
        }
        self.weeks = weeks
        self.hasStrength = hasStrength
        count = weeks.reversed().prefix { $0.state != .missed }.count { $0.state == .kept }
        isInReach = weeks.last.map { $0.missing <= ahead } ?? false
    }
}
