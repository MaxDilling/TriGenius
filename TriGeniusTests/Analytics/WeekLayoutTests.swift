import Testing
import Foundation
@testable import TriGenius

// Pins the layout of the free days: which days are free, the load each week still needs, and
// where the sessions go. Monday 2026-06-01 is "today" unless a case says otherwise, so the
// horizon is that whole week.

private func day(_ ymd: String) -> Date { DateFormatter.ymd.date(from: ymd)! }
private let monday = day("2026-06-01")

private func input(_ change: (inout WeekLayout.Input) -> Void = { _ in }) -> WeekLayout.Input {
    var input = WeekLayout.Input(today: monday)
    input.targets = [monday: [.run: 150]]
    input.habits = [.run: .init(sessionsPerWeek: 3, largestTSS: 90)]
    change(&input)
    return input
}

private func summary(_ layout: WeekLayout) -> [String] {
    layout.slots.map { "\(DateFormatter.ymd.string(from: $0.date).suffix(2)) \($0.family.rawValue) \($0.kind.rawValue) \(Int($0.tss))" }
}

// Three runs: 1.6 + 1 + 1 parts of 150. The long one takes the last weekend day, the hard
// one the first day away from the other runs, the easy one the next with no run beside it.
@Test func weekLayout_longOnWeekendQualityAndEasyApart() {
    #expect(summary(WeekLayout(input())) == ["01 run quality 42", "03 run easy 42", "07 run long 67"])
}

@Test func weekLayout_countsWhatIsPlannedAndLeavesItsDayAlone() {
    let layout = WeekLayout(input { $0.fixed = [.init(date: day("2026-06-02"), family: .run, tss: 60)] })
    // 90 TSS left over two runs, none on the 2nd.
    #expect(layout.days[1].state == .planned)
    #expect(layout.slots.map(\.tss).reduce(0, +) == 90)
    #expect(!layout.slots.contains { $0.date == day("2026-06-02") })
}

@Test func weekLayout_nothingWhenTheWeekIsFull() {
    let layout = WeekLayout(input { $0.fixed = [.init(date: day("2026-06-02"), family: .run, tss: 140)] })
    #expect(layout.slots.isEmpty)   // 10 TSS left, below `leastTSS`
}

@Test func weekLayout_respectsRestDayCalendarAndClosedDays() {
    let layout = WeekLayout(input {
        $0.restWeekday = 2                                       // Monday
        $0.closed = [day("2026-06-07"): .calendar, day("2026-06-03"): .filledBefore]
    })
    #expect(layout.days.map(\.state) == [.restDay, .free, .filledBefore, .free, .free, .free, .calendar])
    #expect(Set(layout.slots.map(\.date)).isDisjoint(with: [monday, day("2026-06-07"), day("2026-06-03")]))
    #expect(layout.slots.count == 3)
}

@Test func weekLayout_leavesOneDayOfTheWeekWithoutTraining() {
    let layout = WeekLayout(input {
        $0.targets = [monday: [.swim: 100, .bike: 300, .run: 200]]
        $0.habits = [.swim: .init(sessionsPerWeek: 3, largestTSS: 60), .bike: .init(sessionsPerWeek: 3, largestTSS: 150),
                     .run: .init(sessionsPerWeek: 4, largestTSS: 90)]
    })
    #expect(layout.slots.count == 6)
}

@Test func weekLayout_neverAboveTenPercentOverTheLargest() {
    let layout = WeekLayout(input { $0.targets = [monday: [.run: 500]] })
    #expect(layout.slots.allSatisfy { $0.tss <= 99 })
}

@Test func weekLayout_nothingHardNextToAHardDay() {
    let layout = WeekLayout(input {
        $0.fixed = [.init(date: day("2026-06-03"), family: .bike, tss: 80, isHard: true)]
        $0.habits[.run]?.largestTSS = 60
    })
    let hard = layout.slots.filter(\.isHard).map(\.date)
    #expect(hard == [monday])
}

@Test func weekLayout_hardOnlyWhereTheTissueIsClear() {
    let layout = WeekLayout(input { input in
        for offset in 0..<4 { input.loaded[Calendar.current.date(byAdding: .day, value: offset, to: monday)!] = [.run] }
    })
    #expect(layout.slots.first(where: \.isHard)?.date == day("2026-06-05"))
}

@Test func weekLayout_nothingHardInDeepFatigueAndOneInALighterWeek() {
    #expect(WeekLayout(input { $0.isDeeplyFatigued = true }).slots.filter(\.isHard).isEmpty)
    #expect(WeekLayout.hardLimit(isLighterWeek: true, isDeeplyFatigued: false) == 1)
    #expect(WeekLayout.hardLimit(isLighterWeek: false, isDeeplyFatigued: false) == 2)
}

// From Thursday on the next week shows only its first three of seven open days.
@Test func weekLayout_nextWeekGetsItsShareOfTheLoad() {
    let nextMonday = day("2026-06-08")
    let layout = WeekLayout(input {
        $0.today = day("2026-06-04")
        $0.targets = [nextMonday: [.run: 140]]
        $0.habits = [.run: .init(sessionsPerWeek: 3, largestTSS: 90)]
    })
    #expect(layout.slots.map(\.tss).reduce(0, +) == 60)   // 140 × 3/7
    #expect(layout.slots.allSatisfy { $0.date >= nextMonday })
}

