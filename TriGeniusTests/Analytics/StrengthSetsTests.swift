import Testing
@testable import TriGenius

// Pins `Analytics/StrengthSets.swift`: a plan's structure as the set table shows
// it, and a recorded session paired set by set with its plan — which sets come
// back flagged (Tissue Load handoff D6), which prescribed sets were never done.

private func plannedExercise(_ id: String, reps: [Int], rest: Double = 90) -> [String: Any] {
    ["type": "exercise", "exercise_id": id,
     "sets": reps.map { ["reps": $0, "rest_seconds": rest] as [String: Any] }]
}

private func performedExercise(_ key: String, reps: [Int?]) -> [String: Any] {
    ["exercise_name": key, "exercise_category": "X",
     "sets": reps.map { r -> [String: Any] in r.map { ["reps": $0] } ?? [:] }]
}

private func compare(_ planned: [[String: Any]], _ performed: [[String: Any]]) -> [StrengthSets.Line] {
    StrengthSets.comparison(planned: planned, performed: StrengthSets.rows(performed: performed))
}

@Test func aPlannedExerciseRestsBetweenItsSetsOnly() {
    let blocks = StrengthSets.blocks(planned: [plannedExercise("back_squat", reps: [10, 10, 10])])
    #expect(blocks[0].items[0].lines.map { $0.set?.restSeconds } == [90, 90, nil])
}

@Test func aCircuitStaysOneBlockWithItsRoundsAndRoundRest() {
    let circuit: [String: Any] = ["type": "repeat", "repeat_count": 4, "rest_between_rounds_seconds": 60,
                                  "repeat_steps": [plannedExercise("push_up", reps: [12]),
                                                   plannedExercise("russian_twist", reps: [20])]]
    let blocks = StrengthSets.blocks(planned: [circuit])
    #expect(blocks.count == 1)
    #expect(blocks[0].rounds == 4)
    #expect(blocks[0].roundRestSeconds == 60)
    #expect(blocks[0].items.count == 2)
}

@Test func aRestStepBetweenExercisesIsItsOwnItemAndReplacesTheRestAfter() {
    let rest: [String: Any] = ["type": "rest", "end_condition": "time", "duration_seconds": 120]
    let blocks = StrengthSets.blocks(planned: [plannedExercise("back_squat", reps: [10]), rest,
                                              plannedExercise("push_up", reps: [10])])
    #expect(blocks.map { $0.items.count } == [1, 1, 2])
    #expect(blocks[1].items[0] == .rest(.timed(seconds: 120)))
}

@Test func anExerciseRestsUntilLapAfterItsLastSetUnlessToldOtherwise() {
    var timed = plannedExercise("push_up", reps: [10])
    timed["rest_after"] = "timed"
    timed["rest_after_seconds"] = 90
    var superset = plannedExercise("russian_twist", reps: [20])
    superset["rest_after"] = "none"
    let steps = [plannedExercise("back_squat", reps: [5]), timed, superset]
    #expect(steps.indices.map { StrengthSets.restAfter(steps, at: $0) } == [.lapButton, .timed(seconds: 90), nil])
}

@Test func everyExerciseStepCountsOnceACircuitsMembersIncluded() {
    let circuit: [String: Any] = ["type": "repeat", "repeat_count": 3,
                                  "repeat_steps": [plannedExercise("push_up", reps: [12]),
                                                   plannedExercise("russian_twist", reps: [20])]]
    #expect(StrengthSets.exerciseCount([plannedExercise("back_squat", reps: [5]), circuit,
                                        plannedExercise("back_squat", reps: [5])]) == 4)
}

@Test func aRestStepFoldsIntoTheExerciseBeforeIt() {
    let rest: [String: Any] = ["type": "rest", "end_condition": "fixed_rest", "duration_seconds": 120]
    let lap: [String: Any] = ["type": "rest", "end_condition": "lap_button"]
    var timed = plannedExercise("push_up", reps: [10])
    timed["rest_after"] = "timed"
    timed["rest_after_seconds"] = 60
    let folded = StrengthSets.foldingRests([rest, plannedExercise("back_squat", reps: [5]), rest, timed, lap])
    #expect(folded.map { $0["type"] as? String } == ["rest", "exercise", "exercise"])
    #expect(StrengthSets.restAfter(folded, at: 1) == .timed(seconds: 120))
    #expect(StrengthSets.restAfter(folded, at: 2) == .lapButton)
}

