import Foundation

// MARK: - Plan adherence
//
// Planned against done per training week, for the feedback export: how many of the planned
// sessions were done, and how much of their planned time and load they came to. A session
// belongs to the week it is planned for, whenever it was done. A measure compares only
// sessions that have it on both sides, so a missing value never reads as zero.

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
        /// The day it is planned for.
        let day: Date
        let isDone: Bool
        let planned: Amounts
        let actual: Amounts

        /// Nil for a plan that is no commitment: a provider's adaptive suggestion is
        /// re-planned daily around the athlete. A race counts once its activity is linked;
        /// until then nobody knows whether it was raced, because only the athlete links it.
        init?(day: Date, isDone: Bool, isSuggestion: Bool = false, isRace: Bool = false,
              planned: Amounts = .init(), actual: Amounts = .init()) {
            guard !isSuggestion, isDone || !isRace else { return nil }
            self.day = day
            self.isDone = isDone
            self.planned = planned
            self.actual = actual
        }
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
        func weekStart(_ date: Date) -> Date { TrainingVolume.weekStart(of: date, calendar: calendar) }
        let judged = sessions.filter { ($0.isDone || $0.day < until) && weekStart($0.day) <= weekStart(until) }
        weeks = Dictionary(grouping: judged) { weekStart($0.day) }
            .filter { !breaks.contains($0.key) }
            .sorted { $0.key < $1.key }
            .map { start, sessions in
                let done = sessions.filter(\.isDone)
                var week = Week(start: start, planned: sessions.count, done: done.count)
                for session in done {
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
