import Foundation
import Testing
@testable import TriGenius

// Pins what the workout editor's draft does to a strength plan: opening and saving
// one changes nothing the athlete didn't, an exercise is chosen with the sets last
// done on it, and what joining or leaving a superset makes of its sets.

private func roundTrip(_ step: [String: Any]) -> NSDictionary { StepDraft(dict: step).dict(swim: false) as NSDictionary }

private func exercise(_ id: String, _ sets: [(reps: Int, kg: Double)]) -> StepDraft {
    StepDraft(dict: ["type": "exercise", "exercise_id": id,
                     "sets": sets.map { ["reps": $0.reps, "weight_kg": $0.kg, "rest_seconds": 90.0] as [String: Any] }])
}

private func history(_ id: String, _ sets: [(reps: Int, kg: Double)]) throws -> StrengthHistory {
    let exercise = try #require(ExerciseLibrary.find(id: id))
    var history = StrengthHistory()
    history.last[exercise.historyKey] = .init(date: .now, sets: sets.map {
        .init(exerciseId: id, exerciseName: exercise.name, reps: $0.reps, weightKg: $0.kg, rest: .timed(seconds: 90))
    })
    return history
}

private func work(_ step: StepDraft?) -> [String] { (step?.sets ?? []).map { "\($0.reps ?? 0)@\(Int($0.weightKg ?? 0))" } }

@Test func aPyramidSurvivesOpenAndSave() {
    let step: [String: Any] = ["type": "exercise", "exercise_id": "back_squat", "exercise_name": "Back squat", "is_time_based": false,
                               "sets": [["reps": 12, "weight_kg": 60.0, "rest_seconds": 90.0],
                                        ["reps": 10, "weight_kg": 70.0, "rest_seconds": 120.0],
                                        ["reps": 8, "weight_kg": 80.0]]]
    #expect(roundTrip(step) == step as NSDictionary)
    #expect(StepDraft(dict: step).listsSets)
}

@Test func anExerciseTheLibraryLacksKeepsGarminsNameAndCategory() {
    let step: [String: Any] = ["type": "exercise", "exercise_name": "ZERCHER_SQUAT", "exercise_category": "SQUAT", "is_time_based": false,
                               "sets": [["reps": 8, "rest_until_lap": true], ["reps": 8]]]
    #expect(roundTrip(step) == step as NSDictionary)
}

@Test func anUnchangedDraftHasTheSameFingerprint() {
    var draft = WorkoutDraft(date: .now, sport: .strength)
    draft.steps = [exercise("back_squat", [(5, 80)])]
    let opened = draft.fingerprint
    #expect(draft.fingerprint == opened)
    draft.steps[0].setValue(82.5, SetField(step: draft.steps[0].id, kind: .weight))
    #expect(draft.fingerprint != opened)
}