@Test func aRecordedSessionBecomesOneStepPerExerciseRun() {
    let rows = StrengthSets.rows(performed: [
        ["exercise_id": "back_squat", "sets": [["reps": 5, "weight_kg": 60, "rest_seconds": 97],
                                               ["reps": 4, "weight_kg": 60]]],
        ["exercise_name": "Nordic curl", "sets": [["duration_seconds": 31.6]]],
    ])
    let steps = StrengthSets.plannedSteps(performed: rows)
    #expect(steps.map { $0["exercise_id"] as? String } == ["back_squat", nil])
    #expect(steps[1]["exercise_name"] as? String == "Nordic curl")
    #expect(steps[1]["is_time_based"] as? Bool == true)
    #expect(StrengthSets.plannedSets(steps).map { $0.reps } == [5, 4, nil])
    #expect(StrengthSets.plannedSets(steps).map { $0.seconds } == [nil, nil, 32])
    #expect(StrengthSets.plannedSets(steps).map { $0.restSeconds } == [90, nil, nil])
}

@Test func aRepeatedSessionTakesItsRestsFromThePlan() {
    var squat = plannedExercise("back_squat", reps: [8, 8, 8], rest: 60)
    squat["rest_after"] = "timed"
    squat["rest_after_seconds"] = 120
    // The first rest skipped, a fourth set added.
    let rows = StrengthSets.rows(performed: [
        ["exercise_id": "back_squat", "sets": [3.0, 58, 61, 200].map { ["reps": 7, "rest_seconds": $0] as [String: Any] }],
    ])
    let steps = StrengthSets.plannedSteps(performed: rows, plan: [squat])
    #expect(StrengthSets.plannedSets(steps).map { $0.restSeconds } == [60, 60, 60, nil])
    #expect(StrengthSets.plannedSets(steps).map { $0.reps } == [7, 7, 7, 7])
    #expect(StrengthSets.restAfter(steps, at: 0) == .timed(seconds: 120))
}

@Test func anUnplannedSkippedRestIsNotRepeatedAsZero() {
    let rows = StrengthSets.rows(performed: [
        ["exercise_id": "back_squat", "sets": [3.0, 58, 200].map { ["reps": 7, "rest_seconds": $0] as [String: Any] }],
    ])
    #expect(StrengthSets.plannedSets(StrengthSets.plannedSteps(performed: rows)).map { $0.restSeconds } == [nil, 60, nil])
}

@Test func aRepeatedAutoExerciseKeepsItsTargetReps() {
    var squat = plannedExercise("back_squat", reps: [8, 8])
    squat["load"] = "auto"
    let rows = StrengthSets.rows(performed: [["exercise_id": "back_squat", "sets": [["reps": 10], ["reps": 6]]]])
    let steps = StrengthSets.plannedSteps(performed: rows, plan: [squat])
    #expect(StrengthProgression.isAuto(steps[0]))
    #expect(StrengthSets.plannedSets(steps).map { $0.reps } == [8, 8])
}

@Test func aRepeatedSessionKeepsItsNotes() {
    var squat = plannedExercise("back_squat", reps: [8, 8]), twist = plannedExercise("russian_twist", reps: [20])
    squat["note"] = "belt"
    twist["note"] = "feet up"
    let circuit: [String: Any] = ["type": "repeat", "repeat_count": 2, "repeat_steps": [plannedExercise("push_up", reps: [12]), twist]]
    let plan = [squat, circuit]
    // A lunge nobody planned has none.
    let done = StrengthSets.plannedSets(plan) + [StrengthSets.SetRow(exerciseId: "walking_lunge", reps: 10)]
    let steps = StrengthSets.plannedSteps(performed: StrengthSets.rows(performed: StrengthSets.entries(done)), plan: plan)
    #expect(StrengthSets.plannedSets(steps).map(\.note) == ["belt", "belt", nil, "feet up", nil, "feet up", nil])
}

