import Foundation
import Testing
@testable import TriGenius

// Golden-master pins for the weekly-ring logic: cross-training credit
// (`applyCrossTrainingCredit`), ring visibility (`visibleFamilies`) and the targets of
// the athlete's own sports (`WeeklyStructure.effectiveRatio`). Expected credits are hand-computed from the formula. Update alongside
// Analytics/WeeklyTarget.swift.

private func target(_ tss: Double) -> WeeklyTarget {
    WeeklyTarget(durationMinutes: 0, tss: tss)
}

/// Apply credit to a fresh projection dict and return the resulting `creditedTSS`
/// per discipline. `actuals` seeds each discipline's `actualTSS` (= `projectedTSS`,
/// so the projected pass mirrors the actual pass unless a test overrides it).
private func actualCredits(
    targets: [SportFamily: WeeklyTarget],
    actuals: [SportFamily: Double],
    factor: Double
) -> [SportFamily: Double] {
    var proj: [SportFamily: WeeklyProjection] = [:]
    for (f, v) in actuals { proj[f] = WeeklyProjection(actualTSS: v, projectedTSS: v) }
    WeeklyTargets.applyCrossTrainingCredit(targets: targets, into: &proj, factor: factor)
    return SportFamily.triathlon.reduce(into: [:]) { $0[$1] = proj[$1]?.creditedTSS ?? 0 }
}

// MARK: - Cross-training credit

@Test func credit_featuresExample_halfFactor() {
    // 200 swim / 400 bike targets; ride 1000 bike (600 surplus), 0 swim.
    // pool = 0.5 × 600 = 300; swim deficit 200 → credited 200 (100 pool unused).
    let c = actualCredits(targets: [.swim: target(200), .bike: target(400)],
                          actuals: [.swim: 0, .bike: 1000], factor: 0.5)
    #expect(c[.swim] == 200)
    #expect(c[.bike] == 0)
}

@Test func credit_quarterFactor() {
    // pool = 0.25 × 600 = 150; swim deficit 200 → credited 150.
    let c = actualCredits(targets: [.swim: target(200), .bike: target(400)],
                          actuals: [.swim: 0, .bike: 1000], factor: 0.25)
    #expect(c[.swim] == 150)
}

@Test func credit_fullFactorCapsAtDeficit() {
    // pool = 1.0 × 600 = 600, but swim's credit can't exceed its 200 deficit.
    let c = actualCredits(targets: [.swim: target(200), .bike: target(400)],
                          actuals: [.swim: 0, .bike: 1000], factor: 1.0)
    #expect(c[.swim] == 200)
}

@Test func credit_twoDeficitsSplitProportionally() {
    // 200 swim / 400 bike / 300 run targets; bike surplus 600, pool 300.
    // deficits swim 200 + run 300 = 500 → swim 300×200/500 = 120, run 300×300/500 = 180.
    let c = actualCredits(targets: [.swim: target(200), .bike: target(400), .run: target(300)],
                          actuals: [.swim: 0, .bike: 1000, .run: 0], factor: 0.5)
    #expect(c[.swim] == 120)
    #expect(c[.run] == 180)
    #expect(c[.bike] == 0)
}

@Test func credit_zeroFactorNoCredit() {
    let c = actualCredits(targets: [.swim: target(200), .bike: target(400)],
                          actuals: [.swim: 0, .bike: 1000], factor: 0)
    #expect(c[.swim] == 0)
}

@Test func credit_noSurplusNoCredit() {
    // Everyone below target → no pool → no credit.
    let c = actualCredits(targets: [.swim: target(200), .bike: target(400)],
                          actuals: [.swim: 100, .bike: 200], factor: 0.5)
    #expect(c[.swim] == 0)
    #expect(c[.bike] == 0)
}

@Test func credit_creditsAMissingProjectionEntry() {
    // Swim has a target but no projection entry at all (never swam / planned) — it
    // must still receive credit from bike's surplus, creating the entry.
    var proj: [SportFamily: WeeklyProjection] = [.bike: WeeklyProjection(actualTSS: 1000, projectedTSS: 1000)]
    WeeklyTargets.applyCrossTrainingCredit(
        targets: [.swim: target(200), .bike: target(400)], into: &proj, factor: 0.5)
    #expect(proj[.swim]?.creditedTSS == 200)
}

@Test func credit_projectedPassUsesProjectedSurplus() {
    // Actual bike surplus 100 (pool 50), projected bike surplus 600 (pool 300):
    // swim's actual credit 50, projected credit 200 (capped at 200 deficit).
    var proj: [SportFamily: WeeklyProjection] = [
        .swim: WeeklyProjection(actualTSS: 0, projectedTSS: 0),
        .bike: WeeklyProjection(actualTSS: 500, projectedTSS: 1000)
    ]
    WeeklyTargets.applyCrossTrainingCredit(
        targets: [.swim: target(200), .bike: target(400)], into: &proj, factor: 0.5)
    #expect(proj[.swim]?.creditedTSS == 50)
    #expect(proj[.swim]?.projectedCreditTSS == 200)
}

