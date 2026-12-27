import Foundation
import Testing
@testable import TriGenius

// Golden-master pins for the ATP engine. Update alongside Analytics/ATPEngine.swift
// (+ ATPConstants.swift shape constants).

private let cal = Calendar.current
private func monday() -> Date { TrainingVolume.weekStart(of: Date(timeIntervalSince1970: 1_700_000_000)) }
private func weeks(_ from: Date, _ n: Int) -> Date { cal.date(byAdding: .weekOfYear, value: n, to: from)! }

private func params(_ start: Date, ctl: Double? = nil, method: ATPMethodology = .weeklyTSS, avg: Double = 0,
                    ramp: Double = 7) -> ATPParams {
    ATPParams(startDate: start, startingCTL: ctl, methodology: method,
              recoveryCycle: 4, maxRampRate: ramp, weeklyAverageTSS: avg)
}
private func event(_ date: Date, _ prio: ATPEventPriority, ctl: Double? = nil) -> ATPEventInput {
    ATPEventInput(id: UUID().uuidString, name: "E", date: date, eventType: .triOlympic,
                  priority: prio, targetCTL: ctl, notes: "")
}

@Test func estimateStartingCTL_perSportPerHour() {
    // Appendix A: CTL per weekly hour — triathlete 8, cyclist 7, runner 9.
    #expect(ATPEngine.estimateStartingCTL(weeklyHours: 10, sport: "triathlete") == 80)
    #expect(ATPEngine.estimateStartingCTL(weeklyHours: 10, sport: "cyclist") == 70)
    #expect(ATPEngine.estimateStartingCTL(weeklyHours: 5, sport: "runner") == 45)
}

@Test func plannedCTL_andFitnessGap_readTheCurvesOnTheDay() {
    let s = monday()
    let day = { (n: Int) in cal.date(byAdding: .day, value: n, to: s)! }
    let plan = ATPPlan(weeks: [], planCurve: (0..<10).map { PMCPoint(date: day($0), ctl: Double(40 + $0), atl: 0, tsb: 0) },
                       detrainingCurve: [], actualCurve: (0..<5).map { PMCPoint(date: day($0), ctl: 38, atl: 0, tsb: 0) },
                       completedTSSByWeek: [:], events: [], maxRampRate: 7, strengthShare: nil)
    #expect(plan.plannedCTL(on: day(-1)) == nil)
    #expect(plan.plannedCTL(on: day(6).addingTimeInterval(14 * 3600)) == 46)
    #expect(plan.fitnessGap(on: day(-1)) == nil)
    #expect(plan.fitnessGap(on: day(3)) == -5)   // 38 − 43
}

@Test func rampWarnings_dropWeeksAlreadyOver() {
    let s = monday()
    let week = { (i: Int, exceeded: Bool) in
        ATPWeekPlan(weekStart: weeks(s, i), period: .base1, periodWeekIndex: i, isRecovery: false, isTaper: false,
                    plannedTSS: 500, rampRate: 8, rampExceeded: exceeded, pinned: false,
                    weeksToNextEvent: nil, nextEventID: nil)
    }
    let plan = ATPPlan(weeks: [week(0, true), week(1, true), week(2, false), week(3, true)],
                       planCurve: [], detrainingCurve: [], actualCurve: [],
                       completedTSSByWeek: [:], events: [], maxRampRate: 7, strengthShare: nil)
    // Today is Sunday of week 1: week 0 is over, week 1 still current.
    let today = cal.date(byAdding: .day, value: 13, to: s)!
    #expect(plan.rampWarnings(asOf: today).map(\.weekStart) == [weeks(s, 1), weeks(s, 3)])
}

@Test func build_nilWithoutAnchorEvent() {
    let s = monday()
    #expect(ATPEngine.build(seasons: [params(s, ctl: 40, method: .weeklyTSS, avg: 600)],
                            events: [], overrides: [], history: []) == nil)
}

