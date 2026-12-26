import Foundation
import Testing
@testable import TriGenius

// Pins `Analytics/Recurrence.swift`: which days a rule stands for, how a block
// counts, and what a changed rule keeps. 2026-01-05 is a Monday.

private func day(_ ymd: String) -> Date { DateFormatter.ymd.date(from: ymd)! }
private func days(_ dates: [Date]) -> [String] { dates.map { DateFormatter.ymd.string(from: $0) } }

private let monday = 2, tuesday = 3, thursday = 5, sunday = 1

@Test func aWeeklyRuleStartsOnTheFirstMatchingDay() {
    // Starts on a Wednesday: the first Tuesday is the week after.
    let rule = Recurrence(weekdays: [tuesday], start: "2026-01-07")
    #expect(days(rule.slots(through: day("2026-01-27"))) == ["2026-01-13", "2026-01-20", "2026-01-27"])
}

@Test func sundayClosesTheWeekItsMondayOpens() {
    // Every second week from Monday 5 January: Sunday the 11th belongs to that week, the 18th to the one left out.
    let rule = Recurrence(weekdays: [sunday, monday], intervalWeeks: 2, start: "2026-01-05")
    #expect(days(rule.slots(through: day("2026-01-26"))) == ["2026-01-05", "2026-01-11", "2026-01-19", "2026-01-25"])
}

@Test func twoWeeksCountFromTheWeekOfTheStart() {
    // Starts on Sunday the 11th: its week is that of Monday the 5th, the next one due the week of the 19th.
    let rule = Recurrence(weekdays: [tuesday, sunday], intervalWeeks: 2, start: "2026-01-11")
    #expect(days(rule.slots(through: day("2026-01-31"))) == ["2026-01-11", "2026-01-20", "2026-01-25"])
}

@Test func theClockChangeMovesNoDay() {
    // Central Europe changes on 29 March and 25 October 2026.
    let spring = Recurrence(weekdays: [sunday, monday], start: "2026-03-22")
    let autumn = Recurrence(weekdays: [sunday, monday], start: "2026-10-18")
    #expect(days(spring.slots(through: day("2026-04-05"))) == ["2026-03-22", "2026-03-23", "2026-03-29", "2026-03-30", "2026-04-05"])
    #expect(days(autumn.slots(through: day("2026-11-01"))) == ["2026-10-18", "2026-10-19", "2026-10-25", "2026-10-26", "2026-11-01"])
}

@Test func aSkippedDayStillCountsInTheBlock() {
    let rule = Recurrence(weekdays: [tuesday], start: "2026-01-06", count: 4, skipped: ["2026-01-13"])
    #expect(days(rule.dates(from: day("2026-01-01"), through: day("2026-12-31"))) == ["2026-01-06", "2026-01-20", "2026-01-27"])
    #expect(rule.position(of: "2026-01-20") == 3)
}

@Test func theLastDayIsIncluded() {
    let rule = Recurrence(weekdays: [tuesday], start: "2026-01-06", until: "2026-01-20")
    #expect(days(rule.slots(through: day("2026-12-31"))) == ["2026-01-06", "2026-01-13", "2026-01-20"])
    #expect(rule.next(from: day("2026-01-21")) == nil)
}

@Test func fourWeeksAreUpcomingAndAtLeastTheNextDay() {
    let weekly = Recurrence(weekdays: [monday], start: "2026-01-05")
    let later = Recurrence(weekdays: [monday], start: "2026-06-01")
    #expect(days(weekly.upcoming(today: day("2026-01-05"))) == ["2026-01-05", "2026-01-12", "2026-01-19", "2026-01-26", "2026-02-02"])
    #expect(days(later.upcoming(today: day("2026-01-05"))) == ["2026-06-01"])
}

@Test func aRunOfSkippedDaysDoesNotEndTheRule() {
    let rule = Recurrence(weekdays: [monday], start: "2026-01-05", skipped: ["2026-01-05", "2026-01-12", "2026-01-19"])
    #expect(rule.next(from: day("2026-01-05")) == day("2026-01-26"))
}

