import Foundation
import Testing
@testable import TriGenius

// Golden-master pins for the strength points. Update alongside Analytics/StrengthPoints.swift.

private let cal = Calendar.current
private let monday = TrainingVolume.weekStart(of: Date(timeIntervalSince1970: 1_700_000_000))
private func day(_ n: Int) -> Date { cal.date(byAdding: .day, value: n, to: monday)! }

private func squat(_ kg: Double?) -> StrengthSets.SetRow {
    .init(exerciseId: "back_squat", reps: 5, weightKg: kg)
}

private func record(_ sport: String, sets: [StrengthSets.SetRow] = [], tss: Double?) -> WorkoutRecord {
    let details: [String: Any] = sets.isEmpty ? [:] : ["strength": ["exercises": StrengthSets.entries(sets)]]
    return WorkoutRecord(id: "w", source: "garmin", date: monday, sport: sport, name: "W", isCompleted: true,
                         durationMinutes: 60, tss: tss,
                         detailsJSON: String(data: try! JSONSerialization.data(withJSONObject: details), encoding: .utf8)!)
}

// MARK: Hard sets

@Test func everySetThatIsNoWarmUpOrStretchIsHard() {
    // Warm-ups end at 60 % of the exercise's heaviest set: 59 of 100 kg is one, 60 is not.
    let sets = [squat(40), squat(59), squat(60), squat(100), squat(100)]
    #expect(StrengthPoints.hardSets(sets).map(\.weightKg) == [60, 100, 100])
}

@Test func warmUpsAreJudgedPerExercise() {
    let curl = StrengthSets.SetRow(exerciseName: "DUMBBELL_BICEPS_CURL", exerciseCategory: "CURL", reps: 10, weightKg: 12)
    #expect(StrengthPoints.hardSets([squat(100), curl, curl]).count == 3)
}

@Test func bodyweightAssistedAndUnnamedSetsCount() {
    #expect(StrengthPoints.hardSets([squat(nil), squat(100)]).count == 2)
    #expect(StrengthPoints.hardSets([.init(exerciseId: "pull_up", reps: 8, weightKg: -20)]).count == 1)
    #expect(StrengthPoints.hardSets([.init(reps: 12)]).count == 1)
}

@Test func stretchesAndGarminWarmUpsDoNotCount() {
    #expect(StrengthPoints.hardSets([
        .init(exerciseId: "stretch", seconds: 30),
        .init(exerciseName: "STRETCH_CALF", exerciseCategory: "WARM_UP", seconds: 30),
        .init(exerciseName: "BICEPS_STRETCH", exerciseCategory: "WARM_UP", seconds: 30),
        .init(exerciseName: "ARM_CIRCLES", exerciseCategory: "WARM_UP", reps: 10),
    ]).isEmpty)
}

// MARK: A session's load

@Test func recordedSetsReplaceTheTSS() {
    // 18 hard sets of a usual hour = 54 points, and nothing of the 30 TSS from heart rate.
    let load = record("strength_training", sets: Array(repeating: squat(100), count: 18), tss: 30).trainingLoad
    #expect(load == TrainingLoad(tss: 0, strengthPoints: 54))
}

@Test func strengthWithoutRecordedSetsCountsItsTSSAsStrength() {
    let load = record("strength_training", tss: 30).trainingLoad
    #expect(load == TrainingLoad(strengthTSS: 30))
    #expect(load.strength == 30)
    #expect(load.total == 30)
    #expect(record("strength_training", tss: nil).trainingLoad == TrainingLoad())
}

@MainActor
@Test func aStrengthPlanWithoutSetsCountsItsTargetAsStrength() {
    let plan = WorkoutRecord(id: "p", source: "local", date: monday, sport: "strength_training", name: "P", isPlanned: true,
                             targetTSS: 40)
    #expect(plan.plannedLoad == TrainingLoad(strengthTSS: 40))
}

@Test func aSessionOfStretchesAddsNothing() {
    #expect(record("strength_training", sets: [.init(exerciseId: "stretch", seconds: 30)], tss: 8).trainingLoad == TrainingLoad())
}

@Test func enduranceKeepsItsTSS() {
    #expect(record("running", tss: 64).trainingLoad == TrainingLoad(tss: 64))
    #expect(record("running", tss: nil).trainingLoad == TrainingLoad())
}