@Test func weeklyTSS_respectsPinAndStaysNonNegative() {
    let s = monday()
    let shells = ATPPeriodization.layout(params: params(s, avg: 600), events: [event(weeks(s, 10), .a)])
    let result = ATPEngine.weeklyTSS(
        shells: shells,
        params: params(s, ctl: 40, method: .weeklyTSS, avg: 600),
        overrides: [ATPWeekOverrideInput(weekStart: s, pinnedTSS: 0, note: "Urlaub")])
    #expect(result[0].plannedTSS == 0)
    #expect(result[0].pinned)
    #expect(result.allSatisfy { $0.plannedTSS >= 0 })
    // Pinning week 0 to 0 pushes its budget onto the free weeks: their mean clears
    // the weekly average.
    let free = result.dropFirst()
    #expect(free.reduce(0) { $0 + $1.plannedTSS } / Double(free.count) > 600)
}

@Test func weeklyTSS_flagsRampExceeded() {
    let s = monday()
    let shells = ATPPeriodization.layout(params: params(s, avg: 600), events: [event(weeks(s, 10), .a)])
    // A tiny ceiling → ramping weeks trip the flag; a huge one → none do.
    let strict = ATPParams(startDate: s, startingCTL: 40, methodology: .weeklyTSS,
                           recoveryCycle: 4, maxRampRate: 0.5, weeklyAverageTSS: 600)
    #expect(ATPEngine.weeklyTSS(shells: shells, params: strict, overrides: []).contains { $0.rampExceeded })
    let loose = ATPParams(startDate: s, startingCTL: 40, methodology: .weeklyTSS,
                          recoveryCycle: 4, maxRampRate: 1000, weeklyAverageTSS: 600)
    #expect(ATPEngine.weeklyTSS(shells: shells, params: loose, overrides: []).allSatisfy { !$0.rampExceeded })
}

@Test func targetCTL_lowerEventNeverReducesTraining() {
    let s = monday()
    let aWeek = weeks(s, 16), bWeek = weeks(s, 8)
    // Same shells for both so we compare only the TSS solve.
    let shells = ATPPeriodization.layout(params: params(s), events: [event(bWeek, .b), event(aWeek, .a)])
    let p = params(s, ctl: 40, method: .targetCTL)
    let high = ATPEngine.targetCTL(shells: shells, params: p, events: [event(aWeek, .a, ctl: 90)], overrides: [])
    // A low-CTL event placed before the A must not pull any week down.
    let both = ATPEngine.targetCTL(shells: shells, params: p,
                                   events: [event(bWeek, .b, ctl: 30), event(aWeek, .a, ctl: 90)], overrides: [])
    for (a, b) in zip(high, both) { #expect(b.plannedTSS >= a.plannedTSS - 0.5) }
}

/// A race that is over, with one free week before its pinned ones, needs a steep build. It
/// ends with that race: the A race eight months later is reached, not overshot.
@Test func targetCTL_anEarlyEventEndsWithItsWeek() throws {
    let s = monday()
    let early = weeks(s, 8), b = weeks(s, 16), a = weeks(s, 46)
    let plan = try #require(ATPEngine.build(
        seasons: [params(s, ctl: 55, method: .targetCTL, ramp: 100)],
        events: [event(early, .b, ctl: 60), event(b, .b, ctl: 53), event(a, .a, ctl: 60)],
        overrides: (1...11).filter { $0 != 7 }.map { ATPWeekOverrideInput(weekStart: weeks(s, $0), pinnedTSS: 350, note: "") },
        history: []))
    func ctl(endOf week: Int) throws -> Double {
        try #require(plan.plannedCTL(on: weeks(s, week + 1).addingTimeInterval(-43_200)))
    }
    #expect(abs(try ctl(endOf: 8) - 60) < 1)
    #expect(try ctl(endOf: 16) > 52)
    #expect(abs(try ctl(endOf: 46) - 60) < 1)
    #expect(try #require(plan.planCurve.map(\.ctl).max()) < 95)
}

/// Fitness far above the next target is held at the target, not left to decay in idle weeks.
@Test func targetCTL_aLowerTargetKeepsTraining() throws {
    let s = monday()
    let events = [event(weeks(s, 16), .a, ctl: 100), event(weeks(s, 22), .a, ctl: 50)]
    let plan = try #require(ATPEngine.build(seasons: [params(s, ctl: 60, method: .targetCTL)], events: events, overrides: [], history: []))
    #expect(plan.weeks[17...22].allSatisfy { $0.plannedTSS > 0 })
    #expect(try #require(plan.plannedCTL(on: weeks(s, 22))) >= 49)
}