@Test func otherWeekdaysKeepTheSessionsAlreadyCounted() {
    // Three Tuesdays done, then Thursdays: three of the six are left.
    let rule = Recurrence(weekdays: [tuesday], start: "2026-01-06", count: 6)
    var edited = rule
    edited.weekdays = [thursday]
    let changed = rule.changed(to: edited, today: day("2026-01-21"))
    #expect(changed.elapsed == 3 && changed.start == "2026-01-21")
    #expect(days(changed.slots(through: day("2026-12-31"))) == ["2026-01-22", "2026-01-29", "2026-02-05"])
}

@Test func otherWeekdaysKeepTheTwoWeekRhythm() {
    // Due in the weeks of 5 and 19 January; changed in the week of the 12th.
    let rule = Recurrence(weekdays: [tuesday], intervalWeeks: 2, start: "2026-01-06")
    var edited = rule
    edited.weekdays = [thursday]
    #expect(days(rule.changed(to: edited, today: day("2026-01-14")).slots(through: day("2026-02-10"))) == ["2026-01-22", "2026-02-05"])
}

@Test func todaysDoneSessionCountsOnce() {
    // Tuesday the 20th is done, then Thursdays: three of the six are left either way.
    let rule = Recurrence(weekdays: [tuesday], start: "2026-01-06", count: 6)
    var edited = rule
    edited.weekdays = [thursday]
    let changed = rule.changed(to: edited, today: day("2026-01-20"), doneToday: true)
    #expect(changed.elapsed == 3 && changed.start == "2026-01-21")
    #expect(days(changed.slots(through: day("2026-12-31"))) == ["2026-01-22", "2026-01-29", "2026-02-05"])
    // Today stays one of the weekdays: it is no slot of the new rule as well.
    edited.weekdays = [tuesday, thursday]
    #expect(days(rule.changed(to: edited, today: day("2026-01-20"), doneToday: true).slots(through: day("2026-12-31")))
        == ["2026-01-22", "2026-01-27", "2026-01-29"])
}

@Test func theFirstSessionDoneTodayCounts() {
    let rule = Recurrence(weekdays: [tuesday], start: "2026-01-06", count: 2)
    var edited = rule
    edited.weekdays = [thursday]
    #expect(days(rule.changed(to: edited, today: day("2026-01-06"), doneToday: true).slots(through: day("2026-12-31"))) == ["2026-01-08"])
}

@Test func aSundayDoneKeepsTheTwoWeekRhythm() {
    // Due in the weeks of 5 and 19 January; Sunday the 11th is done, the week of the 12th stays free.
    let rule = Recurrence(weekdays: [sunday], intervalWeeks: 2, start: "2026-01-05")
    var edited = rule
    edited.weekdays = [monday]
    #expect(days(rule.changed(to: edited, today: day("2026-01-11"), doneToday: true).slots(through: day("2026-02-10"))) == ["2026-01-19", "2026-02-02"])
}

@Test func anotherEndKeepsTheRestOfTheRule() {
    let rule = Recurrence(weekdays: [tuesday], start: "2026-01-06", count: 6, skipped: ["2026-01-13"])
    var edited = rule
    edited.count = 8
    let changed = rule.changed(to: edited, today: day("2026-01-21"))
    #expect(changed.start == "2026-01-06" && changed.count == 8 && changed.skipped == ["2026-01-13"])
}

@Test func endingLeavesTheDaysBefore() {
    let rule = Recurrence(weekdays: [tuesday], start: "2026-01-06", count: 6)
    #expect(days(rule.ending(before: "2026-01-20")?.slots(through: day("2026-12-31")) ?? []) == ["2026-01-06", "2026-01-13"])
    #expect(rule.ending(before: "2026-01-06") == nil)
}

@Test func theStoredRuleReadsBack() {
    let rule = Recurrence(weekdays: [tuesday, sunday], intervalWeeks: 2, start: "2026-01-06", startMinute: 1080,
                          until: "2026-03-01", skipped: ["2026-01-20"], elapsed: 2)
    #expect(Recurrence(json: rule.json) == rule && rule.json.contains("\"interval_weeks\":2"))
    #expect(Recurrence(json: "") == nil)
}

@Test func aPlanIdNamesTemplateAndDay() {
    let slot = Recurrence.slot(ofPlan: Recurrence.planId(template: "ABC", day: "2026-01-06"))
    #expect(slot?.template == "ABC" && slot?.day == "2026-01-06")
    #expect(Recurrence.slot(ofPlan: "local:ABC") == nil)
}
