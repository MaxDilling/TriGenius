import Foundation

// MARK: - Workout Feedback Tool Handler
//
// Always-on and source-agnostic. Lets the coach record the athlete's subjective
// post-session feedback (Garmin's "How did you feel?" + perceived-effort prompt)
// against a completed activity, stored as a local override on the activity record
// so get_workouts surfaces it — independent of whether the activity came from
// Garmin or Apple Health. The matching read-side fields (feel / rpe / notes) are
// populated from Garmin directly in GarminService.formatActivityRecord.

@MainActor
final class WorkoutFeedbackToolHandler: CoachToolHandler {

    var definitions: [ToolDefinition] {
        [
            ToolDefinition(
                name: "log_workout_feedback",
                description: "Record the athlete's subjective feedback on a completed activity, mirroring Garmin's post-workout prompt. Pass the activity's `workout_id` from get_workouts (status `completed`). `feel` is a 1–5 scale (1 = very weak, 3 = normal, 5 = very strong), `rpe` is the session perceived effort on a 1–10 scale (Borg CR10), and `note` is an optional free-text comment. Stored locally on the activity and surfaced by get_workouts. `tss` replaces the calculated TSS of the workout with the athlete's own number: pass it ONLY when the athlete states a TSS number for this workout, never your own estimate. Provide at least one of feel / rpe / note / tss.",
                parameters: [
                    "type": "object",
                    "properties": [
                        "workout_id": ["type": "string", "description": "Workout id from get_workouts (status completed)."],
                        "feel": ["type": "integer", "description": "How the session felt, 1–5 (1 very weak … 5 very strong)."],
                        "rpe": ["type": "integer", "description": "Session perceived effort, 1–10 (Borg CR10)."],
                        "note": ["type": "string", "description": "Optional free-text comment on the session."],
                        "tss": ["type": "number", "description": "The TSS the athlete stated for this workout, 0–2000. Not possible for a strength session with recorded sets, which counts in strength points."]
                    ],
                    "required": ["workout_id"]
                ]
            )
        ]
    }

    func execute(name: String, arguments: [String: Any]) async throws -> String {
        guard name == "log_workout_feedback" else { return "Unknown feedback tool: \(name)" }
        guard let id = Coerce.string(arguments["workout_id"]), !id.isEmpty else {
            return "✗ Error: workout_id is required."
        }
        let feel = Coerce.int(arguments["feel"])
        let rpe = Coerce.int(arguments["rpe"])
        let note = (Coerce.string(arguments["note"])?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
        let tss = Coerce.double(arguments["tss"])
        guard feel != nil || rpe != nil || note != nil || tss != nil else {
            return "✗ Error: provide at least one of feel (1–5), rpe (1–10), note, or tss."
        }
        if let feel, !(1...5).contains(feel) { return "✗ Error: feel must be between 1 and 5." }
        if let rpe, !(1...10).contains(rpe) { return "✗ Error: rpe must be between 1 and 10." }
        if let tss, !TrainingDataStore.enteredTSSRange.contains(tss) { return "✗ Error: tss must be between 0 and 2000." }

        let ok = TrainingDataStore.shared.setWorkoutFeedback(activityId: id, feel: feel, rpe: rpe, note: note)
        guard ok else {
            return "✗ No completed activity found for id \(id). List it with get_workouts (status completed) first."
        }
        var saved: [String] = []
        if let tss {
            guard TrainingDataStore.shared.overrideTSS(activityId: id, tss: tss) else {
                return "✗ The TSS was not saved: \(id) is a strength session with recorded sets, which counts in strength points, not TSS. Any feel, rpe or note you passed was saved."
            }
            saved.append("TSS \(tss.formatted(.number.precision(.fractionLength(0...1)).locale(Locale(identifier: "en_US"))))")
        }
        if let feel { saved.append("feel \(feel)/5") }
        if let rpe { saved.append("RPE \(rpe)/10") }
        if note != nil { saved.append("note") }
        return "✓ Saved feedback for \(id): \(saved.joined(separator: ", "))."
    }
}