/// 53 in the running week from 31 would take over 1100 TSS. The plan ramps by the 7 allowed
/// and says that the target is missed; the race eight months later is reached.
@Test func targetCTL_neverRampsFasterThanAllowed() throws {
    let s = monday()
    let near = event(weeks(s, 0).addingTimeInterval(3 * 86_400), .b, ctl: 53), far = event(weeks(s, 30), .a, ctl: 60)
    let plan = try #require(ATPEngine.build(seasons: [params(s, ctl: 31, method: .targetCTL)], events: [near, far],
                                            overrides: [], history: [], today: s))
    #expect(plan.weeks.allSatisfy { !$0.rampExceeded })
    #expect(abs(plan.weeks[0].rampRate - 7) < 0.05)
    #expect(plan.missedTargets.map(\.event.id) == [near.id])
    // The curve's first day is the starting fitness itself, so the week adds six days of load.
    #expect(abs(try #require(plan.missedTargets.first).ctl - 37) < 0.1)
    #expect(abs(try #require(plan.plannedCTL(on: weeks(s, 31).addingTimeInterval(-43_200))) - 60) < 1)
}

// MARK: Seasons

private func finished(_ plan: ATPPlan, before today: Date) -> [FinishedWeek] {
    plan.weeks.filter { $0.weekStart < today }.map {
        FinishedWeek(weekStart: $0.weekStart, goal: 0, isBreak: false,
                     plan: .init(load: $0.plannedTSS, period: $0.period, isRecovery: $0.isRecovery, isTaper: $0.isTaper))
    }
}

/// Weeks that end leave the ones to come as they were; a new target moves only those.
@Test(arguments: [ATPMethodology.weeklyTSS, .targetCTL]) func aChangeAppliesFromTheRunningWeekOn(method: ATPMethodology) throws {
    let s = monday(), today = weeks(s, 10)
    func plan(_ target: Double, finished: [FinishedWeek] = []) throws -> ATPPlan {
        try #require(ATPEngine.build(seasons: [params(s, ctl: 40, method: method, avg: target * 7)], events: [event(weeks(s, 24), .a, ctl: target)],
                                     overrides: [], finished: finished, history: [], today: today))
    }
    let before = try plan(60), kept = finished(before, before: today)
    #expect(kept.count == 10)
    let same = try plan(60, finished: kept)
    #expect(zip(before.weeks, same.weeks).allSatisfy { abs($0.plannedTSS - $1.plannedTSS) <= 2 })
    #expect(before.weeks.map(\.periodWeekIndex) == same.weeks.map(\.periodWeekIndex))
    let raised = try plan(70, finished: kept)
    #expect(raised.weeks.prefix(10).map(\.plannedTSS) == before.weeks.prefix(10).map(\.plannedTSS))
    #expect(zip(raised.weeks, before.weeks).dropFirst(10).allSatisfy { $0.plannedTSS > $1.plannedTSS })
    if method == .targetCTL {
        #expect(abs(try #require(raised.plannedCTL(on: weeks(s, 25).addingTimeInterval(-43_200))) - 70) < 1)
    }
}

/// A new season starts from the actual 31, whatever the old one had planned, and trains for
/// the events after its start.
@Test func aNewSeasonStartsFromTheActualFitness() throws {
    let s = monday(), start = weeks(s, 10)
    var next = params(start, method: .targetCTL)
    next.id = "season"
    let old = event(weeks(s, 6), .a, ctl: 80), race = event(weeks(s, 30), .a, ctl: 60)
    let history = (0..<70).map { day in
        PMCPoint(date: cal.date(byAdding: .day, value: day, to: s)!, endurance: PMCValues(ctl: 31, atl: 31), strength: PMCValues())
    } + [PMCPoint(date: start, endurance: PMCValues(ctl: 31, atl: 25), strength: PMCValues())]
    let plan = try #require(ATPEngine.build(seasons: [next, params(s, ctl: 55, method: .targetCTL)], events: [old, race],
                                            overrides: [], history: history, today: start))
    #expect(plan.newSeasons == [start])
    #expect(plan.weeks.map(\.weekStart) == plan.weeks.map(\.weekStart).sorted())
    #expect(plan.weeks.count { $0.weekStart < start } == 8)   // up to the old race and its transition week
    #expect(plan.weeks.first { $0.weekStart == start } != nil)
    #expect(plan.plannedCTL(on: start) == 31)
    #expect(plan.planCurve.map(\.date) == Array(Set(plan.planCurve.map(\.date))).sorted())
    #expect(plan.missedTargets.isEmpty)
    #expect(try #require(plan.planCurve.filter { $0.date > start }.map(\.ctl).max()) < 95)
}

