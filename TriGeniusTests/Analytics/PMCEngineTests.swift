import Foundation
import Testing
@testable import TriGenius

// Golden-master pins for the TrainingPeaks EWMA model. Expected values are the
// closed-form CTL/ATL (42-day / 7-day time constants) for the given daily TSS.
// Update alongside Analytics/PMCEngine.swift.

private let cal = Calendar.current
private let today = cal.startOfDay(for: Date(timeIntervalSince1970: 1_700_000_000))

private func daysAgo(_ n: Int) -> Date { cal.date(byAdding: .day, value: -n, to: today)! }

@Test func emptyHistory_hasNoPoints() {
    let r = PMCEngine.compute(dailyLoad: [], today: today)
    #expect(r.points.isEmpty)
    #expect(r.snapshot == nil)
}

@Test func firstDay_appliesOneEWMAStep() {
    // Single 100-TSS day from zero: CTL = 100·(1−e^(−1/42)) ≈ 2.353,
    // ATL = 100·(1−e^(−1/7)) ≈ 13.312, TSB (yesterday's) = 0.
    let r = PMCEngine.compute(dailyLoad: [DailyLoad(date: today, load: .init(tss: 100))], today: today)
    let s = try! #require(r.snapshot)
    #expect(abs(s.ctl - 2.353) < 0.01)
    #expect(abs(s.atl - 13.312) < 0.01)
    #expect(s.tsb == 0)
}

@Test func steadyLoad_convergesToConstant() {
    // 100 TSS/day for long enough that both EWMAs settle: CTL ≈ ATL ≈ 100, TSB ≈ 0.
    let history = (0..<400).map { DailyLoad(date: daysAgo($0), load: .init(tss: 100)) }
    let s = try! #require(PMCEngine.compute(dailyLoad: history, today: today).snapshot)
    #expect(abs(s.ctl - 100) < 0.5)
    #expect(abs(s.atl - 100) < 0.5)
    #expect(abs(s.tsb) < 0.5)
}

@Test func bigSingleDay_drivesFormNegative() {
    // Fatigue (fast EWMA) outruns fitness after a hard day → next-day TSB < 0.
    let history = [DailyLoad(date: daysAgo(1), load: .init(tss: 0)), DailyLoad(date: today, load: .init(tss: 200))]
    let s = try! #require(PMCEngine.compute(dailyLoad: history, today: today).snapshot)
    #expect(s.atl > s.ctl)
}

@Test func project_continuesFromPlannedFutureTSS() {
    let history = PMCEngine.compute(dailyLoad: [DailyLoad(date: today, load: .init(tss: 100))], today: today).points
    let forecast = PMCEngine.project(
        history: history,
        plannedByDay: [cal.date(byAdding: .day, value: 1, to: today)!: TrainingLoad(tss: 80)],
        today: today
    )
    #expect(forecast.count == 1)
    #expect(forecast.first?.date == cal.date(byAdding: .day, value: 1, to: today))
}

@Test func project_emptyWhenNothingPlannedAhead() {
    let history = PMCEngine.compute(dailyLoad: [DailyLoad(date: today, load: .init(tss: 100))], today: today).points
    #expect(PMCEngine.project(history: history, plannedByDay: [:], today: today).isEmpty)
}

@Test func simulate_seedsThenDecaysWithZeroTSS() {
    // Seed CTL 100 at the anchor, then one zero-TSS day: CTL = 100·e^(−1/42) ≈ 97.647.
    let r = PMCEngine.simulate(from: PMCPoint(date: today, ctl: 100, atl: 60, tsb: 0), dailyLoad: [:],
                               through: cal.date(byAdding: .day, value: 1, to: today)!)
    #expect(r.count == 2)
    #expect(r.first?.ctl == 100)
    #expect(r.first?.tsb == 40)
    #expect(abs(r.last!.ctl - 97.647) < 0.01)
}

// MARK: Endurance and strength

/// 60 days of 70 TSS, plus 54 points every third day.
private func mixedLoad(strength: Bool = true) -> [DailyLoad] {
    (0..<60).map { DailyLoad(date: daysAgo($0), load: .init(tss: 70, strengthPoints: strength && $0 % 3 == 0 ? 54 : 0)) }
}

@Test func parts_areTheSameEWMASideBySideAndSumToTheTotal() {
    let split = PMCEngine.compute(dailyLoad: mixedLoad(), today: today).points
    // The total equals the EWMA of the day's two loads added up.
    let summed = PMCEngine.compute(dailyLoad: mixedLoad().map { DailyLoad(date: $0.date, load: .init(tss: $0.load.total)) },
                                   today: today).points
    #expect(split.count == 60)
    for (a, b) in zip(split, summed) {
        #expect(abs(a.ctl - b.ctl) < 1e-9)
        #expect(abs(a.atl - b.atl) < 1e-9)
        #expect(abs(a.tsb - b.tsb) < 1e-9)
    }
}

@Test func strengthPart_oneStep() {
    // 54 points on one day: CTL 54·(1−e^(−1/42)) = 1.2705, ATL 54·(1−e^(−1/7)) = 7.1888.
    let s = PMCEngine.compute(dailyLoad: [DailyLoad(date: today, load: .init(strengthPoints: 54))], today: today).snapshot!
    #expect(abs(s.strength.ctl - 1.2705) < 0.001)
    #expect(abs(s.strength.atl - 7.1888) < 0.001)
    #expect(s.endurance.ctl == 0)
    #expect(s.showsStrength)
}