@Test func aChosenExerciseTakesTheSetsLastDoneRepsAndWeightTogether() throws {
    let choice = ExerciseChoice.library(try #require(ExerciseLibrary.find(id: "back_squat")))
    let step = StepDraft.exercise(choice, history: try history("back_squat", [(12, 40), (5, 80), (5, 82)]))
    #expect(work(step) == ["12@40", "5@80", "5@82"])
}

@Test func anExerciseNeverDoneStartsAtThreeTimesTen() throws {
    let choice = ExerciseChoice.library(try #require(ExerciseLibrary.find(id: "back_squat")))
    #expect(work(StepDraft.exercise(choice, history: StrengthHistory())) == ["10@0", "10@0", "10@0"])
}

@Test func aValueTypedForAllSetsLeavesTheOtherValuesVaried() {
    var step = exercise("back_squat", [(12, 60), (8, 80)])
    step.setValue(70, SetField(step: step.id, kind: .weight))
    #expect(work(step) == ["12@70", "8@70"])
    step.setValue(6, SetField(step: step.id, set: 1, kind: .reps))
    #expect(work(step) == ["12@70", "6@70"])
}

@Test func aCountTypedDigitByDigitKeepsTheOtherSetsRests() {
    var step = exercise("back_squat", [(8, 60), (8, 60), (8, 60), (8, 60)])
    step.sets[1].rest = .timed(seconds: 180)
    let opened = step, sets = SetField(step: step.id, kind: .sets)
    step.type(1, sets, over: opened)
    #expect(step.setCount == 1)
    step.type(12, sets, over: opened)
    #expect(step.setCount == 12)
    #expect(step.sets.prefix(3).map(\.rest) == [.timed(seconds: 90), .timed(seconds: 180), .timed(seconds: 90)])
    step.type(nil, sets, over: opened)
    #expect(step.sets.map(\.rest) == opened.sets.map(\.rest))
}

@Test func aHoldsTimeReadsAsTypedOnANumberPad() {
    #expect(SetField.Kind.time.parse("45") == .some(45))
    #expect(SetField.Kind.time.parse("130") == .some(90))
    #expect(SetField.Kind.time.parse("1:30") == .some(90))
    #expect(SetField.Kind.weight.parse("62,5") == .some(62.5))
    #expect(SetField.Kind.weight.parse("") == .some(nil))
    #expect(SetField.Kind.weight.parse("-") == nil)
}

@Test func aNoteSurvivesTheEditorAndLeavesWithItsExercise() throws {
    var step = StepDraft(dict: ["type": "exercise", "exercise_id": "back_squat", "note": "belt ", "sets": [["reps": 5]]])
    #expect(step.dict(swim: false)["note"] as? String == "belt")
    #expect(exercise("back_squat", [(5, 80)]).dict(swim: false)["note"] == nil)

    var past = try history("bench_press", [(8, 50)])
    let press = try #require(ExerciseLibrary.find(id: "bench_press"))
    step.choose(.library(press), history: past)
    #expect(step.note.isEmpty)
    past.last[press.historyKey] = .init(date: .now, sets: [.init(exerciseId: "bench_press", reps: 8, note: "narrow grip")])
    step.choose(.library(press), history: past)
    #expect(step.note == "narrow grip")
}

// MARK: Supersets

@Test func aSupersetHasOneSetARoundAndGivesThemBack() {
    let squat = exercise("back_squat", [(12, 40), (5, 80), (5, 80)]), press = exercise("bench_press", [(8, 50), (8, 50), (8, 50)])
    var steps = [squat, press]
    steps.group(squat.id, with: 1)
    #expect(steps.count == 1)
    #expect(steps[0].repeatCount == 3)
    #expect(steps[0].children.map(work) == [["5@80"], ["8@50"]])

    steps.ungroup(steps[0].id)
    #expect(steps.map(work) == [["5@80", "5@80", "5@80"], ["8@50", "8@50", "8@50"]])
}

@Test func aSupersetLeftWithOneMemberIsThatExerciseAgain() {
    let members = [exercise("back_squat", [(5, 80), (5, 80)]), exercise("bench_press", [(8, 50), (8, 50)])]
    var steps = [StepDraft.superset(members)]
    steps.delete(members[0].id)
    #expect(steps.map(\.id) == [members[1].id])
    #expect(work(steps.first) == ["8@50", "8@50"])
}

@Test func anExerciseMovesIntoAndOutOfASuperset() {
    let squat = exercise("back_squat", [(5, 80), (5, 80)])
    let members = [exercise("bench_press", [(8, 50), (8, 50)]), exercise("seated_cable_row", [(10, 45), (10, 45)])]
    let superset = StepDraft.superset(members)
    var steps = [squat, superset]

    steps.move(squat.id, to: .superset(superset.id), before: members[1].id)
    #expect(steps.map(\.id) == [superset.id])
    #expect(steps[0].children.map(\.id) == [members[0].id, squat.id, members[1].id])

    steps.move(squat.id, to: .top(after: superset.id))
    #expect(steps.map(\.id) == [superset.id, squat.id])
    #expect(work(steps.last) == ["5@80", "5@80"])
}