/// Two members, two rounds with 90 s between them.
private func plannedCircuit(rounds: Int = 2) -> [String: Any] {
    ["type": "repeat", "repeat_count": rounds, "rest_between_rounds_seconds": 90,
     "repeat_steps": [plannedExercise("push_up", reps: [12]), plannedExercise("russian_twist", reps: [20])]]
}

private func performedRounds(_ rounds: [(reps: Int, kg: Double?)]) -> [StrengthSets.SetRow] {
    rounds.flatMap { [StrengthSets.SetRow(exerciseId: "push_up", reps: $0.reps, weightKg: $0.kg),
                      StrengthSets.SetRow(exerciseId: "russian_twist", reps: 20)] }
}

@Test func aRepeatedCircuitStaysOne() {
    let circuit = plannedCircuit()
    let blocks = StrengthSets.blocks(planned: StrengthSets.plannedSteps(performed: StrengthSets.plannedSets([circuit]), plan: [circuit]))
    #expect(blocks == StrengthSets.blocks(planned: [circuit]))
    #expect(blocks.map(\.rounds) == [2])
    #expect(blocks.map(\.roundRestSeconds) == [90])
}

@Test func aRepeatedCircuitHasTheRoundsDone() {
    let steps = StrengthSets.plannedSteps(performed: performedRounds([(12, nil), (12, nil), (12, nil)]), plan: [plannedCircuit()])
    #expect(StrengthSets.blocks(planned: steps).map(\.rounds) == [3])
}

/// 8 × 20 kg twice and 10 × 15 kg once: the most frequent set, never 10 × 20. Of three
/// different ones, the latest.
@Test func aCircuitMemberWithUnequalRoundsRepeatsASetItDid() {
    func member(_ rounds: [(reps: Int, kg: Double?)]) -> StrengthSets.SetRow? {
        StrengthSets.plannedSets(StrengthSets.plannedSteps(performed: performedRounds(rounds), plan: [plannedCircuit()])).first
    }
    let frequent = member([(8, 20), (8, 20), (10, 15)])
    #expect(frequent?.reps == 8 && frequent?.weightKg == 20)
    let latest = member([(12, 10), (10, 15), (8, 20)])
    #expect(latest?.reps == 8 && latest?.weightKg == 20)
}

@Test func anUnfinishedRoundFollowsItsCircuit() {
    let rows = performedRounds([(12, nil), (12, nil), (12, nil)]).dropLast()
        + [StrengthSets.SetRow(exerciseId: "back_squat", reps: 5, weightKg: 60)]
    let steps = StrengthSets.plannedSteps(performed: Array(rows), plan: [plannedCircuit(rounds: 3), plannedExercise("back_squat", reps: [5])])
    #expect(steps.map { $0["type"] as? String } == ["repeat", "exercise", "exercise"])
    #expect(steps[0]["repeat_count"] as? Int == 2)
    #expect(steps.dropFirst().map { $0["exercise_id"] as? String } == ["push_up", "back_squat"])
}

@Test func aCircuitDoneOnceIsRepeatedAsItsExercises() {
    let steps = StrengthSets.plannedSteps(performed: performedRounds([(12, nil)]), plan: [plannedCircuit()])
    #expect(steps.map { $0["exercise_id"] as? String } == ["push_up", "russian_twist"])
}

@Test func onlyABodyweightExerciseGoesBelowZero() {
    let loads = ["pull_up", "back_squat"].map { id in
        var set = StrengthSets.SetRow(exerciseId: id)
        set.setLoad(-20)
        return set.weightKg
    }
    #expect(loads == [-20, nil])
}

@Test func circuitMembersFollowEachOtherDirectly() {
    let circuit: [String: Any] = ["type": "repeat", "repeat_count": 3,
                                  "repeat_steps": [plannedExercise("push_up", reps: [12]),
                                                   plannedExercise("russian_twist", reps: [20])]]
    #expect(StrengthSets.blocks(planned: [circuit])[0].items.allSatisfy { $0.lines.count == 1 })
}