@MainActor
@Test func aPlanEarnsTheSamePointsAsTheSameSetsDone() {
    let sets = [squat(40), squat(100), squat(100), squat(100)]
    let steps = StrengthSets.plannedSteps(performed: sets)
    let plan = WorkoutRecord(id: "p", source: "local", date: monday, sport: "strength_training", name: "P", isPlanned: true,
                             stepsJSON: String(data: try! JSONSerialization.data(withJSONObject: steps), encoding: .utf8)!)
    #expect(plan.plannedLoad == TrainingLoad(strengthPoints: 9))
    #expect(record("strength_training", sets: sets, tss: nil).trainingLoad == plan.plannedLoad)
}

@Test func labelNamesEachUnit() {
    #expect(TrainingLoad(tss: 320.4, strengthPoints: 54).label() == "320 TSS · 54 points")
    #expect(TrainingLoad(tss: 80).label(approximate: true) == "~80 TSS")
    #expect(TrainingLoad(strengthPoints: 54).label(approximate: true) == "54 points")
    #expect(TrainingLoad(tss: 320, strengthPoints: 54, strengthTSS: 35).label() == "320 TSS · 54 points · 35 strength TSS (HR)")
    #expect(TrainingLoad(enteredStrengthTSS: 40).label() == "40 strength TSS (entered)")
    #expect(TrainingLoad(strengthTSS: 40).label(planned: true, approximate: true) == "~40 strength TSS")
    #expect(TrainingLoad().label() == nil)
}

@Test func aSumIsInPointsOnceStrengthIsInIt() {
    #expect(TrainingLoad(tss: 320.4).sumLabel() == "320 TSS")
    #expect(TrainingLoad(tss: 320, strengthPoints: 54).sumLabel(approximate: true) == "~374 points")
    #expect(StrengthPoints.sets(54) == 18)
    #expect(StrengthPoints.sets(200) == 67)
}

// MARK: Holding it

/// 20 weeks up to the Sunday before `monday`, 10 hard sets on their Mondays, then `thisWeek`.
private func hold(_ thisWeek: [DailyLoad]) -> WeeklyHold? {
    let past = (1...20).map { DailyLoad(date: day(-7 * $0), load: .init(tss: 200, strengthPoints: 30)) }
    return WeeklyHold(PMCEngine.compute(dailyLoad: past + thisWeek, today: day(2)), today: day(2))
}

@Test func hold_countsWhatThisWeekStillTakes() throws {
    // One load L a week, seen on the Sunday after: L·(1−e^(−1/42))·e^(−6/42)·Σe^(−7k/42), k 0…19
    // = L·0.023528·0.866878·6.283 = 0.12815·L → ×7: 26.9 of 30 points (9 sets), 179.4 of 200 TSS.
    let start = try #require(hold([]))
    #expect(start.neededSets == 9)
    #expect(start.missingSets == 9)
    #expect(abs(start.needed.tss - 179.4) < 0.5)
    let after = try #require(hold([DailyLoad(date: day(0), load: .init(tss: 100, strengthPoints: 12))]))
    #expect(after.missingSets == 5)
    #expect(after.strengthLine == "5 more hard sets hold your strength this week")
    #expect(after.missingTSS == start.missingTSS - 100)
    let done = try #require(hold([DailyLoad(date: day(0), load: .init(strengthPoints: 45))]))
    #expect(done.missingSets == 0)
    #expect(done.strengthLine == "Strength held this week")
}

@Test func hold_strengthWithoutSetsLeavesFewerSets() throws {
    // 26.9 needed − 10 from heart rate = 16.9 → 6 sets, 2 of them done.
    let hold = try #require(hold([DailyLoad(date: day(0), load: .init(strengthPoints: 6, strengthTSS: 10))]))
    #expect(hold.neededSets == 6)
    #expect(hold.missingSets == 4)
    #expect(hold.strengthDetail == "2 of 6 hard sets · 10 TSS from heart rate")
}

@Test func hold_sevenTimesThePartSpreadEvenlyKeepsIt() {
    let before = PMCPoint(date: day(-1), endurance: .init(ctl: 50, atl: 50), strength: .init(ctl: 14, atl: 14))
    let week = Dictionary(uniqueKeysWithValues: (0..<7).map { (day($0), TrainingLoad(tss: 50, strengthPoints: 14)) })
    let end = PMCEngine.project(history: [before], plannedByDay: week, today: day(-1)).last!
    #expect(abs(end.endurance.ctl - 50) < 1e-9)
    #expect(abs(end.strength.ctl - 14) < 1e-9)
}

@Test func hold_needsAWeekBefore() {
    let result = PMCEngine.compute(dailyLoad: [DailyLoad(date: day(1), load: .init(tss: 50))], today: day(2))
    #expect(WeeklyHold(result, today: day(2)) == nil)
}