// MARK: - Ring visibility

@Test func visible_defaultRatioShowsAllThree() {
    let v = WeeklyTargets.visibleFamilies(sportRatio: WeeklyStructure.defaultSportRatio)
    #expect(v == SportFamily.triathlon)
}

@Test func visible_zeroRatioHidesDiscipline() {
    let v = WeeklyTargets.visibleFamilies(sportRatio: [.swim: 0, .bike: 0.5, .run: 0.3])
    #expect(v == [.bike, .run])
}

@Test func visible_absentKeyHidesDiscipline() {
    let v = WeeklyTargets.visibleFamilies(sportRatio: [.bike: 0.6, .run: 0.4])
    #expect(v == [.bike, .run])
}

// MARK: - The athlete's sports

private func structure(_ sports: Set<SportFamily>, hours: Int = 10) -> WeeklyStructure {
    var w = WeeklyStructure()
    w.maxHours = hours
    w.chooseSports(sports)
    return w
}

/// This week as a one-week season plan of `tss`.
private func plan(tss: Double, pinned: Bool = false) -> ATPPlan {
    ATPPlan(weeks: [ATPWeekPlan(weekStart: TrainingVolume.weekStart(of: Date()), period: .base1, periodWeekIndex: 1,
                                isRecovery: false, isTaper: false, plannedTSS: tss, rampRate: 0, rampExceeded: false,
                                pinned: pinned, weeksToNextEvent: nil, nextEventID: nil)],
            planCurve: [], detrainingCurve: [], actualCurve: [], completedTSSByWeek: [:], events: [], maxRampRate: 7, strengthShare: nil)
}

@MainActor
private func targets(_ w: WeeklyStructure, tss: Double? = nil, scheduled: [WorkoutRecord] = []) -> [SportFamily: WeeklyTarget] {
    WeeklyTargets.targets(scheduled: scheduled, weeklyStructure: w, atpPlan: tss.map { plan(tss: $0) })
}

@Test @MainActor func sports_neverAsked_keepsTheDefaultSplit() {
    // 10 h × 0.9 = 540 min → 108 / 270 / 162.
    let w = structure([])
    let t = targets(w)
    #expect(w.sports.isEmpty)
    #expect(t[.swim]?.durationMinutes == 108)
    #expect(t[.bike]?.durationMinutes == 270)
    #expect(t[.run]?.durationMinutes == 162)
    #expect(targets(w, tss: 500)[.swim]?.tss == 100)
    #expect(WeeklyTargets.visibleFamilies(sportRatio: w.effectiveRatio) == [.swim, .bike, .run])
}

@Test @MainActor func sports_runOnly_getsTheWholeWeek() {
    let w = structure([.run, .strength])
    let t = targets(w)
    #expect(t[.run]?.durationMinutes == 540)
    #expect(t[.swim]?.tss == 0 && t[.bike]?.tss == 0 && t[.strength]?.tss == 0)
    let planned = targets(w, tss: 500)
    #expect(planned[.run]?.tss == 500)
    #expect(planned[.swim]?.tss == 0 && planned[.bike]?.tss == 0 && planned[.strength]?.tss == 0)
    #expect(WeeklyTargets.visibleFamilies(sportRatio: w.effectiveRatio) == [.run])
}

@Test @MainActor func sports_bikeAndRun_shareBySavedRatio() {
    // 0.5 : 0.3 → 62.5 % / 37.5 % of 400 = 250 / 150; of 8 h × 0.9 = 432 min 270 / 162.
    let w = structure([.bike, .run], hours: 8)
    let planned = targets(w, tss: 400)
    #expect(planned[.bike]?.tss == 250)
    #expect(planned[.run]?.tss == 150)
    #expect(planned[.swim]?.tss == 0)
    #expect(targets(w)[.bike]?.durationMinutes == 270)
    #expect(targets(w)[.run]?.durationMinutes == 162)
}

@Test @MainActor func sports_ownRatioAppliesWithoutASeasonPlan() {
    var w = structure([])
    w.sportRatio = [.swim: 0, .bike: 0.25, .run: 0.75]
    #expect(targets(w)[.swim]?.durationMinutes == 0)
    #expect(targets(w)[.bike]?.durationMinutes == 135)
    #expect(targets(w)[.run]?.durationMinutes == 405)
}