/// The weeks of a season whose race was deleted stay.
@Test func finishedWeeksOutliveTheirEvent() throws {
    let s = monday(), today = weeks(s, 5)
    let before = try #require(ATPEngine.build(seasons: [params(s, ctl: 40, method: .targetCTL)], events: [event(weeks(s, 12), .a, ctl: 60)],
                                              overrides: [], history: [], today: today))
    let after = try #require(ATPEngine.build(seasons: [params(s, ctl: 40, method: .targetCTL)], events: [], overrides: [],
                                             finished: finished(before, before: today), history: [], today: today))
    #expect(after.weeks.map(\.plannedTSS) == before.weeks.prefix(5).map(\.plannedTSS))
}

@Test func targetCTL_progressiveLoadWithRecoveryDips() {
    let s = monday()
    let ev = weeks(s, 30)   // far event: room for a gentle progressive climb
    let shells = ATPPeriodization.layout(params: params(s), events: [event(ev, .a)])
    let p = params(s, ctl: 30, method: .targetCTL)
    let result = ATPEngine.targetCTL(shells: shells, params: p, events: [event(ev, .a, ctl: 90)], overrides: [])
    // Recovery week is a real dip below the load week before it in its block.
    if let ri = result.firstIndex(where: { $0.isRecovery && $0.plannedTSS > 0 }), ri > 0 {
        #expect(result[ri].plannedTSS < result[ri - 1].plannedTSS)
    }
    // Progressive overload: a late build load week outweighs the first base load week.
    let loads = result.filter { $0.period.isBaseOrBuild && !$0.isRecovery && !$0.isTaper }
    #expect(loads.count >= 2)
    #expect(loads.last!.plannedTSS > loads.first!.plannedTSS)
}

@Test func targetCTL_pinnedRestWeekStillReachesTarget() {
    let s = monday()
    let ev = weeks(s, 16)
    let restWeek = weeks(s, 4)
    let plan = try! #require(ATPEngine.build(
        seasons: [params(s, ctl: 40, method: .targetCTL)],
        events: [event(ev, .a, ctl: 70)],
        overrides: [ATPWeekOverrideInput(weekStart: restWeek, pinnedTSS: 0, note: "Urlaub")], history: []))
    // Pin honoured verbatim, and the free weeks re-solve around it so the target is still
    // hit — the P1 regression (a pin used to make the target unreachable).
    #expect(plan.weeks.first { $0.weekStart == restWeek }!.plannedTSS == 0)
    let weekEnd = cal.date(byAdding: .day, value: 6, to: TrainingVolume.weekStart(of: ev))!
    let pt = try! #require(plan.planCurve.last(where: { $0.date <= weekEnd }))
    #expect(abs(pt.ctl - 70) < 3)
}

@Test func targetCTL_planCurveHitsTarget() {
    let s = monday()
    let ev = weeks(s, 12)
    let plan = try! #require(ATPEngine.build(
        seasons: [params(s, ctl: 40, method: .targetCTL)],
        events: [event(ev, .a, ctl: 55)], overrides: [], history: []))
    // The plan-CTL curve should reach the target by the end of the event week.
    let weekEnd = cal.date(byAdding: .day, value: 6, to: TrainingVolume.weekStart(of: ev))!
    let pt = try! #require(plan.planCurve.last(where: { $0.date <= weekEnd }))
    #expect(abs(pt.ctl - 55) < 2)
}

// MARK: Strength in the plan

