import Testing
@testable import TriGenius

// Pins the strength step's text on the watch (`GarminWorkoutBuilder`): the
// exercise's name, the athlete's note, then any assistance.

@Test func theNoteFollowsTheNameOnEverySet() {
    let step: [String: Any] = ["type": "exercise", "exercise_name": "Pull-up", "exercise_id": "pull_up", "note": "wide grip",
                               "rest_after": "none", "sets": [["reps": 8], ["reps": 8, "weight_kg": -20.0]]]
    let steps = GarminWorkoutBuilder.buildStructuredSteps([step], sport: "strength_training")
    #expect(steps.map { $0["description"] as? String } == ["Pull-up · wide grip", "Pull-up · wide grip · 20 kg assistance"])
}