@Test func aSetCanRestUntilLap() {
    let step: [String: Any] = ["type": "exercise", "exercise_id": "back_squat",
                               "sets": [["reps": 5, "rest_until_lap": true], ["reps": 5]]]
    #expect(StrengthSets.blocks(planned: [step])[0].items[0].lines.map { $0.set?.rest } == [.lapButton, nil])
}

@Test func recordedSetsRoundTripThroughTheirStoredEntries() {
    let stored = [performedExercise("PUSH_UP", reps: [10, 11]), performedExercise("RUSSIAN_TWIST", reps: [6])]
    let rows = StrengthSets.rows(performed: stored)
    #expect(StrengthSets.rows(performed: StrengthSets.entries(rows)) == rows)
    #expect(StrengthSets.entries(rows).count == 2)
}

@Test func aRatedSetKeepsItsEffortThroughItsStoredEntry() {
    var rows = StrengthSets.rows(performed: [performedExercise("PUSH_UP", reps: [10])])
    rows[0].effort = .hard
    #expect(StrengthSets.rows(performed: StrengthSets.entries(rows)).map(\.effort) == [.hard])
}

@Test func aRecordedGarminKeyReadsAsTheLibraryName() {
    let rows = StrengthSets.rows(performed: [performedExercise("PUSH_UP", reps: [10]),
                                             performedExercise("LEG_CURL", reps: [10])])
    #expect(rows.map(\.title) == ["Push-up", "Leg curl"])
}

@Test func aRecordedSetIsPairedWithItsPrescribedSet() {
    let lines = compare([plannedExercise("back_squat", reps: [8, 6])],
                        [performedExercise("BARBELL_BACK_SQUAT", reps: [8, 6])])
    #expect(lines.map { $0.plan?.reps } == [8, 6])
}

@Test func setsMatchingThePlanAreNotFlagged() {
    #expect(compare([plannedExercise("back_squat", reps: [10, 10, 10])],
                    [performedExercise("BARBELL_BACK_SQUAT", reps: [10, 10, 10])]).map(\.isFlagged)
            == [false, false, false])
}

@Test func aMiscountedAndAnUncountedSetAreFlagged() {
    #expect(compare([plannedExercise("back_squat", reps: [10, 10, 10])],
                    [performedExercise("BARBELL_BACK_SQUAT", reps: [10, 8, nil])]).map(\.isFlagged)
            == [false, true, true])
}

@Test func anExtraSetBeyondThePlanIsNotADiscrepancy() {
    let lines = compare([plannedExercise("back_squat", reps: [10, 10])],
                        [performedExercise("BARBELL_BACK_SQUAT", reps: [10, 10, 10])])
    #expect(lines.map(\.isFlagged) == [false, false, false])
    #expect(lines[2].plan == nil)
}

@Test func anImprovisedExerciseIsNeverFlagged() {
    let lines = compare([], [performedExercise("PUSH_UP", reps: [12, nil])])
    #expect(lines.map(\.isFlagged) == [false, false])
}

@Test func aSkippedSetFollowsTheLastRecordedSetOfItsExercise() {
    let lines = compare([plannedExercise("back_squat", reps: [10, 10, 10]), plannedExercise("push_up", reps: [12])],
                        [performedExercise("BARBELL_BACK_SQUAT", reps: [10, 10]), performedExercise("PUSH_UP", reps: [12])])
    #expect(lines.map { $0.set?.reps } == [10, 10, nil, 12])
    #expect(lines[2].plan?.reps == 10)
    #expect(lines[2].isFlagged == false)
}

@Test func aSkippedExerciseComesLast() {
    let lines = compare([plannedExercise("back_squat", reps: [10]), plannedExercise("push_up", reps: [12])],
                        [performedExercise("PUSH_UP", reps: [12])])
    #expect(lines.map(\.title) == ["Push-up", "Back squat"])
    #expect(lines[1].set == nil)
}

