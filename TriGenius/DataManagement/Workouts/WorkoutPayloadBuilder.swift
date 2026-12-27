import Foundation

// MARK: - Workout payload builder
//
// Reconstructs the canonical `workout_data` dict (the shape `WorkoutNormalizer`
// produces and every `WorkoutSyncTarget` consumes) from a stored `WorkoutRecord`
// plan. Shared by the coach's scheduling tools (`get_workouts`, re-pushing edits)
// and `DataSyncCoordinator.reconcileWriteTarget`, so a plan can always be
// re-materialized for any target from the local source of truth.

enum WorkoutPayloadBuilder {
    /// Build `workout_data` from a planned `WorkoutRecord`.
    static func workoutData(from rec: WorkoutRecord) -> [String: Any] {
        var d: [String: Any] = ["name": rec.name, "sport": rec.sport]
        if rec.targetDurationMinutes > 0 { d["duration_minutes"] = Int(rec.targetDurationMinutes.rounded()) }
        if rec.targetDistanceMeters > 0 { d["distance_meters"] = rec.targetDistanceMeters }
        if !rec.notes.isEmpty { d["description"] = rec.notes }
        if let pool = rec.poolLengthMeters, pool > 0 { d["pool_length"] = Int(pool.rounded()) }
        if let steps = parseSteps(rec.stepsJSON), !steps.isEmpty { d["steps"] = steps }
        return d
    }

    /// What a workout repeats as — a template, a copy, "Plan Again": the sets a
    /// strength session actually did, with the rests and auto weights its plan
    /// prescribed, else its plan; nil when it has neither. A lightened one (`Deload`)
    /// repeats as its library template, and without one not at all: its full version
    /// isn't kept. `autoWeights` puts every exercise that can be on auto weight.
    static func templateData(from rec: WorkoutRecord, autoWeights: Bool = false) -> [String: Any]? {
        if rec.deload == .applied {
            guard var data = rec.fullVersion?.workoutData else { return nil }
            data["steps"] = StrengthProgression.autoLoading(data["steps"] as? [[String: Any]] ?? [], all: autoWeights)
            return data
        }
        let performed = (rec.details["strength"] as? [String: Any])?["exercises"] as? [[String: Any]]
        let rows = StrengthSets.rows(performed: performed ?? [])
        let plan = StrengthProgression.autoLoading(parseSteps(rec.stepsJSON) ?? [], all: autoWeights)
        if !rows.isEmpty {
            let steps = StrengthSets.plannedSteps(performed: rows, plan: plan)
            return ["name": rec.name, "sport": EditorSport.strength.rawValue,
                    "steps": StrengthProgression.autoLoading(steps, all: autoWeights)]
        }
        guard rec.isPlanned else { return nil }
        var data = workoutData(from: rec)
        if !plan.isEmpty { data["steps"] = plan }
        return data
    }

    /// `workout_data` as one JSON string — how an undoable chat card
    /// carries the plan it would restore (`ChatCard.PlanUndo`).
    static func workoutDataJSON(_ data: [String: Any]) -> String {
        (try? JSONSerialization.data(withJSONObject: data))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    /// Decode a record's `stepsJSON` into the compact step dictionaries.
    static func parseSteps(_ json: String) -> [[String: Any]]? {
        guard let data = json.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
        return arr
    }

    /// JSON-encode compact step dictionaries for storage in `stepsJSON` — sorted, so that
    /// the same steps are the same string on the next sync.
    static func stepsJSON(_ steps: [[String: Any]]) -> String {
        (try? JSONSerialization.data(withJSONObject: steps, options: .sortedKeys))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }
}

extension PlannedWorkout {
    /// A stored plan as its write target takes it.
    init(_ plan: WorkoutRecord) {
        self.init(workoutData: WorkoutPayloadBuilder.workoutData(from: plan), date: DateFormatter.ymd.string(from: plan.date))
    }
}
