import Testing
import Foundation
@testable import TriGenius

// Pins what the app refuses of a proposed week. The layout is `WeekLayoutTests`' plain one:
// a hard 42 on Monday, an easy 42 on Wednesday, a long 67 on Sunday, 150 TSS in all.

private func day(_ ymd: String) -> Date { DateFormatter.ymd.date(from: ymd)! }
private let mon = day("2026-06-01"), tue = day("2026-06-02"), wed = day("2026-06-03"), sun = day("2026-06-07")

private func layout(_ change: (inout WeekLayout.Input) -> Void = { _ in }) -> WeekLayout {
    var input = WeekLayout.Input(today: mon)
    input.targets = [mon: [.run: 150]]
    input.habits = [.run: .init(sessionsPerWeek: 3, largestTSS: 90)]
    change(&input)
    return WeekLayout(input)
}

private func run(_ date: Date, _ tss: Double, hard: Bool = false) -> PlanCheck.Session {
    .init(date: date, family: .run, tss: tss, isHard: hard)
}

private func problems(_ sessions: [PlanCheck.Session], _ layout: WeekLayout = layout()) -> [PlanCheck.Problem] {
    PlanCheck.problems(sessions, for: layout, sports: [.run, .strength])
}

private let good = [run(mon, 45, hard: true), run(wed, 40), run(sun, 70)]

@Test func planCheck_acceptsAWeekThatFits() {
    #expect(problems(good).isEmpty)
}

// 151 needed: 10 % either way is 15.
@Test func planCheck_weeklyLoadWithinTenPercent() {
    #expect(problems([run(mon, 45, hard: true), run(wed, 50), run(sun, 71)]).isEmpty)
    let tooMuch = problems([run(mon, 45, hard: true), run(wed, 80), run(sun, 70)])
    #expect(tooMuch.count == 1)
    #expect(tooMuch.first?.days == [wed])   // furthest above its place
    // Too little is worth a second try but no reason to leave a session out.
    let tooLittle = problems([run(mon, 45, hard: true), run(wed, 20), run(sun, 40)])
    #expect(tooLittle.map(\.days) == [[]])
}

@Test func planCheck_onlyFreeDaysAndOneSessionEach() {
    #expect(problems([run(mon, 45, hard: true), run(tue, 40), run(sun, 70)]).first?.days == [tue])
    #expect(problems([run(mon, 45, hard: true), run(wed, 20), run(wed, 20), run(sun, 70)]).first?.days == [wed])
}

@Test func planCheck_noHardDaysBackToBack() {
    // The easy day turned hard next to a hard session that is there already.
    let withRace = layout { $0.fixed = [.init(date: tue, family: .bike, tss: 60, isHard: true)] }
    let refused = problems([run(withRace.slots[0].date, 40, hard: true)], withRace)
    #expect(withRace.slots[0].date == mon)
    #expect(refused.contains { $0.days == [mon] && $0.text.contains("2026-06-02 is a hard day too") })
}

@Test func planCheck_noMoreHardSessionsThanTheWeekHasRoomFor() {
    let refused = problems([run(mon, 45, hard: true), run(wed, 40, hard: true), run(sun, 70)])
    #expect(refused.map(\.days) == [[wed]])
}

@Test func planCheck_nothingHardOnLoadedTissue() {
    let loaded = layout { $0.loaded = [mon: [.run]] }
    let hardDay = loaded.slots.first(where: \.isHard)!.date
    #expect(hardDay != mon)
    let withMonday = layout { $0.loaded = [mon: [.run]]; $0.closed = [tue: .calendar, day("2026-06-04"): .calendar, day("2026-06-05"): .calendar] }
    #expect(problems([run(mon, 40, hard: true)], withMonday).contains { $0.text.contains("not recovered yet") })
}

@Test func planCheck_noTooLargeStepAndNoForeignSport() {
    #expect(problems([run(sun, 110, hard: true)]).contains { $0.days == [sun] && $0.text.contains("At most 99") })
    let swim = PlanCheck.Session(date: wed, family: .swim, tss: 42, isHard: false)
    #expect(problems([run(mon, 45, hard: true), swim, run(sun, 70)]).first?.days == [wed])
}

@Test func planCheck_refusesExcludedExercises() {
    let gym = PlanCheck.Session(date: wed, family: .strength, tss: 0, isHard: false, refusedExercises: ["back_squat"])
    #expect(problems([run(mon, 45, hard: true), gym, run(sun, 70)]).contains { $0.days == [wed] && $0.text.contains("back_squat") })
}

@Test func planCheck_leavesOutOnlyWhatIsAtFault() {
    let sessions = [run(mon, 45, hard: true), run(wed, 80), run(sun, 70)]
    #expect(PlanCheck.passing(sessions, for: layout(), sports: [.run]) == [mon, sun])
    #expect(PlanCheck.passing(good, for: layout(), sports: [.run]) == [mon, wed, sun])
}

// MARK: Strength with a weekly goal

/// Two gym days of 15 sets; the largest so far had 20, so a session may have 22.
private let gymWeek = layout {
    $0.trainsStrength = true
    $0.countsStrength = true
    $0.targets = [mon: [.strength: 90]]
    $0.habits = [.strength: .init(sessionsPerWeek: 2, largestTSS: 60)]
}

private func gym(_ date: Date, sets: Int) -> PlanCheck.Session {
    .init(date: date, family: .strength, tss: Double(sets) * 3, isHard: false)
}

@Test func planCheck_strengthIsJudgedInHardSets() {
    #expect(problems([gym(mon, sets: 15), gym(tue, sets: 14)], gymWeek).isEmpty)
    let tooLarge = problems([gym(mon, sets: 15), gym(tue, sets: 25)], gymWeek)
    #expect(tooLarge.allSatisfy { $0.days == [tue] })
    #expect(tooLarge.first?.text.contains("25 hard sets is too large a step for this athlete. At most 22.") == true)
    let tooSmall = problems([gym(mon, sets: 15), gym(tue, sets: 8)], gymWeek)
    #expect(tooSmall.map(\.days) == [[]])
    #expect(tooSmall.first?.text.contains("8 of 15 hard sets") == true)
    #expect(tooSmall.first?.text.contains("by more sets") == true)
}

/// Without a goal its slots have no size, so any number of sets passes.
@Test func planCheck_strengthWithoutAGoalIsNotJudged() {
    let unsized = layout {
        $0.trainsStrength = true
        $0.targets = [:]
        $0.habits = [.strength: .init(sessionsPerWeek: 1, largestTSS: 30)]
    }
    #expect(unsized.slots.map(\.sets) == [nil])
    #expect(problems([gym(unsized.slots[0].date, sets: 25)], unsized).isEmpty)
}
