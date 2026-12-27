import Foundation

// MARK: - This week in one sentence
//
// What matters most in the running week, for the dashboard's This Week card, and how each
// of its sessions stands. Whether the week counts is `PlanStreak`'s alone (80 % of its
// goal), so the sentence and the streak never disagree.

nonisolated enum ThisWeek {

    /// A session by its sport.
    struct Session: Equatable, Sendable {
        let date: Date
        let name: String
    }

    enum Message: Equatable, Sendable {
        /// Pinned to 0 in the season plan.
        case rest
        /// The week counts; `next` is still planned.
        case done(next: Session?)
        /// Sports with a goal, nothing done and nothing planned, while the week has room.
        case unplanned([SportFamily])
        /// What is planned is enough.
        case toGo(Int, next: Session)
        /// What is planned is not enough.
        case short
        /// Without a goal and without a plan.
        case empty
    }

    /// `open` are the sessions planned from today on, ascending.
    static func message(week: PlanStreak.Week?, isInReach: Bool, open: [Session], unplanned: [SportFamily]) -> Message {
        if week?.isBreak == true { return .rest }
        if week?.state == .kept { return .done(next: open.first) }
        if !unplanned.isEmpty { return .unplanned(unplanned) }
        let hasGoal = (week?.goal ?? 0) > 0
        if let next = open.first, isInReach || !hasGoal { return .toGo(open.count, next: next) }
        return hasGoal ? .short : .empty
    }

    /// The sports of `week` with a goal and neither anything done nor planned. None once no
    /// free day of the week is left for one of them (`slots`, the planner's sports for the
    /// rest of the week): the sentence offers to plan them.
    @MainActor static func unplanned(_ week: WeekTargets, slots: [SportFamily]) -> [SportFamily] {
        let families = week.visibleFamilies.filter {
            let projection = week.projection(for: $0)
            return week.target(for: $0).tss > 0 && projection.projectedTSS <= 0 && projection.projectedKm <= 0
        }
        return families.contains(where: slots.contains) ? families : []
    }

    // MARK: The week's sessions

    enum State: Equatable, Sendable { case done, open, missed }

    struct Entry: Identifiable {
        let item: ActivityListItem
        let state: State
        var id: String { item.id }
    }

    /// How a session that isn't done stands. Nil, not listed, for a past suggestion of the
    /// watch, which was no commitment; a past race is only waiting for its activity's link.
    static func state(ofOpen day: Date, isSuggestion: Bool, isRace: Bool, today: Date) -> State? {
        if day >= Calendar.current.startOfDay(for: today) { return .open }
        return isSuggestion ? nil : isRace ? .open : .missed
    }
}

// MARK: - Wording

nonisolated extension ThisWeek.Message {
    func text(today: Date = .now) -> String {
        switch self {
        case .rest: "Rest week. Take it easy."
        case .done(nil): "Week done"
        case .done(let next?): "Week done, still planned: \(next.text(today: today))"
        case .unplanned(let sports): "Nothing planned for \(sports.map(\.displayName).formatted(.list(type: .and))) yet"
        case .toGo(1, let next): "1 to go: \(next.text(today: today))"
        case .toGo(let count, let next): "\(count) to go, next: \(next.text(today: today))"
        case .short: "Not enough planned for this week's goal"
        case .empty: "Nothing planned this week"
        }
    }
}

nonisolated extension ThisWeek.Session {
    /// "Swim on Sunday"
    func text(today: Date) -> String {
        let calendar = Calendar.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: today), to: calendar.startOfDay(for: date)).day
        return switch days {
        case 0: "\(name) today"
        case 1: "\(name) tomorrow"
        default: "\(name) on \(date.formatted(.dateTime.weekday(.wide)))"
        }
    }
}