@Test func aCircuitsInterleavedRoundsLineUpWithThePlan() {
    let circuit: [String: Any] = ["type": "repeat", "repeat_count": 2,
                                  "repeat_steps": [plannedExercise("push_up", reps: [12]),
                                                   plannedExercise("russian_twist", reps: [20])]]
    #expect(compare([circuit], [performedExercise("PUSH_UP", reps: [12]), performedExercise("RUSSIAN_TWIST", reps: [20]),
                                performedExercise("PUSH_UP", reps: [9]), performedExercise("RUSSIAN_TWIST", reps: [20])])
                .map(\.isFlagged)
            == [false, false, true, false])
}

@Test func theCoachReadsARecordedSessionOneLinePerExercise() {
    let stored: [[String: Any]] = [
        ["exercise_name": "BARBELL_BACK_SQUAT", "exercise_category": "SQUAT",
         "sets": [["reps": 5, "weight_kg": 60.0], ["reps": 4, "weight_kg": 62.5]]],
        ["exercise_name": "PUSH_UP", "exercise_category": "PUSH_UP", "sets": [["reps": 12]]],
        ["exercise_name": "PLANK", "exercise_category": "PLANK", "sets": [["duration_seconds": 45.2]]],
    ]
    #expect(StrengthSets.coachLines(performed: stored)
            == ["back_squat: 5×60kg, 4×62.5kg", "push_up: 12", "plank: 45s"])
}

@Test func aPlannedExerciseWithoutARecordedSetIsOfferedWithItsSets() {
    let custom: [String: Any] = ["type": "exercise", "exercise_name": "Bauchmuskel Maschine", "note": "seat 4",
                                 "sets": [["reps": 10, "weight_kg": 45.0, "rest_seconds": 60.0], ["reps": 11, "weight_kg": 45.0]]]
    let performed = StrengthSets.rows(performed: [performedExercise("BARBELL_BACK_SQUAT", reps: [5])])
    let missing = StrengthSets.unrecorded(planned: [plannedExercise("back_squat", reps: [5, 5]), custom,
                                                    plannedExercise("push_up", reps: [12])], performed: performed)
    #expect(missing.map { $0.map(\.reps) } == [[10, 11], [12]])
    #expect(missing[0] == [StrengthSets.SetRow(exerciseName: "Bauchmuskel Maschine", reps: 10, weightKg: 45),
                           StrengthSets.SetRow(exerciseName: "Bauchmuskel Maschine", reps: 11, weightKg: 45)])
    #expect(StrengthSets.unplanned(planned: [custom], performed: performed).map(\.title) == ["Back squat"])
    #expect(StrengthSets.unplanned(planned: [plannedExercise("back_squat", reps: [5])], performed: performed).isEmpty)
    // Once added, the sets pair with the plan and the exercise is no longer offered.
    #expect(StrengthSets.unrecorded(planned: [custom], performed: missing[0]).isEmpty)
    #expect(StrengthSets.unrecorded(planned: [plannedExercise("push_up", reps: [12])], performed: missing[1]).isEmpty)
}

@Test func aRecordedExerciseLinkedToAPlannedOneOfAnotherNamePairsWithIt() {
    let custom: [String: Any] = ["type": "exercise", "exercise_name": "Bauchmuskel Maschine",
                                 "sets": [["reps": 10, "weight_kg": 45.0], ["reps": 11, "weight_kg": 45.0]]]
    var linked = performedExercise("PUSH_UP", reps: [9])
    linked["planned_as"] = "Bauchmuskel Maschine"
    let rows = StrengthSets.rows(performed: [linked])
    #expect(StrengthSets.rows(performed: StrengthSets.entries(rows)) == rows)
    let lines = StrengthSets.comparison(planned: [custom], performed: rows)
    #expect(lines.map { $0.plan?.reps } == [10, 11])
    #expect(lines.map { $0.set?.reps } == [9, nil])
    #expect(lines.map(\.title) == ["Push-up", "Push-up"])
    #expect(StrengthSets.unrecorded(planned: [custom], performed: rows).isEmpty)
    #expect(StrengthSets.unplanned(planned: [custom], performed: rows).isEmpty)
    #expect(StrengthSets.plannedCaptions([custom], performed: rows) == ["PUSH_UP": "Planned as Bauchmuskel Maschine"])
}
