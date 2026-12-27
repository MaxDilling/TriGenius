import Testing
import Foundation
@testable import TriGenius

// Pins planned against done per training week.

private let cal: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "Europe/Berlin")!
    c.firstWeekday = 2
    return c
}()

/// Monday, 2026-09-07; `day(7)` is the next Monday.
private func day(_ offset: Int) -> Date {
    cal.date(byAdding: .day, value: offset, to: cal.date(from: DateComponents(year: 2026, month: 9, day: 7))!)!
}

private func session(_ offset: Int, done: Bool = true, planned: PlanAdherence.Amounts = .init(),
                     actual: PlanAdherence.Amounts = .init()) -> PlanAdherence.Session {
    .init(day: day(offset), isDone: done, planned: planned, actual: actual)!
}

private func weeks(_ sessions: [PlanAdherence.Session], breaks: Set<Date> = [], until: Date) -> [PlanAdherence.Week] {
    PlanAdherence(sessions, breaks: breaks, until: until, calendar: cal).weeks
}

@Test func planAdherence_comparesOnlyWhatBothSidesHave() {
    let result = weeks([
        session(0, planned: .init(minutes: 60, tss: 50), actual: .init(minutes: 66, tss: 58)),
        // Done without a load: its planned load is no part of the comparison.
        session(2, planned: .init(minutes: 45, tss: 40), actual: .init(minutes: 40)),
        session(3, planned: .init(strengthMinutes: 50, strengthPoints: 45), actual: .init(strengthMinutes: 55, strengthPoints: 36)),
        // Missed: counted, but in no comparison.
        session(5, done: false, planned: .init(minutes: 120, tss: 90)),
    ], until: day(8))
    #expect(result == [.init(start: day(0), planned: 4, done: 3,
                             plannedAmounts: .init(minutes: 105, tss: 50, strengthMinutes: 50, strengthPoints: 45),
                             actualAmounts: .init(minutes: 106, tss: 58, strengthMinutes: 55, strengthPoints: 36))])
}

@Test func planAdherence_judgesOnlyWhatWasSynced() {
    // Synced through Tuesday: that day's open session is not missed yet, one done ahead counts.
    let result = weeks([session(0, done: false), session(1, done: false), session(3)], until: day(1))
    #expect(result.map { [$0.planned, $0.done] } == [[2, 1]])
}

@Test func planAdherence_aSuggestionCountsNeitherWay() {
    #expect(PlanAdherence.Session(day: day(0), isDone: false, isSuggestion: true) == nil)
    #expect(PlanAdherence.Session(day: day(0), isDone: true, isSuggestion: true) == nil)
}

@Test func planAdherence_aRaceCountsOnceItIsLinked() {
    #expect(PlanAdherence.Session(day: day(0), isDone: false, isRace: true) == nil)
    #expect(PlanAdherence.Session(day: day(0), isDone: true, isRace: true)?.isDone == true)
}

@Test func planAdherence_leavesOutBreaksAndEmptyWeeks() {
    let result = weeks([session(0), session(7, done: false), session(21)], breaks: [day(7)], until: day(28))
    #expect(result.map(\.start) == [day(0), day(21)])
}

@Test func planAdherence_exportsTheMeasuresItHas() {
    let rows = PlanAdherence([session(0, planned: .init(minutes: 60.4), actual: .init(minutes: 66.5)), session(1, done: false)],
                             breaks: [], until: day(7), calendar: cal).exportRows
    #expect(rows.count == 1)
    #expect(rows.first?["sessions_planned"] as? Int == 2)
    #expect(rows.first?["sessions_done"] as? Int == 1)
    #expect(rows.first?["done_minutes"] as? [String: Double] == ["planned": 60, "actual": 67])
    #expect(rows.first?["done_tss"] == nil)
}