@Test @MainActor func sports_switchedOffGetsNoTargetFromAFloorOrASchedule() {
    var w = structure([.run])
    w.sportFloors = [.swim: 80]
    let swim = WorkoutRecord(id: "test:swim", source: "test", date: Date(), sport: "swimming", name: "Swim",
                             isPlanned: true, targetDurationMinutes: 60, targetTSS: 60)
    let t = targets(w, tss: 500, scheduled: [swim])
    #expect(t[.swim]?.tss == 0)
    #expect(t[.run]?.tss == 500)
}

@Test func sports_strengthOnlyWithoutAShareHasNoTargets() {
    #expect(structure([.strength]).effectiveRatio.isEmpty)
}

@Test func sports_allOffIsRefused() {
    var w = structure([.run])
    w.chooseSports([])
    #expect(w.sports == [.run])
}

@Test func sports_offAndOnKeepsTheShare() {
    // Swim off, bike set to 75 % of the rest: 0.8 × 0.75 = 0.6, run 0.2, swim still 0.2.
    var w = structure([.bike, .run])
    w.setEffectiveRatio([.bike: 0.75, .run: 0.25])
    w.chooseSports([.swim, .bike, .run])
    let r = w.effectiveRatio
    #expect(abs((r[.swim] ?? 0) - 0.2) < 1e-9)
    #expect(abs((r[.bike] ?? 0) - 0.6) < 1e-9)
    #expect(abs((r[.run] ?? 0) - 0.2) < 1e-9)
}

@Test func sports_newSportWithoutAShareStartsAtItsDefault() {
    // Swim at 0 joins with 0.2 next to 1.0 → 1/6.
    var w = structure([])
    w.sportRatio = [.swim: 0, .bike: 0.5, .run: 0.5]
    w.chooseSports([.swim, .bike, .run])
    #expect(abs((w.effectiveRatio[.swim] ?? 0) - 1.0 / 6) < 1e-9)
}

@Test func sports_surviveTheMemoryFile() {
    let copy = WeeklyStructure(from: structure([.strength, .run]).toDict())
    #expect(copy.sports == [.run, .strength])
    #expect(WeeklyStructure(from: [:]).sports.isEmpty)
}

@Test func sports_raceIncludingASwitchedOffSport() {
    let legs = ATPEventType.triOlympic.defaultLegs
    #expect(structure([.bike, .run]).switchedOff(in: legs) == [.swim])
    #expect(structure([.swim, .bike, .run]).switchedOff(in: legs).isEmpty)
    #expect(structure([.run]).switchedOff(in: ATPEventType.marathon.defaultLegs).isEmpty)
}

/// A week pinned to 0 is a break, not one without a plan; what is planned in it still counts.
@Test @MainActor func aBreakHasNoGoal() {
    let w = structure([.bike, .run])
    func targets(_ scheduled: [WorkoutRecord] = [], pinned: Bool = true) -> [SportFamily: WeeklyTarget] {
        WeeklyTargets.targets(scheduled: scheduled, weeklyStructure: w, atpPlan: plan(tss: 0, pinned: pinned))
    }
    #expect(targets().values.allSatisfy { $0.tss == 0 && $0.durationMinutes == 0 && $0.distanceKm == 0 })
    #expect(WeeklyTargets.goal(scheduled: [], weeklyStructure: w, atpPlan: plan(tss: 0, pinned: true), weekOf: Date()) == nil)
    let run = WorkoutRecord(id: "test:run", source: "test", date: Date(), sport: "running", name: "Run",
                            isPlanned: true, targetDurationMinutes: 30, targetTSS: 30)
    #expect(targets([run])[.run]?.tss == 30 && targets([run])[.bike]?.tss == 0)
    // Without a pin the hours stand in: 540 min x 0.625.
    #expect(targets(pinned: false)[.bike]?.durationMinutes == 338)
}

// MARK: - Strength as a goal

private func withStrength(_ share: Double, _ sports: Set<SportFamily> = [.bike, .run, .strength]) -> WeeklyStructure {
    var w = structure(sports)
    w.includeStrength(share: share)
    return w
}

private func strengthPlan(tss: Double) -> WorkoutRecord {
    WorkoutRecord(id: "test:gym", source: "test", date: Date(), sport: "strength_training", name: "Gym", isPlanned: true, targetTSS: tss)
}

/// A quarter of strength on 800 points: 200 = 67 sets. The 600 left are what a plan of
/// 600 TSS gives bike and run, 5 : 3.
@Test @MainActor func strength_takesItsShareAndLeavesTheOthersTheirs() {
    let w = withStrength(0.25)
    let t = targets(w, tss: 800), before = targets(structure([.bike, .run]), tss: 600)
    #expect(t[.strength]?.tss == 200)
    #expect(WeeklyAmount(200, of: .strength).text == "67 sets")
    #expect(t[.bike]?.tss == 375 && before[.bike]?.tss == 375)
    #expect(t[.run]?.tss == 225 && before[.run]?.tss == 225)
    #expect(t[.strength]?.distanceKm == 0)
    #expect(WeeklyTargets.visibleFamilies(sportRatio: w.effectiveRatio) == [.bike, .run, .strength])
}

