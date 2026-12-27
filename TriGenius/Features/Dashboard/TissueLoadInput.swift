import Foundation

// MARK: - Tissue Load input (store → model)
//
// Shapes the store's sessions into `TissueSession` doses and runs `TissueLoadModel` —
// the one place the Tissue Load surfaces read the store. A completed session is dosed
// per leg from its scored TL, a strength session from its recorded sets (never its
// HR-derived TL); a plan from its planned TL or its prescribed sets. A strength
// session without sets carries no dose.

extension TissueCardModel.Input {
    /// Nil while Tissue Load is off (`TissueLoad.isShown`).
    @MainActor
    static func live(atpPlan: ATPPlan?, today: Date = Date(), calendar: Calendar = .current,
                     store: TrainingDataStore = .shared) -> (input: Self, chronic: [TissueGroup: [ChronicWeek]]?)? {
        guard TissueLoad.isShown else { return nil }
        let start = calendar.startOfDay(for: today)
        let historyStart = calendar.date(byAdding: .day, value: -TissueConstants.historyDays, to: start) ?? start
        let windowEnd = calendar.date(byAdding: .day, value: TissueMetrics.aheadDays - 1, to: start) ?? start

        let completed = store.activities(since: historyStart).map { record in
            TissueSession(id: record.id, date: record.date, sport: record.family, title: record.name,
                          durationMinutes: Int(record.durationMinutes.rounded()), isPlanned: false,
                          dose: record.tissueDose)
        }
        let planned = store.asExpected(store.openScheduledWorkouts(from: start, to: windowEnd)).map { plan in
            TissueSession(id: plan.id, date: plan.date, sport: plan.family, title: plan.name,
                          durationMinutes: Int(plan.plannedDurationMinutes.rounded()), isPlanned: true,
                          dose: plan.tissueDose)
        }

        let period = atpPlan?.weeks.first { week in
            week.weekStart <= start && start < (calendar.date(byAdding: .day, value: 7, to: week.weekStart) ?? week.weekStart)
        }?.period
        return model(completed + planned, period: period, today: start, calendar: calendar)
    }

    /// The model's output as the card, grid and detail consume it.
    static func model(_ sessions: [TissueSession], period: ATPPeriod?, today: Date,
                      calendar: Calendar = .current) -> (input: Self, chronic: [TissueGroup: [ChronicWeek]]?) {
        let output = TissueLoadModel.run(sessions, today: today, past: TissueMetrics.pastDays,
                                         ahead: TissueMetrics.aheadDays, calendar: calendar)
        let input = Self(forecasts: output.forecasts,
                         conflicts: output.conflicts,
                         planned: output.planned,
                         nextKeySession: output.nextKeySession,
                         previouslyListed: [],
                         period: period,
                         sessionCount: output.sessionCount,
                         drivers: output.drivers,
                         today: calendar.startOfDay(for: today))
        return (input, output.chronic)
    }
}

@MainActor extension WorkoutRecord {
    /// What the session puts on each group: a completed one from what was done, a plan
    /// from what it prescribes. A strength session counts by its sets alone.
    var tissueDose: [TissueGroup: TissueDose] {
        if family == .strength { return TissueSession.strength(tissueSets) }
        return Self.endurance(sport, legs: isCompleted
            ? sportContributions.map { ($0.family, $0.tss) }
            : plannedContributions.map { ($0.family, $0.tss) })
    }

    /// A strength session's muscles come from its exercises, whether Tissue Load is on or
    /// not; what any other session loads comes from the model's doses.
    var tissueImpact: TissueImpact? {
        if family == .strength { return TissueImpact(sets: tissueSets) }
        return TissueLoad.isShown ? TissueImpact(dose: tissueDose) : nil
    }

    private var tissueSets: [StrengthSets.SetRow] { isCompleted ? recordedSets : plannedSets }

    /// The dose of a session's legs. A hike has no `SportFamily` of its own, so the
    /// stored sport key tells it.
    private static func endurance(_ sport: String, legs: [(family: SportFamily, tss: Double)]) -> [TissueGroup: TissueDose] {
        if SportFamily.matches(storedSport: sport, filter: "hiking") {
            return TissueSession.hike(tl: legs.reduce(0) { $0 + $1.tss })
        }
        return legs.reduce(into: [:]) { sum, leg in
            sum.merge(TissueSession.endurance(leg.family, tl: leg.tss), uniquingKeysWith: +)
        }
    }
}
