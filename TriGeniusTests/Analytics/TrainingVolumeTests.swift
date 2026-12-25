import Foundation
import Testing
@testable import TriGenius

// Pins the weekly buckets and the sport share built on them.

@MainActor
private func week() -> [WorkoutRecord] {
    let monday = TrainingVolume.weekStart(of: Date())
    func record(_ id: String, _ sport: String, tss: Double, details: String = "{}") -> WorkoutRecord {
        WorkoutRecord(id: id, source: "test", date: monday, sport: sport, name: id, isCompleted: true,
                      durationMinutes: 60, tss: tss, detailsJSON: details)
    }
    return [
        record("run", "running", tss: 60), record("ride", "cycling", tss: 90),
        // Three recorded sets are 9 points in place of the 20 TSS.
        record("sets", "strength_training", tss: 20,
               details: #"{"strength":{"exercises":[{"exercise_id":"back_squat","sets":[{"reps":5},{"reps":5},{"reps":5}]}]}}"#),
        record("no sets", "strength_training", tss: 35),
    ]
}

@MainActor
@Test func sportShareByTSSSplitsEnduranceAndListsStrengthApart() {
    let share = SportShareModel.make(records: week(), weeks: 2, metric: .tss)
    #expect(share.totals.map(\.sport) == [.bike, .run])
    #expect(share.totals.map(\.value) == [90, 60])
    #expect(share.strength == TrainingLoad(strengthPoints: 9, strengthTSS: 35))
}

@MainActor
@Test func sportShareCountsTheEnduranceFitnessCounts() {
    let records = week()
    var fitness = TrainingLoad()
    for record in records { fitness += record.trainingLoad }
    let share = SportShareModel.make(records: records, weeks: 1, metric: .tss)
    #expect(share.totals.reduce(0) { $0 + $1.value } == fitness.tss)
    #expect(share.strength.strength == fitness.strength)
}

@MainActor
@Test func sportShareByDurationIncludesStrength() {
    let share = SportShareModel.make(records: week(), weeks: 1, metric: .duration)
    #expect(share.totals.first?.sport == .strength)
    #expect(share.totals.first?.value == 2)
    #expect(share.strength == TrainingLoad())
}
