import Foundation

// MARK: - Plan adherence
//
// Planned against done per training week, for the feedback export. What a session is,
// when it is done and which week it belongs to is `PlanStreak`'s; this adds how much of
// the planned time and load the done sessions came to. A measure compares only sessions
// that have it on both sides, so a missing value never reads as zero.

nonisolated struct PlanAdherence: Equatable, Sendable {

    struct Amounts: Equatable, Sendable {
        var minutes = 0.0
        /// Endurance load.
        var tss = 0.0
        /// Apart from `minutes`: a gym plan rarely names its pauses, so its time says little.
        var strengthMinutes = 0.0
        /// Strength by its hard sets.
        var strengthPoints = 0.0

        /// With the name each measure has in the export.
        static var measures: [(key: String, path: WritableKeyPath<Amounts, Double> & Sendable)] {
            [("minutes", \.minutes), ("tss", \.tss), ("strength_minutes", \.strengthMinutes), ("strength_points", \.strengthPoints)]
        }
    }

    struct Session: Sendable {
        let slot: PlanStreak.Session
        let planned: Amounts
        let actual: Amounts
    }

    struct Week: Equatable, Sendable {
        let start: Date
        let planned: Int
        let done: Int
        /// The done sessions, as planned and as they were.
        var plannedAmounts = Amounts()
        var actualAmounts = Amounts()
    }

    /// The weeks with a planned session, oldest first; a week pinned to 0 TSS is a break
    /// and left out.
    let weeks: [Week]

    /// `until` is the day up to which every source was read: an open session from then on
    /// is not missed yet.
    init(_ sessions: [Session], breaks: Set<Date>, until: Date, calendar: Calendar = .current) {
        let until = calendar.startOfDay(for: until)
        let judged = sessions.filter { $0.slot.isDone || $0.slot.day < until }
        let done = Dictionary(grouping: judged.filter(\.slot.isDone)) { TrainingVolume.weekStart(of: $0.slot.day, calendar: calendar) }
        weeks = PlanStreak(judged.map(\.slot), breaks: breaks, isSynced: true, today: until, calendar: calendar).weeks
            .filter { $0.planned > 0 && !$0.isBreak }
            .map { slots in
                var week = Week(start: slots.start, planned: slots.planned, done: slots.done)
                for session in done[slots.start] ?? [] {
                    for (_, measure) in Amounts.measures
                    where session.planned[keyPath: measure] > 0 && session.actual[keyPath: measure] > 0 {
                        week.plannedAmounts[keyPath: measure] += session.planned[keyPath: measure]
                        week.actualAmounts[keyPath: measure] += session.actual[keyPath: measure]
                    }
                }
                return week
            }
    }

    var exportRows: [[String: Any]] {
        weeks.map { week in
            var row: [String: Any] = ["week_start": DateFormatter.ymd.string(from: week.start),
                                      "sessions_planned": week.planned, "sessions_done": week.done]
            for (key, measure) in Amounts.measures
            where week.plannedAmounts[keyPath: measure] > 0 {
                row["done_" + key] = ["planned": week.plannedAmounts[keyPath: measure].rounded(),
                                      "actual": week.actualAmounts[keyPath: measure].rounded()]
            }
            return row
        }
    }
}
