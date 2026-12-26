import Foundation
import Testing
@testable import TriGenius

/// `WorkoutNormalizer.content`: a plan counts as its template's until the athlete
/// changes it, whatever normalizing and storing it did to the dict.
@MainActor
struct WorkoutContentTests {
    private func content(ofPlanFrom template: [String: Any], _ edit: (WorkoutRecord) -> Void = { _ in }) -> NSDictionary {
        let data = WorkoutNormalizer.normalize(template, thresholds: thresholds).workoutData
        let plan = WorkoutRecord(
            id: "local:1", source: "local", date: .now, sport: data["sport"] as? String ?? "", name: data["name"] as? String ?? "",
            isPlanned: true, targetDurationMinutes: Coerce.double(data["duration_minutes"]) ?? 0,
            stepsJSON: WorkoutPayloadBuilder.stepsJSON(data["steps"] as? [[String: Any]] ?? []), notes: data["description"] as? String ?? "",
            poolLengthMeters: Coerce.double(data["pool_length"]))
        edit(plan)
        return WorkoutNormalizer.content(WorkoutPayloadBuilder.workoutData(from: plan))
    }

    private var thresholds: PerformanceSnapshot {
        var snapshot = PerformanceSnapshot()
        snapshot.lactateThrPaceSeconds = 300
        return snapshot
    }

    private func stored(_ raw: [String: Any]) -> [String: Any] {
        WorkoutPayloadBuilder.workoutDataJSON(WorkoutNormalizer.normalize(raw).workoutData).jsonObject ?? [:]
    }

    private let run: [String: Any] = [
        "name": "Tempo", "sport": "running", "duration_minutes": 45,
        "steps": [["type": "warmup", "duration_seconds": 600],
                  ["type": "repeat", "repeat_count": 3, "repeat_steps": [
                    ["type": "interval", "duration_seconds": 480, "target_type": "pace", "target_percent": 100],
                    ["type": "recovery", "duration_seconds": 120]]]],
    ]
    private let gym: [String: Any] = [
        "sport": "strength",
        "steps": [["type": "exercise", "exercise_id": "back_squat", "load": "auto", "sets": [["reps": 5, "weight_kg": 80, "rest_seconds": 120]]]],
    ]

    @Test func aPlanMadeFromATemplateHasItsContent() {
        for template in [stored(run), stored(gym), stored(["sport": "running", "duration_minutes": 45]),
                         stored(["sport": "swimming", "duration_minutes": 45, "pool_length": 25])] {
            #expect(content(ofPlanFrom: template) == WorkoutNormalizer.content(template))
        }
    }

    @Test func aNewAutomaticWeightIsNoChange() {
        let template = stored(gym)
        #expect(content(ofPlanFrom: template) { $0.stepsJSON = $0.stepsJSON.replacingOccurrences(of: "80", with: "85") } == WorkoutNormalizer.content(template))
    }

    @Test func anEditedPlanDiffers() {
        let template = stored(run)
        #expect(content(ofPlanFrom: template) { $0.notes = "Easy today" } != WorkoutNormalizer.content(template))
        #expect(content(ofPlanFrom: template) { $0.stepsJSON = $0.stepsJSON.replacingOccurrences(of: "480", with: "360") } != WorkoutNormalizer.content(template))
        let swim = stored(["sport": "swimming", "duration_minutes": 45, "pool_length": 25])
        #expect(content(ofPlanFrom: swim) { $0.poolLengthMeters = 50 } != WorkoutNormalizer.content(swim))
    }
}
