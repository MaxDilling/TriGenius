import Foundation

// MARK: - Plan streak
//
// The training weeks in which the athlete did what they had planned, counted back from
// today. Weeks rather than days, so a rest day never counts against anyone. A session
// belongs to the week it is planned for, whenever it was done.

nonisolated struct PlanStreak: Equatable, Sendable {

    struct Session: Equatable, Sendable {
        /// The day it is planned for.
        let day: Date
        let isDone: Bool

        /// Nil for a plan that is no commitment: a provider's adaptive suggestion is
        /// re-planned daily around the athlete. A race counts once its activity is linked;
        /// until then nobody knows whether it was raced, because only the athlete links it.
        init?(day: Date, isDone: Bool, isSuggestion: Bool = false, isRace: Bool = false) {
            guard !isSuggestion, isDone || !isRace else { return nil }
            self.day = day
            self.isDone = isDone
        }
    }

    struct Week: Equatable, Identifiable, Sendable {
        enum State: Equatable, Sendable {
            /// Enough of the plan done; the running week gets there before it ends.
            case kept
            /// Not decided yet: the running week, or the last one until its end is synced.
            case open
            case missed
            /// Neither counts nor ends the streak: pinned to 0 TSS, or nothing planned.
            case paused
        }

        let start: Date
        let planned: Int
        let done: Int
        /// Pinned to 0 TSS in the season plan.
        let isBreak: Bool
        let state: State
        var id: Date { start }

        /// Sessions still to do until the week counts.
        var missing: Int { max(0, PlanStreak.needed(of: planned) - done) }
    }

    /// Every week from the first planned one to the running one.
    let weeks: [Week]
    /// The weeks kept since the last missed one.
    let count: Int
    /// Whether today and the rest of the week hold enough open sessions to keep it.
    let isInReach: Bool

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

    /// At least 80 % of the planned sessions, in whole sessions.
    static func needed(of planned: Int) -> Int { (planned * 4 + 4) / 5 }

    /// `breaks` are the weeks pinned to 0 TSS, `isSynced` whether every source was read
    /// after the last week ended.
    init(_ sessions: [Session], breaks: Set<Date>, isSynced: Bool, today: Date, calendar: Calendar = .current) {
        func week(_ date: Date, plus weeks: Int = 0) -> Date {
            let start = TrainingVolume.weekStart(of: date, calendar: calendar)
            return calendar.date(byAdding: .weekOfYear, value: weeks, to: start) ?? start
        }
        let running = week(today), last = week(today, plus: -1)
        let byWeek = Dictionary(grouping: sessions) { week($0.day) }
        var weeks: [Week] = []
        var start = min(byWeek.keys.min() ?? running, running)
        while start <= running {
            let planned = byWeek[start] ?? []
            let done = planned.count(where: \.isDone)
            let isBreak = breaks.contains(start)
            let state: Week.State = if isBreak || planned.isEmpty { .paused }
                else if done >= Self.needed(of: planned.count) { .kept }
                else if start == running || (start == last && !isSynced) { .open }
                else { .missed }
            weeks.append(Week(start: start, planned: planned.count, done: done, isBreak: isBreak, state: state))
            start = week(start, plus: 1)
        }
        self.weeks = weeks
        count = weeks.reversed().prefix { $0.state != .missed }.count { $0.state == .kept }
        let today = calendar.startOfDay(for: today)
        let ahead = (byWeek[running] ?? []).count { !$0.isDone && $0.day >= today }
        isInReach = weeks.last.map { $0.missing <= ahead } ?? false
    }
}