@Test func strengthTSSCountsInTheStrengthPartAndIsNamed() {
    // Half the strength load from heart rate on the same day: 27 of 54 → half the CTL of
    // 60 days every third day.
    let load = mixedLoad().map { d in
        DailyLoad(date: d.date, load: .init(tss: d.load.tss, strengthPoints: d.load.strengthPoints / 2,
                                            strengthTSS: d.load.strengthPoints / 2))
    }
    let split = PMCEngine.compute(dailyLoad: load, today: today)
    let points = PMCEngine.compute(dailyLoad: mixedLoad(), today: today)
    #expect(abs(split.snapshot!.strength.ctl - points.snapshot!.strength.ctl) < 1e-9)
    #expect(split.snapshot!.endurance.ctl == points.snapshot!.endurance.ctl)
    #expect(split.strengthFromHeartRate == Int((points.snapshot!.strength.ctl / 2).rounded()))
    #expect(points.strengthFromHeartRate == 0)
}

@Test func enduranceIsUntouchedByStrength() {
    // Bit-identical: strength changes neither the endurance part nor, absent, the total.
    let with = PMCEngine.compute(dailyLoad: mixedLoad(), today: today)
    let without = PMCEngine.compute(dailyLoad: mixedLoad(strength: false), today: today)
    #expect(with.points.map(\.enduranceOnly.ctl) == without.points.map(\.ctl))
    #expect(with.points.map(\.enduranceOnly.atl) == without.points.map(\.atl))
    #expect(with.points.map(\.enduranceOnly.tsb) == without.points.map(\.tsb))
    #expect(without.snapshot?.showsStrength == false)
}

@Test func shownParts_addUpToTheShownTotal() {
    // 50.4 + 14.4 = 64.8: shown 65 = 50 + 15, never 50 + 14.
    let p = PMCPoint(date: today, endurance: .init(ctl: 50.4), strength: .init(ctl: 14.4))
    let shown = p.shown(\.ctl)
    #expect(shown.total == 65)
    #expect(shown.endurance == 50)
    #expect(shown.strength == 15)
}

@Test func project_carriesBothPartsForward() {
    let history = PMCEngine.compute(dailyLoad: mixedLoad(), today: today).points
    let tomorrow = cal.date(byAdding: .day, value: 1, to: today)!
    let p = PMCEngine.project(history: history, plannedByDay: [tomorrow: .init(strengthPoints: 54)], today: today).first!
    let last = history.last!
    #expect(abs(p.endurance.ctl - last.endurance.ctl * exp(-1.0 / 42)) < 1e-9)
    #expect(abs(p.strength.ctl - (54 + (last.strength.ctl - 54) * exp(-1.0 / 42))) < 1e-9)
}

@Test func simulate_keepsThePartsApart() {
    // One day of 54 strength points from CTL 20: 54 + (20 − 54)·e^(−1/42) = 20.800; endurance only decays.
    let r = PMCEngine.simulate(from: PMCPoint(date: today, endurance: .init(ctl: 100), strength: .init(ctl: 20)),
                               dailyLoad: [cal.date(byAdding: .day, value: 1, to: today)!: .init(strengthPoints: 54)],
                               through: cal.date(byAdding: .day, value: 1, to: today)!)
    #expect(abs(r.last!.strength.ctl - 20.800) < 0.001)
    #expect(abs(r.last!.endurance.ctl - 97.647) < 0.001)
}

/// A plan that doesn't count strength is not moved by any of it, to the digit.
@MainActor
@Test func seasonPlanWithoutAShare_isTheSameWithAndWithoutStrength() {
    func plan(_ load: [DailyLoad]) -> ATPPlan? {
        let race = ATPEventInput(id: "a", name: "A", date: cal.date(byAdding: .day, value: 90, to: today)!,
                                 eventType: .triOlympic, priority: .a, targetCTL: 60, notes: "")
        // No starting CTL: the plan takes it from the history it is given.
        let params = ATPParams(startDate: TrainingVolume.weekStart(of: daysAgo(30)), startingCTL: nil,
                               methodology: .targetCTL, recoveryCycle: 4, maxRampRate: 7, weeklyAverageTSS: 0)
        return ATPEngine.build(seasons: [params], events: [race], overrides: [],
                               history: PMCEngine.compute(dailyLoad: load, today: today).points, today: today)
    }
    let with = plan(mixedLoad()), without = plan(mixedLoad(strength: false))
    #expect(with != nil)
    #expect(with?.weeks.map(\.plannedTSS) == without?.weeks.map(\.plannedTSS))
    #expect(with?.planCurve.map(\.ctl) == without?.planCurve.map(\.ctl))
    #expect(with?.planCurve.map(\.tsb) == without?.planCurve.map(\.tsb))
    #expect(with?.detrainingCurve.map(\.ctl) == without?.detrainingCurve.map(\.ctl))
    #expect(with?.actualCurve.map(\.ctl) == without?.actualCurve.map(\.ctl))
    #expect(with?.loadUnit == "TSS")
}
