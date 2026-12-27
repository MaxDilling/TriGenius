import Foundation
import Testing
@testable import TriGenius

/// A half marathon with a goal of 100 min against a 300 s/km threshold: IF 1.0549, 185.5 TSS.
struct ATPRaceWeekTests {
    private let start = TrainingVolume.weekStart(of: Date(timeIntervalSince1970: 1_790_000_000))
    private let thresholds: PerformanceSnapshot = {
        var s = PerformanceSnapshot()
        s.lactateThrPaceSeconds = 300
        return s
    }()

    private func day(_ week: Int, _ weekday: Int) -> Date {
        Calendar.current.date(byAdding: .day, value: week * 7 + weekday, to: start)!
    }

    private func race(day weekday: Int, targetCTL: Double? = nil, legs: Bool = true) -> ATPEventInput {
        ATPEventInput(id: "a", name: "Race", date: day(11, weekday), eventType: .halfMarathon, priority: .a, targetCTL: targetCTL, notes: "",
                      legs: legs ? [RaceLeg(sport: .run, distanceMeters: 21_097.5, goalMinutes: 100)] : [])
    }

    private func plan(_ event: ATPEventInput, _ methodology: ATPMethodology, pin: Double? = nil, ramp: Double = 5) throws -> ATPPlan {
        let params = ATPParams(startDate: start, startingCTL: 50, methodology: methodology, recoveryCycle: 4,
                               maxRampRate: ramp, weeklyAverageTSS: 400)
        return try #require(ATPEngine.build(
            seasons: [params], events: [event], overrides: pin.map { [ATPWeekOverrideInput(weekStart: day(11, 0), pinnedTSS: $0, note: "")] } ?? [],
            thresholds: thresholds, history: [], today: start))
    }

    private var raceTSS: Double { RaceLoad.legs(race(day: 6).legs, effort: .race, thresholds: thresholds, bikeSpeed: .typical)[0].tss }

    @Test func theRaceLandsOnItsDayAndTrainingBeforeIt() {
        let week = ATPRaceWeek(legsByDay: [5: RaceLoad.legs(race(day: 5).legs, effort: .race, thresholds: thresholds, bikeSpeed: .typical)])
        #expect(week.trainingDays == [0, 1, 2, 3, 4])
        let daily = week.daily(week.tss + 100)
        #expect(daily[..<5].allSatisfy { abs($0 - 20) < 1e-9 })
        #expect(abs(daily[5] - week.tss) < 1e-9)
        #expect(daily[6] == 0)
        #expect(week.daily(50)[5] == 50)   // pinned below the race: nothing left for training
    }

    @Test func weeklyAverageKeepsTheBudgetAndAddsTheRace() throws {
        let with = try plan(race(day: 6), .weeklyTSS), without = try plan(race(day: 6, legs: false), .weeklyTSS)
        #expect(abs(raceTSS - 185.5) < 0.1)
        let (w, flat) = (with.weeks[11], without.weeks[11])
        #expect(w.period == .race)
        #expect(flat.race == nil)
        // 6 of 7 days at the light share, plus the race.
        #expect(w.plannedTSS > raceTSS + 0.5 * flat.plannedTSS && w.plannedTSS < raceTSS + flat.plannedTSS)
        #expect(!w.rampExceeded)
    }

    @Test(arguments: [2, 5, 6]) func theTargetIsTheFitnessOnRaceMorning(weekday: Int) throws {
        let event = race(day: weekday, targetCTL: 70)
        let plan = try plan(event, .targetCTL, ramp: 100)
        #expect(plan.missedTargets.isEmpty)
        let morning = try #require(plan.raceMorning(event))
        // The weekly solver and the daily curve differ by the anchor day and rounding only.
        #expect(abs(morning.ctl - 70) < 1.5)
        #expect(morning.tsb > 0)
        let after = try #require(plan.planCurve.last { $0.date <= event.date })
        #expect(after.ctl > morning.ctl + 2)
    }

    @Test func aPinnedRaceWeekStaysAsPinned() throws {
        #expect(try plan(race(day: 6, targetCTL: 70), .targetCTL, pin: 300).weeks[11].plannedTSS == 300)
        #expect(try plan(race(day: 6), .weeklyTSS, pin: 300).weeks[11].plannedTSS == 300)
    }

    /// Race day is endurance; only the training before it is divided.
    @Test func theRaceTakesNoStrength() throws {
        let plan = try plan(race(day: 6), .weeklyTSS)
        let load = ATPEngine.dailyPlannedLoad(weeks: plan.weeks, strengthShare: 0.25)
        let raceDay = try #require(load[day(11, 6)]), before = try #require(load[day(11, 5)])
        #expect(raceDay.strength == 0)
        #expect(abs(raceDay.tss - raceTSS) < 1e-9)
        #expect(abs(before.strength - 0.25 * before.total) < 1e-9)
    }

    /// The form a race is told from: ten more points of strength fitness and fatigue at the
    /// start of a plan without strength leave it as it was.
    @Test func strengthNeverMovesARaceForecastOfAPlanWithoutIt() throws {
        func morning(strength: Double) throws -> PMCPoint {
            let event = race(day: 6, targetCTL: 70)
            let params = ATPParams(startDate: start, startingCTL: nil, methodology: .targetCTL, recoveryCycle: 4, maxRampRate: 5, weeklyAverageTSS: 0)
            let history = [PMCPoint(date: start, endurance: .init(ctl: 50, atl: 50), strength: .init(ctl: strength, atl: strength))]
            let plan = try #require(ATPEngine.build(seasons: [params], events: [event], overrides: [], thresholds: thresholds,
                                                    history: history, today: start))
            return try #require(plan.raceMorning(event))
        }
        let with = try morning(strength: 10), without = try morning(strength: 0)
        #expect(with.ctl == without.ctl && with.tsb == without.tsb)
    }

    /// The run ring carries the race; the light training around it is divided as always.
    @MainActor @Test func theRaceCountsInItsOwnSport() throws {
        let plan = try plan(race(day: 6), .weeklyTSS)
        var structure = WeeklyStructure()
        structure.setEffectiveRatio([.swim: 0.2, .bike: 0.4, .run: 0.4])
        let t = WeeklyTargets.targets(scheduled: [], weeklyStructure: structure, atpPlan: plan, referenceDate: day(11, 0))
        let training = plan.weeks[11].plannedTSS - raceTSS
        #expect(abs((t[.bike]?.tss ?? 0) - 0.4 * training) <= 1)
        #expect(abs((t[.run]?.tss ?? 0) - 0.4 * training - raceTSS) <= 1)
    }
}