@Test @MainActor func strength_withoutAPlanItsHoursAreOfHardSets() {
    // 540 min: 135 of strength at 54 points an hour = 121.5; 9 h of it alone = 486 = 162 sets.
    let t = targets(withStrength(0.25))
    #expect(t[.strength]?.durationMinutes == 135)
    #expect(abs((t[.strength]?.tss ?? 0) - 121.5) <= 0.5)
    #expect(targets(withStrength(1, [.strength]))[.strength]?.tss == 486)
}

@Test @MainActor func strength_aloneHasTheWholeWeek() {
    let w = withStrength(1, [.strength])
    #expect(w.effectiveRatio == [.strength: 1])
    #expect(w.strengthShare == 1)
    #expect(targets(w, tss: 540)[.strength]?.tss == 540)
    // A second sport later shares the week with it.
    var both = w
    both.chooseSports([.run, .strength])
    #expect((both.strengthShare ?? 1) < 0.5)
}

@Test @MainActor func strength_plannedSetsOnlyRaiseItsGoal() {
    #expect(targets(withStrength(0.25), tss: 800, scheduled: [strengthPlan(tss: 40)])[.strength]?.tss == 200)
    #expect(targets(withStrength(0.25), tss: 800, scheduled: [strengthPlan(tss: 300)])[.strength]?.tss == 300)
}

/// Hours the athlete never set: 3 with strength as the only counted sport, else 8, of which 90 % are the goal.
@Test @MainActor func defaultHours_areFewerForStrengthAlone() {
    func goal(_ w: WeeklyStructure, _ family: SportFamily, hours: Int? = nil, tss: Double? = nil) -> Double? {
        var w = w
        w.maxHours = hours
        return targets(w, tss: tss)[family]?.tss
    }
    let alone = withStrength(0.25, [.strength])
    // 2.7 h at 54 points, in hard sets of 3.
    #expect(goal(alone, .strength) == 146)
    #expect(WeeklyAmount(146, of: .strength).value == 49)
    #expect(goal(alone, .strength, hours: 5) == 243)
    #expect(goal(alone, .strength, tss: 400) == 400)
    // 7.2 h: a quarter strength, all of it running at 70.56 TSS an hour.
    #expect(goal(withStrength(0.25), .strength) == 97)
    #expect(goal(structure([.run]), .run) == 508)
    // Chosen beside running but not counted, strength changes nothing.
    #expect(goal(structure([.run, .strength]), .run) == 508)
}

@Test func strength_takesPartInTheCredit() {
    // Bike 200 over its goal, pool 100, strength 150 short → 100, but only where it counts.
    func credit(_ families: [SportFamily]) -> Double? {
        var proj: [SportFamily: WeeklyProjection] = [.bike: WeeklyProjection(actualTSS: 400, projectedTSS: 400)]
        WeeklyTargets.applyCrossTrainingCredit(targets: [.bike: target(200), .strength: target(150)], into: &proj, factor: 0.5, families: families)
        return proj[.strength]?.creditedTSS
    }
    #expect(credit(SportFamily.selectable) == 100)
    #expect(credit(SportFamily.triathlon) == nil)
}

@Test func strength_shareSurvivesTheMemoryFileAndTheEditor() {
    var w = WeeklyStructure(from: withStrength(0.25).toDict())
    #expect(abs((w.strengthShare ?? 0) - 0.25) < 1e-9)
    w.setEffectiveRatio([.bike: 0.5, .run: 0.4, .strength: 0.1])
    #expect(abs((w.strengthShare ?? 0) - 0.1) < 1e-9)
    // Switched off it has no part of the week.
    w.chooseSports([.bike, .run])
    #expect(w.strengthShare == 0)
    #expect(structure([.bike, .strength]).strengthShare == nil)
}

// MARK: - The streak's goal

@Test @MainActor func goal_isThePlanTheOwnHoursOrWhatIsPlanned() {
    func goal(_ w: WeeklyStructure, tss: Double? = nil, _ scheduled: [WorkoutRecord] = []) -> Double? {
        WeeklyTargets.goal(scheduled: scheduled, weeklyStructure: w, atpPlan: tss.map { plan(tss: $0) }, weekOf: Date())
    }
    #expect(goal(structure([]), tss: 500) == 500)
    #expect(goal(withStrength(0.25), tss: 800) == 800)
    // 1.8 h of swimming at 81 TSS an hour, 4.5 of cycling at 50.41, 2.7 of running at 70.56: 146 + 227 + 191.
    #expect(goal(structure([])) == 564)
    let unset = WeeklyStructure()
    #expect(goal(unset) == nil)
    #expect(goal(unset, [strengthPlan(tss: 40)]) == 40)
}