// Saturday, two of the usual three runs missed: 1.6 of the week's average session, not all 150.
@Test func weekLayout_whatWasMissedIsNotMadeUp() {
    let layout = WeekLayout(input {
        $0.today = day("2026-06-06")
        $0.closed = [day("2026-06-07"): .calendar]
        $0.habits[.run]?.largestTSS = 200
    })
    #expect(summary(layout) == ["06 run easy 80"])   // 1.6 × 150 / 3
}

// 48 TSS a week, of which 3/7 would be a quarter of an hour: one session of half an hour.
@Test func weekLayout_smallLoadIsNotSplit() {
    let nextMonday = day("2026-06-08")
    let layout = WeekLayout(input {
        $0.today = day("2026-06-04")
        $0.targets = [nextMonday: [.run: 48]]
    })
    #expect(layout.slots.map(\.minutes) == [30])
}

@Test func weekLayout_strengthNeverBeforeAHardDay() {
    let layout = WeekLayout(input {
        $0.trainsStrength = true
        $0.habits[.strength] = .init(sessionsPerWeek: 1, largestTSS: 0)
        $0.targets = [:]
        $0.fixed = [.init(date: day("2026-06-02"), family: .run, tss: 110, isHard: true)]
    })
    #expect(summary(layout) == ["03 strength strength 0"])
}

// MARK: Strength with a weekly goal

/// 90 points over the usual two sessions: 45 each, 15 hard sets in 50 minutes.
@Test func weekLayout_strengthIsSizedInHardSets() {
    let layout = WeekLayout(input {
        $0.trainsStrength = true
        $0.countsStrength = true
        $0.targets = [monday: [.strength: 90]]
        $0.habits = [.strength: .init(sessionsPerWeek: 2, largestTSS: 60)]
    })
    #expect(summary(layout) == ["01 strength strength 45", "02 strength strength 45"])
    #expect(layout.slots.map(\.sets) == [15, 15])
    #expect(layout.slots.map(\.minutes) == [50, 50])
}

/// What is done counts, sets are whole, and no session grows more than 10 % over the largest:
/// 100 − 40 = 60, at most 1.1 × 45 = 49.5 → 17 sets = 51.
@Test func weekLayout_strengthCountsWhatIsDoneAndStaysWithinItsStep() {
    let layout = WeekLayout(input {
        $0.trainsStrength = true
        $0.countsStrength = true
        $0.targets = [monday: [.strength: 100]]
        $0.habits = [.strength: .init(sessionsPerWeek: 2, largestTSS: 45)]
        $0.fixed = [.init(date: monday, family: .strength, tss: 40)]
    })
    #expect(summary(layout) == ["02 strength strength 51"])
    #expect(layout.slots.first?.isHard == false)
}

@Test func weekLayout_noStrengthOnceItsGoalIsReached() {
    let layout = WeekLayout(input {
        $0.trainsStrength = true
        $0.countsStrength = true
        $0.targets = [monday: [.strength: 60]]
        $0.fixed = [.init(date: monday, family: .strength, tss: 54)]
    })
    #expect(layout.slots.isEmpty)
}

// MARK: Recovery week

// The endurance slots already hold the recovery target, so `Deload` leaves them; a strength
// session is written in full and gets the app's one cut.
@Test func weekLayout_recoveryWeekIsCutOnce() {
    #expect(WeekLayout.deload(.run, inRecovery: true, countsStrength: false) == .off)
    #expect(WeekLayout.deload(.strength, inRecovery: true, countsStrength: false) == .season)
    #expect(WeekLayout.deload(.run, inRecovery: false, countsStrength: false) == .season)
    func isCut(_ family: SportFamily) -> Bool {
        Deload.isPending(WeekLayout.deload(family, inRecovery: true, countsStrength: false), family: family, date: monday, recovery: [monday], now: monday)
    }
    #expect(!isCut(.run) && !isCut(.bike) && !isCut(.swim) && isCut(.strength))
    // With a weekly goal strength is sized to the recovery week too.
    #expect(WeekLayout.deload(.strength, inRecovery: true, countsStrength: true) == .off)
    #expect(WeekLayout.deload(.strength, inRecovery: false, countsStrength: true) == .season)
}

@Test func weekLayout_recoveryWeekHasNoLongSession() {
    let layout = WeekLayout(input { $0.recovery = [monday] })
    #expect(layout.slots.map(\.tss).reduce(0, +) == 150)
    #expect(!layout.slots.contains { $0.kind == .long })
    #expect(layout.slots.filter(\.isHard).count == 1)
}

// MARK: Ids and rest day

@Test func weekLayout_planIdIsTheSameEverywhereAndNoSeries() {
    let id = WeekLayout.planId(day: monday)
    #expect(id == "local:auto-2026-06-01")
    #expect(Recurrence.slot(ofPlan: id) == nil)
    #expect(WeekLayout.isFilled(planId: id))
    #expect(!WeekLayout.isFilled(planId: Recurrence.planId(template: "auto", day: "2026-06-01")))
}

@Test func weekLayout_readsTheRestDayInTheAthletesWords() {
    let locales = [Locale(identifier: "en"), Locale(identifier: "de")]
    #expect(WeekLayout.weekday(named: "Monday", locales: locales) == 2)
    #expect(WeekLayout.weekday(named: "freitags frei", locales: locales) == 6)
    #expect(WeekLayout.weekday(named: "Monday or Friday", locales: locales) == nil)
    #expect(WeekLayout.weekday(named: "flexible", locales: locales) == nil)
}