@Test func dailyLoad_givesStrengthItsShare() {
    let s = monday()
    let week = ATPWeekPlan(weekStart: s, period: .base1, periodWeekIndex: 1, isRecovery: false, isTaper: false, plannedTSS: 700,
                           rampRate: 0, rampExceeded: false, pinned: false, weeksToNextEvent: nil, nextEventID: nil)
    let load = ATPEngine.dailyPlannedLoad(weeks: [week], strengthShare: 0.25)
    #expect(load[cal.startOfDay(for: s)] == TrainingLoad(tss: 75, strengthPoints: 25))
    #expect(ATPEngine.dailyPlannedLoad(weeks: [week])[cal.startOfDay(for: s)] == TrainingLoad(tss: 100))
}

/// A quarter of strength joins a plan of 450 TSS a week, or one from CTL 30 to 60: the
/// numbers grow by a third, to 600 or 40 → 80, and three quarters of every week are what the week was.
@Test(arguments: [ATPMethodology.weeklyTSS, .targetCTL]) func aShareKeepsTheEnduranceOfEveryWeek(method: ATPMethodology) throws {
    let s = monday(), scale = StrengthInPlan.scale(share: 0.25)
    #expect(scale(450) == 600 && scale(30) == 40 && scale(60) == 80)
    func plan(_ scale: (Double) -> Double, share: Double?) throws -> ATPPlan {
        try #require(ATPEngine.build(seasons: [params(s, ctl: scale(30), method: method, avg: scale(450), ramp: 7 / (1 - (share ?? 0)))],
                                     events: [event(weeks(s, 16), .a, ctl: scale(60))],
                                     overrides: [ATPWeekOverrideInput(weekStart: weeks(s, 5), pinnedTSS: scale(150), note: "")],
                                     history: [], strengthShare: share, today: s))
    }
    let before = try plan({ $0 }, share: nil), after = try plan(scale, share: 0.25)
    #expect(before.weeks.count == after.weeks.count)
    for (a, b) in zip(before.weeks, after.weeks) { #expect(abs(b.plannedTSS * 0.75 - a.plannedTSS) < 1) }
    for (a, b) in zip(before.planCurve, after.planCurve) {
        #expect(abs(a.ctl - b.endurance.ctl) < 0.15)
        #expect(abs(a.tsb - b.endurance.tsb) < 0.3)
    }
    #expect(after.loadUnit == "points")
}

/// The same from the athlete's own fitness, 30 of endurance and hardly any strength yet.
@Test func aShareToGrowIntoKeepsTheEnduranceOfEveryWeek() throws {
    let s = monday()
    func plan(target: Double, share: Double?) throws -> [ATPWeekPlan] {
        try #require(ATPEngine.build(seasons: [params(s, method: .targetCTL, ramp: 7 / (1 - (share ?? 0)))], events: [event(weeks(s, 9), .a, ctl: target)], overrides: [],
                                     history: [PMCPoint(date: s, endurance: .init(ctl: 30, atl: 30), strength: .init(ctl: 1, atl: 1))],
                                     strengthShare: share, today: s)).weeks
    }
    for (a, b) in zip(try plan(target: 60, share: nil), try plan(target: 80, share: 0.25)) {
        #expect(abs(b.plannedTSS * 0.75 - a.plannedTSS) < 1)
    }
}

/// Actual fitness 40 + 10: a plan that counts strength starts from and is compared with 50.
@Test func aPlanWithStrengthReadsBothPartsOfFitness() throws {
    let s = monday()
    let history = [PMCPoint(date: s, endurance: .init(ctl: 40, atl: 40), strength: .init(ctl: 10, atl: 10))]
    func plan(_ share: Double?) throws -> ATPPlan {
        try #require(ATPEngine.build(seasons: [params(s, method: .targetCTL)], events: [event(weeks(s, 10), .a, ctl: 60)], overrides: [],
                                     history: history, strengthShare: share, today: s))
    }
    #expect(try plan(0.2).planCurve.first?.ctl == 50)
    #expect(try plan(0.2).fitnessGap(on: s) == 0)
    #expect(try plan(nil).planCurve.first?.ctl == 40)
    #expect(try plan(nil).actualCurve.first?.ctl == 40)
}
